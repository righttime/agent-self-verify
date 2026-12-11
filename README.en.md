# agent-self-verify

**Three self-verification mechanisms for AI agents** — kill silent failures, recover quarantined memory, learn from mistakes.

[🇰🇷 한국어](README.md) · [🇬🇧 English](README.en.md)

## Why

The most dangerous failure in an agent system is the **silent** one.

- A job reported `status=ok` while actually being **dead for 38 hours** (measured case)
- A memory file was edited, but its provenance stayed `untrusted`, so it was **excluded from auto-injection**
- The agent kept repeating the same mistake on the belief that "this time is different"

This skill generalizes all three. **No dependencies** (bash + python3 stdlib only).

## 1) Verify jobs by evidence

```bash
source scripts/verify-job.sh
verify_begin "job name" "expected seconds"
...work...
verify_end out/result.json out/artifact.txt
```

| status | condition |
|---|---|
| `ok` | finished in time **and the artifacts exist** |
| `failed` | errored |
| `skipped` | could not start (lock/preemption) |
| `timeout` | exceeded expected duration |
| `unverified` | finished but artifact evidence not confirmed |

With no artifact arguments, `ok` is impossible → `unverified`.
**Leaving an `unverified` is the success case.** It must not vanish silently.

## 2) Detect & fix quarantined memory

```bash
bash scripts/guard-memory.sh          # detect only
bash scripts/guard-memory.sh --fix    # repair → auto-injection restored
```

**★ Both levels matter**

| level | where |
|---|---|
| file records | state DB `plugin_state_entries` |
| **chunk records** | agent DB `memory_index_chunk_provenance` — **the actual injection unit** |

Cleaning only the file records does not restore memory: chunks are what actually get injected,
so a quarantined chunk keeps the file looking fine while memory stays unreadable. **Both** must be handled.

File *contents* are never touched — only records are repaired.

## 3) Learn from outcomes

```bash
python3 scripts/learn-outcome.py add '{"domain":"browser","condition":"tab frozen","blocker":"renderer unresponsive","success":"ping for liveness, then recreate the tab","criteria":"DOM read succeeded in the new tab","confirmedOn":"2026-12-08"}'
python3 scripts/learn-outcome.py find tab
```

- Only record what was actually confirmed (`criteria` + `confirmedOn` required)
- Secrets/PII are auto-masked
- Same (domain + condition) key overwrites

## Combining them — the point

```
failed job → verify_end leaves 'unverified'/'failed'
           → learn-outcome.py add records cause + fix
           → learn-outcome.py find reuses it next time
           → guard-memory.sh checks memory integrity
```

The **"fail → learn → reuse"** loop closes automatically.

## Measured (2026-12-08)

While building this skill it found and repaired **its own** quarantine:

- 326 untrusted chunks; 7 were actual memory files (`memory/*.md`)
- after `--fix`: **no quarantine**
- session transcripts (`sessions/`, 319) are not memory files → excluded by default

## License

MIT
