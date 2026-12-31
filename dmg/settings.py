format = "UDZO"
files = ["build/Glance.app"]
symlinks = {"Applications": "/Applications"}
background = "dmg/background.png"
window_rect = ((300, 300), (600, 398))
default_view = "icon-view"
icon_size = 112
text_size = 13
# The background file is parked out of view for people whose Finder shows hidden files.
icon_locations = {"Glance.app": (150, 180), "Applications": (450, 180), ".background.tiff": (150, 1200)}
