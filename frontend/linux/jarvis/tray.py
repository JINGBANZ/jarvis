"""The tray icon: what Jarvis is doing, and the menu."""

from math import pi
from pathlib import Path

import cairo
from gi.repository import Gdk, GdkPixbuf, Gtk

ICON = str(Path(__file__).parent / "icons/tray.svg")

_LIGHTS = {
    "ready": (0.21, 0.89, 0.60),
    "checking": (1.0, 0.75, 0.25),
    "recovering": (1.0, 0.75, 0.25),
    "blocked": (1.0, 0.35, 0.35),
    "cycle_failed": (1.0, 0.35, 0.35),
}


class Tray:
    """`actions` are the menu entries as (name, title, what to do); None is a separator."""

    def __init__(self, actions):
        self._items = {}
        self._menu = Gtk.Menu()
        for action in actions:
            if not action:
                self._menu.append(Gtk.SeparatorMenuItem())
                continue
            name, title, run = action
            self._items[name] = item = Gtk.MenuItem(label=title)
            item.connect("activate", lambda _, run=run: run())
            self._menu.append(item)
        self._menu.show_all()
        self._status = "stopped"
        # Deprecated, but it needs no extra package and X11 panels still show it.
        self._icon = Gtk.StatusIcon(title="Jarvis")
        self._icon.connect("size-changed", lambda *_: self._draw() or True)
        self._icon.connect("activate", lambda icon: self._popup(icon, 0, Gtk.get_current_event_time()))
        self._icon.connect("popup-menu", self._popup)
        self._draw()

    def show_state(self, status, summary):
        self._icon.set_tooltip_text(summary)
        if status != self._status:
            self._status = status
            self._draw()

    def rename(self, name, title):
        self._items[name].set_label(title)

    def enable(self, name, enabled):
        self._items[name].set_sensitive(enabled)

    def _popup(self, icon, button, time):
        self._menu.popup(None, None, Gtk.StatusIcon.position_menu, icon, button, time)

    def _draw(self):
        size = max(16, self._icon.get_size())
        icon = GdkPixbuf.Pixbuf.new_from_file_at_size(ICON, size, size)
        light = _LIGHTS.get(self._status)
        if not light:
            icon.saturate_and_pixelate(icon, 0, False)
        surface = Gdk.cairo_surface_create_from_pixbuf(icon, 1, None)
        if light:
            cr = cairo.Context(surface)
            radius = size * 0.19
            cr.arc(size - radius, size - radius, radius, 0, 2 * pi)
            cr.set_source_rgb(*light)
            cr.fill()
        self._icon.set_from_pixbuf(Gdk.pixbuf_get_from_surface(surface, 0, 0, size, size))
