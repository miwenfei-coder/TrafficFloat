# TrafficFloat

Read [README.md](README.md), [work-log.md](work-log.md) and [项目总结.md](项目总结.md) before editing. The parent workspace applies the shared team rules.

## File zones

| Zone | Path | Contents |
| --- | --- | --- |
| Source | Repository root, `Sources/`, `Tests/`, `scripts/` | App source, tests, build scripts and project records |
| Work | `.work/YYYY-MM-DD_topic/` | Local baselines and verification evidence |
| Cache | `~/Library/Caches/TrafficFloat/` | Regenerable build output and staging bundles |

`.build/` and `build/` are legacy local build locations also used by the current build script. The installed app is at `~/Applications/TrafficFloat.app`. Runtime data is in `~/Library/Application Support/TrafficFloat/`.

At closeout check `git status --short`, `git diff --check` and the current batch's links and paths. Keep subscription credentials and provider responses outside the repository.
