# dmgbuild settings: the window you see when you open Chicken.dmg
app = defines.get("app", "build/Chicken.app")  # noqa: F821 (dmgbuild provides `defines`)
files = [app]
symlinks = {"Applications": "/Applications"}
volume_name = "Chicken"
format = "UDZO"
background = "dmg/background.png"
window_rect = ((200, 140), (640, 400))
icon_size = 128
text_size = 13
icon_locations = {"Chicken.app": (150, 190), "Applications": (490, 190)}
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
show_icon_preview = False
