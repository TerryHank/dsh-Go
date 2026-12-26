"""Bridge public notification text and cancellation to Phosh."""
import json
import sys

from gi.repository import Gio, GLib


def main(message):
    connection = Gio.bus_get_sync(Gio.BusType.SESSION, None)
    if message["method"] == "show":
        body = GLib.markup_escape_text(message["text"])
        app_id = GLib.Variant("s", "io.github.ccch1mneyyy.dsh_go")
        args = GLib.Variant("(susssasa{sv}i)", (
            "DSH Go", message["id"], "io.github.ccch1mneyyy.dsh_go",
            "DSH Go", body, [], {"desktop-entry": app_id}, -1,
        ))
        method = "Notify"
    else:
        args = GLib.Variant("(u)", (message["id"],))
        method = "CloseNotification"
    result = connection.call_sync(
        "org.freedesktop.Notifications", "/org/freedesktop/Notifications",
        "org.freedesktop.Notifications", method, args, None,
        Gio.DBusCallFlags.NONE, 1200, None,
    )
    if method == "Notify":
        print(result.unpack()[0])


if __name__ == "__main__":
    main(json.load(sys.stdin))
