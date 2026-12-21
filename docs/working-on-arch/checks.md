# Checks for a change

Part of [Working on Arch](../../AGENTS.md), which holds the rules for every task. Read this before choosing or running a check, or running `scripts/setup_cef.sh`. The checks for every patch and for Markdown are in [AGENTS.md](../../AGENTS.md#verify-the-requested-result). Before running an app, read [Running apps](running-apps.md). The rules for tests and checks stored in the repository are in [Automated tests](automated-tests.md).

Run commands from the repository root. On a new checkout or after a CEF pin change, inspect `scripts/setup_cef.sh` before using it. It downloads the pinned distribution and replaces local CEF inputs. Do not run setup for a documentation change.

| Change | Check |
| --- | --- |
| Swift or bridge source | Run `swift test`, which builds every target first. Check that the tests actually ran. |
| App behavior or packaging | After building, `./scripts/bundle_app.sh` assembles `build/Arch.app`. Exercise the affected path in the intended build and relevant engines. Building, bundling, signing, launching, installing and observing a result are distinct checks. |
| UI or input | Compare the same state and window size before and after. Exercise the actual control, keyboard path and affected states. For layout and hit testing, check both axes, edges and neighboring controls. For motion, inspect intermediate frames. Still images establish endpoints only. |
| README or hero | Edit `resources/README.preset.md` or the hero inputs, run `./scripts/readme_update.sh`, then inspect both generated outputs. Do not hand-edit `README.md`. |

`./scripts/verify.sh` runs the automated checks that apply to your working changes: `scripts/test_git_guard.py` and `swift test`, and nothing else. It does not replace the other rows of the table. `./scripts/verify.sh --since <base>` does the same for a branch. The script reuses passing results as long as the inputs and tools stay the same. See [checks by risk](../../README.md#checks).
