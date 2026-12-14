# Layout of the AnyProof disk image, read by dmgbuild from scripts/make_dmg.sh.
format = "UDZO"
files = [defines.get("app")]  # noqa: F821
symlinks = {"Applications": "/Applications"}
icon = "Resources/AppIcon.icns"
background = defines.get("background")  # noqa: F821
window_rect = ((200, 200), (660, 400))
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
icon_size = 128
text_size = 13
icon_locations = {"AnyProof.app": (165, 190), "Applications": (495, 190)}
