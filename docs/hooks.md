# Hooks design

This note designs hooks for Arch, feature rows 66 to 68, 71, and 72. A hook runs a script when a browser event matches it, and the script can run an agent. Each part has one job, one interface, and its own tests, so a later feature can use one part without the others: browser events, the shared hook scheduler, model tiers, the hook registry, the script runner, the agent run API, the agent hook editor with the Tidy Tab Names preset, and the same parts for outside programs. Browser events, the shared hook scheduler, model tiers, the hook registry, the JavaScript and shell script runners, the agent run API, the agent hook editor, Tidy Tab Names, and outside-program hooks are built. Bundle checks VII.23.1, VII.24.1, VII.25.1, VII.26.1, VII.27.1, VII.30 (regression check 91), VII.31.1, and VII.32 remain in `docs/plan.md`. The design builds on the AI interface (`docs/ai.md`), the plugin system (`docs/plugins.md`), and agents (`docs/agents.md`), whose rules apply unless this note says otherwise.

Terms: an "event" is a `BrowserEvent` delivered by the browser event bus. A "hook" is a trigger, a filter, and a script that Arch runs for each matching event. A "run" is one script handling one event. An "agent run" is one call of the agent run API: a prompt with a model choice, a record level, granted tools, and caller-selected limits. An "agent hook" is a hook whose script the agent hook editor writes around one agent run.

## Purpose and principles

- One source of browser events serves every consumer: the AI hook center, hooks, plugins, and outside programs. Events carry identifiers, kinds, engines, reasons, and addresses, never page text, titles, or file paths (hook decision 2).
- One scheduler runs every hook: the AI hook center's hooks, plugin hooks, and the registry's hooks for one event run in one ordered chain per subject, under one set of rules for waiting, replacement, configured timeouts, cancellation, and budgets (hook decision 15).
- A hook's action is always a script. A script that needs AI calls the agent run API. The agent hook editor writes an ordinary hook and its script, which the user can open and change, so agent hooks need no separate machinery (hook decision 3).
- One agent run API serves hook scripts, Arch's own interface, and `arch-cli`. Each run names its model or tier, what Arch keeps, the tools it may call, and its limits; for a hook the user sets these once in the editor.
- A saved hook runs under the access its user selected. Outside clients and plugins follow their live grants, including approval cards when their mode requires them. An in-app session uses its mode alone: Read Only refuses changes, Ask Before Acting asks once on the panel card, and Act in Agent Tabs and Always Allow act without an extra confirmation. Besides the mode, the only boundary is tabs outside the session's reach.
- Arch stays local. Hooks add no server, port, launchd job, or process that outlives Arch. Outside programs reach events and hooks through the agents' control channel under its grants (agent decision 1). AI goes only through the AI interface, subscriptions only through the CLIs that Arch runs (agent decision 3), keys stay in the Keychain, and run logs stay on the Mac without content. Arch collects no telemetry.
- Events, scripts, and agent runs work alike on WebKit and Chromium tabs: events come from `Tab` and the session, which both adapters feed; scripts run in Arch's own sandbox regardless of the tab's engine; and agent runs act through the tool host.
- Public APIs only: WebKit for the script sandbox, `posix_spawn` for shell scripts, Security and CryptoKit for the seal and digests, LocalAuthentication when the user enables confirmation for shell trust or outside hook proposals. Nothing here needs a private API flag.
- Add kinds, permissions, tools, and methods only when a feature needs them, as with the engine protocols and the AI interface.

## Parts

| Part | Module | One job | Interface | Used by | Task |
|---|---|---|---|---|---|
| Browser events | `Events` (new) | Turns session changes into typed events and delivers them | `BrowserEventBus`, `BrowserEvent`, `BrowserEventFilter`, `BrowserEvent.view(_:)` | The AI hook center through `BrowserHooks`, the hook registry, plugins' events, outside subscribers | VII.23 (built) |
| Hook scheduler | `AI` | Runs each event's hooks one at a time per subject in one order, with waits, replacement, configured timeouts, cancellation, and budget checks | `AIHookScheduler`, `AIHookStep`, `AIHookStepOutcome` | The AI hook center, plugin hooks, the hook registry | VII.23 (built) |
| Model tiers | `AI` | Names models by tier (Fast, Standard, Deep) and lets a request carry its route | `AIModelTier`, `AIRouteChoice`, `AIFeatureRouting`, `AIService.resolvedModels(for:route:)` | Agent runs, `arch-cli agent run`, the agent composer's model menu | VII.24 (built) |
| Hook registry | `Hooks` (new) | Keeps hooks and matches events to them; runs their scripts as steps of the shared scheduler with user-selected limits, loop protection, and pausing; logs runs | `HookRegistry`, `Hook`, `HookStore`, `HookRunLog` | Settings ▸ Automation, the editor, `arch-cli hooks` | VII.25 (built) |
| Script runner | `Hooks`, on `Plugins`' script runtime | Runs one script for one event: JavaScript in the script plugin sandbox, or a shell script the user trusts | `HookScriptRunning`, `HookScriptRunner`, `ShellHookRunner`, the script API | The hook registry | VII.26 (JavaScript, built), VII.31 (shell, built) |
| Agent run API | `Agent` | Runs one agent to completion for a caller, with a model choice, a record level, tools, and limits | `AgentRunner.run(_:personaID:rename:)`, `arch.agent.run`, `agent/run`, `arch-cli agent run` | Hook scripts, the editor's Test, outside programs | VII.25 (value types, built), VII.27 (built) |
| Agent hook editor | `Preferences`, `Hooks` | Writes an agent hook: its situation, instructions, model, record, actions, limits, and script | Settings ▸ Automation, `AgentHookTemplate` | The user | VII.28 (built) |
| Tidy Tab Names | `Hooks` | A preset agent hook | `HookPresets.tidyTabNames` | The editor | VII.29 (built) |
| Outside programs | `AgentControl`, `ArchCLI`, `Agent`, `Hooks` | Events, hooks, agent runs, and renames for `arch-cli` and `arch-mcp` under grants | `events/*`, `hooks/*`, `agent/run`; the tools `watch_events` and `rename_tab`; `AgentHookRegistrar` | Scripts and agents outside Arch | VII.30 (built) |

```
Browsing: BrowserEventSource ──post──▶ BrowserEventBus (Events)
   ├─▶ BrowserHooks ──AIHookEvent──▶ AIHookCenter (AI): Tab Names, Download Names ──steps──┐
   ├─▶ HookRegistry (Hooks) ──steps──────────────────────────────────────────────────────▶ AIHookScheduler (AI): one ordered chain per event
   │      └─ a step runs JavaScript in the plugin sandbox, or a trusted shell script
   │            └─▶ arch.agent.run, or arch-cli agent run ──▶ AgentRunner (Agent)
   ├─▶ PluginManager ──PluginEvent──▶ plugins' listeners, arch.events.on; a plugin with ai: steps ──▶ AIHookScheduler
   └─▶ AgentService (Agent) ──events/event──▶ arch-cli events; watch_events ──▶ arch-mcp
AgentRunner ──▶ AIService (AI: tiers, routes, budgets, usage)
   ├─▶ API-key tool loop (VII.19) ──▶ AgentToolHost
   └─▶ AIAgentSession on claude or codex (VII.16, VII.17) ──▶ arch-mcp --session ──▶ AgentToolHost
```

- `Browsing` depends on `Events`. `Plugins` and `Agent` add `Events`, and `Browsing`, `Preferences`, and `Arch` add `Hooks`, with the tasks that use them. `AI` gains no dependency, and `ArchCLI` still depends on `AgentControl` alone: it prints events, hooks, and run results as JSON from Arch, as it does for tool results.
- The parts are separate modules because they serve different users: `Agent` and `Plugins` both need events and cannot depend on `Hooks`, which depends on both; the AI interface stays free of browser types.

## Decisions

Code comments and documents cite these as "hook decision 1" and so on.

1. One event bus. `BrowserEventBus` in the new `Events` module delivers every browser event, and `Browsing` posts them from one place, `BrowserEventSource`. The AI hook center keeps its `AIHookEvent`, which `BrowserHooks` makes from bus events, so `AI` keeps no dependencies and its hook tests stay unchanged. `Events` depends on `AI` only for `AISitePattern`, so site filters and site exclusions share one matcher, on `ARCHEngine` for `EngineKind`, and on `AgentControl` for `AgentAddress.reduced` and `AgentUntrusted`, so the outside view reduces addresses and marks names as agents' tools do.
2. Events carry no page content: identifiers, kinds, engines, reasons, and addresses only. A title or page text reaches a consumer only through a call its grant allows.
3. A hook's action is always a script. An agent hook is a hook whose script the editor writes; within a hook, only a script's call to the agent run API runs an agent.
4. Scripts are JavaScript in the script plugin sandbox by default. A shell script runs only after Allow Shell Scripts is on and the file is trusted: by the user in Settings, with Touch ID or the login password while Confirm Script Trust with Touch ID is on, or by an in-app agent's `create_hook` or `update_hook` with `script_path`, which the session's mode alone decides and which turns Allow Shell Scripts on within the same step, without Touch ID (docs/agents.md, Hooks from agents). Arch then runs its own copy, checked by digest. Arch never writes, generates, or edits a shell script, and outside programs propose JavaScript hooks only.
5. A run works on the tabs its caller may give it (hook decision 16) and calls the tools its options name within its grant. Saved hooks use their configured access. Outside clients and plugins follow their grant, including a pre-run card in Ask Before Acting when the run needs an allowance to rename tabs.
6. A run names a model or a tier (Fast, Standard, Deep) whose models the user assigns once in Settings ▸ AI ▸ Model Tiers. Tiers are routes in `ai.json`. An empty tier fails rather than falling back to another tier or the default route, since the user chose the tier for its cost.
7. Three record levels: Keep the Session, Keep Activity Only, and Keep Nothing (Record levels). No level writes a prompt, reply, title, page text, or address path to disk: Claude Code runs without session persistence and Codex with `--ephemeral` at every level, and Keep Nothing keeps only usage counters. Outside programs choose their run's record level too.
8. `hooks.json` is sealed like `agent.json`, with its own Keychain key, and holds each script's digest and the providers the user set up (Known providers). A program that edits Arch's files therefore cannot add a hook, change one's script, or send a hook's data to a provider it wrote into `ai.json`. A hook script can read signed-in pages through agent runs and write tab names, which `session.json` keeps. Allowing a program to add a hook by editing the file would let it read the user's signed-in pages through Arch; for the same reason, hooks that outside programs propose stay within what the proposing grant can read (Hooks from outside programs).
9. Loop protection by causes: every event caused by code names the hooks whose runs led to it. A hook never runs for its own runs' effects, or for an event whose chain already holds it, so no hook runs twice in one chain; a chain of different hooks runs at any length. No rate cap skips a hook's runs, and no hook pauses for running often.
10. Outside programs may watch events under a grant scope and propose hooks. Read Only refuses a proposed hook, Ask Before Acting asks on its proposal sheet, and Act in Agent Tabs and Always Allow add it directly. Touch ID or the login password applies only while Confirm Script Trust with Touch ID is on. The hook reaches no more than the proposing grant and pauses when that grant ends. This is the one exception to agents' rule that no command changes Arch's settings (`docs/agents.md`, What the agent can never change). The only other hook change a client can make is removing its own hooks.
11. `arch-mcp` offers events through `watch_events` and hooks through `propose_hook`, with the same grant checks as `hooks/add`; it offers no agent run tool. A client with a shell can use `arch-cli agent run`. In-app `propose_hook` follows the session's mode: Read Only refuses, Ask Before Acting asks once on the panel card with the script, and the acting modes add it directly as the user's hook. Outside proposals follow their live grants and user settings (Hooks from outside programs).
12. Tidy Tab Names runs on a new tab's first page load, not when the tab opens, since it has no title then and often no address.
13. Renames from code (AI hooks, plugins, hook scripts, and agents) set the tab's suggested name under the AI hooks' `renameTab` rules (`docs/ai.md`, Actions). Each rename names the document it belongs to: an AI hook's event address, a hook run's document for the tab (Run tabs), or, for plugins, sessions, and outside clients, the tab's address when the call arrives. It applies only while the tab still shows that document, ignoring the fragment, and is `stale` otherwise. The user's own name always wins, and a name the user rejects stays rejected for that address.
14. Site exclusions follow the step, not who added it. An AI step that sends data to a provider on its own, as a built-in summary or name or a plugin with `ai`, keeps to the sites AI may read, whoever added it. An agent step keeps to no excluded sites: a hook's agent runs, the agent run API, and sessions follow only their mode or grant, also for an outside program, whose grant holds no site exclusions. A hook without `agent` sends nothing to a provider, so every hook runs on every site its filter covers and sees titles and addresses as its permissions allow.
15. One scheduler. The AI hook center's scheduling becomes `AIHookScheduler`, which the center, plugin hooks, and the hook registry share: one event's hooks run in one ordered chain per kind and subject, under one set of rules for waits, replacement, timeouts, cancellation at a close or a new document, and budgets (The shared scheduler). It lives in `AI` because `AI` depends on nothing, so both the center and `Hooks` can use it. Plugins never register with the center.
16. A hook reaches only the tabs its filter covers in the event's Persona, agent tabs only when the filter names them: its script's tab calls and its agent runs accept no other tab (Run tabs). A hook from an outside program reaches the same tabs.

## Browser events

### Kinds and payloads

The types are in `Events/BrowserEvent.swift`.

| Kind | Posted when | Subject | Posts nothing for |
|---|---|---|---|
| `tabOpened` | A tab joins the session after launch, from any source: the palette, a link, a page, another app, a pinned tab's first opening, a plugin, an agent, or a hook | Tab | Tabs restored from the saved session, favorite tabs that a browser import opened or sidebar sync added, tabs that move between spaces or windows |
| `tabClosed` | A tab leaves the session; posted while the session still lists it, so a consumer can read its last name and address during delivery (Closed tabs) | Tab | Tabs at quit; a favorite tab that a close unloads, since it stays listed |
| `pageLoaded` | The tab's main frame finishes loading a document while the tab has an address (`webContentsDidFinishLoadingDocument`) | Tab | Frames inside the page, navigations within the document |
| `addressChanged` | The tab's committed address changes: a new document's address when the engine commits it, and an address within the document (`webContentsDidChangeURL`) at once while the page does not load, otherwise once the load or its document's load ends, with the address the tab then shows | Tab | A report that repeats the tab's address, an address the tab leaves before it commits, as WebKit reports for a navigation that fails or becomes a download |
| `titleChanged` | The tab row's name changes (`Tab.displayTitle`) while the tab shows its committed address; a change while its address waits to settle posts once it settles, if the name then differs, with the committed address | Tab | An input change that leaves the shown name unchanged, a name shown only while the tab is at an address it leaves before it commits |
| `tabSelected` | A window selects the tab | Tab | Selections that restore windows at launch |
| `downloadFinished` | A download entry's state becomes `completed` and its file exists | Download | Downloads that fail or are canceled |
| `spaceSwitched` | A window's current space changes; `previousPersonaID` differs when the Persona changes with it | Window | The first space of each window at launch |

Scope filters, Persona checks, and a hook script's Persona treat `spaceSwitched` as an event of the space the window switched to. A pinned tab's live tab and a download belong to their Persona only, so only a whole Persona in a scope takes their events.

### The bus

`BrowserEventBus` is in `Events/BrowserEventBus.swift`, and `BrowserEventFilter` with `BrowserEventScope` and `BrowserPlace` in `Events/BrowserEventFilter.swift`.

- A post gets its identifier, sequence, date, and the cause of the enclosing `withCause` block when it has none, and reaches every subscriber whose filter matches, in subscription order, before `post` returns. A post from a handler is delivered once the current event has reached every subscriber.
- In a filter, an empty set or list matches every kind, site, or engine, and every tab kind but `agent`, which only a filter that names it matches, also for a download that started in an agent tab. An event without an address never matches a site list, and other events without a tab ignore engines and tab kinds. A scope is `"everywhere"` or a list of places, each `{"persona": "<id>"}` or `{"space": "<id>"}`, which the interface shows as "Persona" and "Persona / Space".
- Handlers run immediately on the main actor and must not wait: each consumer queues its own work. Every consumer sees events in sequence order.
- `BrowserSession` creates the bus (`BrowserSession.events`) and passes it to the consumers the app shell creates: `BrowserHooks`, each `PluginManager`, `AgentService`, and `HookRegistry`.

### Causes

`BrowserEventCause`, in `Events/BrowserEvent.swift`, has an origin (`hookRun` with the hook and run, `agentSession`, `outsideClient` with the grant, or `plugin`) and the hooks whose runs led to the change, oldest first, each at most once.

- An immediate change from code, such as a rename, runs inside `withCause`, so its events carry the cause.
- A navigation or new tab started by code finishes later. The source keeps the cause on the tab (`Tab.pendingCause`) and attaches it to that tab's next `addressChanged` events and `pageLoaded`, which uses it up, and to the `tabOpened` of a tab opened by code inside `withCause`, which keeps it for its first load. Code that starts a navigation sets `pendingCause` to the bus's `currentCause`. The cause belongs to that one navigation: a load that ends without a `pageLoaded`, as one that fails or becomes a download, drops it once the rest of that update has run, since WebKit reports the end of a load just before its document's load. The user's own navigation in the tab from the app, from the address field, Home, Back, Forward, the History menu, Reload, the page's context menu, or the crash notice's Reload, clears it. A link the user follows in the page while code's navigation still loads keeps the cause, since Chromium does not report such a click.
- A run's actions carry `hookRun` with the triggering event's `hookChain` followed by the run's hook, so successive effects keep their history (Loop protection). The agent tool host's actions carry `agentSession` or `outsideClient`, and tool calls from an agent run started by a hook carry the hook's run.

### Delivery views

Each consumer sees an event through the view its access allows. `BrowserEvent.view(_:)` in `Events` creates every view, giving the rules one implementation and one set of tests.

| Consumer | Tabs | Downloads | Cause | Events from excluded sites |
|---|---|---|---|---|
| Arch's own code (`BrowserHooks`, the registry, the agent service) | Everything | Everything | Everything | Each consumer applies its rule |
| A hook script or a script plugin | Identifiers, kind, engine, Persona, and space; the address with `tabs`, or when the grant's sites cover the page, for a plugin with `whenInvoked` only in a tab where it has access, as with plugin tabs | With `downloads` (plugins) or `tabs` (hooks): name, type, size, and both addresses; otherwise identifiers only | None | As any site, whoever added the hook (hook decision 14); an AI step whose feature keeps to the sites AI may read skips them |
| An outside program with the events scope (Outside programs) | Its own agent tabs and tabs shared with it: the tab handle and reduced address (`AgentAddress.reduced`); the user's other tabs in the grant's current scope: a watch ID and host only | Only downloads started by its own agent tabs: name as an untrusted block, type, size, and the source's host | `byThisClient` when its own action causes the event | As any site: agent steps keep to no excluded sites |

A hook script's event, with `tabs`:

```json
{ "id": "5E2C…", "kind": "pageLoaded", "date": "2026-11-14T09:30:12Z",
  "tab": { "id": "8A41…", "personaId": "D59D…", "spaceId": "1F07…", "kind": "open", "engine": "chromium", "url": "https://example.org/pricing" },
  "isRestore": false, "isFirstLoadAfterOpen": true,
  "hook": { "id": "3B0D…", "name": "Tidy Tab Names", "agent": { … } } }
```

An outside program's line for one of the user's tabs:

```json
{ "seq": 812, "kind": "pageLoaded", "date": "2026-11-14T09:30:12Z",
  "tab": { "watch": "w4", "space": "s1", "kind": "open", "engine": "chromium", "site": "example.org" },
  "isRestore": false, "isFirstLoadAfterOpen": true }
```

- Watch IDs (`w1`, `w2`, …) are per grant, last while Arch runs, and are never reused. No tool accepts one, so watching a tab never lets a program read or act on it; `request_tab` remains the only way to share one (`docs/agents.md`, Tools).
- Window events for an outside program follow its live Persona and Space scope. `spaceSwitched` arrives when either side is in scope. Windows get per-grant handles (`win1`, `win2`, …), and an allowed space gets its space handle (`s1`). A side outside an explicit scope is `"outsideScope": true` without its identifier; an older grant without an explicit scope uses `"otherPersona": true`.
- The registry adds `hook` for hook scripts (Script API); a plugin's event has none.

`BrowserEventScriptAccess`, `BrowserEventOutsideReader`, and both views are in `Events/BrowserEventView.swift`.

- A tab's engine shows as `webkit` or `chromium` in both views, as `arch-cli` and the agent tools name it.
- An outside program's tab carries `handle` and the reduced `url`, or `watch` and the host as `site`, on any site; an address change adds `previousUrl` or `previousSite`. A download carries the name as `<untrusted source="page">…</untrusted>`, the type, the size, the source's host, and the agent tab's handle. A space switch carries `window`, `to`, and `from`, each `{"space": "s1"}`, `{"outsideScope": true}`, or for a legacy grant `{"otherPersona": true}`:

```json
{ "seq": 813, "kind": "spaceSwitched", "date": "2026-11-14T09:31:02Z", "window": "win1", "to": { "otherPersona": true }, "from": { "space": "s1" } }
```

### The source

`BrowserEventSource` in `Browsing` follows the session's tabs, pinned tabs, small windows' tabs, windows, and downloads, as `BrowserHooks` now follows three kinds, and posts every kind.

- `tabClosed` comes from `BrowserSession.removeTab(_:closedRecord:reason:eventReason:)`, which every close reaches, through `closeTab(_:reason:)` and its `TabCloseAction` or through sync removal, with `TabCloseReason` mapped case by case: a deleted Persona's tabs close with `persona`, which maps to `spaceDeleted`, and a favorite tab removed by a sidebar sync deletion with `sync`; deleting a space moves its tabs instead. `closeAgentTab(_:reason:)` passes `agent`, and a plugin's `closeTab(_:)` passes `plugin`, which the editor's When offers among the reasons; closes by hooks will pass `hook` once a task adds tab closing. A close that unloads a tab posts nothing, since the tab stays listed. The source posts it before the session removes the tab from its lists, so the tab's last name and address are still there while subscribers handle the event.
- `tabOpened` follows the session's tab lists and names the opening tab, which the session sets before a popup's tab joins its list. The tabs listed when the session attaches the source are the restored ones.
- `titleChanged` follows the inputs of `Tab.displayTitle` with the tab's committed address, and waits while the tab's address waits to settle, so a navigation the tab leaves before it commits posts no name for that address, and the page's title of a document that commits posts after its `addressChanged`. A suggested name that code gives while the address waits, which the tab takes for the document it still shows, keeps its cause, and the title change that names it posts with that cause once the address settles, so the hook or plugin that gave it still sees its own effect. Its source is the input that supplies the new name: `customTitle` set or cleared, or a hook's name that the user turns down (`user`); a hook's name in `suggestedTitle` (`suggested`); and otherwise the page's title or host (`page`), also when another address drops a hook's name.
- `addressChanged` follows `Tab.committedURL`, which takes a new document's address when the engine commits it, just after the tab's document identifier changes, so the event carries the new document's, and takes the tab's address at once when it changes while the page is not loading. WebKit reports a navigation's address before it commits and goes back to the earlier one when the navigation fails, is stopped, or becomes a download, so another address that the tab reports while the page loads, as within the document, waits until the load ends or its document loads, and posts only when the tab then shows an address it has not posted. The tab drops a hook's name at the same points, so the name stays through a navigation that never commits, and every event's `BrowserTabRef.url` is the committed address.
- `tabSelected` and `spaceSwitched` follow each `BrowserWindowModel`'s selected tab and `currentSpaceID`, with the window model's identifier as `windowID`. Reopening main windows from the saved session, or the last main window once none is open, runs inside `BrowserEventSource.restoringWindows(_:)`, so their selections and spaces, and what other windows give up for them, post nothing. A window's space when the source first sees it is no switch.
- `pageLoaded` keeps the current rules for `isRestore`: the first load of a tab restored from the saved session. A favorite tab that browser import or sidebar sync adds is restored only while it joins the list, so it posts no `tabOpened`, and its first load is the user's.
- A tab in an agent folder (`Tab.agentOwnerID`) posts with kind `agent`, also its `tabOpened`, since the session puts an agent's new tab and the popups its page opens in the folder before they join its list. A tab the user takes over, by dragging it out or with Keep Tabs, posts with its own kind from then on. Closes by the agents' code go through `BrowserSession.closeAgentTab(_:reason:)` and give `agent`.
- Once both exist, the agents' tool host (VII.12) gets navigations, opened tabs, and downloads for its tool results' events from the bus, filtered to the session's agent tabs.

### The AI hook center

The center keeps `AIHookEvent`, its registrations, actions, and tests, and runs its hooks on the shared scheduler. `BrowserHooks` subscribes to the bus for `pageLoaded`, `tabOpened`, `downloadFinished`, `addressChanged`, and `tabClosed` on every tab kind except `agent`, and maps:

| Bus event | The center or its scheduler |
|---|---|
| `pageLoaded(tab, isRestore, _)` | `post(.pageLoaded(AIPageLoad(tabID: tab.id, url: …, isRestore: isRestore, documentID: tab.documentID)), event: event.id)` with the tab's address, which a `pageLoaded` always has |
| `tabOpened(tab, _)` | `post(.tabOpened(AITabOpen(tabID: tab.id, url: tab.url)), event: event.id)` |
| `downloadFinished(download)` | `post(.downloadFinished(AIDownloadFinish(…)), event: event.id)`, with the file's URL from the session's entry, omitted from the bus event, and `AIDownloadInfo` from the event's name, type, size, and addresses |
| `addressChanged(tab, previousURL)` to another document, ignoring the fragment | `scheduler.cancel(subject: tab.id, otherThan: tab.url, documentID: tab.documentID)` |
| `tabClosed(tab, _)` | `scheduler.cancel(subject: tab.id, except: event.id)` |

Removing a download from the list still calls `cancel(subject:)` directly. The center's ordering, actions, checks, and built-in hooks stay as `docs/ai.md` describes them. `BrowserHooks.events`, the filter it subscribes with, names no tab kinds, so agent tabs stay out, which also keeps Tab Names off them, as VII.12 requires. `attach(events:service:)` hosts the center of any `AIService`, which the tests use.

### The shared scheduler

The center's scheduling moves out of `AIHookCenter` into `AIHookScheduler`, in `AI` beside it (hook decision 15). The center owns it (`AIHookCenter.scheduler`), and the hook registry and the plugin managers post their steps to the same instance, so one event's hooks from every owner run in one chain.

`AIHookScheduler`, `AIHookStep`, and `AIHookStepOutcome` are in `AI/AIHookScheduler.swift`. Every posted step ends exactly once: finished, failed, timed out, stopped while it ran, or skipped before it started.

- What moves from the center unchanged: chains per kind and subject; each step's delay measured from the event, with a newer event of the same kind and subject replacing the chain, waiting steps included; one step at a time in order; a canceled step's chain waiting for it to stop, never past its timeout, before the next chain starts; timeouts; cancellation at quit; and, for steps with an AI feature, the checks before the step starts and again after its delay: the owner is not paused, the feature is automatic, switched on, and has a usable model, it is within the daily limit for automatic requests and the monthly spending limit, and the event's addresses are not excluded from AI.
- No failure pause: `authentication` and `providerUnavailable` request errors, consecutive ones included, pause no owner, and the owner's row shows the error. `pausedOwners` and a change to one of the step's routes, which resumes an owner, remain for pauses an older `hooks.json` records. Each owner keeps its other rules: the center its last errors, actions, and `appliedActions`; the registry its matching, loop protection, the runs a day the user set, and run log.
- `AIHookStep` and `AIHookRegistration` have no timeout by default. A user-configured hook timeout is enforced; a plugin step without one waits until completion or cancellation.
- Order: one event's steps from every owner join one chain in ascending order, ties in posting order: built-in hooks at 100, plugin hooks at 200, and the registry's hooks at 1,000 plus their place in its list. So Tab Names runs before Tidy Tab Names on the same page load, and the name Tidy Tab Names gives wins.
- Documents: steps of `pageLoaded`, `addressChanged`, and `titleChanged` events carry the event's address. When a tab commits another document, `BrowserHooks` cancels the tab's chains for other documents, whose renames would no longer fit and whose page reads would read the wrong page.
- Closes: at `tabClosed`, the tab's other chains end, registry runs included, and the close's own chain runs.
- `AIHookCenter.post(_:)` keeps its signature and posts under a new event identifier, so the center's tests pass unchanged; `post(_:event:)` takes the bus event's identifier. `pausedFeatures` and `resume(_:)` read and resume the scheduler's owners. The center's kinds use the bus's kind names, so its steps join the chain of the bus event they come from. A center hook's `stop` skips the center's later hooks only; the center applies a hook's actions when its step ends finished and records a failure, a timeout, or a reached budget as the feature's last error. Ending a subscription cancels its feature's steps (`cancel(owner:)`).
- A route change cancels the running steps whose `routes` name it and resumes the owners whose latest steps with a feature name it.
- A `perRequest` feature (Model choice and tiers) has a usable model only with a route, and a step names its routes in `ai.json` but not its route choice, so the built check finds a `perRequest` feature unavailable. VII.25, whose `agentHook.<id>` features are the first `perRequest` steps, added `AIHookStep.route: AIRouteChoice?`, which the check passes to `AIService.isAvailable(_:route:)`; the center's features keep their stored routes and pass none.

### Plugins

Plugin events come from the bus (built with hook scripts, since both use `Plugin.handle(_:)` and `arch.events.on`). Each `PluginManager` subscribes within its granted Persona or private session, including agent tabs, and an enabled plugin receives the kinds listed in its manifest's `events`, through the script view above with its grant's access, as the events arrive; what its listener throws goes nowhere. Plugin listeners run outside hook chains, so their calls carry no hook chain, and loop protection for them works by owner instead: a plugin never receives a title change whose cause is its own (`plugin(id:)`), its rename's, while it receives its other tab calls' events, as a web extension does (`docs/plugins.md`, Values, events, and storage). No rate caps the events a plugin receives or the tabs it opens, so that a plugin's automated work never stops for a count; a hook that answers a plugin's renames follows the rate limit its user selected, if any. The plugin kinds are the bus's kinds and the plugin's own `settingChanged` (`docs/plugins.md`, Contributions), which comes from an extension's Settings in Settings ▸ Extensions rather than the bus, so that the hook scheduler does not apply to it.

Plugin hooks take the same path. A plugin with `ai` whose manifest lists bus kinds in `events` declares hooks: each of its events runs its listeners as a step of the event's chain at order 200 under its feature `plugin.<id>`, which is then automatic, so the scheduler applies that feature's checks; it does not register with the center (hook decision 15). Its steps run one at a time, so that the AI requests the plugin asks for while a listener runs belong to that step. The plugin's calls do not say which listener made them, so the requests of its commands, page script values, and `settingChanged` listeners meanwhile belong to the step too. Their errors are reported without pausing later steps. When the scheduler stops the step, they end with `cancelled`, later ones end at once without going out, and the step renames nothing more; until then its renames of its event's tab are for its event's document. A script plugin's panel has a bridge of its own, so its requests and renames, which the user makes there, belong to no step. A step that waits for the plugin's earlier steps holds its chain: the event's later hooks, the registry's among them, wait too, and the wait counts toward an explicitly configured step timeout. Without one, the step has no fixed timeout. Configured rate limits and the plugin's own renames apply as above. An event that a plugin's call caused names `plugin.<id>` among the owners that the plugin manager and the hook registry post it with, so that it joins a running step's chain rather than stopping it. Other plugins' listeners get events as they arrive, outside any chain.

## Hook registry

### A hook

```swift
// Hooks
public struct Hook: Identifiable, Codable, Sendable {
    public var id: UUID
    public var name: String
    public var trigger: HookTrigger
    /// Its kinds come from the trigger.
    public var filter: BrowserEventFilter
    public var script: HookScript
    public var grant: HookGrant
    /// The agent run that an agent hook's script starts through `event.hook.agent`, which the editor edits; nil for other hooks.
    public var agent: AgentRunOptions?
    /// What the run log keeps of this hook's runs (Run log).
    public var record: AgentRunRecord
    public var timing: HookTiming
    public var state: HookState
    public var origin: HookOrigin
    public var created: Date
}

public enum HookTrigger: Codable, Hashable, Sendable {
    case tabOpened
    /// Empty matches every reason.
    case tabClosed(reasons: Set<BrowserTabCloseReason>)
    case pageLoaded(loads: HookPageLoads, includesRestoredTabs: Bool)
    case addressChanged(changes: HookAddressChanges)
    /// `[.page]` by default, so names that code gives start nothing.
    case titleChanged(sources: Set<BrowserTitleSource>)
    case tabSelected
    case downloadFinished
    case spaceSwitched(personaChangesOnly: Bool)

    public var kind: BrowserEventKind { get }
    /// The trigger's options; the filter is checked apart. `previousDocument` is the tab's last loaded address, which `newAddress` compares, and `carriesFirstLoad` is the `firstAfterOpen` carry-over (Running, step 4).
    public func matches(_ event: BrowserEvent, previousDocument: URL? = nil, carriesFirstLoad: Bool = false) -> Bool
}

public enum HookPageLoads: String, Codable, Hashable, Sendable {
    /// The tab's first page after it opened in this launch (`isFirstLoadAfterOpen`).
    case firstAfterOpen
    /// A load whose address, without the fragment, differs from that of the tab's previous document. The default.
    case newAddress
    case every
}

public enum HookAddressChanges: String, Codable, Hashable, Sendable {
    /// The default, so that a single-page site's own address changes start nothing. A new site is another host as `SiteEquivalents` compares sites, so a move to another subdomain starts the hook.
    case newHost
    case any
}

public enum HookScript: Codable, Hashable, Sendable {
    /// `Hooks/<hook id>/hook.js`. `generated`: the editor's template, which the editor writes again when `agent` changes.
    case javaScript(digest: String, generated: Bool)
    /// The file the user trusted, copied to `Hooks/<hook id>/hook.sh` (Shell scripts); `source` is where the user keeps it, and `interpreter` the program its first line resolved to when the user trusted it.
    case shell(source: String, digest: String, interpreter: HookInterpreter)
}

public struct HookInterpreter: Codable, Hashable, Sendable {
    /// Absolute, with links resolved.
    public var path: String
    /// SHA-256 of the executable file.
    public var digest: String
}

public enum HookPermission: String, Codable, Hashable, Sendable, CaseIterable {
    /// Titles and addresses of the tabs the hook's filter covers in the event's Persona (Run tabs).
    case tabs
    /// Names tabs; the user's own name always wins (hook decision 13).
    case tabsRename = "tabs.rename"
    /// Agent runs within `HookGrant.agent`, whose tab access says whether they read page text.
    case agent
}

public struct HookGrant: Codable, Hashable, Sendable {
    public var permissions: Set<HookPermission>
    /// The ceiling of the script's agent runs; nil without `agent`.
    public var agent: AgentRunGrant?
}

public struct HookTiming: Codable, Hashable, Sendable {
    /// Zero or more; 1.5 seconds by default for `pageLoaded` and 1 second for `addressChanged` and `titleChanged`. A newer event of the same kind for the same subject during the wait replaces the waiting run (Running).
    public var delay: Duration
    /// Any positive time the user sets, 30 seconds by default; for an agent hook, the agent run's time limit and 5 seconds.
    public var timeout: Duration
    /// The runs a day the user set; nil, the default, counts none.
    public var runsPerDay: Int?
}

public enum HookState: Codable, Hashable, Sendable {
    case active
    case paused(HookPauseReason)
}

public enum HookPauseReason: String, Codable, Hashable, Sendable {
    /// `failures`, `providerErrors`, and `ranTooOften` are pauses an earlier Arch recorded, which Arch no longer makes and the user resumes; `scriptChanged` covers a shell hook's interpreter too; `grantEnded` an outside program's hook whose grant ended; `unknownProvider` a run that would reach a provider Arch did not see the user set up (Known providers).
    case user, failures, providerErrors, ranTooOften, stopAllAgents, placeDeleted, scriptChanged, shellScriptsOff, needsNewerArch, grantEnded, unknownProvider
}

public enum HookOrigin: Codable, Hashable, Sendable {
    case user
    case preset(String)
    /// Added with `arch-cli hooks add` after the user allowed it.
    case outsideClient(AgentClientIdentity.Key, name: String)
}

/// Conforms to `AgentHookRegistrar` for outside clients.
@MainActor
public final class HookRegistry: ObservableObject {
    @Published public private(set) var hooks: [Hook]
    /// Settings ▸ Automation ▸ Run Automations Automatically. While it is off, no event reaches a hook.
    @Published public var runsHooks: Bool
    /// The last runs of each hook (Run log).
    @Published public private(set) var lastRuns: [UUID: [HookRunSummary]]
    /// Each hook's runs and failures today, in memory.
    @Published public private(set) var dayCounts: [UUID: HookDayCount]
    /// A file set aside, a key the Keychain did not give, a file from a newer Arch, or a change not written, for Settings.
    @Published public private(set) var notice: HookStoreNotice?
    /// Whether `hooks.json` has been read; until then no event reaches a hook and no change is accepted.
    @Published public private(set) var isReady: Bool
    public let log: HookRunLog
    /// The app shell deletes the kept agent runs that no row reaches: a removed hook's or an ended editor test's feature, runs that left a hook's last runs, and every kept run at Clear Activity.
    public var featureDidEnd: ((AIFeatureID) -> Void)?
    public var runsDidLeave: ((Set<UUID>) -> Void)?
    public var activityDidClear: (() -> Void)?

    /// The app's registry: `hooks.json` in `directory` and `AIService.shared`, whose hook scheduler the center's hooks run on too.
    public convenience init(directory: URL, bus: BrowserEventBus, host: any HookBrowserHost, javaScript: any HookScriptRunning, shell: any HookScriptRunning)
    /// The scheduler is `ai.hooks.scheduler`; the registry also registers its features with `ai` and reads its providers and site exclusions.
    public init(store: HookStore, bus: BrowserEventBus, ai: AIService, host: any HookBrowserHost,
                javaScript: any HookScriptRunning, shell: any HookScriptRunning, now: @escaping () -> Date = Date.init)
    /// Settings' Try Again after the Keychain did not give the key.
    public func retryLoading()
    public func add(_ hook: Hook, script: Data) throws
    /// Keeps the hook's origin, creation date, and state, which only `pause(_:)`, `resume(_:)`, and the registry's own pauses change, and stops its running runs, whose scripts keep the grant they started with.
    public func update(_ hook: Hook, script: Data?) throws
    public func remove(_ id: UUID)
    public func move(_ id: UUID, to index: Int)
    /// Clear Activity: empties the run log and the rows' last runs, then calls `activityDidClear`.
    public func clearActivity()
    public func pause(_ id: UUID)
    public func resume(_ id: UUID)
    /// Stop All Agents: cancels running runs and pauses every hook with `agent`, also one paused with `providerErrors`, until the user resumes it.
    public func stopAgentHooks()
    /// Runs the hook once for the tab as if its event had happened: the editor's Test and a row's Run on Current Tab. Without `applying`, actions are reported, not applied. A close hook treats the tab as closed without closing it (Closed tabs). A tab the hook's filter does not cover, such as an agent tab, is not run.
    public func test(_ id: UUID, onTab tab: UUID, applying: Bool) async -> HookRunResult
}

/// The browser side the registry needs, which `Browsing` provides.
@MainActor
public protocol HookBrowserHost: AnyObject {
    /// Every Persona with its spaces, in the session's order, for filters and their names.
    var places: [HookPersonaPlaces] { get }
    /// The tab as the bus would describe it now, or nil once it is gone.
    func tab(_ id: UUID) -> BrowserTabRef?
    /// The Persona's tabs in sidebar order; a private identifier lists that private session. The hook filter determines which tabs reach a run (Run tabs).
    func tabs(inPersona id: UUID) -> [BrowserTabRef]
    /// A listed tab's shown name and committed address, which while its `tabClosed` is delivered are the closing tab's last ones; nil once the tab is gone. The registry asks only at a close and for a test of a close hook.
    func closingTab(_ id: UUID) -> AgentRunClosedTab?
    /// Set by the registry; called after Personas or spaces change.
    var placesDidChange: (() -> Void)? { get set }
}

/// Runs one script for one event. The JavaScript and shell runners conform, and the tests use a fake.
@MainActor
public protocol HookScriptRunning: AnyObject {
    func run(_ invocation: HookInvocation) async -> HookRunOutcome
    func cancel(run: UUID)
}
```

`HookInvocation` carries the hook, the event in its script view, the run's identifier and cause (the run, with the event's hook chain and the hook), its deadline, whether actions apply, the script's checked bytes, the run's tabs, the event's tab and its document, a close's closed tab, the known providers, and a callback for each AI request's end, which reports request errors without adding a failure pause. `HookRunOutcome` is completed (with the actions applied or, in a test, proposed, and the run's agent use), failed (with a code and a sentence), timed out, or canceled. `HookRunResult`, which `test(_:onTab:applying:)` returns, is the outcome or the sentence of a test that could not start. It also carries the event's Persona, and each run tab's document (Run tabs), which the registry sets as the run starts. The app gives the registry `HookScriptRunner` for JavaScript and `ShellHookRunner` for shell scripts (Shell scripts).

What VII.25 decided while building the registry:

- The registry takes the AI service rather than the scheduler alone, since it also registers the hooks' features, reads site exclusions, and follows `AISettingsStore.providers`; the scheduler is the service's `hooks.scheduler`.
- `HookBrowserHost` gives each Persona's open tabs (`tabs(inPersona:)`), from which the registry takes the run's tabs with the filter applied to each tab as to an event about it.
- An empty tier, or another missing model, fails the run with the AI interface's sentence, which the row shows, and counts toward no failure pause, since no setting of the hook changes it.
- The daily run and failure counts live in memory and start again at each launch, as Keep Nothing keeps them; agent runs' daily counts, which cost the user's plan, are kept in `ai-usage.json` by VII.27.
- A test runs at once, outside the scheduler and the counts, within the hook's timeout, and is logged with `test` at the first two record levels. It runs only on a tab the hook's filter covers, so it never passes a tab outside the hook's reach to the script (hook decision 16). An editor test counts provider usage and leaves the hook's automatic daily allowance available.
- `update(_:script:)` keeps the hook's state, as it keeps its origin and creation date, so an edit cannot lift a pause that Resume would refuse or that the scheduler holds.
- A hook that an earlier Arch paused with `providerErrors` resumes when the tier route its options name changes, also after a relaunch.
- Every run starts at once; none waits for a slot, so none is dropped. `dropped` stays readable in older logs.

### Triggers and filters

- A hook has one trigger and one filter. The editor shows the scope as "Persona / Space" entries, with a whole Persona shown alone, such as "Personal / Work" or "Personal".
- Hooks skip agent tabs and downloads that started in them, including downloads that finish after the user takes over or closes the tab, unless the filter names agent tabs, which the editor offers as Agent tabs.
- The filter is also the hook's reach: its script's tab calls and its agent runs accept only the tabs the filter covers in the event's Persona (hook decision 16, Run tabs).
- A hook skips an event whose chain holds it (Loop protection); a chain of other hooks reaches it at any length.
- A hook gets events from every site, also one excluded from AI, whoever added it (hook decision 14). An AI step whose feature keeps to the sites AI may read skips an event from an excluded site, when it arrives and again after the delay.
- Deleting a Persona or space removes it from every filter; a hook left with an empty scope pauses with `placeDeleted`.
- For each hook with `agent`, the registry registers the AI feature `agentHook.<hook id>`, named after the hook (Model choice and tiers), and unregisters it when the hook is removed.

### Storage

`<Arch data folder>/hooks.json` is app-wide, since filters name Personas and spaces:

```json
{
  "seal": "…",
  "settings": {
    "version": 1,
    "generation": 7,
    "runsHooks": true,
    "allowsShellScripts": false,
    "knownProviders": [ { "id": "6F1C…", "destination": "https://api.example.com/v1" } ],
    "hooks": [
      {
        "id": "3B0D…",
        "name": "Tidy Tab Names",
        "trigger": { "pageLoaded": { "loads": "firstAfterOpen", "includesRestoredTabs": false } },
        "filter": { "scope": "everywhere", "sites": [], "exceptSites": [], "engines": [], "tabKinds": ["open", "pinned"] },
        "script": { "javaScript": { "digest": "sha256:…", "generated": true } },
        "grant": { "permissions": ["agent"],
                   "agent": { "tools": ["rename_tab"], "tabAccess": "title", "minimumRecord": "none", "maximumRecord": "none",
                              "limits": { "timeout": 20, "rounds": 1, "toolCalls": 2 }, "returnsReply": true } },
        "agent": { "prompt": "…", "tabAccess": "title", "model": { "tier": "fast" }, "record": "none", "tools": ["rename_tab"],
                   "limits": { "timeout": 20, "rounds": 1, "toolCalls": 2 } },
        "record": "none",
        "timing": { "delay": 1.5, "timeout": 25 },
        "state": "active",
        "origin": { "preset": "tidyTabNames" },
        "created": 816000000.0
      }
    ]
  }
}
```

- Seal: `HookStore` seals the file like `agent.json` (`docs/agents.md`, Sealed settings): an HMAC-SHA256 over the settings' JSON with sorted keys, including members unknown to this build, with a 32-byte key and the last write's generation in its own Keychain item, service `xyz.taeyoon.arch.hooks`. VII.25 made the seal reusable: `AgentSettingsFile`'s seal, generation record, and Keychain queue became `SealedSettingsFile` in `Agent`, which takes the file's address and a key store: `AgentKeychainSealKey` with the file's own Keychain service and account (account `hooks.json seal`). A sealed file's generation member stays out of the settings it reads, so `HookStore` keeps the other members as read. Both `agent.json` and `hooks.json` use it. Arch reads the key once per launch, only when the file exists or Arch first writes one, so a user without hooks sees no keychain prompt.
- A file is renamed `hooks.json.unreadable` if its seal does not match, it cannot be read, its key is missing from the Keychain, or its generation is below the item's. Arch starts with no hooks and says so in Settings ▸ Automation. If the Keychain does not give the key, Arch leaves the file unchanged and runs no hook for that launch, with Try Again.
- Scripts live in `<Arch data folder>/Hooks/<hook id>/`, mode 0700, as `hook.js` or `hook.sh`, mode 0600. The sealed file holds each script's SHA-256 digest; a script whose bytes no longer match is not run, and its hook pauses with `scriptChanged` until the user reviews it in the editor.
- Versions: `version` starts at 1, and `HookStore.migrations` holds one step per later version. An earlier version is migrated in memory, step by step, and written at the next change. Arch keeps no copy: the next write raises the key's generation, so a copy put back would be set aside. Of a later version, Arch reads what it knows and keeps unknown members and hooks unchanged in the sealed file. It lists a hook it cannot read as needing a newer Arch (`needsNewerArch`) and does not run it. In a later version's file, that includes a hook with a member this build does not know inside one of its values, such as one that narrows its filter or grant, since this build keeps only a hook's own unknown members and would drop the other at its next write.
- Arch writes the file at each change, as it does for `agent.json`. Removing a hook deletes its folder and unregisters its feature; usage totals stay under the feature's identifier.
- `knownProviders` lists the providers the user set up while Arch ran (Known providers).

### Running

1. Match. For each bus event while Run Automations Automatically is on, the registry selects active hooks whose trigger and filter match, in list order, skipping one whose identifier appears in the event's `hookChain`.
2. Schedule. Each matching hook becomes a step of the event's chain in the shared scheduler, at order 1,000 plus its place in the list, with its delay and timeout; a hook with `agent` names its feature and the tier route its options use. A newer event of the same kind and subject replaces the chain, waiting runs included; one that arrives during a run cancels it and drops unapplied actions, and the new chain starts after the run stops, never later than the run's timeout. An event whose hook chain holds the running run's hook, its own effect, joins the chain after its waiting steps instead (Loop protection).
3. Order. One event's steps, the center's hooks and the registry's alike, run one at a time in order, so a later hook sees what an earlier one changed. Different subjects and kinds run independently.
4. Documents and closes. When a tab commits another document, its chains for earlier documents end, registry runs included; when that ends a `firstAfterOpen` run, the hook also matches the tab's next page load once, which `firstAfterOpen` alone would not, so a page that moves on during the run still gets its name. A tab's close ends its other chains, and the close's own chain runs (The shared scheduler).
5. Concurrency. Every run starts at once, however many run, for one hook or in all; none waits for a slot and none is dropped.
6. Checks before a run starts, after the delay: the hook is still active and within the runs a day the user set, if any, which is checked again as the run starts, since runs of other chains may have used them up meanwhile; the subject still exists, except for `tabClosed`, whose subject is gone by design (Closed tabs); a `pageLoaded`, `addressChanged`, or `titleChanged` hook's tab still shows the event's address, ignoring the fragment; the site checks of Triggers and filters pass; and, for a hook with `agent`, the scheduler's checks for its feature pass.
7. Timeout. At the hook's timeout, the user's setting, the runner cancels the run, which ends `timedOut` and pauses nothing.

### Closed tabs

- While a `tabClosed` event is delivered, `HookBrowserHost.closingTab(_:)` gives the tab's last shown name and committed address. The registry keeps them in memory with each queued close run, never on disk, and drops them when the run ends.
- A close run's script gets the event with the tab as it was in the script view; `arch.tabs.get` returns `null` for it, since it is gone.
- An agent run for a close gets the closed tab as data: the option `closedTab` with the event's tab identifier puts its last name and reduced address in the first message as an untrusted block without a handle, and no tool acts on it. The runner accepts `closedTab` only from a run of that close. The run's tabs, which it may read and rename, are open tabs its filter covers (Run tabs), such as the tabs left in the closed tab's space, which the editor's script passes.
- Test on Current Tab and Run on Current Tab run a close hook with the front window's selected tab as the closed tab, without closing it, and the rest of its space as the tabs left.

### Loop protection

- Own effects: a hook never runs for an event whose `hookChain` holds it, so a script that renames, opens, or navigates tabs never restarts itself through those changes. Such an event never stops the run either: when it has the kind and subject of the chain the run runs in, as a `titleChanged` hook's rename does, the other hooks' steps for it join that chain after its waiting steps, and the registry passes the event's hook chain as the scheduler's `causes` for this.
- Depth: a chain grows by one hook per step and holds each hook at most once, so two hooks that react to each other stop when each has run once in the chain; a chain of different hooks runs at any length.
- Rate: no rate cap skips a hook's runs, and no hook pauses for running often (`BrowserEventRateLimiter` caps only what an owner sets, and sets nothing by default). `rateLimit` skips and `ranTooOften` pauses stay readable in older logs and files.
- `titleChanged` hooks react to page titles only unless the user picks other sources.
- The runs a day the user set, `runsPerDay`, skip runs past it until the next day, log one `dailyLimit` entry that day, and the row says so; a hook without it runs for every event.

### Pausing

- A hook pauses when the user pauses it; at Stop All Agents for every hook with `agent`; when its scope is deleted, its script or a shell hook's interpreter changes outside Arch, shell scripts are switched off, or it needs a newer Arch; and when the grant of the outside program that added it ends (`grantEnded`). Failed and timed-out runs, provider errors, and runs that would reach a provider Arch did not see the user set up pause nothing: such a run fails alone with `unknownProvider`, and the row offers Review. `failures`, `providerErrors`, `ranTooOften`, and `unknownProvider` pauses that an earlier Arch recorded stay until the user resumes them or reviews the provider.
- Resume needs no count to clear. A paused hook keeps its place and settings, and its row shows why with Resume or Review.
- Turning Run Automations Automatically off stops every hook without changing their states.

### Run log

`<Arch data folder>/hooks-activity.json` keeps runs for 30 days, at most the latest 10,000 entries, with Clear Activity in Settings ▸ Automation ▸ Automation Records, which also empties the rows' last runs. Arch writes it only after an entry or Clear Activity changes it, so a launch without runs leaves no file. A file that cannot be decoded is renamed `hooks-activity.json.unreadable`, as in other stores.

```json
{ "id": "…", "date": "2026-11-14T09:30:14Z", "hook": "3B0D…", "event": "pageLoaded", "subject": "open", "site": "example.org",
  "persona": "D59D…", "outcome": "completed", "duration": 1.8, "actions": { "renameTab": 1 },
  "agent": { "provider": "6F1C…", "model": "model-a", "inputTokens": 310, "outputTokens": 12 }, "test": false }
```

- Outcomes: `completed`, `failed` with a code, `timedOut`, `cancelled`, and `skipped` with `loop`, `dailyLimit`, or `budget`; `rateLimit` and `dropped` appear only in older logs. A hook past a limit logs one skip for it a minute, `budget`, or a day, `dailyLimit`.
- Entries never hold page text, titles, assigned names, prompts, replies, script output, or an address's path or query. The site is the page's host in lowercase, without scheme, port, or credentials, as in the agents' log (`AgentActivityEntry.site(of:)`).
- The hook's `record` decides: Keep the Session and Keep Activity Only log every run; Keep Nothing logs none. `lastRuns` keeps the last 20 runs in memory for Settings, from the log at the first two levels. For Keep Nothing it keeps only the day's run count, failure count, and the last run's or skip's time, outcome, code, and reason, with Arch's own failure sentence, never a script's or a model's words.
- A run's entry carries the run's ID, which its kept agent runs name; a skip's entry has its own ID.
- Events matching no hook's filter are not logged.

## Script runner

### JavaScript scripts

- A JavaScript hook script uses `Plugins`' unchanged script runtime: a `ScriptPlugin` instance with its hidden web view, `PluginSchemeHandler`, content security policy, rule list, Lockdown Mode, non-persistent data store, and bridge (`docs/plugins.md`, Sandboxing). The runner makes a package in memory: the manifest's identifier `xyz.taeyoon.arch.hook.<hook id>`, the hook's name, the plugin permissions of its grant's (`tabs` and `tabs.rename`, with the hook-only `arch.agent.run` bridge when the hook has an agent grant), `events` with the trigger's kind, and `hook.js` as the background script, which the scheme handler serves from the checked bytes the package holds. `Plugins` makes `ScriptPlugin` and the package initializer public for this. The plugin manager takes no part. Hook scripts are not extensions in Settings ▸ Extensions and have no storage, secrets, settings, network, clipboard, or notifications.
- `HookScriptContext` in `Hooks` is the script's `PluginContext`, bound to the event's Persona with the hook's grant and the run's tabs (Run tabs). Every action carries the run's cause and honors its test flag. Storage and secrets are empty and read-only.
- The script is a classic script of any size and must parse. `JSCheckScriptSyntax` checks it without running it, as the composer checks plugins AI writes. It calls `arch.events.on(kind, listener)` when it loads; the run ends when the listener's promise settles. A rejected promise or thrown error fails the run with the error's message. Its first 200 characters stay in memory for the hook's last runs.
- A script with `agent` calls `await arch.agent.run(event.hook.agent)`, or options that name the same saved route and stay within the grant; the result holds the reply only when the grant returns it. A listener's end, a change to the hook, and the run's end cancel its pending agent calls, and an instance that has `agent` is released after each run, so that no callback acts on a later event.
- Instances: up to 2 idle instances are retained per hook and Persona, each handling one run at a time. Additional concurrent runs receive temporary instances immediately; this is no run concurrency limit. Every call an instance makes belongs to its current run. An instance stops after 30 seconds without a run. An explicitly configured hook timeout ends its instance. Plugin runtime timeouts are optional and follow the user's setting.

What VII.26 decided while building the runner:

- The package holds the checked bytes in memory, and the scheme handler serves `hook.js` from there rather than from the hook's folder (`PluginPackage.init(manifest:background:source:rootURL:)`), so a change to the file between the registry's digest check and the load cannot run.
- A run that comes while both of a hook's kept instances run gets an instance that ends with its run instead of waiting.
- An instance belongs to its hook's script, name, trigger kind, permissions, and timeout; a change to any of them ends the old instances once their runs end.
- The runner's own watchdog ends a run at its deadline as `timedOut`, beside the scheduler's cancel, and the script plugin's hang limit, the hook's timeout and a second, only backs it up; a cancel ends the instance too.
- `Plugin.handle(_:)` throws, so a hook run fails with a listener's error, and the plugin manager ignores what a plugin's throws. The bridge's delivery function catches what a listener throws and returns it as JSON, `{"error": text}`, or `{"noListener": true}` for a script that set no listener for the kind, and `ScriptPlugin.handle(_:)` throws them as `PluginError.listenerFailed(text)` and `PluginError.noListener`, so the runner reads only these public errors and no WebKit exception details. The text is an error's message, after its name unless it is a plain `Error` (`TypeError: …`), or the thrown value as text. The codes: a listener's error fails the run with `scriptError` and that text; a script without a listener for the run's kind with `noListener`; a load that fails with `loadFailed`; an instance whose web content process ends, or whose document does not finish loading within the hang limit, with `stopped`; and a script that is not UTF-8 or does not parse with `invalidScript`.
- The runner holds the instance it picks for a run (`ScriptPlugin.isHeld`) until the run ends, so the instance's idle stop, which may come due as the runner picks it, cannot end it before the event reaches it.
- `arch.events.on` may set several listeners for a kind, which run one after another; one for a kind the manifest does not list never runs. The event's dates are ISO 8601.
- The registry gives every run tab its document as the run starts, so the script context, and later the agent runner, bind renames alike. `BrowserHookHost` describes tabs as events do, by their committed addresses, so a WebKit tab whose navigation has not committed keeps the document it shows, for renames and for site exclusions alike. `rename(id)` without a name, or with `null`, removes a suggested name for that document, keeps a name the user turned down, and is not listed among the run's actions.
- A tab's title and address show on any site, as the hook's `tabs` permission allows (hook decision 14).
- Storage and secrets refuse writes with `quotaExceeded`, `ui.copy` throws `permissionDenied`, `arch.pages.run` and `post` reject with `notGranted`, since a hook reaches no page, `arch.tabs.selected()` resolves `null` and `open`, `close`, `select`, and `move` reject with `permissionDenied`, since a hook acts on its run's tabs and its grant has no `tabs.manage`, and badges do nothing. `arch.agent.run` exists only for a hook with `agent` and saved agent options (`PluginAgentContext.permitsAgentRuns`), and needs no plugin permission.
- A tab the script does not reach is refused with `PluginError.notGranted`, whose bridge name is `notGranted`. Tab objects name the engine as plugin tabs do (`webKit` or `chromium`), and events as their views do (`webkit` or `chromium`).

### The script API

| JavaScript | Needs | Does |
|---|---|---|
| `arch.events.on(kind, (event) => …)` | — | Receives the hook's events: the script view with `hook: {id, name, agent}` |
| `arch.tabs.get(id)` | — | `{id, spaceId, kind, engine, isPinned, isSelected}`, with `title` and `url` under `tabs`, for a tab the hook reaches (Run tabs), otherwise `null`; `url` is the run's document for the tab, which its renames belong to, not a navigation's address that WebKit shows before it commits |
| `arch.tabs.list()` | — | The tabs the hook reaches, in sidebar order, in the same form |
| `arch.tabs.rename(id, name)` | `tabs.rename` | Sets the suggested name of a tab the hook reaches under hook decision 13, with the name's first line trimmed and cut to 60 characters. The name belongs to the run's document for the tab; it resolves `true` when the tab takes it and `false` when the user's name or refusal prevents it or the tab no longer shows that document. `null` clears the suggested name |
| `arch.agent.run(options)` | `agent` | An agent run (Agent run API); resolves with its result and includes `reply` when the hook's grant permits it |

- These names match the plugin JavaScript API (`docs/plugins.md`, JavaScript API for script plugins). The same `PluginContext` members serve both: `tabs()`, `tab(_:)`, `renameTab(_:to:)`, and `runAgent(_:)`, which the context passes to the agent runner. `PluginBrowserHost` in `Plugins`, implemented by `Browsing`, reaches the tabs: its tab list includes agent tabs within scope, and its `renameTab(_:to:showing:)` takes the address the name belongs to, which the hook context sets to the run's document and plugins to the tab's address when the call arrives.
- In a test run, `rename` and the agent's `rename_tab` report what they would do and change nothing.

The editor's script for Tidy Tab Names:

```js
// Arch wrote this script for the agent hook "Tidy Tab Names".
// Its instructions, model, record, actions, and limits are in event.hook.agent, which Settings ▸ Automation edits.
arch.events.on("pageLoaded", async (event) => {
  await arch.agent.run({ ...event.hook.agent, tabs: [event.tab.id] });
});
```

The template for "A tab closes" passes the closed tab as data and the tabs left in its space as the run's tabs, and runs no agent when none is left, as the template for "You switch spaces" does for an empty space:

```js
arch.events.on("tabClosed", async (event) => {
  const left = (await arch.tabs.list()).filter((tab) => tab.spaceId === event.tab.spaceId);
  if (left.length) await arch.agent.run({ ...event.hook.agent, closedTab: event.tab.id, tabs: left.map((tab) => tab.id) });
});
```

### Shell scripts

- Settings ▸ Automation ▸ Script and Private-Window Access ▸ Allow Shell Scripts is off by default. Turning it off stops every shell hook's runs and pauses each active one with `shellScriptsOff`; a hook paused for another reason keeps that reason, and no shell hook runs while the switch is off.
- Add Automation ▸ New Automation ▸ New Script Automation… ▸ Script ▸ Shell Script ▸ Choose File… opens `NSOpenPanel`. Arch shows the file's full text, its interpreter's resolved path, and what the script receives, and says: "Commands this script runs by name come from your PATH, and each of them gets this hook's access to Arch." On Trust and Save, after Touch ID or the login password while Confirm Script Trust with Touch ID is on, Arch trusts the file, copies it into the hook's folder as `hook.sh`, and records its SHA-256 digest and its interpreter in `hooks.json`. Update from File does the same for a changed file and marks the changed lines. Arch runs only its own copy.
- The file is a regular UTF-8 file of any size. It holds no control character other than tab and line feed, no formatting character such as a text direction mark or a zero-width space, and no line or paragraph separator, so the trust sheet shows the text as the interpreter reads it, with lines broken at line feeds only. Its first line is `#!` with an absolute path to an executable, or `/usr/bin/env` and one program name.
- Interpreter: at trust time Arch resolves the first line to an absolute path, looking a `/usr/bin/env` program up in the PATH the script will get and following links, and records the path and the SHA-256 of the executable (`HookInterpreter`). Before each run it checks both and starts that path itself, never through `env`. A changed interpreter, as after an update or a replaced file, pauses the hook with `scriptChanged`, whose Review shows the interpreter's path and asks for Touch ID again only while Confirm Script Trust with Touch ID is on. Arch does not refuse interpreters in folders the user can write to, since package managers install there; the sheet names such a folder.
- With `agent`, a shell hook's runs get tab access `title` unless the user also checks Let Agent Runs Read Pages on the trust sheet, which is off by default and states that the script and every command it runs can then read the event's page through agent runs. The trust sheet offers Allow Agent Runs for a shell hook, whose script starts its runs with `arch-cli agent run` (Outside programs), and a shell hook never opens in the guided editor, which writes Arch's JavaScript.
- Running: Arch reads its copy, checks the digest and the interpreter, and starts the interpreter with `posix_spawn` in its own process group, as `CommandLineProcess` starts command-line tools. It pipes the checked bytes to the interpreter as descriptor 3 and passes `/dev/fd/3` as the script's path, so what runs is what Arch checked. Standard input carries the event as JSON in the script view with the event's tab's handle (`t1`) for `arch-cli`, then closes.
- Environment, with nothing else from Arch's: `PATH` (the bundle's `Contents/Helpers`, then the login shell's PATH as `LoginShell` reads it), `HOME`, `LANG`, `TMPDIR` set to the run's working folder, `ARCH_HOOK_ID`, `ARCH_HOOK_EVENT` (the kind), and `ARCH_HOOK_TICKET`.
- The working folder is `Arch-Hook-<run id>/` in Arch's temporary folder, mode 0700, removed after the run.
- At the hook's timeout, Arch sends `SIGTERM` to the process group and `SIGKILL` 2 seconds later. Standard output is read and dropped. The last 4 KB of standard error stay in memory for the hook's last runs at Keep the Session or Keep Activity Only, never on disk. Exit status 0 completes the run; any other status fails it.
- Acting: `arch-cli` presents `ARCH_HOOK_TICKET` in `hello`. Arch binds the connection to the run when the ticket matches in a constant-time comparison and the script's process is an ancestor of the peer, following the rule for in-app sessions' tickets (`docs/agents.md`, In-app sessions: tickets). The bound connection has the hook's grant, the event's tab as `t1` and the run's other tabs as further handles (Run tabs), and the commands `rename`, `tabs`, and `agent run`. The socket listens while a shell hook runs, as for an in-app session on a CLI. A `hello` without a ticket from the run's script process or its descendants, as from a command that cleared `ARCH_HOOK_TICKET` with `env -i`, is refused with the ticket reason, "Programs in a hook's run reach Arch only with the run's ticket.", and logged as `refusedPeer` with the run's ID, so that it never becomes an outside client shown as Arch's terminal, also with Allow Other Programs to Use Arch on.
- A shell script runs with the user's rights. Arch vouches only for the text the user trusted, not for what it does (Risks). Outside programs cannot add shell hooks, AI never writes one, and Arch never edits one.

What VII.31 decided while building the runner (`ShellHookRunner` and `HookShellScript` in `Hooks`):

- After an absolute path, the first line may name one option, `-` and letters from `e`, `f`, `u`, `v`, `w`, and `x`, as in `#!/bin/sh -eu` or `#!/usr/bin/awk -f`, which the interpreter gets before `/dev/fd/3`. Across shells, awk, Python, Perl, and Ruby these letters stop at errors, trace, warn, or name the program's file. Any other word is refused, since `-s`, `-i`, or `-` would make a shell or Python run standard input, which carries the event and with `tabs` the page's address, in place of the trusted text, and a word without `-` would name another script. A line with more words, an option to `env`, or a relative program is refused too. One word keeps the line's meaning the same however a system splits it.
- Before each run, Arch resolves the first line again in the PATH the run gets and compares the path and the digest with the recorded interpreter, so a link that a package manager points elsewhere changes the interpreter too. Digests are kept by file, device, inode, size, and modification and change times, so a large interpreter is read again only after it changes.
- A run whose interpreter changed fails with `scriptChanged` and the sentence "Its interpreter changed.", and the hook pauses with `scriptChanged`, also after a test. Resume does not lift that pause for a shell hook; trusting the file again does, through `HookRegistry.update(_:script:)` with the bytes the sheet showed.
- Turning Allow Shell Scripts on resumes the hooks it paused. An agent's `create_hook` or `update_hook` with `script_path` turns it on before the change and off again when the change fails. While it is off, and for an outside program's hook, `HookRegistry.add(_:script:)` and `update(_:script:)` refuse a shell script with `shellScriptsOff`, and a file the runner would not run with `invalidScript`.
- Standard input is one line: the script view, with the event's tab's handle when the run reaches it, as `tab.handle`, or as `download.handle` for the tab a download came from, and `hook: {id, name, agent}` as a JavaScript listener gets it.
- The interpreter starts at its recorded path with the path the first line names it by, before links resolve, as its first argument, as the system's `#!` handling would pass it, so a program that serves several tools under several names knows which one runs.
- Every process the script starts inherits descriptor 3. Arch writes the script to it without blocking a thread, as the pipe takes it, and closes the pipe once it is written, the reader is gone, or the interpreter ends, so a background process that keeps the descriptor holds nothing of Arch's.
- Without the login shell's PATH, which `LoginShell` reads once per launch and tries again after a failure, a run fails with `loginShell` and "Arch could not read the PATH of your login shell, which this script runs with.", which counts toward no pause, since its commands and a `/usr/bin/env` interpreter would come from other folders. The trust sheet then resolves no interpreter, says the same, and records none until Choose Another File… or Update from File reads it again.
- `t1` is always the event's tab; the other run tabs are `t2`, `t3`, and on, in sidebar order, so a run without the event's tab has no `t1`.
- `arch-cli` presents the ticket in `hello`'s `ticket`, the field an in-app session's `arch-mcp` uses, and only `arch-cli` may present a run's ticket; a refused ticket says "No hook run in Arch has this ticket for this program." and exits 6. The bound connection lists `list_tabs`, and `rename_tab` with `tabs.rename`, and refuses other tools with `notGranted`; `arch-cli tabs` and `arch-cli call rename_tab '{"tab": "t1", "name": "…"}'` reach them. `list_tabs` shows titles and the run's documents only under `tabs`, on any site; `rename_tab` renames under hook decision 13 with the run's cause, answers `stale` once the tab shows another document, and in a test reports without applying. `arch-cli rename t1 …` reaches `rename_tab`, and `arch-cli agent run` reaches `agent/run` on the run's connection, which runs under the hook's grant, feature, and run tabs, with the event's tab when it names none and the hook's saved model when it names none (VII.30).
- A nonzero exit fails the run with `exitStatus` and "Exited with status \<n>: \<the last line of standard error>", a signal with `signal`, and an interpreter that does not start with `notStarted`, as does a run whose ticket Arch could not make, which never starts the script: "Arch could not make the run's ticket, so the script did not start." The last 4 KB of standard error show under the run in the hook's last runs, in memory only, and never at Keep Nothing; for a run that the scheduler recorded as its time passed, they join the run once the script has ended.
- The trust sheet saves as Trust and Save for a new file, another file even with the same bytes, which the hook then records, other bytes, another interpreter, or Let Agent Runs Read Pages turned on; other edits save plainly. Only while Confirm Script Trust with Touch ID is on does Trust and Save ask for Touch ID or the login password, Cancel is off meanwhile, and a sheet that closes meanwhile saves nothing. Update from File reads the file again at the path the hook records, Choose Another File… takes another, and both mark the lines that differ from the copy the user trusted last, or none when Arch's copy changed outside Arch, since it is then no longer the copy the user trusted.
- A cancel, a pause, Allow Shell Scripts turned off, and the time limit first end the run's tools and close its `arch-cli` connections, so no call of a script that ignores SIGTERM, or of a run the scheduler has already left, lands after them, and then send the process group SIGTERM, and SIGKILL 2 seconds later. At quit Arch does the same, waits at most half a second after SIGTERM, sends SIGKILL to whatever of the groups still runs, and removes the runs' folders, since the timer and the runs' own cleanup end with it. A process that a script leaves in the background after it exits keeps running, but the run's ticket binds nothing after the run.

## Agent run API

### The call

```swift
// Agent
public enum AgentRunTabAccess: String, Codable, Comparable, Sendable {
    /// The tab's title and reduced address in the first message.
    case title
    /// Also the read tools on the tab's page.
    case page
}

public enum AgentRunRecord: String, Codable, Comparable, Sendable {
    case none, activity, session
}

public struct AgentRunLimits: Codable, Hashable, Sendable {
    /// 30 seconds by default; any positive time.
    public var timeout: Duration
    /// Model requests, or a CLI's turns; 2 by default, at least 1.
    public var rounds: Int
    /// 5 by default, at least 1.
    public var toolCalls: Int
}

public struct AgentRunOptions: Codable, Hashable, Sendable {
    /// Not empty.
    public var prompt: String
    public var tabAccess: AgentRunTabAccess
    public var model: AIRouteChoice
    public var record: AgentRunRecord
    /// Catalog names from the run tools (Tools).
    public var tools: [String]
    public var limits: AgentRunLimits
    /// A close hook's closed tab, given to the agent as data (Closed tabs).
    public var closedTab: UUID?
    /// Report the actions instead of applying them, for Test and `--dry-run`.
    public var dryRun: Bool
}

/// What a caller's runs may ask for: a hook's grant, or an outside client's (arch-cli agent run and rename).
public struct AgentRunGrant: Codable, Hashable, Sendable {
    public var tools: Set<String>
    public var tabAccess: AgentRunTabAccess
    /// The minimum record selected in the grant; outside programs may choose `none`.
    public var minimumRecord: AgentRunRecord
    public var maximumRecord: AgentRunRecord
    /// The runs a day the user set, at least 1; nil, the default, counts none.
    public var runsPerDay: Int?
    /// nil means no ceiling on the caller's limits.
    public var limits: AgentRunLimits?
    /// Whether the script receives the reply, as selected in the grant.
    public var returnsReply: Bool
}

public enum AgentRunOrigin: Hashable, Sendable {
    case hook(UUID, run: UUID)
    case test(hook: UUID, run: UUID)
    case outsideClient(grant: UUID)
}

/// Who wrote the prompt, which the first message names.
public enum AgentRunPromptSource: Hashable, Sendable {
    /// A hook the user made or a preset: "The user's instructions".
    case user
    /// An outside program's hook or `arch-cli agent run`: "Instructions from <name>, a program the user allowed".
    case program(name: String)
}

public struct AgentRunRequest: Sendable {
    public var options: AgentRunOptions
    /// The tabs the run reads and renames (Run tabs).
    public var tabs: [UUID]
    /// For a hook, the tabs it reaches, which `tabs` must stay within; nil for an outside client.
    public var allowedTabs: Set<UUID>?
    /// The document each run tab's renames belong to; the event's address for the event's tab, and the runner adds the others' addresses as it writes the first message.
    public var documents: [UUID: URL]
    /// A close run's closed tab, from the registry.
    public var closedTab: AgentRunClosedTab?
    /// For a hook, the providers in `knownProviders`; a route that resolves to another provider is refused (Known providers).
    public var knownProviders: [AIProviderID: String]?
    public var origin: AgentRunOrigin
    public var promptSource: AgentRunPromptSource
    /// `agentHook.<hook id>` or `agentRun`.
    public var feature: AIFeatureID
    public var grant: AgentRunGrant
}

/// A closed tab's last shown name and committed address, kept in memory for its close runs.
public struct AgentRunClosedTab: Sendable {
    public var name: String
    public var url: URL?
}

public struct AgentRunResult: Codable, Sendable {
    public enum Status: String, Codable, Sendable { case completed, failed, timedOut, cancelled, refused }
    public var status: Status
    /// The AI error, or the refusal's rule, such as `notGranted` or `unknownProvider`.
    public var code: String?
    public var message: String?
    /// Applied, or proposed in a dry run.
    public var actions: [AgentRunAction]
    /// The agent's last text, for the caller only; nil when the grant returns no reply.
    public var reply: String?
    public var model: AIModelRef?
    public var usage: AIUsage
    /// Set with Keep the Session: the kept run in memory.
    public var keptRun: UUID?
}

/// In JSON, `{"renamedTab": {"tab": …, "name": …}}`.
public enum AgentRunAction: Codable, Hashable, Sendable {
    case renamedTab(tab: UUID, name: String)
}

@MainActor
public final class AgentRunner {
    /// Every run starts at once.
    public func run(_ request: AgentRunRequest, personaID: UUID, rename: @escaping Rename) async -> AgentRunResult
    /// Runs kept with Keep the Session, newest first, at most 20 per feature, in memory until deleted or quit; each of a hook's names the hook run that started it.
    @Published public private(set) var keptRuns: [KeptRun]
    public func deleteKeptRun(_ id: UUID)
    /// A removed hook's, or an ended editor test's. A run of the feature that is still ending keeps nothing.
    public func deleteKeptRuns(of feature: AIFeatureID)
    /// Delete Session, and hook runs that left their row's last runs.
    public func deleteKeptRuns(ofHookRuns runs: Set<UUID>)
    /// Clear Activity.
    public func deleteAllKeptRuns()
    /// Stop All Agents.
    public func cancelAll()
}
```

- Callers: hook scripts through `arch.agent.run`; the editor's Test and a hook row's Run on Current Tab through `HookRegistry.test(_:onTab:applying:)`; outside programs through the control method `agent/run` and `arch-cli agent run`; and a shell hook's `arch-cli agent run` under the hook's grant. `AgentService` owns the runner.
- Before a run starts, the runner checks the options against the grant: tools within its tools, tab access at most its own, the record between its minimum and maximum, and limits at most its ceilings. A call that asks for more is `refused` with `notGranted` and a sentence naming the field. Each initial tab must be in `allowedTabs` when the request sets it and within the caller's current scope. A tab that shows another document than the one its renames belong to (Run tabs) is left out of the run, as while it loads another address. The run is refused with `stale` when that leaves it no tab and no closed tab, which a later run can pass once the page has loaded. A tab on a site excluded from AI joins the run as any other. `closedTab` must be the close of the run's own event. The route must resolve to a known provider for a hook, and any daily run count selected in its grant is checked before the run starts.
- In JavaScript and on the wire, options are JSON: `{"prompt": …, "tabAccess": "title", "model": {"tier": "fast"} or {"models": [{"provider": …, "model": …}]}, "record": "none", "tools": ["rename_tab"], "limits": {"timeout": 20, "rounds": 1, "toolCalls": 2}, "tabs": [<tab id>], "closedTab": <tab id>, "dryRun": false}`, with durations in seconds. Omitted fields use the grant's values for tools and tab access and the defaults above for the rest; `prompt` and `model` are required. `AgentRunOptions`' own decoding, which `hooks.json` uses, requires `tabAccess` and `tools` too, so the script API and `agent/run` fill them from the grant before decoding (VII.27).

### Run tabs

- A hook's run tabs are the open tabs its filter covers across its selected Personas and tab kinds. An outside program's hook additionally intersects its current grant. A private event stays in its own isolated session. The registry captures each tab's Persona, address, and document identity; JavaScript and shell contexts enumerate only that captured tab set. Newly opened run tabs stay in the same scope. When a user hook finishes, its remaining new tabs become user tabs without being closed; private tabs retain their private context.
- The event's tab is the tab of a tab event, the download's tab for `downloadFinished` while it is open, and none for `spaceSwitched` and for `tabClosed`, whose tab is gone (Closed tabs).
- Arch captures a tab's in-memory document identifier alongside its committed address. A main-document replacement cancels scheduled work even when the address stays the same. A script or agent checks that identifier before accessing the tab or renaming it, and the agent rechecks after reading page text. Event JSON and script views omit the identifier.
- Each run tab's renames belong to one document: for the event's tab of a `pageLoaded`, `addressChanged`, or `titleChanged` event, the event's address; for any other run tab, the tab's committed address when the run starts, which the first message shows. `rename_tab` and `arch.tabs.rename` apply only while the tab still shows that document, ignoring the fragment; otherwise `rename_tab` returns `stale` and `arch.tabs.rename` resolves `false`. A tab without a committed address takes no name from a run.
- An outside client's runs use its own agent tabs, private ones included, and tabs its grant reaches. Always Allow includes the granted user tabs without a sharing card. Newly opened tabs join that run's handles and remain inside the same scope (arch-cli agent run and rename). A run follows the grant as it is at each call, found by its id: raising or lowering its level or scopes and the user's edits to its Personas and spaces apply to the run's next call. A run offers its tools whatever the level is when it starts, and the live grant decides each call, so `rename_tab` that Read Only refused renames on the run's next call once the user raises the level; the program's other calls that mark the grant used leave the run going, and only the grant's end ends the run.

Private events use the originating Persona and Space to match the hook's filter and outside grant. Allow Automations in Private Windows is off by default; when enabled, matching hooks, including those from outside programs, run only on that private session's tabs. Their summaries stay in memory, agent runs keep no durable activity, and closing the private session removes its summaries and cancels its work. Turning the setting off cancels private runs immediately. Private events never enter an ordinary outside client's event buffer.

### Model choice and tiers

`AIModelTier` and `AIRouteChoice` are in `AI/AIRouting.swift`, `AIFeature.routing` (`stored` or `perRequest`) in `AI/AIFeature.swift`, and `resolvedModels(for:route:)` and `isAvailable(_:route:)` on `AIService`.

- Tiers are routes in `ai.json` under `tier.fast`, `tier.standard`, and `tier.deep`, each with a model and up to two fallbacks. Their `isEnabled` is written true and not read, so a hand-written tier may leave it out. The Fast Tier, Standard Tier, and Deep Tier groups of Settings ▸ AI ▸ Model Tiers edit them with the same model and fallback menus as a feature's screen, explain each tier's purpose in a sentence that names no feature, say that a tier without a model fails rather than using another tier or Default Model, and start empty. A tier lists any connected model; requirements drop unsuitable models when a request resolves it.
- Resolution: a `perRequest` feature takes the request's route and throws `notConfigured(.noModel)` without one. A `stored` feature with trigger `user` may use a request's route instead of its stored one, as the agent composer's model menu and `arch-cli agent run --tier` do. A `stored` automatic feature refuses one with `blockedByPolicy(.routeNotAllowed)`, so Tab Names keeps its own route; its sentence, "This feature uses the models chosen for it in Settings ▸ AI, so a request cannot name its own.", blames no provider, and it offers no action, since neither a retry nor a setting changes it. A tier resolves to its route's models; an empty tier throws `notConfigured(.emptyTier(_:))`, whose action is "Assign a model to the Fast tier in Settings ▸ AI." with Open AI Settings. Step 3 of Routing (`docs/ai.md`) then drops models without a required capability, and fallbacks follow the tier's list as for any route.
- A stored automatic feature refuses a request's route before its switch is read, so the refusal does not depend on the switch. A route that lists no model throws `notConfigured(.noModel)`; one that lists more than three keeps the first three.
- `AIAgentSessionRequest.route` applies when the request names no `model`, which stays the way to pin one model. A pinned model resolves as a route of that one model, so a stored automatic feature refuses it with `routeNotAllowed` and a stored feature's switch applies to it. A CLI session makes no Activity entry, so `recordsContent` is on `AIRequest` alone, which an API-key session's rounds use; a CLI session's transcript stays with its owner in memory.
- `resolvedModels(for:route:)` tells a caller which models a choice reaches before any request, as the runner needs to pick the API-key loop or a CLI session and to check known providers; `isAvailable(_:route:)` answers the same question as a Boolean, and a `perRequest` feature is available only with a route.
- Budgets, rate limits, part checks, and usage apply as for every request. A `perRequest` automatic feature counts toward the daily limit for automatic requests and the monthly spending limit, on a CLI session too: each turn of an automatic feature's session is checked against both limits, counts as one automatic request, and waits behind the user's requests for a provider slot.
- Features: `agentHook.<hook id>` for each hook with `agent`, automatic and `perRequest`, named after the hook, requiring `agent`, with data `page` limited to 0 characters of text for tab access `title` and to the model's limit for `page`; and `agentRun`, "Agent Runs from Programs", automatic and `perRequest`, for runs started by outside programs.
- A run with tab access `title` sends the title and address as a page part without text, so the service's site exclusions and query removal apply on API-key models. CLI runs receive them in the first message after the runner's exclusion check and address reduction, as the tool host checks page data it passes to CLI sessions.

### Known providers

`ai.json` is not sealed, so a program could add a provider with its own address, or change an existing provider's address, and point a tier at it; every hook on that tier would then send its titles and page text there. Hooks therefore use only providers Arch saw the user set up.

- `hooks.json` keeps `knownProviders`: each provider's identifier and destination (`AIProviderConfiguration.hookDestination`): an HTTP provider's base address, since its headers and format cannot send requests to another host, or a command-line tool's executable path followed by the SHA-256 of its preset, arguments, and environment, since a variable such as one that names another server or a proxy, or another argument, can send the tool's requests elsewhere. The registry follows `AISettingsStore.providers` while Arch runs and records each provider the user adds or changes in Settings ▸ AI ▸ Connections. When Arch first writes `hooks.json`, it records the providers `ai.json` holds then, but only when no earlier `hooks.json` was sealed with the key (`HookStore.trustsCurrentProviders`), so a program that deletes or corrupts the file and edits `ai.json` gains no known provider; one that also removes the Keychain item resets this.
- The AI interface checks a hook's approved destination again after the wait for a provider slot: for HTTP after the Keychain read and before the request, and for a CLI before its sign-in check and again before the tool gets the message. A changed destination refuses the run before any page data goes out.
- `AISettingsStore` reads `ai.json` only at launch, so a provider or destination that first appears at a later launch came from an edit outside Arch. A hook's run that resolves to it is refused with `unknownProvider` before any request, without pausing the hook. Its row offers Review, whose dialog shows each such provider from its settings now: an HTTP provider's base address, or a command-line tool's executable, arguments, and environment, with the values of variables whose names contain KEY, TOKEN, or SECRET hidden, and says that another program may have changed them. Allow records the provider, saves `hooks.json`, and resumes the hook.
- Outside clients' runs (`agentRun`) skip the check, since their results go to the client that asked anyway.

### Record levels

| Level | Transcript | Run log and agent activity | AI Activity in memory | Usage |
|---|---|---|---|---|
| Keep the Session (`session`) | The prompt, agent's replies, and tool steps kept in memory as a kept run until the user deletes it or Arch quits; at most 20 per feature | An entry per run in `hooks-activity.json`, or in `agent-activity.json` for an outside client's run, and one per tool call in `agent-activity.json`, as for any agent | With content | Counted |
| Keep Activity Only (`activity`) | None: dropped when the run ends | As above | Without content | Counted |
| Keep Nothing (`none`) | None | None | Without content | Counted: the totals in `ai-usage.json` and the day's run count only |

- Recorded hook tool calls appear in Settings ▸ Automation ▸ Other Programs ▸ Agent Activity for API-key and CLI runs. Each entry keeps the time, hook ID, automatic run ID when present, Persona ID, and catalog tool name and class, decision and outcome. Unknown tool names, domains, addresses, titles, prompts, arguments, results and replies stay out of this file. Settings names the entry by its hook's current name, or “Agent Hook” when no saved hook has the entry's ID, as after deletion or for an editor test of edited settings. An interrupted call records cancellation and a previewed rename records its preview. Keep Nothing writes no tool entry. The activity store expires its entries after 90 days and keeps at most 10,000.
- AI Activity applies to API-key runs, whose rounds are requests of the AI interface with `recordsContent` true only at Keep the Session outside a private session. A private run never records AI content, including when a caller requests Keep the Session. A CLI run makes no Activity entry at any level, as no CLI session does (Model choice and tiers); its usage counts all the same.
- No level writes a prompt, reply, title, page text, or address path to disk; kept runs stay in memory, as agent sessions' transcripts do (`docs/agents.md`, Storage). Claude Code runs with `--no-session-persistence` and Codex with `--ephemeral` at every level, so neither tool keeps the run, and a kept run's transcript is Arch's copy in memory. Runs never resume, so no level needs the tool's own thread.
- Keep Nothing is available to the user's hooks and outside programs. It records usage counters without run or tool activity content.
- Outside programs and their hooks select the record level; Keep Activity Only remains the default for `agent run`.
- The caller gets the result in memory at every level.

### Tools

A run selects tool names from the shared agent catalog within its grant. `read_text` and `snapshot` require page access; a full snapshot also requires `read_text`, because it includes page text. There is no separate three-tool whitelist. A catalog tool that needs persistent session state or event registration the bounded runner does not create returns `notAvailable`; this is an implementation availability result. The guided editor and Tidy Tab Names still offer their implemented reading and renaming choices.

`AgentRunToolContext` gives the run its own handles and passes its non-rename calls to `AgentToolHost`. Existing tabs outside the supplied set remain out of reach; tabs the run opens join its reach. Each use checks the live caller, tab scope, and document. A successful action refreshes the affected document binding, so a navigation performed by the run can continue on its result; an unrelated document replacement remains stale. A private run keeps every tab in its isolated private session. The shared host applies the same mode and tab-scope checks as other agent calls.

A saved hook's explicit tool grant is advance authorization. Outside and plugin runs use their live caller grant and its mode, including approvals where required; Read Only refuses changes. Renaming a shared tab in Ask Before Acting uses its allowance or approval card, while acting grants rename without that card. A dry run reports changes without applying them.

`rename_tab` sets a suggested name for the run's document, preserving a name the user supplied or rejected. A replacement document makes it `stale`. Run snapshots use the caller's field-visibility policy: Read Only masks values, Ask Before Acting asks for an explicit reveal, and the acting modes reveal them without a separate gate.

The first message identifies the user's instructions or the outside program that supplied them, gives tab handles and titles and reduced addresses as untrusted data, and lists the selected tools. A closed tab is data without a usable handle.

### Limits

- Rounds count model requests on API-key models and turns on CLIs. With one round, an API-key run performs the round's tool calls and ends without sending their results back, so a rename costs one request. Claude Code takes `--max-turns`. Codex has no turn limit flag, so the host ends its turn at the tool-call or time limit.
- At a limit, the run stops and applied actions stay; the result names the limit.
- The time limit covers the whole run, including the CLI's start.
- Every run starts at once, however many run; provider scheduling and the run's own time limit still apply.
- A route that mixes API-key providers and CLI presets runs on the kind of its first usable model, with that kind's models as its fallbacks.
- Runs per day, where the user or the grant set them, count per feature in `ai-usage.json`, beside the day's automatic request counts, and for outside clients per grant there too.

### How a run runs

1. The runner resolves the route and takes its first usable model.
2. An API-key model with `tools` runs `AIClient.run` with the run's tools as `AIToolHandler`s over the tool host as client `run`, the resolved models as the first round's route, the model that served the first round pinned for every later round (`AIRequest.pinnedModel`; `docs/agents.md`, API-key sessions), and the rounds limit. It uses no socket.
3. A Claude Code or Codex preset runs one turn of an `AIAgentSession` (VII.16): `AIService.startAgentSession(_:)` with the route, the runner's instructions, a tool server listing only the run's tools under a ticket bound to the run (VII.17's binding), `maxTurns` set to the rounds, and `ephemeral` true at every record level. It sends the first message, waits for `turnFinished`, and calls `end(keepingThread: false)`. A Claude Code turn that stops at `--max-turns` (`error_max_turns`) ends completed with `roundLimit`, as an API-key run at its rounds limit does. `AIAgentSessionRequest.maxTurns` sets Claude Code's bound to the caller's positive round count, without an additional fixed ceiling. With `ephemeral` set, Codex includes `--ephemeral` on its first turn. The session refuses a second message and removes its folder after the first turn finishes. The runner never sets a thread to keep, so Keep a Copy of Agent Chats in Codex does not apply to runs. Before a bounded run reaches the tool, a cached probe checks Claude Code's missing-value diagnostic for `--max-turns` or Codex's `exec --ephemeral --help`. Both checks run without a model. Each run starts a process and takes a few seconds; the editor says so when the first model in a hook's choice is a CLI.
4. Fallbacks move to the next model only before the model's first output, as for sessions.
5. Stop All Agents, a canceled hook run, and the time limit stop the turn or loop and end the session; no process of the run remains.
6. The result lists the actions the tool host applied during the run, the last text, the model, and usage.

## Agent hook editor

### Settings ▸ Automation

- The page calls hooks automations. Automatic Actions has Run Automations Automatically and Add Automation, whose one New Automation menu has Tidy Tab Names, New Agent Automation…, and New Script Automation…. Automations lists every agent and script hook in run order, or No Automations Yet. Tidy Tab Names and New Agent Automation… appear in the menu while a model with `agent` exists; script hooks need no AI. Script and Private-Window Access has Allow Shell Scripts, Allow Automations in Private Windows, and Confirm Script Trust with Touch ID (off by default; it asks for Touch ID or the login password before Arch adds a program's hook or trusts a shell script). Automation Records has Clear Activity, with the retention sentence in its footer. Other Programs follows, a row that opens Settings ▸ Automation ▸ Other Programs (`docs/agents.md`).
- Each row shows the hook's switch, name, situation ("When a new tab loads its first page · Everywhere · All sites"), model ("Fast · model-a"), record ("Keeps nothing"), last run ("2 minutes ago · renamed a tab"), and, for a hook added by an outside program, origin ("Added by Codex · Terminal"). A paused row gives the reason, with Resume, or Review for a changed script or interpreter and for an unknown provider. Edit… of a script changed outside Arch opens Review too, Edit… of a missing script or one that is not text says that Arch cannot read it, and Duplicate takes no changed script, so another program's bytes run only once the user has read and saved them (hook decision 8). Duplicate makes an outside program's hook a copy of the user's own. The row's menu has Edit…, Run on Current Tab, Duplicate, and Delete…, which asks first; dragging reorders rows. A row opens to its last runs under Recent Runs. A run whose agent runs were kept with Keep the Session offers Show Session, which shows their transcript under the run, each message indented under "Arch" or "Agent" with page and selection text quoted, so that a page cannot write a label or one of Arch's lines, and Delete Session…, which asks first; Clear Activity deletes the kept runs with the last runs, and a run that leaves the last runs takes its kept runs with it.
- Notices: a file set aside, a key the Keychain did not provide (Try Again), and a file from a newer Arch.
- `ScriptHookSheet` edits a script hook's situation and its options, Everywhere or places named as Persona rule 7 names them (`BrowserSession.displayedPlace(ofPersona:space:among:)`), sites, engines, tab kinds, of which the last one left on stays on, since an empty set means every kind, Agent tabs, off by default, and Read Tab Titles and Addresses and Rename Tabs, also for an outside program's hook, whose agent settings the user edits too. Add, or Save for a hook that exists, checks the script with `HookScriptRunner.problem(in:)`. `HookRegistry.scriptFile(of:)` reads the file and pauses an active hook whose file no longer matches its digest with `scriptChanged`, so that Edit… opens Review and Duplicate refuses it. Allow Shell Scripts stops every shell hook's runs and pauses each active one with `shellScriptsOff` when it goes off and resumes the ones it paused when it comes back on; while it is on, the sheet's Script section offers Shell Script for a new hand-written hook, and the sheet becomes the trust sheet of Shell scripts. A shell hook's row names its file ("Shell script · tidy.sh"), its Edit… and Review open the trust sheet with Arch's copy, and Duplicate refuses it, since the user trusts a file for its own hook only.

### The editor

New Agent Automation… opens the guided editor while a connected model supports agent runs. A new draft has no model, and saving or testing requires a connected model or a configured tier. The Model section shows each selected provider's exact destination. Test on Current Tab runs the draft’s checked JavaScript without installing a hook. The test result stays in the sheet until it closes. Editing a saved hook leaves its active grant in effect for its normal events until Save.

The sheet shows its sections in this order: Name, When, Agent, Model, Allowed Actions, Test, Where It Runs (folded to a summary), Script (with Arch's own script folded), Script Permissions (folded, once the script is the user's), and Records and Run Limits (folded):

1. Name.
2. When: the Situation in plain words: "A New Tab Opens", "A Tab Loads a Page" (with "Only a New Tab’s First Page", "Each New Address", or "Every Load"), "A Tab’s Address Changes" (with "Only a New Site" or "Any Change"), "A Tab’s Title Changes" (with "The Page’s Title", "Your Names", and "Names from Automations and Agents"), "You Select a Tab", "A Tab Closes" (with its reasons), "A Download Finishes", and "You Switch Spaces" (with "Only When the Persona Changes").
3. Agent: Allow Agent Runs, the instructions, with a placeholder example, and the switches Read Page Text and Read Page Outline (Read Text of the Tabs Left and Read Outlines of the Tabs Left for "A Tab Closes"). Without either the editor says that the model receives titles and reduced addresses; with either it says that the model may read the selected kinds of page information on the tabs the automation can access; with Read Page Outline it says that outlines hold headings, labels, and links and hide form values, with field visibility following the run's access. It also says that Sites Excluded from AI Features does not block agent runs. For "A Tab Closes", the agent gets the closed tab's last title and address as data and the tabs left in its space as the tabs it may act on (Closed tabs).
4. Model: the Use menu lists Choose a Model, Fast, Standard, and Deep, then each connected model that has `agent`; below it, each resolved model with its provider's destination, "Choose a Model for the Fast Tier" with the tier's menu inline when empty, and the note for a CLI model.
5. Allowed Actions: Rename the Tab, or Rename the Tabs Left for "A Tab Closes". The list grows with the run tools.
6. Test, with Test on Current Tab: runs the hook once on the front window's selected tab; a close hook treats that tab as closed without closing it (Closed tabs). It reports actions without applying them unless Apply Changes is checked. The sheet shows the result until it closes: what would change, the agent's reply, the model, tokens, and time. A test counts toward usage, not the hook's daily count. The editor's test is not logged; a row's Run on Current Tab is logged with `test` at the first two record levels. The test is not offered while the sheet reviews a script changed outside Arch, or while agent runs are off.
7. Where It Runs, folded to one line that sums up its places and sites: Everywhere, or "Persona / Space" entries; Sites: All Sites, Only These Sites, or All Sites Except These, as `AISitePattern` entries; Engines: Both, WebKit, or Chromium; Tabs: Open Tabs, Favorite Tabs, Pinned Tabs, Small-Window Tabs, and Agent Tabs.
8. Records and Run Limits, folded: Keep offers Keep the Session, Keep Activity Only, or Keep Nothing, each with one sentence from Record levels.
9. Also under Records and Run Limits: Time Limit, which the hook's timeout exceeds by 5 seconds, Steps (model rounds), Actions (tool calls), Limit Runs per Day with Runs per Day, which sets both the hook's daily count and its agent runs', and Wait before running. Time Limit, Steps, Actions, and Runs per Day take a typed number beside their steppers.
10. Script, with a guided hook's generated script folded under Generated Script and a hand-written or shell script or one under review in view: Generated Script reveals the generated script, read-only; Edit Script makes it the user's (`generated` false). The editor then edits the situation and agent block but no longer writes the script. Restore Arch's Script writes the template again. The syntax check runs when the user saves an edited script.
11. Save: writes the hook with a grant derived exactly from its options, `agent` with the options' tools, tab access, record, limits, and runs per day, and registers its feature. An edited script calling `arch.tabs` needs `tabs` or `tabs.rename`, which Script Permissions then offers as checkboxes (Read Tab Titles and Addresses, Rename Tabs). The user's edits in Arch need no Touch ID, as switching on Tab Names needs none. Records and Run Limits takes positive time, round, and tool-call values; Limit Runs per Day is off by default. Delay conversion and the five-second startup margin saturate at the duration representation, so large values do not overflow or introduce a policy ceiling.

`AgentHookTemplate` in `Hooks` turns the editor's choices into the hook and its script, so Settings, the presets, and tests make hooks the same way.

## Tidy Tab Names

| Setting | Value | Why |
|---|---|---|
| Situation | A tab loads its first page after it opens (`pageLoaded`, `firstAfterOpen`), excluding restored tabs | A new tab has no title when it opens, and often no address; the first load has both (hook decision 12). Restored tabs keep their names |
| Wait | 1.5 seconds | Titles set by scripts settle, as Tab Names waits |
| Where | Everywhere; every site, one excluded from AI included; both engines; open tabs and favorite tabs | Pinned tabs go by their tile names, and small windows show no tab row |
| Gives the agent | The title and the address | Enough for a name without page text, so one request to a fast model works |
| Model | Fast | The user's choice for this task |
| Record | Keep Nothing | The user's choice for this task |
| Actions | `rename_tab` only | Nothing else to do |
| Limits | 20 seconds, 1 round, 2 tool calls, no daily count unless selected | One request per tab |

Instructions: "Give this browser tab a short name that tells it apart from other tabs: at most four words, in the language of its title. Use the title and address in the tab block, and drop site names, slogans, counters, and separators unless the name needs them. Call rename_tab once with the name. If the title is already short and clear, do not call it."

- Choosing New Automation ▸ Tidy Tab Names opens the editor with each choice filled in for the user to see before saving. Opening and canceling a preset installs nothing. When the Fast tier is empty, the Model section asks for its model inline.
- Tab Names (`hook.tabName`, Settings ▸ AI ▸ Automatic Features) is an AI hook: a plain model request without tools on every new document of a tab, with up to 2,000 characters of page text, under its own stored route. It and Tidy Tab Names both set the suggested name, so both send a request on a new tab's first page. Both run in that load's chain, Tab Names first (The shared scheduler), so the name Tidy Tab Names gives wins. Arch does not merge them. Whenever an active hook renames on `tabOpened` or `pageLoaded` while Tab Names is on, the editor and hook's row say "Tab Names also names tabs. Turn on one of them." with Turn Off Tab Names.
- Which to turn on: Tidy Tab Names for the user's case of new tabs only, a fast model, no page text, and no record. Tab Names remains for naming every page a tab loads from its text.
- The preset is data, `HookPresets.tidyTabNames`. Once saved it is an ordinary hook that the user can edit, duplicate, or delete.

## Outside programs

### Grants

- Watch Browser Events (off by default) allows `events/subscribe` and `watch_events` in the granted Personas and Spaces. Touch ID follows the outside-client setting. The sheet says: "See when tabs open, load, change, and close in \<Persona>, with their sites. Never their titles or pages."
- The scope is `AgentGrantScopes.watchEvents`. `AgentGrantScopes` and `AgentGrant` get hand-written decoders that read the new members with `decodeIfPresent`, `watchEvents` false and no daily run limit when absent, as `AgentSettings` and `AgentClientIdentity` read their later members, so an `agent.json` written before VII.30 still opens with its grants and Allow Other Programs to Use Arch instead of being set aside.
- `agent/run` needs the existing Start Agent Tasks scope and runs under the client's run grant (arch-cli agent run and rename). `hooks/add` follows the current grant level. `rename_tab` follows agents' rules with P19.
- Revoking a grant ends its subscriptions and pauses the hooks it added (Hooks from outside programs).

### Hooks from outside programs

A proposed hook follows the caller's current grant. Read Only refuses adding or removing hooks, Ask Before Acting asks on the proposal or removal card, and Act in Agent Tabs and Always Allow proceed. Touch ID is used only when its setting is enabled. The live grant's Persona and Space scope limits the hook's events and run tabs; the hook's own filter can narrow that scope. There is no additional program-only ban on titles, page access, agent tabs, Keep Nothing, or returned replies, and no fixed hook count, script-size, or run-count ceiling.

The request carries JavaScript source and selected permissions, agent options, and filters. The source must parse and tool names must exist. A hook's model route and granted tools still control the run. The user's later edits can change these choices while the outside grant remains authoritative for browser scope. When that grant ends, its calls stop and its hooks pause with `grantEnded`.

Allow Automations in Private Windows also applies to these hooks. A matching private event uses the originating Persona and Space for the filter and then confines the hook to that private session. Its activity and agent records remain in memory, and its data never enters the ordinary outside event stream.

### arch-cli events

```
arch-cli events [--kind <kind>]… [--space <name>]… [--site <pattern>]… [--except-site <pattern>]…
                [--engine webkit|chromium] [--tab-kind open|pinned|favorite|small-window|agent]… [--after <seq>] [--json]
```

- It streams until interrupted: with `--json`, one event per line in the outside view; otherwise one line per event such as `09:30:12 pageLoaded w4 example.org (chromium, open)`. It exits 6 without the scope.
- Events stay within the current grant's Personas and Spaces, and `--space` narrows that scope. `--after` first replays events after that sequence from the grant's full in-memory buffer, then follows new events.
- Control methods: `events/subscribe` returns a subscription and current sequence; `events/event` carries each matching event, and `events/unsubscribe` ends the subscription. Replay buffers, connection queues, and subscription counts have no fixed ceiling.

What VII.30 decided while building events (`Agent/AgentEventBuffer.swift`):

- A grant records events only while outside access is on, it has the scope, and it is in force, from the first event after that; `--after` and `watch_events` replay what it recorded. A grant whose time is up records nothing more, also before the expiry check ends it.
- The client's own new agent tab's `tabOpened`, which the session posts before it lists the tab, reaches the client with the tab's handle, since the event's tab names its agent folder's owner (`BrowserTabRef.agentOwnerID`, never encoded).
- In an outside program's filter, an empty tab kind list matches every kind, the client's own agent tabs included, since the outside view shows no other agent's tabs and a download reaches it only from its own; naming kinds narrows it. Spaces are named as `--space` names them, without regard to case. Site patterns match only addresses AI may read, so that a filter cannot tell an excluded event's host.
- `events/subscribe` without the scope fails with -32001, which `arch-cli` exits 6 for, and a filter naming a kind, space, site, engine, or tab kind Arch does not know with -32602, which exits 4. Subscriptions have no fixed count limit.
- The service flushes queued events in arrival order after the current main-queue turn. It does not evict older events at a fixed count.
- `watch_events` without `after` starts after the grant's last event, so it returns only new events; `after: 0` replays the whole buffer. A kind Arch does not know in `kinds` fails with `invalidArguments`, as `events/subscribe` refuses it. Neither calls nor subscriptions have a fixed count limit.

### arch-cli hooks

```
arch-cli hooks list [--json]
arch-cli hooks add --name <name> --event <kind> [--loads first|new|every] [--space <name>]… [--site <pattern>]…
                   [--except-site <pattern>]… [--engine webkit|chromium] [--tab-kind <kind>]… [--delay <ms>] [--timeout <s>]
                   --script <file.js> [--permission tabs|tabs.rename|agent]… [--agent <options.json>] [--record none|activity|session]
arch-cli hooks remove <id>
```

- `list` shows the hooks this client's identity added: identifier, name, trigger, state (`active`, or `paused` with the reason's name, such as `paused (grantEnded)`), and, for a grant with Watch Browser Events, last run, whose time would otherwise tell when the user visited the hook's sites.
- `add` reads JavaScript and the requested agent options, checks their syntax and catalog names, and sends `hooks/add`. Read Only refuses it, Ask Before Acting waits for the proposal answer, and acting grants add it directly. The resulting hook stays inside the live grant's Personas and Spaces.
- The sheet appears like the grant sheet: in Arch's frontmost main window, with a notification without content while Arch is in the background. It names the client and its path, then the hook's name, its situation in words with "Persona / Space" entries, its permissions in sentences, its agent options (the model or tier with the resolved model, the record, the actions, and the limits), the sentence about tab names above, the agent's instructions, and the script's full source, both read-only. It has no default button; Escape is Don't Allow; Allow needs a pointer click, and Touch ID or the login password while Confirm Script Trust with Touch ID is on. An unanswered sheet closes as Don't Allow after the outside clients' approval window, and so does the sheet of a program whose connection closes, as at Ctrl-C or Revoke. Each proposal shows its own sheet, also several from one identity. A program whose access ended while its sheet showed adds nothing, and Arch does not ask for Touch ID. After a decline, the identity may propose again at once.
- An allowed hook is an ordinary active hook with origin `outsideClient`; its current browser scope comes from the live grant.
- `remove` removes a hook this identity added under the grant's mode: Read Only refuses, Ask Before Acting asks, and acting grants proceed. Any other identifier returns not found. No command edits, pauses, or resumes a hook; the user does that in Settings.

What VII.30 decided while building hooks from outside programs (`Agent/AgentHookRegistrar.swift`, `Hooks/HookRegistry.swift`, `Hooks/HookProposalSheet.swift`):

- `AgentHookRegistrar` gains `grantsDidChange(inForce:)`: the service reports the identities with a grant in force, and the registry pauses with `grantEnded` the active hooks of an identity that had one and has none now. The first report after a launch counts every program as having had one, so a hook whose grant ended while Arch was closed, as one until Arch quits does, pauses then. A hook the user resumed while its program has no grant stays active until that program's next grant ends. Until the first report, which the service sends once it has checked `agent.json`, no program's hook runs, so a hook whose grant ended while Arch was closed never runs before it pauses, also while the Keychain does not give `agent.json`'s key.
- The service checks the request and current grant, and the registry checks syntax and selected filters. `hooks/add` returns `added`, `declined`, or `refused`; additions and removals follow the same mode contract.
- A proposal without explicit places covers the current granted scope. A selected filter must stay within that scope.
- An agent hook from a program gets the agent run's time limit and 5 seconds as its timeout, or the proposal's when longer, and no runs a day. Its runs carry the program's label in the first message and follow the hook's grant.
- The sheet names places as "Persona / Space", or a whole Persona by its name, and the tier with its first model.

### arch-cli agent run and rename

```
arch-cli agent run (<prompt>|-) [--tab <t>]… [--tier fast|standard|deep | --model <provider>/<model>] [--page]
                   [--record none|activity|session] [--tools <tool>,…] [--timeout <s>] [--rounds <n>] [--dry-run] [--json]
arch-cli rename <tab> <name>
```

- From an outside client, `agent run` needs Start Agent Tasks, works on the client's agent tabs and the tabs shared with it, runs under `agentRun`, and counts toward a daily limit only when the user selected one. Without `--tier` or `--model` it uses the Standard tier; without `--record`, Keep Activity Only. Its run grant, `AgentRunGrant.forClient(_:)` in `Agent`, comes from the client's `AgentGrant`:

| Field | Value |
|---|---|
| `tools` | Every served catalog tool a grant can hold at any level and scope, with `rename_tab`; the run offers the requested ones (`rename_tab` by default, in every mode), and the grant as it is at each call decides that call |
| `tabAccess` | `page` |
| `minimumRecord`, `maximumRecord` | Keep Nothing through Keep the Session, selected by the caller |
| `limits` | No ceiling; each run's limits are the client's |
| `runsPerDay` | `AgentGrant.runsPerDay`, absent by default and optional in Settings; the day's count is kept per grant in `ai-usage.json` |
| `returnsReply` | true, since the client asked |

- Each outside run whose record level requests activity logs an entry with its grant, client, model, and outcome in `agent-activity.json`, and one per tool call with its tab's site, as the client's own calls are, so a run reads nothing that `arch-cli text` would not have logged. Its prompt is labeled as the program's in the first message.
- Inside a shell hook's run it uses the hook's grant, feature, and run tabs, with `t1` the event's tab, and its answer names each renamed tab by the run's handle.
- It prints the result's sentence and reply, or the result as JSON with `--json`, in which each renamed tab is the client's handle, or inside a shell hook's run the run's handle, and exits 0 when completed, 1 when failed, 4 when refused, and 5 when timed out.
- `rename` calls `rename_tab`.

What VII.30 decided while building outside clients' runs and renames (`Agent/AgentRun.swift`, `Agent/AgentRunner.swift`, `Agent/AgentService.swift`, `Browsing/BrowserAgentHost.swift`):

- Without `--tab`, a run works on every agent tab of the client and tab shared with it. Without `--tools`, it calls `rename_tab`, and with `--page` the read tools too. Its first message names the run tabs `t1`, `t2`, … in the run's order, which need not be the grant's handles.
- The day's runs count under `agentRun.<grant id>` in `ai-usage.json`, beside the feature's totals under `agentRun`. Kept runs at Keep the Session count 20 for the feature as a whole, not per grant.
- The run's entry and its tool calls' entries carry the run's ID (`AgentActivityEntry.runID`). A run follows its caller-selected limits and any daily count in the grant; there is no independent daily tool-call cap. A dry run's rename is logged as `previewed`, as a hook run's is.
- The run's own activity entry is the event `agentRun`, with its model as `provider/model`, its outcome, and its refusing rule; its tool calls are `toolCall` entries under the grant, as the client's own calls are.
- `BrowserAgentHost` gives agent tabs suggested names through `AgentTabNaming`, a protocol beside `AgentBrowserHost`, under the same rules as hooks' names, with the grant as the cause. The client's `rename_tab` names the document the tab has committed and returns `stale` while the tab loads another address. It runs in the tool host (`AgentToolHost.renameTab`), so that P19's card, which asks in Ask Before Acting before a client renames a tab the user shared, waits as other cards do and answers `approvalPending` after the outside clients' wait. A name the tab would not take, as for a tab the user named, answers `userNamed` without a card. The card is not sensitive, so Allow for This Tab asks for no Touch ID; the allowance holds while the tab stays shared (`AgentGrantHandles.renamingSharedTabIDs`), also in the client's runs (`AgentRunRequest.renamingSharedTabs`), where the run uses its preflight approval or an acting grant. After Allow for This Tab the call checks the tab again before it renames: a call canceled meanwhile renames nothing, another fragment of the page keeps the name's page, a tab moved into the client's own agent folder renames as its agent tabs do, and one that left the client is refused with P17. A card that the tab's close withdraws answers that the tab closed or left the client. A run binds each tab's committed address as `rename_tab` does, so a tab that loads another address joins a run only once the load commits, and no rename of it answers `userNamed` for the page it is leaving; a run that this leaves with no tab is refused with `stale`, as `rename_tab` answers.
- A shell hook's `agent/run` answer names each renamed tab by the run's handle, which `ShellHookRunner` gives the service with the run's access (`AgentHookRunChannel.openHookRun(_:tools:handles:call:agentRun:)`); a tab without one is left out, so no answer carries Arch's identifiers.
- `arch-cli agent run` exits 1 for a canceled run, as for a failed one.

### arch-mcp

- `rename_tab` and `watch_events` join the tools `arch-mcp` lists when the connection's grant allows them.
- `watch_events` takes `kinds?`, `after?` (the `last` sequence of the previous result), and `timeout_ms?` (30,000 by default; any positive integer milliseconds). It returns events after `after` from the grant's buffer in pages of up to 100, or waits up to the timeout for the first; its structured result is `{"events": […], "last": <seq>}`. It is class R and needs the events scope. Download names in it are untrusted blocks.
- No MCP notifications carry events, and `arch-mcp` offers no agent run tool (hook decision 11). It offers `propose_hook`, which proposes a hook as `hooks add` does and waits for the same sheet.

### Control methods and the registrar

`AgentControlProtocol.swift` adds `events/subscribe`, `events/unsubscribe`, `hooks/list`, `hooks/add`, `hooks/remove`, and `agent/run`, and the notification `events/event`; `hooks/add` and `agent/run` send `progress` while they wait. `AgentCommandLine.swift`'s table gains `events`, `hooks`, `agent run`, and `rename`, which the `cli` guide topic lists from the table. `Agent` reaches the registry through a protocol that `HookRegistry` implements, since `Agent` cannot depend on `Hooks`:

```swift
// Agent
@MainActor
public protocol AgentHookRegistrar: AnyObject {
    func hooks(addedBy client: AgentClientIdentity.Key) -> [AgentHookSummary]
    /// Shows the proposal sheet and returns once the user answers or the approval window closes.
    func propose(_ proposal: AgentHookProposal, from client: AgentClientIdentity, grant: AgentGrant) async -> AgentHookDecision
    func remove(_ id: UUID, addedBy client: AgentClientIdentity.Key) -> Bool
}
```

The app shell sets `AgentService.hookRegistrar` once both exist. The proposal sheet is `HookProposalSheet` in `Hooks`.

## Storage

| File | Contents | Protection |
|---|---|---|
| `<Arch data folder>/hooks.json` | Run Automations Automatically, Allow Shell Scripts, Allow Automations in Private Windows, Confirm Script Trust with Touch ID, the known providers, and the hooks with their triggers, filters, grants, agent options, record levels, timing, states, origins, script digests, and shell interpreters | Sealed; no secrets |
| `<Arch data folder>/agent.json` | Grants gain the Watch Browser Events scope and `runsPerDay`, both read with `decodeIfPresent` | Sealed, as `docs/agents.md` describes |
| `<Arch data folder>/Hooks/<hook id>/hook.js` or `hook.sh` | The hook's script, or Arch's copy of a trusted shell script | 0700 folder, 0600 file, digest in the sealed file |
| `<Arch data folder>/hooks-activity.json` | Run log, 30 days | No content |
| `ai.json` | The tier routes `tier.fast`, `tier.standard`, and `tier.deep` | As `ai.json` |
| `ai-usage.json` | Totals of the hooks' features and `agentRun`, and the day's run counts per feature and per outside grant | No content |
| `$TMPDIR/Arch-Hook-<run id>/` | A shell run's working folder | 0700, removed after the run |

- Keychain: `xyz.taeyoon.arch.hooks` holds the seal key and the last write's generation. Run tickets live only in memory and in the run's process tree.
- Kept runs, last runs, event buffers, closed tabs' last names and addresses, and test results stay in memory until deleted, used, or Arch quits.

## Errors

| Situation | What the user, the script, or the program sees |
|---|---|
| An empty tier | `notConfigured(.emptyTier)`: "Assign a model to the Fast tier in Settings ▸ AI." with Open AI Settings; the hook's row shows it |
| Options beyond the grant | `refused`, `notGranted`, with the field: "This hook may not keep sessions." |
| A step that needs approval | The caller's mode and live grant decide whether to refuse, show the ordinary approval card, or proceed |
| A tab on an excluded site | Joins the run as any other tab; agent steps keep to no excluded sites |
| A run tab that shows another document than the run's, as while it loads another address | Left out of the run; `refused` with `stale` before the run starts when no tab remains |
| A tab outside the hook's reach | `refused`, `notGranted`, naming the tab |
| A script that throws or exits nonzero | The run fails with its message; the hook stays on |
| A script changed outside Arch | The hook pauses: "Its script changed outside Arch." with Review |
| `hooks.json` set aside or unreadable | The notice in Settings ▸ Automation; no hooks run |
| Shell scripts switched off | Shell hooks pause: "Shell scripts are off." |
| A hook paused by an earlier Arch for running too often | Its row says "This hook ran too often, so Arch paused it." with Resume; Arch no longer pauses or skips a hook for its rate |
| A rename after the tab moved to another document | `rename_tab` returns `stale`; `arch.tabs.rename` resolves `false` |
| A run that would reach a provider not set up in Arch | `refused`, `unknownProvider`; that run fails and the hook's row offers Review without pausing later runs |
| A shell hook's interpreter changed | The run fails with `scriptChanged`, "Its interpreter changed.", and the hook pauses: "Its script or its interpreter changed." with Review |
| The grant that added a hook ended | The hook pauses: "The program's access ended." with Resume |
| `arch-cli` without the events scope, or a declined hook | Exit 6, or 3 |

## Tests

- `EventsTests` (VII.23): each payload's JSON against fixed text; `kind`, `subject`, `personaID` (the new side for `spaceSwitched`), and `urls` for every case; filters by kind, scope (whole Personas and single spaces, with `spaceSwitched` matched by its new space), sites and exceptions through `AISitePattern`, engines, and tab kinds, with `agent` matched only when named and events without an address never matching a site list; every delivery view, with no titles, addresses only under `tabs` or a covering grant, hosts and watch IDs for outside programs, downloads only from the client's agent tabs, `excluded: true`, and `byThisClient`; the outside view of `tabSelected` and `spaceSwitched`, delivered only with the grant's scope on one side, with window and space handles and an outside-scope marker without identifiers for the other side; `withCause` and sequence order.
- `BrowsingTests` (VII.23): the source posts each kind for session changes on fake web contents: a new tab but no restored tabs, closes with each reason and the tab's last address, `isRestore` and `isFirstLoadAfterOpen`, address changes with the previous address, only for addresses the tab commits, title changes from the input that supplies the shown name but none when it stays, a hook's name kept and no title change through a WebKit navigation that becomes a download or is stopped before it commits, selection and space switches with a Persona change, a finished download, and `Tab.pendingCause` on the next load, dropped by a load that ends without one; `BrowserHooks` maps bus events to the AI hook center as before, cancels a tab's chains for an earlier document, not for an address the tab leaves before it commits, and at its close, and existing hook action tests pass unchanged. The tests build no session, so VII.23.1 confirms the session's code: `removeTab` posts `tabClosed` while the session still lists the tab, `adopt` and `openSmallWindow` set a popup's opener before its tab joins the list, every selection of `reopenWindows`, from `restoreWindows()` and `sidebarTarget()` alike, runs inside `restoringWindows(_:)`, and `deletePersona` closes its tabs with reason `.persona`, which posts `spaceDeleted`. Nothing in the bundle subscribes to `tabSelected`, `spaceSwitched`, or a popup's opener before VII.26, so checks 87 and 91 observe them.
- `AITests` (VII.23): `AIHookScheduler` with steps of one event from two owners in order, steps of another event replacing the chain, `cancel(subject:except:)` keeping the close's own chain, `cancel(subject:otherThan:)` ending only other documents' chains, authentication or provider errors that pause no owner, the feature checks for steps with a feature and none without, and a step stopped after its work returned but before its chain took the end ending as stopped; the center's existing hook tests pass unchanged.
- `AITests` (VII.24, built in `ModelTierTests.swift`): tier resolution with fallbacks, an empty tier's error, request routes accepted for `perRequest` and user features and refused for stored automatic ones, capability drops after a tier, budgets for `perRequest` automatic features, `recordsContent` false leaving Activity without content, a session started on a tier, `AIRouteChoice`'s JSON, and the tier routes read and written in `ai.json`.
- `HooksTests` (VII.25, built in `HookStoreTests.swift` and `HookRegistryTests.swift`): `hooks.json` read and written sealed; an edited file, a restored earlier copy, and a missing key handled as for `agent.json`; a test migration from version 0, and a file from a later version kept, with its unknown hook listed but not run; triggers and filters; list order after the center's hooks in one chain through the scheduler; delay and replacement; a newer event canceling a run; a new document ending a run for the earlier one, and a `firstAfterOpen` hook so ended running once for the next load; a `tabClosed` hook running after the tab is gone, with the closed tab's last name and address kept in memory only; a close ending the tab's other runs; every run starting at once; loop protection (own effects, a chain of any length, no rate cap, and no `titleChanged` pause); failures, timeouts, provider errors, and unknown providers that pause no hook, and Resume; an update that keeps the state; Stop All Agents; a deleted place; a changed digest; the runs a day the user set, also for runs of one moment; a later version's hook with an unknown member inside a value listed but not run; a command-line provider's destination; a test only on a tab the filter covers; run log entries with no title, name given, prompt, reply, output, or address path, with none at Keep Nothing; no file without hooks; and the log's latest entries. `AgentTests` (VII.25, built in `AgentRunTests.swift`): the JSON of `AgentRunOptions`, `AgentRunLimits`, `AgentRunGrant`, `AgentRunRecord`, `AgentRunTabAccess`, and `AgentRunResult` against fixed text, with `closedTab` and the grant's `minimumRecord` and `returnsReply`. `AITests` (VII.25, built in `AIHookSchedulerTests.swift`): a `perRequest` step skipped as `unavailable` without its route and run with a tier that has a model.
- `HooksTests` and `PluginsTests` (VII.26, built in `HookScriptRunnerTests.swift` with `Fixtures`, `PluginEventsTests.swift`, and, for the rename rule, `BrowserEventSourceTests.swift`, with the row texts in `AgentHooksSummaryTests.swift`): a fixture hook script in the sandbox receiving its event; `arch.tabs.get` without `tabs` lacking title and address; `arch.tabs.list` and `get` limited to the tabs the hook's filter covers in the event's Persona or private session, including agent tabs when the filter selects them, and, for a hook with `agent`, without the title and address of a tab on an excluded site; `rename` of a tab outside the filter refused; `rename` through a fake `PluginBrowserHost` under the suggested name rules, carrying the run's cause and reporting in a test, bound to the run's document and resolving `false` after the tab moves to another document; a timed-out run ending its instance; a held instance kept past its idle limit; a listener's thrown values as the run's message; a run tab's committed document from the registry keeping an excluded page's title out while the tab shows another address; the syntax check; plugin events through the script view for a manifest's `events`, never for the plugin's own renames (`PluginEventsTests.swift`), and an event rate with no cap unless its owner sets one (`BrowserEventRateLimiterTests.swift` in `EventsTests`); a run's own effect joining its chain without stopping it (`AIHookSchedulerTests.swift`, `HookRegistryTests.swift`); a deferred name's cause and the hook host's committed addresses (`BrowserEventSourceTests.swift`); and `scriptFile(of:)`, Edit… and Duplicate on a changed file, and the last tab kind kept on (`HookRegistryTests.swift`, `AgentHooksSummaryTests.swift`).
- `AgentTests` (VII.27): run options against the selected grant; unknown catalog tools; initial tab scope and document binding; mode-based tool dispatch through the shared host; private run isolation; chosen record levels and optional replies; known-provider checks; caller-selected time, round, tool-call, and daily limits; concurrent starts without a fixed cap; API-key and CLI execution; and Stop All Agents.
- `PreferencesTests` and `HooksTests` (VII.28, VII.29): the editor's choices turned into a hook, a grant, and the template script, the close template among them; an edited script kept and the template restored; Test reporting a rename without applying it, and Test of a close hook treating the selected tab as closed; row summaries with "Persona / Space" entries; the Tidy Tab Names preset's values; `firstAfterOpen` matching a new tab's first page but neither its second nor a restored tab's; and the Tab Names warning.
- `AgentControlTests` and `AgentTests` (VII.30): event filters, cursors, complete replay buffers and connection queues without eviction; current grant scope and expiry; hook proposals retaining selected title/page access, records and replies; unknown tools; mode-based additions and removals; grant revocation during a proposal; outside runs with Keep Nothing; selected-tab download scope; page actions and explicit snapshot-value reveals under each mode; renaming shared tabs through Ask Before Acting or automatic modes; and stale documents. `HooksTests` covers proposals under grant modes, optional Touch ID, grant expiry, matching private events under Allow Automations in Private Windows, private records kept out of the durable log, and private editor tests.
- `HooksTests` (VII.31): fixture shell scripts receiving the event on standard input, exactly the listed environment, the checked bytes through `/dev/fd/3`, a changed copy refused, first-line options that would run standard input and characters the trust sheet cannot show refused, the interpreter recorded by path and digest, a replaced interpreter pausing the hook with `scriptChanged`, the hook's agent grant at tab access `title` until the user allows pages, the time limit ending the process group, a cancel and a pause ending the run's access before its processes, quit's SIGKILL to a script that ignores SIGTERM and its folder removed, a timed-out run's standard error, the first argument from the first line, a download's tab handle, a run without the login shell's PATH failing without a pause, a run without a ticket failing before its script starts, standard error kept only in memory, and the ticket bound only within the run's process tree, with a ticketless `hello` from that tree refused (`AgentTests`). `PreferencesTests`: the trust sheet's Touch ID for another file, other bytes, another interpreter, and Review, the trusted copy that changed lines are marked against, and a shell hook's agent grant at tab access `title` until Let Agent Runs Read Pages. `AITests`: the script pipe closing once the interpreter ends while a child keeps descriptor 3.

## Checks from the bundle

Each task that needs the app adds its check to the regression checklist in `docs/plan.md` with these numbers. Run them on both engines with a fresh Application Support folder.

87. Script hooks: with Run Automations Automatically on, New Script Automation… with a JavaScript script that renames a new tab's first page to its host through `arch.tabs.rename` renames tabs on both engines and leaves tabs the user named alone, and Save refuses a script that does not parse. A second hook that renames on `titleChanged` with the source "Names from Automations and Agents" runs once for each of the first hook's renames and never for its own; Pause and Resume work. A hook on "A tab closes" runs once for each open tab the user closes. Right after a relaunch, hooks on "You select a tab" and "You switch spaces" have not run; each then runs once for each selection and switch the user makes. A hook on "A new tab opens" gets a sign-in popup's opener as `openerTabId`. Dragging a row reorders the hooks, Duplicate and Delete… work, and Run on Current Tab reports what the hook did. Editing `hook.js` in another editor pauses the hook with Review, whose Save lets it run again. Editing `hooks.json` by hand sets it aside, shows the notice, and no hook runs.
88. Agent runs: with an API-key model with tools as the Fast tier, a script hook calling `arch.agent.run` with the Fast tier and `rename_tab` renames a new tab in one request (Settings ▸ AI ▸ Usage and Limits… ▸ Recent Requests). At Keep Nothing, `hooks-activity.json` gains no entry and the Recent Requests entry has no Show Content; at Keep Activity Only, an entry has no title or address path; at Keep the Session, the row's last runs offer Show Session. An empty Fast tier fails with its sentence.
89. The editor: New Agent Automation… makes the hook described in Tidy Tab Names by hand. Test on Current Tab shows the proposed name without renaming; Apply Changes renames. Generated Script shows the template, Edit Script keeps the user's change, and Restore Arch's Script restores the template.
90. Tidy Tab Names: the preset with the Fast tier on an API-key model renames each new tab once on both engines, leaves restored tabs alone after a relaunch, and keeps nothing. With Claude Code, then Codex, as the Fast tier, each new tab's run ends with no `claude`, `codex`, or `arch-mcp` process left, and Codex keeps no thread. With Tab Names also on, the warning appears, and Turn Off Tab Names switches it off.
91. Outside programs: with Allow Other Programs to Use Arch and Watch Browser Events enabled, verify the event stream in the grant's selected Personas and Spaces, reduced addresses, excluded sites, ordered replay, and continued delivery beyond the former buffer and subscription counts. In Read Only, adding and removing hooks refuses; Ask Before Acting shows the proposal or removal card; Act in Agent Tabs and Always Allow proceed. Confirm with Touch ID adds authentication only when enabled. Proposals may request titles, page access, Keep Nothing, and replies within their grant. Revoke pauses the client's hooks. Run `arch-cli agent run` with allowed read, rename, and page-action tools in each mode, verify scope and record choices, and read events through `watch_events`.
92. Shell scripts: with Allow Shell Scripts on, trusting a script copies it, after Touch ID while Confirm Script Trust with Touch ID is on; the script receives the event on standard input and only the listed environment, and `arch-cli rename t1 …` inside it renames the event's tab. Changing the source file has no effect until Update from File, a script whose `#!/usr/bin/env` names an interpreter in a folder of the user's on PATH pauses with Review after that file is replaced, the time limit ends a sleeping script, and `lsof -nP -p <Arch pid> -i` lists no listening port.
93. The registry at launch (VII.25.1): with a fresh Application Support folder and no hooks, a launch, a new tab on each engine, and a quit leave no `hooks.json`, `hooks-activity.json`, or `Hooks` folder, no keychain prompt appears, and `security find-generic-password -s xyz.taeyoon.arch.hooks` finds no item; a `hooks.json` with any text written before a launch is renamed `hooks.json.unreadable` at launch without a prompt; and Tab Names still names a new tab once on both engines.

## Risks

1. A hook with page access sends signed-in pages' text to the model automatically. The editor says so, site exclusions apply, and agent hooks default to the title and address only.
2. A JavaScript hook script the user made can copy an agent run's result into tab names, which `session.json` keeps in plain text and the user's other programs can read. Arch runs only scripts the user wrote, reviewed, or allowed. The seal keeps programs from adding one, names are cut to 60 characters, and each hook's grant decides its page access and whether its script receives replies (Hooks from outside programs).
3. Effects without a cause can still chain, as when a page changes its title because a hook renamed its tab. Only rate limits the user selected bound them.
4. A shell script runs with the user's rights and can do anything the user can. Arch ensures only that the text the user trusted is the text that runs, and that its interpreter is the one recorded. Commands the script runs by name come from the PATH and get the hook's ticket; the trust sheet says so. A program that replaces the interpreter's file between Arch's check and the start can still run in its place.
5. A run on Claude Code or Codex starts a process for each event and uses the user's plan; many new tabs can use much of it. The editor explains this cost; the run's limits and any daily count the user selected apply. No fixed concurrency cap limits the runs.
6. Hooks added by outside programs pause when their grants end and stay until the user resumes or removes them.
7. Watch IDs let a program with the events scope follow one tab's sites over time, so its grant states that access; Touch ID follows the outside-client setting.
8. `ai.json` stays unsealed. Known providers keep hooks' data from a provider that only an edit outside Arch added or changed, but other AI features, such as Tab Names, still follow whatever providers and routes `ai.json` names, as agents' site exclusions do (`docs/agents.md`, Risk 9).
9. A client with a shell that a page steers can propose a hook or start agent runs. The grant's level and its proposal sheet, Confirm Script Trust with Touch ID when the user turns it on, what the grant can read, the selected record level, and any runs per day selected in the grant govern this; a steered client can still spend the grant's runs on the pages it was shared.

## Open decisions

None needs the user's decision. The live sources design in `docs/live-sources.md` awaits the user's approval. It describes sidebar folders filled by a scheduled hook and adds a scheduled trigger, hook network, GitHub search, and folder items to these parts. The following remain for later features: storage for hook scripts, which none needs yet; Tab Names as an agent hook preset, which a plain request serves well today; and the `agent` permission for installed script plugins, whose install sheet would then state the grant.
