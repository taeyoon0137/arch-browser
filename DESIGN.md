---
version: alpha
name: Arch
description: A sidebar-first macOS browser with a tinted window, a distinct page frame and compact native controls.
omitted:
  - section: colors
    reason: The window resolves system colors, materials and Space tints at runtime. The Colors section specifies the native roles and their compositing values.
---

# Arch

## Overview

The page is the main surface. The user should be able to identify the active Space and tab, switch pages, and work beside a page without losing the place they were reading. Keep frequent navigation compact in the leading sidebar. Give a sustained task its own trailing column. A temporary command or question belongs near the content it acts on.

The window has three visual levels. A tinted frame establishes place. Rows and fields become more distinct as the user interacts with them. The page keeps its own contents and colors. Repeated navigation should be easy to scan, with stable icon columns, text baselines and predictable targets. Reserve the strongest accent for the action or selection that needs it.

**Reference.** Measurements below come from the source of [v0.1.0-202612150607](https://github.com/taeyoon0137/arch-browser/releases/tag/v0.1.0-202612150607), [main at 043ab26c](https://github.com/taeyoon0137/arch-browser/tree/043ab26c502e7f7594af1d95b604ba8861f9a422/Packages/ARCH/Sources). They describe that release, without implying every detail was intentional or tested. Use the matching role as a starting point. The design guidance explains what to preserve when a new situation differs. A later request may deliberately change a role.

**Units.** All native dimensions are macOS points. In the [DESIGN.md format](https://github.com/google-labs-code/design.md/blob/main/docs/spec.md), dimension strings below use `px` as a serialization convention for one logical layout unit. Read `28px` as 28 points in SwiftUI or AppKit, independent of display scale. Never use a screenshot's raw pixel count for layout. Numeric weights map regular, medium, semibold and bold to 400, 500, 600 and 700. Use the system font API and native weights.

## Colors

The tint identifies a Space. The accent identifies an action. Changing one must not make an inactive tab look selected or make a destructive action look ordinary. Resolve primary, secondary and tertiary labels, accent, separator, focus and error colors in the containing appearance. Keep selected, focused, pressed, open and unavailable states distinct even when their colors coincide.

The following values are overlays on the local surface. Percentages are opacity. The resulting color depends on what is underneath.

| Role | Light | Dark |
| --- | --- | --- |
| Field and resting chip | black 5% | white 7% |
| Hovered row | black 4% | white 5% |
| Selected row | white 80% | white 13% |
| Button hover / on / pressed fills | primary 8% / 10% / 16% | same roles |
| Grouped content | system quaternary fill | system quaternary fill |
| User message / quoted evidence | primary 7% / 6% | same roles |
| Increased contrast edge | primary 50% | primary 50% |

**Window.** The automatic tint follows the system accent. Other Spaces can use system blue, purple, pink, orange, green, teal or gray. The top-leading to bottom-trailing wash uses 8% to 3% for subtle, 30% to 15% for medium, and 80% to 60% for strong. Keep the material visible. Check label contrast over both ends of the wash and over the selected fill. A popover with its own background resolves its own appearance.

**Private window.** The released palette uses dark material and a Display P3 base of (0.054, 0.060, 0.075). Field and box fills use white at 7%, button hover and on use white at 7.7%, and row hover and selection use Display P3 (0.98, 0.984, 1) at 15% and 20%. The label palette uses white at 80%, 50% and 30%. Preserve a recognizable private context alongside explicit labels. Color alone cannot communicate privacy, permission or failure.

Source roles live in `Controls/ArchControlColors.swift` and `Browsing/SpaceTheme.swift` under the reference above. Use the role in the target appearance. Do not sample a resolved pixel as a new brand color.

## Typography

Use the macOS system face and its script fallbacks. Keep titles restrained. A task title and its body can both be 13 pt, distinguished by weight. A tab label needs enough size to scan repeatedly. A keyboard hint can be smaller because the action is also named. Use monospaced digits where a changing count would move its neighbors. Keep code and addresses selectable when inspection or copying matters.

```yaml
typography:
  task-title: { fontFamily: system-ui, fontSize: 13px, fontWeight: 600 }
  body: { fontFamily: system-ui, fontSize: 13px, fontWeight: 400 }
  tab-label: { fontFamily: system-ui, fontSize: 14px, fontWeight: 400 }
  control: { fontFamily: system-ui, fontSize: 13px, fontWeight: 500 }
  small-control: { fontFamily: system-ui, fontSize: 12px, fontWeight: 500 }
  menu-label: { fontFamily: system-ui, fontSize: 12px, fontWeight: 400 }
  palette-query: { fontFamily: system-ui, fontSize: 22px, fontWeight: 400 }
```

Preserve text position and weight when a title becomes editable. Give meaningful text the available width first. Let explanations and errors wrap. A dense one-line menu or tab may truncate after secondary content yields space. Make the full distinguishing text available through the open menu, help or accessible name. Keep the action and any critical destination visible.

## Layout

Start with the content that must remain visible. Dock a persistent tool beside it, overlay a transient tool, and anchor a local control inside the owning pane. Keep the page's unaffected edges stationary during a resize. When a transient surface pushes content aside, move the content as a unit if reflow would lose the user's place.

```yaml
spacing:
  sidebar-inset: 6px
  sidebar-section: 8px
  sidebar-bottom: 10px
  page-margin: 8px
  row-leading: 10px
  row-trailing: 6px
  compact-row-trailing: 10px
  button-inset: 12px
  small-button-inset: 8px
  toolbar-icon-gap: 0px
  search-icon-gap: 8px
  panel-content: 14px
```

| Surface | Released geometry in points | Behavior under pressure |
| --- | --- | --- |
| Main / small window | Default content 1200 × 800 / 1185 × 832. Minimum 800 × 500 / 480 × 360. | Defaults apply without a saved or cascaded frame. Test the actual available pane, including split views. |
| Sidebar | 250 wide, adjustable from 240 to 400 | Its 6-point inset contributes to the 8-point gap beside the page. Only 2 more points are needed there. |
| Library in a docked sidebar | Sidebar width, 60 of the sidebar still visible, 8 either side of the divider | The page moves 76 points and keeps its width. The floating sidebar contains the library instead. |
| Reader or agent column | Default and minimum 340, maximum 640 | Width calculation reserves 320 for the page when possible. Constrain the displayed width without replacing a wider saved preference. |
| Page prompt | Preferred width 420, normally 12 clear on each side | Below 320 of card width, stack actions and reduce ornament. Cap height at pane height minus 16. Scroll the body while keeping identity and actions reachable. |
| Command palette | At most 600 wide, query 62 high, 12 before results | Keep the query and result text aligned. Results appear when there is something to act on. |

The frame, visible mark and hit region are separate. A compact icon can have a generous target. Extending a target must not move its label, change the height of a toolbar, create a new row or capture a neighboring button's click. Include horizontal and vertical edges in review. A transparent view above a control can still intercept input.

Layout references include `Browsing/BrowserWindowController.swift`, `BrowserWindowView.swift`, `SidebarView.swift`, `PageReaderPanel.swift`, `PromptLayout.swift` and `CommandPaletteView.swift`. These describe different surfaces, not a universal spacing grid.

## Elevation & Depth

Use proximity and alignment for ordinary groups. Reserve a distinct surface for independent input, selection or a decision. Avoid piling cards inside a panel just to separate paragraphs. Put scrolling content behind a clear boundary so it cannot show through fixed controls.

A surface that floats over the window uses regular glass where available and regular material as a fallback. A control that floats over the page casts the shared floating shadow, black at 15%, radius 9, offset 3 down. The shared soft shadow for a small control resting on a surface is black at 15%, radius 3, offset 1 down. Choose a surface that remains legible over both a bright page and moving dark content. Respect reduced transparency and increased contrast.

## Shapes

Keep related outlines concentric. The page and its clipping mask share a 9-point continuous corner at an 8-point outer margin. Use a continuous rounded rectangle for fields, rows and tiles. Give every button round ends, a capsule for words and a circle or near circle for a symbol alone, so that buttons and rows read apart. Buttons side by side share one height. A larger radius on a large search surface is a property of that surface.

```yaml
rounded:
  small-control: 6px
  control: 8px
  page: 9px
  row: 12px
  search: 13px
  find: 14px
  palette-query: 18px
```

## Motion & Micro-interaction

Motion should tell the user where something came from, what it belongs to and where to find it again. A panel entering from the trailing edge carries its contents with it. A control that changes location keeps its identity, using shared movement or coordinated exit and entry in the same direction. Never leave an interactive copy behind. Keep typing responsive during transitions.

An element leaves sight in only two ways: another element visibly covers it, or it moves out of its own area past a visible boundary. It never vanishes suddenly or gets cut at an invisible line such as an inner padding edge. Do not hide such a cut with blur, a gradient or opacity; move the clip to the visible boundary instead, as the sidebar's space pages do.

The sidebar's released spring uses response 0.35 seconds and damping fraction 0.88. A prompt enters from above with response 0.30 and damping 1. A spring response is not a fixed duration. A row that joins an agent's running turn, as a thought or a step, fades in as it rises 6 points over 0.2 seconds ease-out (`AgentItemMotion`); with Reduce Motion it only fades, over 0.15 seconds. In the sidebar's bottom bar the current Space's dot is 9 points and the others are 6; as a swipe moves between Spaces, one shrinks and loses its color as the other grows and takes its own, by the distance covered (`SidebarBottomBar`). The window's wash and everything else that takes the Space's tint move by the same distance (`WindowSpaceTheme`), and settle with the pages' spring. The following fixed timings belong to prompt dismissal and reduced-motion presentation in `Browsing/PromptMotion.swift`.

```yaml
motion:
  prompt-exit: { duration: 200ms, timingFunction: ease-in }
  prompt-reduced-enter: { duration: 150ms, timingFunction: ease-out }
  prompt-reduced-exit: { duration: 120ms, timingFunction: ease-in }
```

With Reduce Motion, preserve the same final state, focus and availability. Prefer a short dissolve or an immediate update over travel, scaling, shaking or staggered blur. Respect an inner scroller's direction and remaining travel before handing a gesture to its parent. Check reversal, interruption, reopening and the first input after the transition.

## Voice & Content Strategy

Use the user's language and the product's established nouns. A Persona identifies whose browsing context is in use. A Space groups work within it. If a choice covers one Space, show enough context to distinguish identically named Spaces. If it covers an entire Persona, do not imply it is limited to the current Space.

Name controls by outcome. Separate the scope of an action from its permission and from whether the choice persists. Use a short verb for an action and a selected value for a menu. An empty state should make the first action evident. During work, show what is happening and the available interruption. On failure, keep the draft and give the next useful action. Localize whole messages, including help and accessibility labels. Preserve proper names and user content.

## Components

Use the macOS control that expresses the action. A button performs one, a menu chooses one, a toggle holds a state, and a field accepts input. Start with the released component of that role. Extend shared behavior only if it belongs to the role across callers. A compound editor may need its own layout around the shared field treatment.

```yaml
components:
  button:
    typography: "{typography.control}"
    rounded: "{rounded.control}"
    height: 28px
  button-small:
    typography: "{typography.small-control}"
    rounded: "{rounded.small-control}"
    height: 22px
  toolbar-icon:
    width: 30px
    height: 28px
    rounded: "{rounded.control}"
  row-icon:
    size: 22px
    rounded: "{rounded.small-control}"
  search-field:
    height: 36px
    rounded: "{rounded.search}"
  menu-small:
    height: 22px
    typography: "{typography.menu-label}"
    rounded: "{rounded.small-control}"
```

| Role | Released sizing and state | Native reference |
| --- | --- | --- |
| Text action | Regular / small minimum height 28 / 22, horizontal inset 12 / 8. Quiet actions gain a fill on hover. A prominent action uses accent. Destructive actions carry explicit wording. | `ArchButtonStyle` |
| Toolbar / inline icon | 30 × 28 with a 15 medium symbol / 22 × 22 with an 11 semibold symbol. Adjacent toolbar icon frames touch because the marks already have room inside them. | `ArchIconButton` |
| Round action / chip | Round diameter 28 / 24 with an 11 bold mark. Chip height 26 / 20 with a 12 / 11 medium label. | `ArchButtonRole` |
| Menu | Small text label 22 high with an 8-point inset per side. Use matching label and menu sizes. Align an inline label by its text. Hover highlights the target and tracking keeps it highlighted until dismissal. | `ArchMenuLabel`, `ArchMenuIcon`, `archMenu` |
| Field | Small, regular, row and large minimum heights 22 / 28 / 28 / 36. Fonts 13 / 13 / 14 / 14, radii 6 / 8 / 8 / 13, horizontal insets 6 / 8 / 8 / 10. Multiline content may grow. | `archField`, `archFieldChrome` |
| Search | 14-point text, 11 semibold magnifier in an 18-point column, 8-point gap. | `ArchSearchField` |
| List row | Regular / compact / two-line minimum heights 36 / 32 / 40. Leading inset 10, trailing 6 / 10 / 10. Selected fill persists when another row is hovered. | `ArchRowButtonStyle`, `archRowFill` |

**Icons and marks.** Use SF Symbols for actions, matching the apparent size and weight of neighboring controls. A provider mark or favicon identifies an entity. Use a verified asset with its intended rendering. Do not draw a substitute or use an unrelated symbol as a brand mark. Give icon-only actions accessible names and help. Keep decorative images out of the focus order.

**Keyboard and pointer.** Selection identifies the current item. Focus identifies the recipient of the next key. Hover identifies the pointer target. Show each without moving content. A pressed element shrinks around its center and springs back on release, to 94% for a button, icon, chip or narrow tile and 98% for a row, card or wide tile, without moving its neighbors, and keeps its size with Reduce Motion (`archPressScale`). Shared buttons and fields in this release use a 2.5-point focus stroke at 75% opacity with 2 points of outward expansion under Full Keyboard Access. Leave room for the ring. Preserve native text composition, keyboard navigation, Escape, and focus return on dismissal. A disabled or hidden control must not consume another action's input.

## Do's and Don'ts

- To make a small button easier to click, check its edges and the boundary with the next button. Keep the toolbar's original baselines and occupied size.
- To add a choice to an existing row, use available width and keep related choices independently operable. Do not move the row or add a decorative icon to convey hierarchy.
- To show a menu inside a fixed header, keep it visible when the body scrolls. Being first in the scroll view does not give it that behavior.
- To assess a visual change, compare the same build context, content, appearance and width. Check narrow panes, long Korean and English strings, keyboard access and the affected accessibility settings. Check motion between endpoints. A screenshot cannot establish hit testing or focus behavior.
