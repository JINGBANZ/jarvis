"""Puts the parts together: the server's events in, the user's actions out."""

import signal
import sys
from pathlib import Path

from gi.repository import Gdk, Gio, GLib, Gtk, Keybinder

from . import screen
from .capture import Capture
from .config import Config
from .history import History
from .overlay import Overlay
from .server import Server
from .settings import Settings
from .tray import Tray

ICON = str(Path(__file__).parent / "icons/jarvis.svg")


class App(Gtk.Application):
    def __init__(self):
        super().__init__(application_id="io.github.jingbanz.Jarvis", flags=Gio.ApplicationFlags.FLAGS_NONE)
        self.state = {"status": "stopped", "summary": "Jarvis is starting…", "running": False}
        self.settings = {}
        self.server = None
        self._bound, self.taken = {}, []
        self._dialog = None
        self._starting = True  # Until the server answers, a failure is worth a dialog.

    def do_startup(self):
        Gtk.Application.do_startup(self)
        self.hold()  # It lives in the tray, without a window.
        GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, signal.SIGINT, self.quit)
        GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, signal.SIGTERM, self.quit)
        Gtk.Window.set_default_icon_from_file(ICON)
        Keybinder.init()
        Keybinder.set_use_cooked_accelerators(False)  # Otherwise shortcuts with Shift never arrive.
        self.config = Config()
        self.server = Server(self._on_event, self._on_lost)
        self.capture = Capture(self.server)
        self.overlay = Overlay(self.config, self.shortcut)
        self.settings_window = Settings(self)
        self.history = History(self.server)
        self.tray = Tray([
            ("toggle", "Start Jarvis", self.toggle),
            ("restart", "New Session", self.restart),
            ("manual", "Switch to Manual Coaching", self.toggle_manual),
            None,
            ("history", "Activity…", self.history.present),
            ("settings", "Settings…", self.settings_window.present),
            None,
            ("quit", "Quit Jarvis", self.quit),
        ])
        self.bind_shortcuts()
        self._show_state()
        self.server.start()

    def do_activate(self):
        """The first start stays in the tray. Starting it again opens the settings, for desktops without one."""
        if self.settings or self.state["status"] == "blocked":
            self.settings_window.present()

    def do_shutdown(self):
        if self.server:
            self.capture.stop()
            self.server.close()
        Gtk.Application.do_shutdown(self)

    # What the user does

    def toggle(self):
        if self.state["running"]:
            self.server.call("DELETE", "/session", failed=self.overlay.notify)
        elif self.settings.get("needs_key"):
            self.settings_window.present()
        else:
            self._starting = True
            self.server.call("POST", "/session", failed=self._alert)

    def restart(self):
        """The server swaps sessions once the new one is ready. The box starts over with it."""
        if self.state["running"]:
            self.server.call("POST", "/session", failed=self.overlay.notify)
        else:
            self.toggle()

    def toggle_manual(self):
        mode = "automatic" if self.settings.get("coaching_mode") == "manual" else "manual"
        self.server.call("PATCH", "/settings", {"coaching_mode": mode}, failed=self.overlay.notify)
        self.overlay.notify("Automatic" if mode == "automatic" else f"Manual — press {self.shortcut('hint')} to send")

    def ask(self, kind):
        self.server.call("POST", "/session/ask", {"kind": kind}, failed=self.overlay.notify)

    # Shortcuts

    def shortcut(self, name):
        key, modifiers = Gtk.accelerator_parse(self.config["shortcuts"].get(name) or "")
        return Gtk.accelerator_get_label(key, modifiers) if key else ""

    def release_shortcuts(self):
        for keys in self._bound.values():
            Keybinder.unbind(_in_first_layout(keys))
        self._bound = {}

    def bind_shortcuts(self):
        """`taken` are the names of those another program already uses."""
        self.release_shortcuts()
        actions = {
            "hint": lambda: self.ask("hint"),
            "explanation": lambda: self.ask("explanation"),
            "code": lambda: self.ask("code"),
            "previous": lambda: self.overlay.step(-1),
            "next": lambda: self.overlay.step(1),
            "collapse": self.overlay.toggle_collapsed,
            "manual": self.toggle_manual,
            "restart": self.restart,
        }
        wanted = {name: keys for name, keys in self.config["shortcuts"].items() if keys and name in actions}
        self._bound = {name: keys for name, keys in wanted.items()
                       if Keybinder.bind(_in_first_layout(keys), lambda _, name=name: actions[name]())}
        self.taken = [name for name in wanted if name not in self._bound]

    # What the server says

    def _on_event(self, event):
        match event.pop("type"):
            case "state":
                self._change_state(event)
            case "settings":
                is_first, self.settings = not self.settings, event
                self.tray.rename("manual", "Switch to Automatic Coaching" if event["coaching_mode"] == "manual"
                                 else "Switch to Manual Coaching")
                self.settings_window.show_settings(event)
                if is_first and event["needs_key"]:
                    self.settings_window.present()
            case "subscriptions":
                self.settings_window.show_subscriptions(event["subscriptions"])
            case "reply":
                self.overlay.put(event)
            case "reply_withdrawn":
                self.overlay.withdraw(event["id"])
            case "transcript":
                self.overlay.show_transcript(event["rows"])
            case "screen_request":
                self._answer_screen(event["id"])
            case "notice":
                if event["alert"]:
                    self._alert(event["message"], event["title"])
                else:
                    self.overlay.notify(event["title"], event["message"], seconds=8)

    def _on_lost(self, problem):
        if self.state.get("session"):
            self.overlay.notify("Jarvis stopped", problem, seconds=8)
        self._change_state({"status": "blocked", "summary": problem, "running": False})

    def _change_state(self, state):
        before, self.state = self.state.get("session"), state
        session = state.get("session")
        if session and not before:
            self.capture.start()
        elif before and not session:
            self.capture.stop()
        self._show_state()
        if state["status"] == "blocked" and self._starting:
            self._alert(state["summary"])
        self._starting &= state["status"] == "checking" and not session

    def _show_state(self):
        state = self.state
        self.tray.show_state(state["status"], state["summary"])
        self.tray.rename("toggle", "Stop Jarvis" if state["running"] else "Start Jarvis")
        self.tray.enable("restart", state["running"])
        self.overlay.show_state(state)
        self.settings_window.show_state(state)

    def _answer_screen(self, key):
        image = screen.capture(self.config["screen"], self.overlay)
        self.server.call("POST", f"/session/screens/{key}", {"image": image} if image else {})

    def _alert(self, message, title="Jarvis couldn't start"):
        """Only ever the answer to something the user just did."""
        if self._dialog:
            self._dialog.destroy()
        self._dialog = dialog = Gtk.MessageDialog(message_type=Gtk.MessageType.WARNING, text=title, secondary_text=message)
        dialog.add_buttons("Open Settings", 1, "Close", Gtk.ResponseType.CLOSE)

        def answered(dialog, answer):
            self._dialog = None
            dialog.destroy()
            if answer == 1:
                self.settings_window.present()

        dialog.connect("response", answered)
        dialog.present()


def _in_first_layout(keys):
    """Keybinder knows a key only by what it types in the first keyboard layout, which may not be a Latin one."""
    key, modifiers = Gtk.accelerator_parse(keys)
    keymap = Gdk.Keymap.get_for_display(Gdk.Display.get_default())
    found, places = keymap.get_entries_for_keyval(key)
    if found:
        _, key, *_ = keymap.translate_keyboard_state(places[0].keycode, 0, 0)
    return Gtk.accelerator_name(key, modifiers)


def main():
    Gdk.set_allowed_backends("x11")  # Wayland has no global shortcuts, tray or windows that stay on top.
    return App().run(sys.argv)
