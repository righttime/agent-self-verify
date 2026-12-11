# 기억 격리 수리 절차 (수동)

`guard-memory.sh` 는 **읽기 전용**이라서 여기서 수리를 하지 않는다.
공개 스킬이 에이전트 내부 상태 DB 를 스스로 고치게 하는 건 위험하므로 의도적으로 분리했다.

아래는 **사람이 직접 실행하는** 절차다.

## 언제 실행하나

`bash scripts/guard-memory.sh` 결과에 `⚠ 격리 발견` 이 떴을 때만 실행한다.
(격리 없으면 실행하지 말 것)

## 왜 두 레벨인가

| 레벨 | 위치 | 왜 필요한가 |
|---|---|---|
| 파일 레코드 | 상태 DB `plugin_state_entries` (`core:memory-artifact-provenance`) | 파일 단위 provenance |
| **청크 레코드** | 에이전트 DB `memory_index_chunk_provenance` | **실제 자동 주입 단위** |

파일 레코드만 정리하면 **복구가 안 된다.** 청크가 untrusted 로 남으면 파일은 정상인데
자동 주입에서 계속 제외된다. **둘 다** 정리해야 한다.

## 실행

```bash
python3 - <<'EOF'
import sqlite3, os, json

home = os.path.expanduser('~/.openclaw')
state_db = None
for c in (os.path.join(home,'state','openclaw.sqlite'), os.path.join(home,'openclaw.sqlite')):
    if os.path.exists(c) and os.path.getsize(c) > 0:
        state_db = c; break
agent_db = os.path.join(home,'agents','main','agent','openclaw-agent.sqlite')

# 1) 파일 레코드 정리
c = sqlite3.connect(state_db, timeout=8)
c.execute('PRAGMA busy_timeout=8000')
rows = c.execute("""select entry_key, value_json from plugin_state_entries
    where plugin_id='core:memory-artifact-provenance'""").fetchall()
bad = []
for key, vj in rows:
    try: v = json.loads(vj)
    except Exception: continue
    if v.get('originClass') not in (None, 'agent'):
        bad.append(key)
for k in bad:
    c.execute('delete from plugin_state_entries where entry_key=?', (k,))
c.commit(); c.close()
print('파일 레코드 %d건 정리' % len(bad))

# 2) 청크 레코드 정리 (실제 주입 단위)
c = sqlite3.connect(agent_db, timeout=8)
c.execute('PRAGMA busy_timeout=8000')
cur = c.execute("""update memory_index_chunk_provenance set origin_class='agent'
    where origin_class='untrusted'
      and chunk_id in (select id from memory_index_chunks
          where path='MEMORY.md' or path='USER.md' or path like 'memory/%.md')""")
c.commit(); c.close()
print('청크 %d건 복구' % cur.rowcount)
EOF
```

## 주의

- **파일 내용은 절대 건드리지 않는다.** 레코드만 정리한다.
- 정리 후 폴백 판정은 `agent` → 자동 주입이 복구된다.
- **다음 추적 쓰기는 오너 턴이어야** `agent` 로 재기록된다.
  (비오너 턴·백그라운드 연속 턴에서 쓰면 또 격리된다)
- 세션 트랜스크립트(`sessions/`) 청크는 기억 파일이 아니므로 기본 대상이 아니다.
  필요하면 같은 방식으로 `path like 'sessions/%'` 를 추가하되, 자기 대화 기록을
  임의로 '신뢰' 처리하는 것이니 신중할 것.
