"""The Activity window: what was heard and said, session by session."""

from html import escape

from gi.repository import GdkPixbuf, GLib, Gtk, Pango

from .document import Document
from .settings import complain

WIDTH = 720  # of the text column


class History(Gtk.Window):
    def __init__(self, server):
        super().__init__(title="Jarvis Activity", default_width=1000, default_height=680,
                         window_position=Gtk.WindowPosition.CENTER)
        self._server, self._session = server, None
        self._list = Gtk.ListBox(activate_on_single_click=True)
        self._list.set_placeholder(Gtk.Label(label="No sessions yet", visible=True, margin=24, sensitive=False))
        self._list.connect("row-selected", lambda _, row: row and self._open(row.session))
        self._entries = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=16, margin=24)
        self._export = Gtk.Button(label="Save as Markdown…", sensitive=False)
        self._export.connect("clicked", lambda _: self._save())
        delete = Gtk.Button(label="Delete All…")
        delete.connect("clicked", lambda _: self._delete())

        buttons = Gtk.ButtonBox(margin=8, spacing=8, layout_style=Gtk.ButtonBoxStyle.EXPAND, homogeneous=False)
        buttons.add(self._export)
        buttons.add(delete)
        side = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
        side.pack_start(_scrolled(self._list), True, True, 0)
        side.pack_start(buttons, False, False, 0)
        side.set_size_request(270, -1)
        self._scroll = _scrolled(self._entries)
        layout = Gtk.Box()
        layout.pack_start(side, False, False, 0)
        layout.pack_start(Gtk.Separator(orientation=Gtk.Orientation.VERTICAL), False, False, 0)
        layout.pack_start(self._scroll, True, True, 0)
        self.add(layout)
        layout.show_all()
        self.connect("delete-event", lambda *_: self.hide() or True)
        self.connect("map", lambda _: self._refresh())

    def _refresh(self):
        self._call("GET", "/sessions", self._show_sessions)

    def _call(self, method, path, done):
        self._server.call(method, path, done=done, failed=lambda text: complain(self, text))

    def _show_sessions(self, answer):
        for row in self._list.get_children():
            row.destroy()
        self._clear(None)
        for session in answer["sessions"]:
            label = Gtk.Label(xalign=0, margin=10, ellipsize=Pango.EllipsizeMode.END)
            label.set_markup(escape(session["label"]) + ("  <small><b>LIVE</b></small>" if session["live"] else ""))
            row = Gtk.ListBoxRow(child=label)
            row.session = session
            self._list.add(row)
        self._list.show_all()
        self._list.select_row(self._list.get_row_at_index(0))

    def _clear(self, session):
        self._session = session
        self._export.set_sensitive(bool(session))
        for child in self._entries.get_children():
            child.destroy()

    def _open(self, session):
        self._clear(session)
        self._call("GET", f"/sessions/{session['id']}", lambda answer: self._show(session, answer["entries"]))

    def _show(self, session, entries):
        if session is not self._session:
            return
        for entry in entries:
            box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6)
            text = Gtk.Label(xalign=0, wrap=True, wrap_mode=Pango.WrapMode.WORD_CHAR, selectable=True, can_focus=False)
            text.set_markup(f'<small><span alpha="60%">{escape(entry["time"])}</span></small>\n{escape(entry["message"])}')
            box.pack_start(text, False, False, 0)
            if entry.get("detail"):
                box.pack_start(_detail(entry["detail"], entry.get("diagram")), False, False, 0)
            if entry.get("image"):
                self._add_image(box, session, entry["image"])
            self._entries.pack_start(box, False, False, 0)
        self._entries.show_all()
        self._scroll.get_vadjustment().set_value(0)

    def _add_image(self, box, session, name):
        image = Gtk.Image(halign=Gtk.Align.START)
        box.pack_start(image, False, False, 0)

        def show(data):
            loader = GdkPixbuf.PixbufLoader()
            loader.connect("size-prepared", lambda loader, width, height: width > WIDTH and loader.set_size(
                WIDTH, height * WIDTH // width))
            loader.write(data)
            loader.close()
            image.set_from_pixbuf(loader.get_pixbuf())

        self._server.call("GET", f"/sessions/{session['id']}/images/{name}", done=show)

    def _save(self):
        session = self._session
        chooser = Gtk.FileChooserNative.new("Save Session", self, Gtk.FileChooserAction.SAVE, "Save", "Cancel")
        chooser.set_current_name(f"Jarvis {session['id']}.md")
        chooser.set_do_overwrite_confirmation(True)
        if chooser.run() == Gtk.ResponseType.ACCEPT:
            path = chooser.get_filename()

            def write(text):
                try:
                    GLib.file_set_contents(path, text)
                except GLib.Error as error:
                    complain(self, error.message)

            self._call("GET", f"/sessions/{session['id']}/export", write)

    def _delete(self):
        dialog = Gtk.MessageDialog(transient_for=self, modal=True, message_type=Gtk.MessageType.WARNING,
                                   text="Delete all saved sessions?",
                                   secondary_text="This removes their transcripts, hints and screenshots from this "
                                                  "computer. A session that is running stays.")
        dialog.add_buttons("Cancel", Gtk.ResponseType.CANCEL, "Delete All", Gtk.ResponseType.ACCEPT)
        dialog.get_widget_for_response(Gtk.ResponseType.ACCEPT).get_style_context().add_class("destructive-action")
        answer = dialog.run()
        dialog.destroy()
        if answer == Gtk.ResponseType.ACCEPT:
            self._call("DELETE", "/sessions", lambda _: self._refresh())


def _detail(markdown, graph):
    """The same drawing as in the overlay box, on its dark panel."""
    area = Gtk.DrawingArea(halign=Gtk.Align.START)
    page = Document(markdown, graph).fit(area.get_pango_context(), WIDTH, 0, 14, 14)
    area.set_size_request(WIDTH, int(page.height))

    def draw(_, cr):
        cr.set_source_rgb(0.055, 0.07, 0.10)
        cr.paint()
        page.draw(cr)

    area.connect("draw", draw)
    return area


def _scrolled(child):
    scroll = Gtk.ScrolledWindow(hscrollbar_policy=Gtk.PolicyType.NEVER)
    scroll.add(child)
    return scroll
