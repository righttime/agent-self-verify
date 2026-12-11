# agent-self-verify

**에이전트 자기검증 3종** — 조용한 실패를 없애고, 기억이 안 읽히는 걸 복구하고, 실수를 학습합니다.

[🇰🇷 한국어](README.md) · [🇬🇧 English](README.en.md)


## 배포 노트 (2026-12-11)

- ClawHub: `righttime/agent-self-verify` v1.0.4 published · `righttime/memory-provenance-audit` v1.0.1 published
- publish 는 **절대경로**로 할 것. 상대경로는 워크스페이스 설치본을 올린다.
- 스킬 폴더에 `.clawhubignore` 로 `__pycache__/` `*.pyc` 를 명시할 것
  (저장소 루트 .gitignore 로는 패키징에서 안 막힌다).
- 격리 해제(승격) 절차는 어떤 패키지에도 넣지 말 것 → `malicious` 판정.
- 읽기 전용을 주장하면 파일 생성까지 없애야 한다 → `suspicious` 판정.

## 스킬 2개로 분리 (v1.0.3 / 2026-12-11)

원래 한 스킬에 있던 **기억 격리 감지**를 분리했습니다.

| ClawHub 슬러그 | 내용 | 표면 |
|---|---|---|
| `agent-self-verify` | 잡 증거 판정(`verify-job.sh`) + 성공/실패 학습 저장소(`learn-outcome.py`) | 쓰기 허용(워크스페이스 `out/` 한정) |
| `memory-provenance-audit` | 기억 provenance 격리 **감지만**(`guard-memory.sh`) | **완전 읽기 전용** |

<p align="center"><img src="assets/hero3.png" alt="memory-provenance-audit" width="640"></p>


`memory-provenance-audit` 는 격리를 해제하거나 신뢰 상태를 바꾸는 기능이 없습니다.
수리는 운영자가 공식 절차로 직접 판단해 처리합니다(자동 승격은 의도적으로 제외).

`docs/repair-memory.md` 는 GitHub 참고용이며 어떤 ClawHub 패키지에도 포함되지 않습니다.


## 왜

에이전트 시스템에서 가장 위험한 실패는 **조용한 실패**입니다.

- 잡이 `status=ok` 인데 실제로는 **38시간 동안 죽어 있었다** (실측 사례)
- 기억 파일을 편집했는데 provenance 가 `untrusted` 로 남아 **자동 주입에서 제외**됐다
- 같은 실수를 반복하면서 "이번엔 다르다" 는 근거 없이 믿고 있었다

이 스킬은 그 셋을 일반화합니다. **의존성 없음** (bash + python3 표준 라이브러리만).

## 1) 잡을 증거로 판정

```bash
source scripts/verify-job.sh
verify_begin "잡 이름" "예상 소요초"
...작업...
verify_end out/result.json out/artifact.txt
```

| 상태 | 조건 |
|---|---|
| `ok` | 예상 시간 내 끝났고 **산출물이 실제로 존재** |
| `failed` | 오류로 종료 |
| `skipped` | 선점/동시제한으로 시작 못 함 |
| `timeout` | 예상 소요시간 초과 |
| `unverified` | 끝났지만 산출물 증거 확인 못 함 |

산출물 인자가 없으면 `ok` 가 될 수 없습니다 → `unverified`.
**`unverified` 를 남기는 게 성공입니다.** 조용히 사라지면 안 됩니다.

## 2) 기억 격리 감지·복구

```bash
bash scripts/guard-memory.sh          # 감지만
bash scripts/guard-memory.sh --fix    # 정리 → 자동 주입 복구
```

**★ 두 레벨 다 봐야 합니다**

| 레벨 | 위치 |
|---|---|
| 파일 레코드 | state DB `plugin_state_entries` |
| **청크 레코드** | agent DB `memory_index_chunk_provenance` — **실제 자동 주입 단위** |

파일 레코드만 정리해선 복구 안 됩니다. 청크가 실제 주입 단위라서, 청크가 `untrusted` 면
파일은 정상인데 기억이 안 읽힙니다. **둘 다** 처리해야 합니다.

파일 *내용*은 절대 건드리지 않고 레코드만 정리합니다.

## 3) 성공/실패를 학습해 재사용

```bash
python3 scripts/learn-outcome.py add '{
  "domain": "browser",
  "condition": "탭이 멈췄을 때",
  "blocker": "렌더러 무응답",
  "success": "ping 으로 생존 확인 후 탭 재생성",
  "criteria": "새 탭에서 DOM 읽기 성공",
  "confirmedOn": "2026-12-08"
}'

python3 scripts/learn-outcome.py find 탭
```

- 실제로 확인된 경우만 기록 (`criteria` + `confirmedOn` 필수)
- 개인정보·인증정보는 자동 마스커
- 같은 (domain + condition) 키는 덮어씀

## 조합 — 이것이 핵심

```
실패한 잡 → verify_end 가 'unverified'/'failed' 로 남김
          → learn-outcome.py add 로 원인·해결법 기록
          → 다음 시도 직전에 learn-outcome.py find 로 재사용
          → guard-memory.sh 로 기억 격리까지 점검
```

**"실패 → 학습 → 재사용"** 루프가 자동으로 닫힙니다.

## 실측 기록 (2026-12-08)

이 스킬을 만든 자리에서 **자기 자신의 격리를 발견·복구**했습니다.

- untrusted 청크 326건 중 기억 파일 관련 7건(`memory/*.md`)이 실제 문제
- `--fix` 실행 후 재확인 → **격리 없음**
- 세션 트랜스크립트(`sessions/`) 319건은 기억 파일이 아니므로 기본 대상에서 제외

## 라이선스

MIT
