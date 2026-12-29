"""The overlay box: hints, their details and the live transcript, above every other window."""

import time
from datetime import datetime
from html import escape

import cairo
from gi.repository import Gdk, GLib, Gtk, Pango

from . import diagram
from .document import Document
from .replies import Replies

RADIUS = 12
EDGE = 8  # how close to the border a drag resizes instead of moving
SMALLEST = 240, 140
TRANSCRIPT_WIDTH = 260
FRAME = 60  # milliseconds between redraws while a reply streams in

STYLE = b"""
.jarvis, .jarvis * { background: none; border: none; box-shadow: none; text-shadow: none; color: white;
  -gtk-icon-shadow: none; outline: none; }
.jarvis button { padding: 0; margin: 0 2px; min-width: 26px; min-height: 24px; border-radius: 6px; opacity: 0.6; }
.jarvis button:hover, .jarvis button:checked { background: rgba(255,255,255,0.14); opacity: 1; }
.jarvis button:disabled { opacity: 0.2; }
.jarvis .title { font-weight: 600; opacity: 0.72; }
.jarvis .line { background: rgba(255,255,255,0.10); }
.jarvis .transcript { background: rgba(15,15,15,0.55); border-bottom-right-radius: 12px; }
.jarvis .detail { background: rgb(14,18,26); border-radius: 0 0 12px 12px; }
.jarvis .beside .detail { border-bottom-right-radius: 0; }
.jarvis .strip label { font-size: 11px; font-weight: 600; opacity: 0.86; }
.jarvis .strip .position { opacity: 0.5; margin: 0 6px; }
.jarvis paned > separator { background: image(rgba(255,255,255,0.10)) top / 100% 1px no-repeat;
  min-height: 1px; padding: 0 0 5px; margin: 0 0 -5px; }
.jarvis scrollbar slider { background: rgba(255,255,255,0.3); min-width: 4px; }
"""


SAMPLE = {
    "id": "sample", "final": True, "hint": "Start with the simple version, then say what it costs.",
    "detail": "Every number checks whether its **complement** came before.\n\n"
              "```python\nif target - n in seen:\n    return [seen[target - n], i]\n```",
}


class Overlay(Gtk.Window):
    """Up during a session, and for a moment when there is something to say. It never takes the keyboard.
    `shortcut(name)` gives the label of a shortcut for the texts."""

    def __init__(self, config, shortcut):
        super().__init__(title="Jarvis", decorated=False, app_paintable=True, accept_focus=False, focus_on_map=False,
                         skip_taskbar_hint=True, skip_pager_hint=True, type_hint=Gdk.WindowTypeHint.NOTIFICATION)
        self.replies = Replies()
        self._config, self._shortcut = config, shortcut
        self._state, self._notice, self._sample = {}, None, False
        self._drag = self._pending = self._share = self._panes_size = None
        self._labels = {}
        provider = Gtk.CssProvider()
        provider.load_from_data(STYLE)
        Gtk.StyleContext.add_provider_for_screen(self.get_screen(), provider, Gtk.STYLE_PROVIDER_PRIORITY_USER)
        self.get_style_context().add_class("jarvis")
        self.set_visual(self.get_screen().get_rgba_visual() or self.get_screen().get_system_visual())
        self.set_keep_above(True)
        self.stick()
        self.set_default_size(config["width"], config["height"])
        self._build()
        self.add_events(Gdk.EventMask.BUTTON_PRESS_MASK | Gdk.EventMask.BUTTON_RELEASE_MASK
                        | Gdk.EventMask.POINTER_MOTION_MASK)
        self.connect("draw", self._draw)
        self.connect("button-press-event", self._press)
        self.connect("motion-notify-event", self._motion)
        self.connect("button-release-event", self._release)
        self.connect("delete-event", lambda *_: True)

    # What the app calls

    def show_state(self, state):
        if state.get("session") != self._state.get("session"):
            self._start_over()
        self._state = state
        self._refresh()

    def put(self, reply):
        self.replies.put(reply)
        self.refresh_soon()

    def withdraw(self, key):
        self.replies.withdraw(key)
        self.refresh_soon()

    def show_transcript(self, rows):
        colors = {"me": "#5cdbc7", "them": "#ffffff"}
        looks = {"handled": 'alpha="42%"', "unhandled": 'alpha="92%"', "in_progress": 'alpha="55%" style="italic"'}
        self._transcript.set_markup("\n".join(
            f'<span color="{colors[row["speaker"]]}" {looks[row["state"]]}>'
            f'<span weight="semibold" style="normal">{"You" if row["speaker"] == "me" else "Them"}:</span> '
            f'{escape(row["text"])}</span>' for row in rows))

    def notify(self, title, text="", seconds=2):
        """The title stands in for the box's own, the text for the one shown without any hints."""
        self._notice = notice = title, text
        self._refresh()

        def end():
            if self._notice is notice:
                self._notice = None
                self._refresh()

        GLib.timeout_add_seconds(seconds, end)

    def show_sample(self, shown):
        """For the settings, unless a session is using the box."""
        if self._state.get("session"):
            return
        self._start_over()
        self._sample = shown
        if shown:
            self.replies.put({**SAMPLE, "at": time.time()})
        self._refresh()

    def toggle_collapsed(self, *_):
        width, height = self.get_size()
        collapsing = self._body.get_visible()
        self._body.set_visible(not collapsing)
        self._collapse.get_image().set_from_icon_name("pan-down-symbolic" if not collapsing else "pan-end-symbolic", 1)
        self.set_size_request(SMALLEST[0], -1 if collapsing else SMALLEST[1])
        self.resize(width, self._header.get_allocated_height() if collapsing else self._config["height"])

    def step(self, by):
        self.replies.step(by)
        self._refresh()

    def restyle(self):
        for label, reply in self._labels.values():
            self._write_hint(label, reply)
        self.queue_draw()
        self._refresh()

    def area(self):
        """Where it is on the screen, or None while it is hidden."""
        return self.get_window().get_frame_extents() if self.get_visible() else None

    def refresh_soon(self):
        """A streaming reply changes far more often than anyone can read."""
        if not self._pending:
            self._pending = GLib.timeout_add(FRAME, self._refresh)

    # The parts

    def _build(self):
        self._collapse = _button("pan-down-symbolic", self.toggle_collapsed, "Collapse or expand")
        self._title = _label("title", ellipsize=Pango.EllipsizeMode.END)
        clear = _button("edit-clear-all-symbolic", self._clear, "Clear the box")
        self._column_toggle = _button("view-dual-symbolic", None, "Live transcript", toggle=True)
        self._column_toggle.set_active(self._config["transcript"])
        self._column_toggle.connect("toggled", self._toggle_transcript)
        self._header = Gtk.Box(margin_start=4, margin_end=4)
        self._header.pack_start(self._collapse, False, False, 0)
        self._header.set_center_widget(self._title)
        self._header.pack_end(self._column_toggle, False, False, 0)
        self._header.pack_end(clear, False, False, 0)

        self._feed = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=14, margin=14)
        self._empty = _label(wrap=True, opacity=0.5, justify=Gtk.Justification.CENTER, valign=Gtk.Align.CENTER, margin=24)
        self._stack = Gtk.Stack()
        self._stack.add_named(self._empty, "empty")
        self._stack.add_named(Following(self._feed), "hints")

        self._detail = Detail(self)
        self._panes = Gtk.Paned(orientation=Gtk.Orientation.VERTICAL)
        self._panes.pack1(self._stack, True, True)
        self._panes.pack2(self._detail, False, False)
        self._panes.connect("button-release-event", self._divided)
        self._panes.connect("size-allocate", self._resized)

        self._transcript = _label(wrap=True, xalign=0, yalign=0, margin=10, margin_top=8, selectable=False)
        self._column = Following(self._transcript)
        self._column.set_size_request(TRANSCRIPT_WIDTH, -1)
        self._column.get_style_context().add_class("transcript")
        self._column.set_no_show_all(True)
        self._transcript.show()

        self._body = Gtk.Box()
        self._body.pack_start(self._panes, True, True, 0)
        self._body.pack_start(self._column, False, False, 0)
        line = Gtk.Box(height_request=1)
        line.get_style_context().add_class("line")
        column = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
        column.pack_start(self._header, False, False, 0)
        column.pack_start(line, False, False, 0)
        column.pack_start(self._body, True, True, 0)
        self.add(column)
        column.show_all()
        self._show_column(self._config["transcript"])

    def _refresh(self):
        if self._pending:
            GLib.source_remove(self._pending)
            self._pending = None
        status, summary = self._state.get("status"), self._state.get("summary", "")
        title, shortcut = "Jarvis", self._shortcut("hint")
        if status in ("recovering", "cycle_failed"):
            title = summary
        elif self._state.get("coaching_mode") == "manual":
            title = "Jarvis · Manual"
            if status == "ready" and shortcut:
                summary = f"Press {shortcut} for a hint"
        if self._notice:
            title, summary = self._notice[0], self._notice[1] or summary
        self._title.set_text(title)
        self._header.set_size_request(-1, min(44, max(26, round(self._config["height"] * 0.075))))
        self._empty.set_text(summary)
        self._refresh_hints()
        self._refresh_detail()
        wanted = bool(self._state.get("session") or self._sample or self._notice)
        if wanted and not self.get_visible():
            self._appear()
        elif not wanted:
            self.hide()
        return False

    def _appear(self):
        if not self._body.get_visible():
            self.toggle_collapsed()
        self._place()
        self.show()

    def _start_over(self):
        self.replies.reset()
        self._transcript.set_text("")
        self._sample, self._share = False, None

    def _refresh_hints(self):
        hints = {reply["id"]: reply for reply in self.replies.hints}
        for key in set(self._labels) - set(hints):
            self._labels.pop(key)[0].destroy()
        for key, reply in hints.items():
            label, written = self._labels.get(key) or (None, None)
            if not label:
                label = _label(wrap=True, wrap_mode=Pango.WrapMode.WORD_CHAR, xalign=0, visible=True)
                self._feed.pack_start(label, False, False, 0)
            if written != reply:
                self._write_hint(label, reply)
                self._labels[key] = label, reply
        self._stack.set_visible_child_name("hints" if hints else "empty")

    def _write_hint(self, label, reply):
        size = self._config["hint_size"]
        below = "  detail below" if reply.get("detail") or reply.get("diagram") else ""
        label.set_markup(f'<span size="{max(8, size * 0.38)}pt" alpha="50%">{_stamp(reply)}{below}</span>\n'
                         f'<span size="{size * 0.75}pt" weight="semibold">{escape(reply["hint"])}</span>')

    def _refresh_detail(self):
        replies = self.replies
        reply = replies.shown
        self._detail.set_visible(bool(reply))
        if not reply:
            return
        total = self._panes.get_allocated_height()
        self._detail.show_strip(reply, replies)
        strip = self._detail.strip.get_preferred_height()[1]
        room = int(total * (self._share or (0.72 if reply.get("diagram") else 0.45))) - strip
        page = self._detail.lay_out(reply, max(100, self._panes.get_allocated_width()), max(60, room), self._config["detail_size"])
        height = 0 if replies.rolled else room if self._share else min(page.height, room)
        self._panes.set_position(int(total - strip - height - 1))

    def _toggle_transcript(self, button):
        """The box grows for the column, so the hints keep their room."""
        shown = button.get_active()
        self._config.change(transcript=shown)
        self._show_column(shown)
        x, y = self.get_position()
        width, height = self.get_size()
        width = max(SMALLEST[0], width + (TRANSCRIPT_WIDTH if shown else -TRANSCRIPT_WIDTH))
        area = self.get_display().get_monitor_at_point(x, y).get_workarea()
        self.move(max(area.x, min(x, area.x + area.width - width)), y)
        self.resize(width, height)
        self._remember_soon()

    def _show_column(self, shown):
        self._column.set_visible(shown)
        style = self._body.get_style_context()
        (style.add_class if shown else style.remove_class)("beside")

    def _clear(self, *_):
        self.replies.clear()
        self._refresh()

    # Sizes and positions

    def _resized(self, _, area):
        size = area.width, area.height
        if size != self._panes_size:
            self._panes_size = size
            self.refresh_soon()

    def _divided(self, panes, event):
        if event.window == panes.get_handle_window():
            self._share = 1 - panes.get_position() / max(1, panes.get_allocated_height())
            self.refresh_soon()

    def _place(self):
        """Where it was last, if that is still on a screen, or else the top right corner."""
        display, config = self.get_display(), self._config
        x, y = config["x"], config["y"]
        areas = [display.get_monitor(index).get_workarea() for index in range(display.get_n_monitors())]
        if x is None or not any(area.x <= x + 60 < area.x + area.width and area.y <= y + 10 < area.y + area.height
                                for area in areas):
            area = (display.get_primary_monitor() or display.get_monitor(0)).get_workarea()
            x, y = area.x + area.width - config["width"] - 24, area.y + 24
        self.move(x, y)

    def _edges(self, event):
        """Which way a drag from here resizes: -1, 0 or 1 across and down."""
        x, y = self.get_position()
        width, height = self.get_size()
        across = -1 if event.x_root - x < EDGE else 1 if x + width - event.x_root < EDGE else 0
        down = -1 if event.y_root - y < EDGE else 1 if y + height - event.y_root < EDGE else 0
        return across, down if self._body.get_visible() else 0

    def _press(self, _, event):
        if event.button == 1:
            self._drag = event.x_root, event.y_root, *self.get_position(), *self.get_size(), *self._edges(event)
        return True

    def _motion(self, _, event):
        if not self._drag:
            self.get_window().set_cursor(Gdk.Cursor.new_from_name(self.get_display(), _CURSORS[self._edges(event)]))
            return
        from_x, from_y, x, y, width, height, across, down = self._drag
        moved_x, moved_y = int(event.x_root - from_x), int(event.y_root - from_y)
        if across or down:
            new_width, new_height = max(SMALLEST[0], width + across * moved_x), max(SMALLEST[1], height + down * moved_y)
            self.move(x + (width - new_width if across < 0 else 0), y + (height - new_height if down < 0 else 0))
            self.resize(new_width, new_height if self._body.get_visible() else height)
        else:
            self.move(x + moved_x, y + moved_y)

    def _release(self, *_):
        if self._drag:
            self._drag = None
            self._remember_soon()

    def _remember_soon(self):
        """The window manager takes a moment to apply a new size."""
        def remember():
            (x, y), (width, height) = self.get_position(), self.get_size()
            self._config.change(x=x, y=y, width=width, height=height if self._body.get_visible() else self._config["height"])

        GLib.timeout_add(200, remember)

    def _draw(self, _, cr):
        cr.set_operator(cairo.OPERATOR_SOURCE)
        cr.set_source_rgba(0, 0, 0, 0)
        cr.paint()
        cr.set_operator(cairo.OPERATOR_OVER)
        diagram.rounded(cr, 0, 0, *self.get_size(), RADIUS)
        cr.set_source_rgba(0.10, 0.10, 0.10, self._config["opacity"])
        cr.fill()


class Detail(Gtk.Box):
    """Code, a diagram or an explanation, below a strip that says whose it is."""

    def __init__(self, overlay):
        super().__init__(orientation=Gtk.Orientation.VERTICAL, no_show_all=True)
        replies = overlay.replies
        self._overlay, self._page, self._shown = overlay, None, None
        self._title, self._position = _label(xalign=0, margin_start=12, ellipsize=Pango.EllipsizeMode.END), _label("position")
        self._earlier = _button("go-previous-symbolic", lambda *_: overlay.step(-1), "Earlier detail")
        self._later = _button("go-next-symbolic", lambda *_: overlay.step(1), "Later detail")
        self._hold = _button("view-pin-symbolic", self._toggle_held, "Hold: a new detail won't replace this one", toggle=True)
        self._roll = _button("go-down-symbolic", self._toggle_rolled, "Dismiss")
        self._replies = replies
        self.strip = Gtk.Box(margin_top=2, margin_bottom=2, margin_end=4)
        self.strip.get_style_context().add_class("strip")
        self.strip.pack_start(self._title, True, True, 0)
        for widget in (self._position, self._earlier, self._later, self._hold, self._roll):
            self.strip.pack_start(widget, False, False, 0)
        self._area = Gtk.DrawingArea()
        self._area.connect("draw", lambda _, cr: self._page and self._page.draw(cr))
        self._scroll = Gtk.ScrolledWindow(hscrollbar_policy=Gtk.PolicyType.NEVER)
        self._scroll.add(self._area)
        self._scroll.get_style_context().add_class("detail")
        self.pack_start(self.strip, False, False, 0)
        self.pack_start(self._scroll, True, True, 0)
        self.strip.show_all()
        self._scroll.show_all()

    def show_strip(self, reply, replies):
        count, position = len(replies.details), replies.position
        self._title.set_text(f"DETAIL · FROM {_stamp(reply)}")
        self._position.set_text(f"{position + 1} of {count}")
        for widget in (self._position, self._earlier, self._later):
            widget.set_visible(count > 1)
        self._earlier.set_sensitive(position > 0)
        self._later.set_sensitive(position < count - 1)
        self._hold.handler_block_by_func(self._toggle_held)
        self._hold.set_active(replies.held)
        self._hold.handler_unblock_by_func(self._toggle_held)
        self._roll.get_image().set_from_icon_name("go-up-symbolic" if replies.rolled else "go-down-symbolic", 1)
        self._roll.get_accessible().set_name("Show" if replies.rolled else "Dismiss")
        self._scroll.set_visible(not replies.rolled)

    def lay_out(self, reply, width, height, size):
        self._page = Document(reply.get("detail"), reply.get("diagram")).fit(
            self._area.get_pango_context(), width, height, size)
        self._area.set_size_request(-1, int(self._page.height))
        self._area.queue_draw()
        if reply["id"] != self._shown:
            self._shown = reply["id"]
            self._scroll.get_vadjustment().set_value(0)
        return self._page

    def _toggle_held(self, button):
        self._replies.held = button.get_active()

    def _toggle_rolled(self, *_):
        self._replies.rolled = not self._replies.rolled
        self._overlay.refresh_soon()


class Following(Gtk.ScrolledWindow):
    """Stays at the end as its contents grow, unless the user scrolled up to read."""

    def __init__(self, child):
        super().__init__(hscrollbar_policy=Gtk.PolicyType.NEVER)
        self.add(child)
        self._at_end = True
        adjustment = self.get_vadjustment()
        adjustment.connect("value-changed", self._scrolled)
        adjustment.connect("changed", self._grew)

    def _scrolled(self, adjustment):
        self._at_end = adjustment.get_value() >= adjustment.get_upper() - adjustment.get_page_size() - 4

    def _grew(self, adjustment):
        if self._at_end:
            adjustment.set_value(adjustment.get_upper() - adjustment.get_page_size())


_CURSORS = {(0, 0): "default", (-1, 0): "w-resize", (1, 0): "e-resize", (0, -1): "n-resize", (0, 1): "s-resize",
            (-1, -1): "nw-resize", (1, -1): "ne-resize", (-1, 1): "sw-resize", (1, 1): "se-resize"}


def _label(style=None, **properties):
    label = Gtk.Label(**properties)
    if style:
        label.get_style_context().add_class(style)
    return label


def _button(icon, clicked, name, toggle=False):
    """`name` is for screen readers. Never a tooltip: GTK opens it in its own window, which ends up in the screenshots."""
    button = (Gtk.ToggleButton if toggle else Gtk.Button)(can_focus=False, valign=Gtk.Align.CENTER)
    button.get_accessible().set_name(name)
    button.set_image(Gtk.Image.new_from_icon_name(icon, Gtk.IconSize.MENU))
    if clicked:
        button.connect("toggled" if toggle else "clicked", clicked)
    return button


def _stamp(reply):
    return datetime.fromtimestamp(reply["at"]).strftime("%H:%M:%S")
