#!/usr/bin/env bash
# AI 상무관 사전 심층조사 재생성
# 기본: 통상협력국 회사용 Claude(claude-work CLI + 웹검색)로 먼저 생성하고, 실패하면 기존 Codex(codex --search exec, ChatGPT 구독)로 다시 시도.
# 사용법: bash gen_missions.sh [동시실행수=3] [대상 예: uz_supply ...]
# 환경변수:
#   ENGINE=claude|codex   한쪽만 사용 (기본 claude → 실패 시 codex)
#   MERGE=1               끝나면 merge_missions.py 실행 (주의: out/ 에 있는 카드만으로 ../data/missions.json 을 새로 만듦)
#   CHECKED_DATE=YYYY-MM-DD  카드 checked_date (기본: 오늘)
# 결과: out/<cc>_<mission>.json, out/<cc>_<mission>.engine (어느 엔진이 만들었는지), logs/<건>.log
# 병합·배포는 결과를 확인한 뒤 따로 한다. 기존 카드(63건)는 다시 만들지 않는 한 그대로 유지된다.
set -uo pipefail
cd "$(dirname "$0")"
PAR=${1:-3}; shift || true
TARGETS=("$@"); [ ${#TARGETS[@]} -eq 0 ] && TARGETS=($(ls seeds | grep -E '^[a-z]{2}_(supply|entry|partner)\.json$' | sed 's/\.json$//'))
ENGINE=${ENGINE:-auto}
CHECKED_DATE=${CHECKED_DATE:-$(date +%F)}
CLAUDE_WORK=${CLAUDE_WORK_BIN:-claude-work}
mkdir -p out logs

valid_json(){ python3 -c "import json,sys;json.load(open(sys.argv[1]))" "$1" 2>/dev/null; }

run_claude(){
  t=$1
  prompt="$(cat mission_prompt.md)

<seed>
$(cat seeds/$t.json)
</seed>

추가 지시: 규칙 7의 checked_date 는 \"$CHECKED_DATE\" 로 쓴다. 웹검색(WebSearch)과 페이지 열람(WebFetch)으로 출처를 직접 확인한 뒤 작성한다. 최종 응답은 JSON 하나만."
  "$CLAUDE_WORK" -p --tools "WebSearch,WebFetch" --allowedTools "WebSearch,WebFetch" --permission-mode dontAsk \
     --no-session-persistence --output-format json --json-schema "$(cat mission_schema.json)" "$prompt" > logs/$t.claude.json 2> logs/$t.claude.err \
  && python3 - "$t" <<'PY'
import json, sys
t = sys.argv[1]
j = json.load(open(f'logs/{t}.claude.json', encoding='utf-8'))
if j.get('is_error'): sys.exit(1)
d = j.get('structured_output')
if d is None:
    txt = str(j.get('result') or '').strip()
    if txt.startswith('```'): txt = txt.split('\n', 1)[1].rsplit('```', 1)[0]
    d = json.loads(txt)
json.dump(d, open(f'out/{t}.json.tmp', 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
PY
}

run_codex(){
  t=$1
  prompt="$(cat mission_prompt.md)

<seed>
$(cat seeds/$t.json)
</seed>"
  codex --search exec --skip-git-repo-check --ephemeral -s read-only \
       --output-schema mission_schema.json -o out/$t.json.tmp "$prompt" > logs/$t.codex.log 2>&1
}

run_one(){
  t=$1
  rm -f out/$t.json.tmp
  if [ "$ENGINE" != codex ] && command -v "$CLAUDE_WORK" >/dev/null; then
    if run_claude "$t" && valid_json out/$t.json.tmp; then
      mv out/$t.json.tmp out/$t.json; echo claude-work > out/$t.engine; echo "OK  $t (claude-work)"; return
    fi
    echo "  claude-work 실패 $t → Codex로 재시도" ; rm -f out/$t.json.tmp
  fi
  if [ "$ENGINE" != claude ]; then
    if command -v codex >/dev/null && codex login status >/dev/null 2>&1; then
      if run_codex "$t" && valid_json out/$t.json.tmp; then
        mv out/$t.json.tmp out/$t.json; echo codex > out/$t.engine; echo "OK  $t (codex fallback)"; return
      fi
    else echo "  codex 사용 불가(미설치 또는 로그인 필요)"; fi
  fi
  rm -f out/$t.json.tmp; echo "FAIL $t (logs/$t.*)"
}
export -f run_one run_claude run_codex valid_json
export ENGINE CHECKED_DATE CLAUDE_WORK
printf '%s\n' "${TARGETS[@]}" | xargs -P "$PAR" -I{} bash -c 'run_one {}'
if [ "${MERGE:-0}" = 1 ]; then python3 merge_missions.py; else echo "병합 안 함 (MERGE=1 일 때만 ../data/missions.json 갱신)"; fi
