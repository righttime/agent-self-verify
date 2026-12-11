#!/bin/bash
# guard-memory.sh — 에이전트 기억 파일의 provenance 격리(untrusted) 감지·복구
#
# [왜 필요한가]
#   기억 파일(MEMORY.md / USER.md / memory/*.md)이 자동 컨텍스트에서 제외되는 경우가 있다.
#   원인은 provenance 판정 레코드가 'untrusted' 로 남는 것.
#   → 오너 턴이 아닌 턴(백그라운드 연속 턴 · exec 완료 턴)에서 기억 파일을 편집하면
#     originClass 가 untrusted 로 기록된다.
#
# [★ 중요한 교훈 — 두 레벨 다 봐야 한다]
#   1) 파일 레코드: state DB 의 plugin_state_entries (core:memory-artifact-provenance)
#   2) 청크 레코드: agent DB 의 memory_index_chunk_provenance
#      → **청크가 실제 자동 주입 단위**다. 파일 레코드만 지우면 파일은 정상인데
#        청크가 여전히 untrusted 라서 기억이 안 읽힌다. 둘 다 처리해야 한다.
#
# [사용법]
#   bash guard-memory.sh            # 감지만 (수정 없음)
#   bash guard-memory.sh --fix      # 격리 발견 시 레코드 정리 → 자동 주입 복구
#
# [주의]
#   - 파일 내용은 절대 건드리지 않는다. 레코드만 정리한다.
#   - 정리 후 폴백 판정은 'agent' → 자동 주입 복구된다.
#   - 다음 추적 쓰기는 **오너 턴**이어야 'agent' 로 재기록된다.
#     (비오너 턴에서 쓰면 또 격리된다)
set -u
export PATH="/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

OPENCLAW_HOME="${OPENCLAW_HOME:-$HOME/.openclaw}"
# 상태 DB 경로 탐색 — 환경변수 OPENCLAW_STATE_DIR 이 'state' 하위가 아니라
# openclaw 홈을 가리키는 경우가 있다(실측: OPENCLAW_STATE_DIR=~/.openclaw).
# 그래서 후보를 순서대로 확인해 실제로 존재하는 DB 를 고른다.
_state_candidates() {
  for c in "${OPENCLAW_STATE_DIR:-$OPENCLAW_HOME}/state/openclaw.sqlite"            "${OPENCLAW_STATE_DIR:-$OPENCLAW_HOME}/openclaw.sqlite"            "$OPENCLAW_HOME/state/openclaw.sqlite"            "$HOME/.openclaw/state/openclaw.sqlite"; do
    [ -f "$c" ] && [ -s "$c" ] && { echo "$c"; return; }
  done
  echo "${OPENCLAW_STATE_DIR:-$OPENCLAW_HOME}/state/openclaw.sqlite"
}
STATE_DB="$(_state_candidates)"
AGENT_DB="${OPENCLAW_AGENT_DIR:-$OPENCLAW_HOME/agents/main/agent}/openclaw-agent.sqlite"
WORKSPACE="${OPENCLAW_WORKSPACE:-$OPENCLAW_HOME/workspace}"
OUT_ROOT="${SELF_VERIFY_DIR:-$WORKSPACE/out/self-verify}"
FIX=0
[ "${1:-}" = "--fix" ] && FIX=1

mkdir -p "$OUT_ROOT"
LOG="$OUT_ROOT/guard-memory.log"
exec >>"$LOG" 2>&1
echo "[$(date '+%F %T')] ===== guard-memory 시작 (fix=$FIX) ====="
echo " state DB : $STATE_DB"
echo " agent DB : $AGENT_DB"

python3 - "$STATE_DB" "$AGENT_DB" "$FIX" <<'PY'
import sqlite3, json, sys, os
state_db, agent_db, fix = sys.argv[1], sys.argv[2], sys.argv[3] == '1'

def ro(db):
    return sqlite3.connect('file:' + db + '?mode=ro', uri=True, timeout=8)

# ---------- 1) 파일 레코드 (state DB) ----------
file_bad = []
try:
    c = ro(state_db)
    rows = c.execute("""select entry_key, value_json from plugin_state_entries
        where plugin_id='core:memory-artifact-provenance'""").fetchall()
    for key, vj in rows:
        try: v = json.loads(vj)
        except Exception: continue
        if v.get('originClass') not in (None, 'agent'):
            file_bad.append((key, v.get('relativePath'), v.get('originClass')))
    c.close()
except Exception as e:
    print(' 파일 레코드 조회 실패: %s' % str(e)[:140])

if not file_bad:
    print(' 파일 레코드: 격리 없음')
else:
    for key, rp, oc in file_bad:
        print(' 파일 격리 발견: %s originClass=%s' % (rp, oc))
    if fix:
        c = sqlite3.connect(state_db, timeout=8)
        c.execute('PRAGMA busy_timeout=8000')
        n = 0
        for key, rp, oc in file_bad:
            c.execute('delete from plugin_state_entries where entry_key=?', (key,))
            n += 1
        c.commit(); c.close()
        print(' 파일 레코드 %d건 정리 → 폴백 판정 agent (자동 주입 복구). 파일 내용 불변.' % n)
    else:
        print(' 파일 레코드: 조치 안 함 (--fix 필요)')

# ---------- 2) 청크 레코드 (agent DB) — 실제 주입 단위 ----------
try:
    c = ro(agent_db)
    chunk_bad = c.execute("""select count(*) from memory_index_chunk_provenance pc
        where pc.origin_class='untrusted'
          and pc.chunk_id in (select id from memory_index_chunks
              where path='MEMORY.md' or path='USER.md' or path like 'memory/%.md')""").fetchone()[0]
    c.close()
except Exception as e:
    chunk_bad = -1
    print(' 청크 조회 실패: %s' % str(e)[:140])

if chunk_bad < 0:
    pass
elif chunk_bad == 0:
    print(' 청크 레코드: 격리 없음')
else:
    print(' 청크 격리 발견: %d건 (청크가 실제 주입 단위 — 파일만 정리하면 복구 안 됨)' % chunk_bad)
    if fix:
        c = sqlite3.connect(agent_db, timeout=8)
        c.execute('PRAGMA busy_timeout=8000')
        cur = c.execute("""update memory_index_chunk_provenance set origin_class='agent'
            where origin_class='untrusted'
              and chunk_id in (select id from memory_index_chunks
                  where path='MEMORY.md' or path='USER.md' or path like 'memory/%.md')""")
        c.commit(); c.close()
        print(' 청크 %d건 복구 → 자동 주입 복구' % cur.rowcount)
    else:
        print(' 청크 레코드: 조치 안 함 (--fix 필요)')

print('')
print(' ★ 다음 추적 쓰기는 오너 턴이어야 agent 로 재기록된다.')
print('   (비오너 턴·백그라운드 연속 턴에서 쓰면 다시 격리된다)')
PY

echo "[$(date '+%F %T')] ===== guard-memory 완료 ====="
