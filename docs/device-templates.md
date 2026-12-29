# Device templates, browser styles, and frames

The device preview in the developer tools lays a tab's page out as a phone or tablet would show it (`DevToolsDock.swift`, `DeviceSimulation.swift`, `DevicePreview.swift`). Each device is described by a template that holds the values the device's own browser reports. A browser style describes the device's browser that the preview draws natively around the page. The device frame drawn over the device, if any, comes from a folder that the user fills.

## Template files

`Packages/ARCH/Sources/Browsing/Resources/DeviceTemplates.json` holds the templates that Arch ships. `DeviceTemplates` is the only code that reads template files. A later feature can read the user's own template files through the same loader and add or replace templates by `id`. That override is not built yet.

A template file is a JSON object:

| Key | Value |
| --- | --- |
| `format` | `1`. A file in another format holds no templates that this build reads. |
| `templates` | A list of templates. The device menu shows them in this order, phones first, then tablets. |

A template:

| Key | Value |
| --- | --- |
| `id` | Lowercase words joined by hyphens, such as `iphone-17`. Settings store it, and frame file names use it. |
| `name` | The name in the device menu, such as `iPhone 17`. |
| `kind` | `phone` or `tablet`, which picks the menu's section. |
| `pixelRatio` | `devicePixelRatio`. |
| `userAgent` | `navigator.userAgent`, also sent as the `User-Agent` header. |
| `platform` | `navigator.platform`, or absent to keep the engine's. |
| `maxTouchPoints` | `navigator.maxTouchPoints`. A value above 0 turns on touch, and the mouse then sends touch events. |
| `cornerRadius` | Optional. The screen's outer display corner radius in points (the screen's own points, not CSS pixels or frame-image pixels), read from the `displays` of the Simulator device type's `capabilities.plist`. On a foldable, the folded screen's right corners. The preview rounds the screen, the page and the pane's cutout around it at this radius, scaled with the preview, even without a device frame; an active frame's image gives the shape instead. Absent: the page frame's radius. |
| `leftCornerRadius` | Optional. The folded screen's left corners where they differ from `cornerRadius`, as on the Duo's asymmetric 8 and 59 points. In landscape the radii turn with the device: clockwise puts the portrait left corners on top, counterclockwise at the bottom. |
| `innerCornerRadius` | Optional. The unfolded screen's corners in points, in the unfolded mode and in both halves, from the same `displays`. The split gap between the halves keeps its own inner rounding. |
| `camera` | Optional. `x`, `y`, `width`, and `height` of the camera's cutout on the upright screen, on a foldable the folded one, in points. With `y` 0 it is a notch, otherwise a capsule. The preview draws it when no frame image does. The notches' sizes come from Xcode's device profiles and the others from the Simulator's own masked capture of the screen. Phones that share a screen shape share the values. A device without one, or a screen whose cutout was not measured, such as the unfolded iPhone Duo, omits it. |
| `statusMarks` | Optional. Where a phone's status row shows `time`, `signal`, `wifi`, and `battery` on the upright screen: each has its center's `x` and `y` in points and a `size`, the type size of the time and the Wi-Fi symbol, the diameter of one signal dot, and the battery's width with its cap. Measured from the Simulator's captures on iOS 27.0, on one phone of each screen shape: the phones that share a shape in the Simulator's device profiles share the values, which three such pairs confirmed to within 0.2 points. A phone without them takes iPhone 17's, from the nearer side of its screen. |
| `portrait` | The device held upright (below). |
| `landscape` | The device on its side (below), or absent until it was measured that way. Rotate Left and Rotate Right are unavailable without it. |
| `measured` | `source`, `runtime`, and `date` of the measurement. |

An orientation, in CSS pixels:

| Key | Value |
| --- | --- |
| `screen` | `width` and `height` of the screen, which a frame's clear screen is scaled to. The shipped values equal `reportedScreen`. |
| `reportedScreen` | `screen.width` and `screen.height` as the page reads them. |
| `viewport` | `x`, `y`, `width`, and `height` of the page's viewport on the screen. `width` and `height` are `innerWidth` and `innerHeight`. The browser's own bars take the rest of the screen. |
| `safeArea` | `top`, `right`, `bottom`, and `left` of `env(safe-area-inset-*)` in a page without `viewport-fit=cover`. |
| `coverSafeArea` | The same in a page whose viewport meta tag has `viewport-fit=cover`. |

Chromium's `Emulation.setSafeAreaInsetsOverride` sets `env()` whatever the page's viewport meta tag says. The Chromium adapter therefore reads the tag as each document finishes loading, and again when the page's report shows that the tag changed, and sends `coverSafeArea` or `safeArea` to match. Until a cover page has loaded, it reads `safeArea`.

## How the shipped values were measured

The values come from the iOS Simulator's own browser (Xcode 27.2, build 27B52) on December 16, 2026. Each model was measured on the newest installed runtime that offers it: iOS 27.1 for iPhone Duo, iOS 27.0 for most models, and iOS 18.5 for the models that iOS 27.0 no longer offers. Each model ran on a simulator made for the measurement and deleted afterwards. `xcrun simctl openurl` opened a page from a local server without `viewport-fit=cover`; tablets then opened the same page with `viewport-fit=cover` in the same tab, since a second tab adds a tab bar there, and phones in a second `openurl`. The page reported the values above to the server, and the safe area was read from the computed padding of an element styled with `env(safe-area-inset-*)`. Four fixed 20-pixel markers, 20 CSS pixels inside the viewport's corners, located the viewport on the simulator's screenshot, at the screenshot's pixels per CSS pixel of `screen.width`. Upright, with and without `viewport-fit=cover`, every iPad on iOS 27.0 reported a 20-pixel bottom safe area; on iOS 18.5, the 11-inch and 12.9-inch iPad Pro models reported 25 pixels and the others none. iPads other than the iPad mini models reported a desktop user agent with `MacIntel`.

Every iPhone reported a zero safe area upright, with and without `viewport-fit=cover`, as the page loaded. In those screenshots the viewport lay between the status bar and the browser's toolbar. Landscape values are not measured yet: `simctl` has no command to rotate a device, and rotation needs the simulator panel's access, which was not granted during the measurement. Until then, templates have no `landscape`, except iPhone Duo, whose rotated sizes are partly measured in a later Simulator run and otherwise come from WebKit's published values (see iPhone Duo modes).

## Browser styles

`Packages/ARCH/Sources/Browsing/Resources/DeviceBrowserStyles.json` holds the styles that Arch ships. `DeviceBrowserStyles` is the only code that reads style files, so a later feature can read the user's own files through the same loader and add a style by `id`. The preview's settings offer each style by `name`; Arch ships one, iOS 27.

A style file is a JSON object with `format` `1` and `styles`, a list of styles. A style:

| Key | Value |
| --- | --- |
| `id`, `name` | Settings store `id`; the style menu shows `name`, such as `iOS 27`. |
| `measured` | `source`, `runtime`, and `date` of the measurement. |
| `runtimes` | The starts of the template `measured.runtime` values whose devices run this browser, such as `iOS 27`. A device measured on another version shows no bars of this style, only its template's viewport. |
| `glass` | `light` and `dark`, each `base` and `slope`: the Simulator's glass over a backdrop color is `base + slope × channel` for each 0–255 channel. A record of the measurement: the bars themselves are the system's glass. |
| `families` | The arrangements of bars, each for devices named in `templates` by `id`, or else for a template `kind` in `kinds`. The first match serves a device. |

A family has `statusBar` (`row` across the top, whose height is the template's upright `viewport.y`; `tablet`, 32 points, where an iPad also shows AM or PM, the date and the app's name; or `column`, where an item of kind `status` shows the time, battery, Wi-Fi and signal, or on the unfolded iPhone Duo's screen `clock` and `wifi`), `tintsBar` (the bars sit on a band in the page's top color), `layouts`, and `webView`. A layout has an `id` (`compact`, `bottom`, or `top`, which the address bar menu shows as Compact, Bottom, and Top) and `states`, `expanded` and optionally `collapsed`, or `sameAs` another layout's `id`. A state has:

| Key | Value |
| --- | --- |
| `viewport` | Edge lengths in points from the screen's edges (`top`, `right`, `bottom`, `left`). `topBelowStatusBar` counts `top` from the status bar's bottom edge. |
| `safeArea`, `coverSafeArea` | `env(safe-area-inset-*)` without and with `viewport-fit=cover`, absent edges being 0. `topIsStatusBar` makes `top` the status bar's height. |
| `items` | The bars' parts, each a `kind` and a `frame`. |

An item's `frame` takes any two of `left`, `right`, and `width`, or `centerX` (an offset from the screen's center) with `width`, and any two of `top`, `bottom`, and `height`, in points; `topBelowStatusBar` counts `top` from the status bar. Kinds: `button` (a glass circle with `symbol`, an SF Symbol), `stack` (a glass capsule of `symbols` stacked), `address` (the glass address capsule: the page menu, the page's host, and reload), `host` (the host alone at 12 points, the capsule growing with it, which a click expands), `panel` (a glass card with `cornerRadius`), `field` (the address field in a panel), `toolbar` (`symbols` spread from `symbolInsets`, the centers of the first and last in points from the toolbar's edges, on glass unless `glass` is false), `bar` (a band in the page's top color), and `status`. `action` (`back` or `forward`), or `actions` in a toolbar's symbol order, dims a symbol while the tab cannot go there. `webView` has `viewport` and `coverViewport`, for pages without and with `viewport-fit=cover`, and `safeArea` and `coverSafeArea`, and optionally `items` for the system's status where the family's `statusBar` row or `status` item doesn't show it. Measured with a `WKWebView` filling an app's screen: the page ends at its viewport but its scrolled content goes on under the status bar, a bar fixed at the page's edge doesn't reach past the viewport, and the area beside the page keeps the page's background. The unfolded iPhone Duo's status is in the row at the top right when upright and in the side area on the right when turned either way.

Outside the live host, which is the viewport and the extension beneath the browser's bars or a web view's status bar, the preview fills the screen. In a Browser layout with bar items it takes the page's own background there, the body's color over the root's, so a folded iPhone Duo's column keeps one color while the page scrolls. A bar that the page keeps at that side, such as its own sidebar, gives the column its color instead, for the screen's full height. A bar that the page keeps fixed or sticky at its top or bottom edge fills the live host from there to the screen's edge, over the content behind it. The rule is WebKit's (`LocalFrameView::fixedContainerEdges`): the bar spans at least 90% of the edge, the backgrounds of that width in it, over one another, give the color, an alpha of at least 0.75 counts as opaque, and a bar that blurs what lies behind it takes the page's background. An edge keeps its last bar's color after the bar has scrolled away from it, until the bar is hidden or removed, and under a layer that covers the whole viewport, such as a dialog's dimming (`Page::updateFixedContainerEdges`). WebKit samples the pixels of a bar painted any other way, which a page's script cannot: a gradient gives its stop nearest the edge, and a bar painted by an image or by narrower parts keeps the color it had or fills nothing. Without a bar the live page itself shows there, its background at the top of the page and its content after a scroll, and the marks above take their contrast from whichever it is. The page's script cannot look above the viewport, so the content behind the status row counts with the color it had at the viewport's top when the scroll passed it. Around a web view the screen takes the page's background, and a fixed bar stops at the viewport, so the marks above take their contrast from the background then. In a layout without bars the screen above the viewport takes the color the page shows along its top edge and the screen below it the color along its bottom edge: the background of the element at the edge or of the first element it nests in that paints one, then the root's and the body's, then the canvas as Chromium paints it, `rgb(18, 18, 18)` in the dark color scheme and white otherwise (`ChromiumDevicePageScript`). The status bar's marks take black over a color whose encoded red, green, and blue, weighed for brightness, come to more than 0.4 of white, and white otherwise: over 20 colors in the device's browser on iPhone Duo (iOS 27.1), they were white up to 0.39 and black from 0.41. The symbols on the glass are black in the light appearance and white in the dark one, over every color, and so are the marks on a band (`tintsBar`), an iPad's and the unfolded iPhone Duo's in a Browser layout. The marks show this Mac's status (`MacStatus`): its time in its 12- or 24-hour cycle, its battery's level, green with a bolt on the adapter and red from 20% down, and its Wi-Fi signal, faint without a connection. A Mac without a battery shows a full one, a wired connection shows full Wi-Fi bars, and the cellular signal stays the four faint dots of a phone without service. A row 20 points high, an iPhone SE's, shows the carrier instead of the dots, Wi-Fi beside it, the time in the middle and the battery. Screenshot Mode shows 9:41, a full battery and full signals instead. Their shapes and colors follow the Simulator's own status bar in each of those states (`DeviceStatusMarks.swift`). Without a frame image the preview draws the template's `camera` in black over the screen. While the device has a `collapsed` state, the user's scroll down, a scroll within 600 milliseconds of a wheel, touch, pointer, or key event, shrinks the bars, the user's scroll up expands them, and the top of the page expands them whoever scrolled; a script's scroll leaves them. Each state's viewport goes to the engine, so the page resizes as in the device's browser.

### How the iOS 27 style was measured

The values come from the iOS Simulator (Xcode 27.2, build 27B52) on December 17, 2026: iPhone 17 and iPhone 18 Pro on iOS 27.0, which gave the same values and pixels, iPad Pro 11-inch (M5) on iOS 27.0, and iPhone Duo folded on iOS 27.1. A page from a local server reported its values, and screenshots gave the bars' geometry at the screenshot's pixels per point. The address bar's place is the `PreferredCapsuleLayoutStyle` key in the browser's preferences (0 or none Compact, 1 Bottom, 2 Top), named in the runtime's browser settings bundle (`TabBar.strings`) and confirmed by screenshots after the browser restarted. On the iPad, that key changed nothing.

In points on iPhone 17, upright:

| Layout, state | Viewport (top–bottom) | `innerHeight` | `100vh` / `svh` / `lvh` / `dvh` | Safe area |
| --- | --- | --- | --- | --- |
| Compact, expanded | 62–776 | 714 | 754 / 714 / 754 / 714 | 0 |
| Compact, shrunk | 62–816 | 754 | 754 / 714 / 754 / 754 | 0 |
| Bottom, expanded | 62–716 | 654 | 754 / 654 / 754 / 654 | 0 |
| Bottom, shrunk | 62–816 | 754 | 754 / 654 / 754 / 754 | 0 |
| Top, expanded | 122–782 | 660 | 812 / 660 / 812 / 660 (`lvh` 874 with cover) | 0 |
| Top, shrunk | 106–874 | 768 | 812 / 660 / 812 / 768 (`lvh` 874 with cover) | bottom 34 |
| Web view | 62–874 | 812 | 874 / 874 / 874 / 812 | 0 |
| Web view, cover | 0–874 | 874 | 874 for all | top 62, bottom 34 |

`outerHeight` was 874 in the browser. `window.scrollTo` never shrank the bars; the simulator tool's swipe on iPhone 17 did, and a swipe back to the top expanded them. A `theme-color` meta tag never showed: the screen above the viewport and the screen around the bars took the page's edge colors. The glass read `#85a3ff` over `#2040d0`, `#6ae288` over `#20a040`, and `#fdfdfd` over white in the light appearance, and `#202020` over black and `#bababa` over white in the dark one, which `glass` approximates. iPhone Duo folded keeps an 84-point column at the right for the time, Wi-Fi, back, bookmarks, new tab, and tabs, with the viewport 0–580 in Compact and Bottom and 88–678, with a 34-point bottom safe area, in Top. The iPad showed its toolbar row 32–75.5 on a band tinted from the page's color, which the style draws in the page's color itself. On the iPad Pro 11-inch (M5) in iOS 27.0, in the dark appearance, the 834 × 1210 screen gave a viewport at y 86 with height 1124 with the bars expanded and at y 57 with height 1153 once the swipe shrank them, and scrolling back reversed it. On iPhone 17 and the iPad, scrolled content showed through the bars.

Chromium on macOS has no browser controls: `RenderWidgetHostImpl` takes their heights from `RenderViewHostDelegateView::GetTopControlsHeight`, which only the Android, iOS, and Aura views implement, so with `arch-8078-25` and earlier `100vh`, `svh`, `lvh`, and `dvh` all read as the viewport in the preview, and `100vh`, `lvh`, and `outerHeight` did not match the device's browser. `arch-8078-27` carries the engine's measured CSS heights (`docs/plan.md`). In a Browser layout with bar items, the page's logical size is unchanged: the viewport, `vh`, `vw`, and `visualViewport` stay the measured values. The live Chromium host extends vertically beneath the system glass (`DeviceScreen.liveDisplay`), by `paintInsetTop` and `paintInsetBottom` in CSS pixels (`DeviceLayout.paintInsets`), so scrolled content shows through the bars as in the Simulator. The engine maps input through the inverse of that extension, and the page gets no JavaScript overrides for it. The page's background or side bar color fills the screen outside the host, a bar fixed at the page's top or bottom fills the host from the viewport to the screen's edge, and these colors set the status bar's ink. The glass is the system's Liquid Glass on macOS 26 and later (`.glassEffect(.regular, in:)`) and the system material before; a tablet's or an unfolded device's band is a system material with glass controls over it. No pixel identity is claimed. A web view's host reaches under its status bar the same way. Styleless iOS 18.5 is unchanged. The engine commit `ae04a38dc` (`arch_device_underlay.patch`, and a revision of `arch_device_viewport.patch`), task VI.3, is released in `arch-8078-28`; the checks below that name `arch-8078-27` ran on that earlier release or in the Simulator (see `docs/plan.md`).

### Viewport measurements and coverage

In the iOS 27.0 iPad Pro 11-inch (M5) Simulator, on an 834 px wide screen, `100svh` was 1124 px, and `100vh` and `100lvh` were 1153 px. `100dvh`, `innerHeight`, and `visualViewport.height` went 1124 px, then 1153 px as the bars shrank on scrolling, then 1124 px on returning to the top. Arch reproduced these same values in its iPad Pro 11 M5 preview, so both the Simulator and Arch gave them.

Arch checked this in an isolated Chromium preview: the 57 iOS 27 templates, 116 samples of the 24 CSS viewport units (`v`, `sv`, `lv`, and `dv`, each with `w`, `h`, `i`, `b`, `min`, and `max`), live color changes at a fixed scroll, four input targets, and two tabs. It did not check every device in the Simulator, and it makes no claim of pixel identity.

Observed in the Simulator and not drawn by Arch: the unfolded iPhone Duo screen's extra tab strip with more than one tab (see iPhone Duo modes below). Each Arch tab holds its own device preview independently, and each page pane shows its own tab's preview, so Arch draws no such strip. Not measured: every other device on its side, and the shrunk bars on devices other than the iPhone 17, the iPad Pro 11-inch (M5), and the iPhone Duo; and any device the installed iOS 27 runtimes do not offer, whose template keeps its own measurement and shows no bars.

## iPhone Duo modes

iPhone Duo has optional modes besides the folded screen that its template measured. A template lists them in `modes`; a template without `modes` has the single screen described above.

| Mode | Orientations | Frame ID |
|---|---|---|
| Folded (outer screen) | portrait and landscape | `iphone-duo` |
| Unfolded (inner screen) | portrait and landscape | `iphone-duo-unfolded` |
| Left Half, Right Half (the unfolded screen split in two) | landscape only | `iphone-duo-unfolded` |

A mode has its own frame ID, which names its frame files in place of the template's `id` (see Device frames). The folded mode keeps `iphone-duo-portrait.png` and `iphone-duo-landscape.png`. Unfolded and either half use `iphone-duo-unfolded-portrait.png` or `iphone-duo-unfolded-landscape.png`.

A split mode draws the physical unfolded screen in landscape, 951 × 669, and gives the page one half. In the JSON file, each split entry in `modes` has an `app` rectangle with `x`, `y`, `width`, and `height` in device coordinates, that is, on the 951 × 669 screen. Swift's `settings.appRect` is computed from that property and is the page's half. The other half is an empty, flat panel in the dark-mode system window background color in both appearances, with no label, icon, or Space tint, and it is not a second running app. Rotate Left and Rotate Right do nothing in a split. In Folded and Unfolded, each rotates its own way, and choosing the active one again returns to portrait. In browser mode the controls sit at the outer edge of each half, away from the hinge, so the left half's layout is the right half's with only the positions reflected, following [Apple's iPhone Duo guidance](https://developer.apple.com/videos/play/tech-talks/111466/?time=336). Both engines offer the modes, but only Chromium simulates the actual screen. In WebKit a mode changes the page's width and user agent only, with no device surround.

Two sets of viewport sizes apply. The first table holds [WebKit's published values](https://webkit.org/blog/18486/webkit-features-for-safari-27-1/) for the browser, as a published reference (in CSS pixels, width × small height, large height). They are a published reference, separate from the Simulator measurements below, which differ from them where noted:

| Screen | Width × small height, large height |
|---|---|
| Folded (outer), upright | 382 × 580, 618 |
| Folded (outer), rotated | 594 × 368, 406 |
| Unfolded (inner), upright | 669 × 867, 902 |
| Unfolded (inner), rotated | 951 × 585, 620 |
| Either half of the unfolded split | 385 × 571, 609 |

The native bounds, the screen size and each half's `appRect`, come from a different source, [iPhone Duo Best Practices](https://iphoneduobestpractices.com/layouts/split-view) ([safe areas](https://iphoneduobestpractices.com/device/safe-areas)). The two sets of values describe different things, so each is used only for its own purpose.

Measured values the preview now uses. These come from a new iOS 27.1 (24A94425) iPhone Duo simulator, with real swipes on a tall numeric page and the dark appearance, not from the published table. They cover only the cases below and the single-tab measurements after them, not other devices. The iPad's measurements are in the paragraph above the table.

| Case | Bars | Top viewport | Bottom viewport |
|---|---|---|---|
| Folded, upright | expanded | 382 × 590 | 382 × 580 |
| Folded, upright | shrunk | 382 × 608, `lvh` 678 | 382 × 598 |
| Unfolded landscape split, either side | expanded | 385 × 581 | left and right 385 × 571 |
| Unfolded landscape split, either side | shrunk | 385 × 599, `lvh` 669 | left and right 385 × 589 |

Scrolling toward the top of the page expands the bars again. The side controls stay in place, and the time and Wi-Fi sit on the right only in a split. In the phone layout (not the tablet layout or the full unfolded screen) in dark mode, the address is white, the host collapses, and the glass icons are white, with the status ink in a contrasting color over the page's background. The family's `fixedItemsByKey` holds the persistent browser items by `barsKey` in both states, in browser mode only.

Further Simulator measurements of the same build (iOS 27.1, 24A94425, dark, single browser tab, real swipes), in CSS pixels, expanded → shrunk. The inner screen's values exclude an extra tab strip. They are native references:

| Case | Viewport |
| --- | --- |
| Unfolded (inner), upright | 669 × 871 → 900 |
| Unfolded (inner), rotated | 951 × 589 → 618 |
| Folded (outer), rotated clockwise, top address bar | 594 × 378 → 396, `lvh` 466 |
| Folded (outer), rotated clockwise, bottom address bar | 594 × 368 → 386, `lvh` 386 |

On the unfolded screen the upper band is 80 → 51 points and the safe area is 2 → 31 at the top and 34 at the bottom. The time and Wi-Fi sit on the right only while the bars are expanded. Back and bookmarks sit to the left of the address and the plus and tabs buttons to its right. When the bars shrink, the address collapses to a centered host. On the folded screen rotated clockwise, the controls sit on the right, there is no clock, and the address is centered across the screen. Rotated counterclockwise, the iOS 27.1 Simulator put the outer controls on the left. With two tabs open, the inner screen showed an extra 46-point tab strip, observed only. Arch rotates folded and unfolded both ways, with the folded controls on the left when rotated counterclockwise and on the right when rotated clockwise, and draws no tab strip: each Arch tab simulates its device independently.

Arch checked these cases in the new preview with Chromium `arch-8078-27`, in an isolated dark window, with real scrolling on a local color-band page: the unfolded screen upright and rotated, and the folded screen rotated clockwise with the address bar on top and at the bottom. The page's viewport sizes and `svh`, `lvh`, and `dvh` matched the Simulator values above in both scroll directions. This is not a claim of pixel-exact drawing or of the screen size JavaScript reports.

Rotated outer-screen rows other than the two above and every other mode not listed here keep the published reference values; the bars Arch draws in them are approximate and reuse the existing bar graphics and geometry.

## Device frames

Arch ships no device frames. Apple's product bezels are under the App Store Marketing Artwork License Agreement, which permits their use only to market the licensee's apps on the App Store, while the licensee is a member of the Apple Developer Program. The license is not transferable, and the marketing guidelines forbid modifying the images. This repository is public, so it cannot redistribute them.

Device Preview reads the user's PNGs from `~/Library/Application Support/Arch/Device Frames`, outside the app bundle. While frames are on and any are missing, turning the preview on asks about all of them on the shared page card (`DeviceFrameQuestion`), which leaves the page and the preview working. View License opens [Apple's artwork license](https://developer.apple.com/app-store/marketing/guidelines/#download-agreement) in a new tab and the card asks again on return. Go Without turns frames off. Agree and Download records acceptance of that license; opening or leaving the card does not. Either answer holds across launches. Preview Settings ▸ Device Frame then has Show Device Frame, Download Missing Frames…, Download It Yourself, which opens [Product Bezels](https://developer.apple.com/design/resources/#product-bezels), and Show Frames Folder.

Agree and Download starts one task in the window's Persona and Space, under the usual agent permissions, with no page attached (`BrowserWindowModel.startAgentTask`). If no model can run it, the task opens in the composer. The task asks the agent to download each Photoshop and PNG disk image once, copy unmodified PNGs without replacing existing files, and report what is still missing and any different license terms.

The task gives a rule for the file names rather than a list, so it stays a short message: the device's name in lowercase with hyphens, then `-portrait.png`. Every template's `id` follows this rule, and a new one must too. The iPhone Duo's four files are named in full, with Outer Closed for the folded screen. An open preview watches the folder for new frames.

Name each file after a template's `id`, or after a mode's frame ID when the mode has one:

- `<id>-portrait.png` for the device upright, such as `iphone-17-portrait.png`
- `<id>-landscape.png` for the device on its side

The screen inside the frame must be transparent. Arch finds the screen from the image's center, along lines at 30, 50, and 70 percent across, as far as the first fully opaque pixel, so a camera housing over the screen does not shorten it and the screen reaches under the bezel's soft inner edge. Arch scales the image so that the screen's width matches the template's `screen.width`, and it never rotates or crops the image. The image is drawn over the device, so its own screen gives the device its shape. The image's transparent part around the device, found as the transparent pixels connected to the image's border, takes the pane's surface, so the screen's square corners do not show past a thin bezel's rounded ones, and the pane around the device takes a faint shade. An image whose center is not transparent is ignored. Without an image for the chosen device and orientation, the screen shows without a frame.

## What each engine gives the page

In Chromium with `arch-8078-27`, the iPhone 17 portrait preview matched the table across all three address bar layouts and both Web View states. The page reported a 402 by 874 screen, a pixel ratio of 3 and five touch points. Turning off the preview restored the desktop values. Collapsing bars were also checked in the app with a scroll harness in Chromium with `arch-8078-27`, in dark mode, on the iPhone 17, the iPhone Duo folded and on both halves, and the iPad. On the Duo's left half the top address bar heights and viewport units matched on a live page and on a local measurement page, and the bottom address bar heights matched on the measurement page (571 to 589 and back), after scrolling down, scrolling partway up and returning to the top. The iPhone Duo folded upright, folded rotated clockwise, unfolded upright and rotated, and unfolded split values were measured in a Simulator; the unfolded upright and rotated and folded rotated clockwise values were then also checked in the app (see iPhone Duo modes). In Chromium, iPhone Duo can be shown Folded, Unfolded, Left Half, or Right Half (see iPhone Duo modes), and rotated left or right only when Folded or Unfolded. No other template provides rotation. In an isolated Chromium `arch-8078-27` window, 13 iPhone Duo states were each captured three times (at the start, scrolled down, and back): both rotations, including the folded screen with the bars on top and at the bottom, the unfolded screen both ways, and both split halves. Tab A (folded, rotated counterclockwise) kept a scroll of 380 and tab B (unfolded, upright) kept 0, and closing a tab in the background cleared its emulation.

With the WebKit engine the page gets the template's width (402 for iPhone 17) and the mobile user agent only, and the desktop returns when the preview ends. Height, pixel ratio, touch, and safe area stay the Mac's, so the page's height and pixel ratio depend on the Mac's view and zoom, not on the phone, and the preview there is not the whole device.

## Form controls in WebKit tabs

The sheet is conditional. `WebKitUserContentController` adds `iPhoneFormControls.css` after the app's own user style sheets, at the user level through `_WKUserStyleSheet` (behind the flag `webkit.userStyleSheets`), only while every web view that shares the controller simulates an iPhone (a device whose user agent names one), and the app has not opted out. A popup shares its opener's controller, so one web view that does not simulate an iPhone keeps the sheet off for all of them. The app opts out by explicitly setting an empty list of user style sheets (the compatibility opt-out), which also keeps the device's sheet off. The sheet goes away as soon as these conditions stop holding or the flag turns off; WebKit restyles the page as a sheet comes and goes, so the page is not reloaded. Author styles still win over it, except for a meter's bar and value (below). Colors and images that differ between the light and the dark appearance use `light-dark()`, which follows the color scheme each element uses, so a page that supports only the light scheme keeps light controls and icons in a dark system.

The sheet makes the controls look as the iOS 27.0 Simulator's browser draws them on iPhone 17 (December 17, 2026), since the preview shows how a page looks on the device. It starts from the values that browser computed for 68 properties of 41 controls and states (text-like fields, search, date and time fields, color, range, checkbox, radio, file, buttons, select, textarea, progress, and meter, with their disabled, read-only, checked, and placeholder states), with sizes that follow the font in `em`. The device's browser draws most controls natively whatever their computed values say, so the sheet then draws what it draws, from the shapes, glyph paths, and colors in WebKit's `RenderThemeCocoa.mm` and `RenderThemeIOS.mm` (commit `9c44d56d137e`, whose BSD notice the sheet carries), and computed values differ from the device's where it does: `appearance: none`, since WebKit on the Mac adjusts a control from its own theme while its appearance is `auto`; fields with a half-pixel edge at 5-pixel corners; the search field's capsule and magnifier glyph, 1em square with 0.36em after it, and its clear button only while it has the focus; no number spinner; checkboxes as a 1.5-pixel ring at 5.5-pixel continuous corners, or the accent with WebKit's checkmark glyph, 0.581875 of the box wide and 0.24375 of it from the top, and, disabled and checked, the accent at half strength over the canvas with the check at half strength over that; radio buttons as a ring or the accent with a dot 7/20 in from each side; the slider's 4-pixel track, inset a pixel at each end, its accent up to a 24 by 16 white capsule thumb with a 2-pixel shadow at 24 percent, and the lighter colors that the device fades by its 40 percent opacity while disabled; the color well's hue ring with WebKit's five display-p3 stops, 3 pixels wide; progress as an 8-pixel capsule and meter as a 14-pixel one, a pixel in from each edge, a meter's value ending in the track's round cap; the select's capsule with WebKit's up and down chevron, 0.55em wide; buttons as capsules also in dark, where the device computes square corners; and text with grayscale antialiasing (`-webkit-font-smoothing: antialiased`), as the device draws it. A meter's bar and value take `!important`: WebKit gives them styles that a user sheet's normal declarations do not override, though a page's do, so a page's own normal styles for them do not show in the preview. The checkbox's continuous corners are an approximation (`squircle` corners with Apple's published constants), since WebKit draws them with Core Graphics, which CSS cannot reach.

Compared with the device's browser in an offscreen WebKit view 402 points wide with the iPhone user agent and the sheet, snapshotted at 3 pixels per CSS pixel (`WKSnapshotConfiguration.snapshotWidth`, so the engine draws at the device's scale rather than resampling), counting pixels whose channels differ by more than 16, in the light and the dark scheme: text-like fields, textareas, and buttons other than submit match except a few edge pixels (0 to 71); the search field 18 to 24, select 11 to 96, checkboxes 0 to 84, radio buttons 0 to 96, the slider 42 to 162, progress 62, meter 107 to 116, the color well 199 to 210, and submit 130, at the edges of their shapes, where Core Graphics and WebKit's CSS painting antialias differently. These do not meet the target of differences only at text edges. What the sheet cannot reach: the text that WebKit on the Mac writes into date and time fields (the device writes "2026. 12. 17." and "오전 9:41"; the Mac writes its own separators, a two-digit hour, and, for month and week, which it does not support, "2026-12" and "2026-W51"), and its date for an empty field; the file input's button and label text, which WebKit localizes from the app; a multiple select, which the device shows as a capsule with the selected option and an ellipsis and WebKit on the Mac as a list box whose options CSS does not hide; and the pickers that the device opens over the page for dates, times, colors, files, and selects, which are the system's screens, not the page's. WebKit on the Mac also paints a dark page's canvas `rgb(30, 30, 30)` where the device paints black; the sheet styles controls only.
