from pathlib import Path
import subprocess
import sys

from dmgbuild import build_dmg
from ds_store import DSStore
from mac_alias import Bookmark


VOLUME_ICON = Path(__file__).resolve().parents[1] / "Resources" / "Installer" / "VolumeIcon.icns"


def package(app, background, output):
    mount = None

    def remember_mount(path, _settings):
        nonlocal mount
        mount = Path(path)

    def update_background_bookmark(event):
        if event["type"] != "operation::finished" or event.get("operation") != "dsstore::create":
            return
        # Finder on macOS 26 could not resolve the bookmark emitted by dmgbuild 1.6.5.
        # Ask Foundation for a bookmark on the mounted image before it is compressed.
        with DSStore.open(str(mount / ".DS_Store"), "r+") as store:
            image = mount / ".background.tiff"
            data = subprocess.check_output(
                ["swift", "-module-cache-path", ".build/module-cache", "-", str(image)],
                input=b"""import Foundation
let image = URL(fileURLWithPath: CommandLine.arguments[1])
let bookmark = try image.bookmarkData(options: [.minimalBookmark])
try FileHandle.standardOutput.write(contentsOf: bookmark)
""",
            )
            store["."]["pBBk"] = Bookmark.from_bytes(data)

    build_dmg(
        output,
        "Slimmer",
        settings={
            "files": [str(app)],
            "symlinks": {"Applications": "/Applications"},
            "filesystem": "APFS",
            "background": str(background),
            "icon": str(VOLUME_ICON),
            "window_rect": ((160, 160), (640, 400)),
            "default_view": "icon-view",
            "show_toolbar": False,
            "show_sidebar": False,
            "show_status_bar": False,
            "show_pathbar": False,
            "icon_size": 120,
            "text_size": 14,
            # Finder positions icons relative to the content under its 32 pt title bar.
            "icon_locations": {app.name: (170, 138), "Applications": (470, 138)},
            "create_hook": remember_mount,
        },
        callback=update_background_bookmark,
    )


if __name__ == "__main__":
    app, background, output = sys.argv[1:]
    package(Path(app), Path(background), output)
