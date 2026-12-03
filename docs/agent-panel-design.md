# Agent panel design

The panel in row VII.34 uses the existing SwiftUI and AppKit views in the trailing `PageReaderColumn.width` column of main and small windows. Preserve its spacing, materials, corner radii, title controls, transcript, and approval behavior when changing the controls below.

## States

| State | Layout and main action |
| --- | --- |
| Empty or composing | A local greeting appears immediately, with permission and range menus below it. Four suggested tasks sit above the empty field. The field keeps file attachment, model, reasoning, and Send on one toolbar. Missing setup offers Open Providers or Open Features without discarding the draft. |
| Running | The permission and range menus move inside the fixed navigation bar, directly below the title and between its side buttons. Only the conversation scrolls. The field accepts the next message, and Send becomes Stop while the turn runs. |
| Waiting on a card | The oldest decision stays above the message field. Its facts scroll when needed; inputs and answer buttons remain visible. Exact targets, captures, and security warnings remain available before an answer. |
| Taken over | A persistent strip says the user has control and offers Hand Back. The conversation and affected tabs remain reachable. |
| Ended | The conversation remains, the field is disabled, and New Agent Task starts another draft. Keep Tabs and Delete Session remain in the session menu. |
| Failed | The error retains its existing Retry, Sign In, or Open AI Settings action. An unsent task or message remains available for correction. |

## Controls

- Permission and range are separate native menus side by side, joined by a middle dot as model and reasoning are. The permission menu's items carry the symbols `magnifyingglass`, `bubble.left`, `lock`, and `exclamationmark.shield`, without circle badges or range-dependent colors; its label is the mode's name alone. Range choices show the actual Persona / Space, Persona, and All Personas. Private tasks stay in their isolated window and omit this range choice. There is no duplicate place line.
- Model and reasoning are separate menus on the existing attachment toolbar. The model menu groups models under each connection's name. Known model identifiers have readable names, such as Luna 6.1 or GPT-5.5; unknown identifiers stay intact. A tool's own default model shows the provider's name, as before, until a session's first answer names the model, which the session label then shows. An unspecified reasoning level says Default, and the label shows a level only while the chosen model offers it. Available models and reasoning levels come from the connected providers.
- Menu labels are quiet secondary text with no disclosure arrow, as the earlier mode and model menus were; only the model label adds the provider mark.
- The header's buttons, the paperclip, and the menu labels use the sidebar's plain button style and its hover fill, in the shape of the sidebar's space menu button for symbols and the label's width for text; a menu's highlight clears when the menu closes.
- Provider marks use the official bundled OpenAI and Claude SVG paths as template images, sized and aligned with the paperclip and tinted by the system. Other connections use a neutral system symbol.
- Permission, range, model, and reasoning changes apply to the current task. Each menu separately offers saving that choice for new tasks. Turning its saved default off leaves the current draft or session unchanged and restores the next draft's Ask Before Acting mode, Persona range, automatic model route, or default reasoning level. Explicit saved-default flags distinguish a saved factory value from an unchecked toggle; older settings preserve their recorded choices.
- A session's reasoning change applies to its next message, preserving the current turn and queued-message order. It survives conversation reopening. A model switch does not discard a pending reasoning change, and an empty capability-probe result does not clear the selected reasoning level. A draft drops a level its model does not offer without counting that as the user's choice, so a saved default still applies when the model changes; a session leaves its stored level alone and starts no new runner for it.

Keep the original toolbar and header layout. Hit areas extend around controls without changing their layout size. Icons of one level share one color.

## Input and motion

New tasks open with focus in the editor and without attaching the current page, including through double Find in an ordinary private window. Explicit page requests keep their reviewed attachment. There is no permanent current-tab row. Typing `@` opens live tab search by title and address, with the window's currently selected tab marked and ordered first. Arrow keys select; Enter or Tab attaches the chosen document; Escape dismisses that query until it changes. Plain Tab outside the list keeps native focus navigation. Native editing, IME composition, file selection, paste, and drops remain available.

A mention stores the selected tab's identity and document snapshot, not just its displayed title. Editing or removing its token updates the attachment; reopening the panel preserves exact references. Submission rechecks every selected document before sharing any, including private-window and range boundaries. Already shared tabs remain available for later mentions. Native editor updates publish only changed values so an open or dismissed list settles without repeated SwiftUI updates.

The four suggestions are present from the first frame and move with the panel. Each general or page suggestion has a symbol for what it works on (folder, history, news, and tabs; or page, table, web, and list); suggestions the model writes keep the earlier sparkle. Rows reveal in order with short staggered blur, opacity, and vertical movement; Reduce Motion omits movement and blur. Their shortcuts are ⌥⌘1 through ⌥⌘4, leaving Command-number for sidebar navigation. When the first task starts, the greeting rises, blurs, and fades toward the title bar, then the session replaces the composer while the permission and range menus move through a shared geometry transition to the row below the title. Reduce Motion replaces both with a short fade.

The draft owns one greeting request through the shared AI interface. It prefers the lightest known small model of the selected provider (nano, then mini, then Haiku or Luna); a configured Fast model can choose among those, and without one the Fast model or else the selected model writes the greeting. It sends only local date, time, and locale, records no content, and retains the immediate local greeting on failure. Changing models or reopening the same draft does not generate another greeting. Page-based suggested tasks have their separate existing cache and refresh rules.

Horizontal movement opens or closes conversation history only after inner horizontal content reaches its edge. Further finger movement in the same gesture may hand off to the panel; momentum alone and vertical gestures do not start the transition. Cancellation returns to the starting state, and both drawing and hit testing stay inside the column. Explicit New Agent Task closes history; Show Earlier Tasks opens it.

## Verification

Service and native hidden-window tests cover defaults, document identity, mention editing and dismissal, focus, reasoning changes, greeting requests, and history gestures. These tests do not establish installed-app pointer behavior, narrow-column layout, animation, or accessibility. The latest source changes still require the coordinated build, regression run, and actual-app review; earlier test results are not evidence for this revision.
