# The DMG's contents and Finder window for dmgbuild, which scripts/release_app.sh runs with `-D app=<Arch.app> -D background=<background.tiff>`.
# The window shows resources/dmg/background.svg (rendered by scripts/dmg_background.sh), an Arch window as a silhouette, with Arch and the Applications link in its page.
import os.path

app = defines["app"]  # noqa: F821 (dmgbuild provides `defines`)

format = "UDZO"
files = [app]
symlinks = {"Applications": "/Applications"}
# No hidden extension: dmgbuild hides one by writing Finder information on the bundle, which fails the app's strict signature check (`codesign --verify --strict`) in every copy, Sparkle's included.

background = defines["background"]  # noqa: F821
# The window's content is 640×400 points, the background's size; the title bar adds its own height.
window_rect = ((200, 120), (640, 428))
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False

icon_size = 104
text_size = 13
arrange_by = None
# The centers of the icons, in the page on either side of the arrow.
icon_locations = {
    os.path.basename(app): (288, 200),
    "Applications": (488, 200),
}
