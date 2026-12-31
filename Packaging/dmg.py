"""Run at the repository root using dmgbuild -s Packaging/dmg.py -D app=/path/to/RouteHub.app RouteHub output.dmg."""

from pathlib import Path

app = Path(defines["app"]).resolve()
if app.name != "RouteHub.app" or not (app / "Contents/MacOS/RouteHub").is_file():
    raise ValueError("Supply the exported RouteHub.app with -D app=/path/to/RouteHub.app")

files = [str(app)]
symlinks = {"Applications": "/Applications"}
background = str(Path("Packaging/background.png").resolve())
format = "UDZO"
window_rect = ((160, 120), (640, 400))
icon_locations = {
    "RouteHub.app": (165, 225),
    "Applications": (475, 225),
    # Finder can display hidden files. Keep the artwork outside the opening window.
    ".background.png": (820, 225),
}
icon_size = 88
text_size = 14
show_toolbar = False
show_status_bar = False
show_pathbar = False
show_sidebar = False
