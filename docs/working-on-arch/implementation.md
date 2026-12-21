# Implementation

Part of [Working on Arch](../../AGENTS.md), which holds the rules for every task. Read this before changing code or UI, fixing a bug, adding a service or dependency, using a design measurement, splitting work among workers or handing off a long task. Before running a build, read [Running apps](running-apps.md). Before choosing checks, read [Checks for a change](checks.md).

## Before the change

- Read [DESIGN.md](../../DESIGN.md) before UI work. For nontrivial changes, briefly plan the files, expected behavior and verification. Keep temporary plans out of tracked files.
- For a bug, establish trigger, expected result and actual result. Reproduce it when possible. Trace the failing path. If reproduction is blocked, label the hypothesis and check an observable consequence.
- For design measurements, match the latest published release tag to its commit and remote `main`. Use `git show <sha>:<path>` or `git grep` at that revision. If the branch has advanced, identify the difference and use the shipped commit. Do not substitute `develop`, a mockup or an unverified checkout. A different reference applies only when the user names it.

## Make the change

- Modify the existing path that owns the behavior. Reuse a suitable component or API after checking its contract. Keep unrelated layout, defaults, shortcuts, data formats and public behavior intact. Avoid parallel implementations, unrelated cleanup and speculative dependencies.
- Trace ownership through the relevant window, Persona, Space, tab, document and session. Check what happens when the user switches, closes, cancels or retries during asynchronous work. Preserve isolation and avoid applying a stale result to a new owner. Try migrations on disposable examples of earlier data.
- Run independent checks in parallel. Give each worker a distinct scope, baseline and expected result. Serialize overlapping edits and jobs sharing one build directory. The primary agent inspects the integrated diff and verifies outcomes. Report background work only after starting it.
- For a long task or handoff, keep a short task-local record of current decisions, outstanding approvals, the starting revision and pre-existing changes, work in progress, checks and remaining blockers. Exclude secrets. Reconcile it with the latest messages and worktree after resuming. Never replay old jobs automatically.

## Find the right layer

| Concern | Where to start | Boundary |
| --- | --- | --- |
| Targets and app entry points | [Package.swift](../../Package.swift), `Packages/ARCHApp/Sources/` | Maintain the manifest by hand. Add a target for a genuinely new module. The app, helper and CLI are separate executables. |
| Features and controls | `Packages/ARCH/Sources/`, [feature index](../features.md), [design system](../../DESIGN.md) | Locate the owner and shared parts first. Feature rows describe scope. A fix does not require a new module or a queue entry. |
| Browsing and rendering | [Engine contract](../engine-protocol.md), `Packages/ARCHKit/Sources/ARCHEngine*`, `CEFBridge` | Keep app policy above the adapters. Trace both Chromium through CEF and WebKit. Extend the protocol only for a demonstrated caller. Identify the missing engine capability and evaluate app-level alternatives before proposing an engine change. |
| AI and automation | [AI interface](../ai.md), [in-app agents](../agents.md) | Route AI through the provider-neutral interface. Users supply their own connections. Keep credentials in Keychain and send authentication keys only to their provider. Preserve the distinction between session policy and outside-client grants. |
| Persistence and sync | [Windows and Personas](../windows-personas.md), [sync](../sync.md) | Check old data, missing values, private sessions and cross-device changes when relevant. Keep tests off the user's profile. |

For in-app actions within tab range, Read Only refuses actions, Ask Before Acting asks once on the panel card, and Act in Agent Tabs and Always Allow proceed without another prompt. Closing user tabs follows the same rule. Keep policy centralized. Do not add gates by tool, tab kind, Space or Persona. Outside programs follow their grants. Do not change access policy as a side effect of a UI fix.

Prefer public macOS facilities on both engines, including system media services and the user's password manager. If a private API is necessary, require the global, API and feature flags on `flags://`, a quiet availability check and a public fallback or hidden feature. Record it in [Private APIs](../features.md#private-apis). CEF source work belongs in `taeyoon0137/arch-chromium` under its own instructions. Consume a pinned release in `scripts/setup_cef.sh` and record engine changes in the plan.

## Project boundaries

- Do not add hosted services, telemetry, crash reporting or remote flags. Updates use Sparkle with the project's release assets and profiling off. The CloudKit release notice carries only the version and build number. Keep signing secrets in the release secret store. See [updates](../updates.md).
