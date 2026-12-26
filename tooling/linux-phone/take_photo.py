"""Use the user's Prism Camera shutter and keep only the image chosen for this draft."""
from pathlib import Path
import shutil
import sys
import tempfile

import gi

gi.require_version("Gtk", "4.0")
from gi.repository import Gtk

sys.path.insert(0, "/usr/lib/prism-camera")
from prism import Camera


class AttachmentCamera(Camera):
    def __init__(self, app, directory, destination):
        self.destination = destination
        super().__init__(app, demo=False, folder=directory)
        self.mode.set_visible(False)
        self.album.set_visible(False)
        self.window.set_title("DSH Go · 拍照")

    def done(self, result):
        super().done(result)
        if not self.closed and self.last and self.last.suffix == ".jpg":
            shutil.copyfile(self.last, self.destination)
            self.window.close()


def main():
    destination = Path(sys.argv[1])
    with tempfile.TemporaryDirectory(prefix="dsh-camera-", dir=destination.parent) as work:
        app = Gtk.Application()

        def activate(instance):
            instance.camera = AttachmentCamera(instance, Path(work), destination)

        app.connect("activate", activate)
        return app.run([])


if __name__ == "__main__":
    sys.exit(main())
