# Layout of the disk image's window, for dmgbuild: the app on the left, Applications on the right, an arrow between.
#   dmgbuild -s scripts/dmg/settings.py -D app=<Rinsed.app> "Rinsed PDF Redactor" <out.dmg>
import os
app = defines["app"]
files = [app]
symlinks = {"Applications": "/Applications"}
format = "UDZO"
filesystem = "HFS+"
background = os.path.join(os.path.dirname(os.path.abspath(defines["settings"])), "background.tiff")
window_rect = ((200, 160), (660, 400))
default_view = "icon-view"
show_status_bar = False; show_tab_view = False; show_toolbar = False; show_pathbar = False; show_sidebar = False
icon_size = 112
text_size = 13
arrange_by = None
icon_locations = {os.path.basename(app): (180, 170), "Applications": (480, 170)}
