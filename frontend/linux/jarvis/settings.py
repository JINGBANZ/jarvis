"""The settings window. The server owns most settings; the overlay, screenshots and shortcuts are this app's own."""

from pathlib import Path

from gi.repository import Gdk, Gtk, Pango

SHORTCUTS = {
    "hint": ("Ask for a hint", "Sends what was said so far."),
    "explanation": ("Explain", "The reasoning behind the latest hint."),
    "code": ("Show code", "The code for the current question."),
    "previous": ("Earlier detail", ""),
    "next": ("Later detail", ""),
    "collapse": ("Collapse or expand the box", ""),
    "manual": ("Switch automatic and manual coaching", "Manual coaching speaks up only when you ask."),
    "restart": ("Start a new session", ""),
}
DOCUMENTS = ["*.txt", "*.md", "*.markdown", "*.pdf", "*.docx"]


class Settings(Gtk.Window):
    def __init__(self, app):
        super().__init__(title="Jarvis Settings", default_width=780, default_height=560,
                         window_position=Gtk.WindowPosition.CENTER)
        self._app, self._server = app, app.server
        self._catalog, self._settings = None, None
        self._sections, self._showing = [], False
        self._subscriptions, self._verdicts, self._editing = [], {}, None
        self._pages = Gtk.Stack(transition_type=Gtk.StackTransitionType.CROSSFADE)
        self._status = _dim("")
        self._start = _button("Start Jarvis", lambda _: app.toggle())
        side = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, width_request=190)
        side.pack_start(Gtk.StackSidebar(stack=self._pages), True, True, 0)
        more = Gtk.Box(spacing=8, homogeneous=True)  # Without a tray, there is no other way to these.
        more.add(_button("Activity…", lambda _: app.history.present()))
        more.add(_button("Quit", lambda _: app.quit()))
        for widget in (self._status, self._start, more):
            widget.set_property("margin", 12)
            side.pack_start(widget, False, False, 0)
        self._status.set_margin_bottom(0)
        more.set_margin_top(0)
        self._status.set_width_chars(20)
        self._status.set_max_width_chars(20)
        layout = Gtk.Box()
        layout.pack_start(side, False, False, 0)
        layout.pack_start(self._pages, True, True, 0)
        self.add(layout)
        self.connect("delete-event", lambda *_: self.hide() or True)
        self.connect("map", lambda _: self._server.call("POST", "/subscriptions/refresh"))  # Not checked before.
        self.connect_after("key-press-event", self._escape)

        page = self._page("Connections", "The accounts and keys I use.")
        self._section(page, "API keys", lambda s: (s["saved_keys"], self._verdicts, self._editing), self._build_keys)
        self._section(page, "Subscriptions", lambda _: self._subscriptions, self._build_subscriptions)
        page = self._page("Brain", "Who does my thinking, and how hard I think.")
        self._section(page, "Provider route", lambda s: (s["route"], s["saved_keys"]), self._build_route)
        self._section(page, None, lambda s: (s["effort"], s["save_conversations"]), self._build_thinking)
        page = self._page("Transcription", "How I turn the conversation into text. Applies to the next session.")
        self._section(page, None, lambda s: s["transcription"], self._build_transcription)
        page = self._page("Overlay", "How my hints show up on your screen, and what I look at when I check it.")
        page.connect("map", lambda _: app.overlay.show_sample(True))
        page.connect("unmap", lambda _: app.overlay.show_sample(False))
        self._section(page, None, lambda _: None, self._build_overlay)
        page = self._page("Shortcuts", "They work in every program. Click one to change it; Backspace turns it off.")
        self._section(page, None, lambda _: (app.config["shortcuts"], app.taken), self._build_shortcuts)
        page = self._page("References", "Find relevant context in files you choose. Files stay where they are.")
        self._section(page, None, lambda s: s["references"], self._build_references)
        page = self._page("Skills", "Coaching know-how I load when a matching question comes up. Applies to the next session.")
        self._section(page, None, lambda s: s["disabled_skills"], self._build_skills)
        layout.show_all()

    def _escape(self, _, event):
        """Only when nothing in the window had a use for the key."""
        if event.keyval != Gdk.KEY_Escape:
            return
        if self._editing:
            self._edit(None)
        else:
            self.hide()

    def show_state(self, state):
        self._status.set_text(state["summary"])
        self._start.set_label("Stop Jarvis" if state["running"] else "Start Jarvis")

    def show_settings(self, settings):
        self._settings = settings
        if self._catalog:
            self._show()
        else:
            self._server.call("GET", "/catalog", done=self._learn)

    def show_subscriptions(self, subscriptions):
        self._subscriptions = subscriptions
        self._show()

    def _learn(self, catalog):
        self._catalog = catalog
        self._show()

    def _show(self):
        """Rebuilds the sections whose values changed."""
        if not self._catalog or not self._settings:
            return
        self._showing = True
        for section in self._sections:
            value = repr(section["value"](self._settings))
            if value != section["shown"]:
                section["shown"] = value
                for child in section["list"].get_children():
                    child.destroy()
                section["build"](section["list"], self._settings)
                section["list"].show_all()
        self._showing = False

    def _change(self, path="/settings", method="PATCH", done=None, **values):
        """Sends a change. The server answers with an event that shows it, or the refusal puts the old value back."""
        if not self._showing:
            self._server.call(method, path, values, done=done, failed=self._refused)

    def _refused(self, text):
        for section in self._sections:
            section["shown"] = None
        self._show()
        complain(self, text)

    # The pages

    def _build_keys(self, rows, settings):
        for key in self._catalog["keys"]:
            name, saved = key["id"], key["id"] in settings["saved_keys"]
            detail = f"{'Saved' if saved else 'Not saved'} · {key['roles']}"
            if verdict := self._verdicts.get(name):
                detail += f"\n{verdict}"
            if name != self._editing:
                _row(rows, key["vendor"], detail,
                     _button("Edit" if saved else "Add API key", lambda _, name=name: self._edit(name)))
                continue
            entry = Gtk.Entry(visibility=False, placeholder_text=key["placeholder"], width_chars=26,
                              input_purpose=Gtk.InputPurpose.PASSWORD)
            save = lambda *_, name=name, entry=entry: self._save_key(name, entry.get_text().strip())
            entry.connect("activate", save)
            _row(rows, key["vendor"], detail, entry, _button("Save", save, "suggested-action"),
                 _button("Cancel", lambda _: self._edit(None)))
            page = Gtk.LinkButton(uri=key["page"], label=f"Create a key at {key['vendor']}", halign=Gtk.Align.START)
            rows.add(page)
            entry.connect("map", lambda entry: entry.grab_focus())

    def _edit(self, name):
        self._editing = name
        self._verdicts.pop(name, None)
        self._show()

    def _save_key(self, name, key):
        if not key:
            return
        vendor = next(item["vendor"] for item in self._catalog["keys"] if item["id"] == name)
        is_first = self._settings["needs_key"]

        def saved(_):
            self._editing = None
            self._tell(name, f"Checking the key with {vendor}…")
            if is_first:
                self._server.call("POST", f"/credentials/{name}/adopt")
            self._server.call("POST", f"/credentials/{name}/check", {}, timeout=40,
                              done=lambda verdict: self._tell(name, verdict["message"]),
                              failed=lambda text: self._tell(name, text))

        self._change(f"/credentials/{name}", "PUT", saved, key=key)

    def _tell(self, name, verdict):
        self._verdicts[name] = verdict
        self._show()

    def _build_subscriptions(self, rows, _):
        for item in self._subscriptions:
            _row(rows, item["name"], item["detail"], *(
                _button(action["title"], lambda _, path=f"/subscriptions/{item['id']}/{action['id']}":
                        self._change(path, "POST", self._open_page), sensitive=action["enabled"])
                for action in item["actions"]))

    def _open_page(self, answer):
        if answer.get("page"):
            Gtk.show_uri_on_window(self, answer["page"], Gdk.CURRENT_TIME)

    def _build_route(self, rows, settings):
        route, brains = settings["route"], {brain["id"]: brain for brain in self._catalog["brains"]}

        def change(index, target):
            self._change(route=route[:index] + ([target] if target else []) + route[index + 1:])

        for index, target in enumerate(route):
            brain = brains[target["provider"]]
            lacks_key = brain.get("credential") and brain["credential"] not in settings["saved_keys"]
            provider = _choice(brains.values(), target["provider"], lambda choice, index=index: change(
                index, {"provider": choice, "model": brains[choice]["models"][0]["id"]}))
            model = _choice(brain["models"], target["model"], lambda choice, index=index, target=target: change(
                index, {**target, "model": choice}))
            remove = _button(None, lambda _, index=index: change(index, None), icon="list-remove-symbolic",
                             tooltip="Remove", sensitive=len(route) > 1)
            _row(rows, f"Fallback {index}" if index else "Primary",
                 "Needs an API key" if lacks_key else "" if index else "I ask this one first.", provider, model, remove)
        free = next((brain for brain in brains.values() if all(brain["id"] != target["provider"] for target in route)), None)
        add = _button("Add fallback", lambda _: self._change(
            route=[*route, {"provider": free["id"], "model": free["models"][0]["id"]}]), sensitive=bool(free))
        _row(rows, "", "When one fails, I go on with the next.", add)

    def _build_thinking(self, rows, settings):
        _row(rows, "Reasoning effort", "More effort produces slower hints.",
             _choice(self._catalog["efforts"], settings["effort"], lambda choice: self._change(effort=choice)))
        _row(rows, "Save conversations with AI providers",
             "Allow providers to keep a saved copy of your requests and replies. Applies to the next session.",
             _switch(settings["save_conversations"], lambda on: self._change(save_conversations=on)))

    def _build_transcription(self, rows, settings):
        current = settings["transcription"]
        providers = self._catalog["transcription"]
        provider = next(item for item in providers if item["id"] == current["provider"])

        def change(**values):
            self._change(transcription=values)

        _row(rows, "Provider", "", _choice(providers, current["provider"], lambda choice: change(provider=choice)))
        _row(rows, "Model", "The model that turns speech into text.",
             _choice(provider["models"], current["model"], lambda choice: change(model=choice)))
        if provider["modes"]:
            _row(rows, "Mode", "Smart drops filler words. Verbatim keeps every word.",
                 _choice(provider["modes"], current.get("mode"), lambda choice: change(mode=choice)))
        _row(rows, "Expected languages", "Selected languages guide recognition. Pick none for automatic detection.",
             _checklist(self._catalog["languages"], current["languages"], lambda chosen: change(languages=chosen)))
        if provider["takes_keywords"]:
            entry = Gtk.Entry(text=", ".join(current.get("keywords") or []), width_chars=28,
                              placeholder_text="e.g. Kubernetes, gRPC, Ada Lovelace")

            def save(*_):
                words = [word.strip() for word in entry.get_text().split(",") if word.strip()]
                if words != (self._settings["transcription"].get("keywords") or []):
                    change(keywords=words)

            entry.connect("activate", save)
            entry.connect("focus-out-event", save)
            _row(rows, "Vocabulary", "Names and jargon I should spell right, separated by commas.", entry)

    def _build_overlay(self, rows, _):
        config = self._app.config

        def slider(name, low, high, step, text):
            scale = Gtk.Scale.new_with_range(Gtk.Orientation.HORIZONTAL, low, high, step)
            scale.set_size_request(220, -1)
            scale.set_value_pos(Gtk.PositionType.RIGHT)
            scale.connect("format-value", lambda _, value: text(value))
            scale.set_value(config[name])
            scale.connect("value-changed", lambda scale: self._restyle(**{name: type(config[name])(scale.get_value())}))
            return scale

        _row(rows, "Opacity", "", slider("opacity", 0.3, 1.0, 0.01, lambda value: f"{value:.0%}"))
        _row(rows, "Hint text size", "", slider("hint_size", 12, 32, 1, lambda value: f"{value:.0f} px"))
        _row(rows, "Detail text size", "Code, diagrams and explanations. Shrinks when there is a lot to show.",
             slider("detail_size", 12, 24, 1, lambda value: f"{value:.0f} px"))
        scopes = [{"id": "window", "name": "Active window (recommended)"}, {"id": "screen", "name": "Whole screen"}]
        _row(rows, "What I capture", "I take a picture only when a question needs it, and never of my own box. "
             "It goes to your Brain provider, and a copy stays in the session folder.",
             _choice(scopes, config["screen"], lambda choice: config.change(screen=choice)))

    def _restyle(self, **values):
        self._app.config.change(**values)
        self._app.overlay.restyle()

    def _build_shortcuts(self, rows, _):
        for name, (title, detail) in SHORTCUTS.items():
            if name in self._app.taken:
                detail = "Another program already uses these keys."
            _row(rows, title, detail, ShortcutButton(self._app, name, self._show))

    def _build_references(self, rows, settings):
        current = settings["references"]

        def change(**values):
            self._change(references=values)

        def add(folder):
            action = Gtk.FileChooserAction.SELECT_FOLDER if folder else Gtk.FileChooserAction.OPEN
            chooser = Gtk.FileChooserNative.new("Add References", self, action, "Add", "Cancel")
            chooser.set_select_multiple(True)
            if not folder:
                kinds = Gtk.FileFilter()
                for pattern in DOCUMENTS:
                    kinds.add_pattern(pattern)
                chooser.set_filter(kinds)
            if chooser.run() == Gtk.ResponseType.ACCEPT:
                change(sources=list(dict.fromkeys([*current["sources"], *chooser.get_filenames()])))

        _row(rows, "Use references", "TXT, Markdown, PDF and DOCX. Applies to the next session.",
             _switch(current["enabled"], lambda on: change(enabled=on)))
        for source in current["sources"]:
            path = Path(source)
            _row(rows, path.name, str(path.parent) if path.exists() else f"Not found at {path}",
                 _button(None, lambda _, source=source: change(sources=[item for item in current["sources"] if item != source]),
                         icon="list-remove-symbolic", tooltip="Remove"))
        _row(rows, "", "" if current["sources"] else "Add files or folders to get started.",
             _button("Add files…", lambda _: add(False)), _button("Add folder…", lambda _: add(True)))

    def _build_skills(self, rows, settings):
        disabled = settings["disabled_skills"]
        for skill in self._catalog["skills"]:
            name = skill["id"]
            _row(rows, name.replace("-", " ").capitalize().replace(" ai", " AI"), skill["description"], _switch(
                name not in disabled,
                lambda on, name=name: self._change(disabled_skills=[other for other in disabled if other != name] + [name] * (not on))))

    # Building blocks

    def _page(self, title, summary):
        page = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=12, margin=24)
        heading = Gtk.Label(xalign=0)
        heading.set_markup(f'<span size="150%" weight="bold">{title}</span>')
        page.pack_start(heading, False, False, 0)
        page.pack_start(_dim(summary), False, False, 0)
        scroll = Gtk.ScrolledWindow(hscrollbar_policy=Gtk.PolicyType.NEVER)
        scroll.add(page)
        self._pages.add_titled(scroll, title, title)
        return page

    def _section(self, page, title, value, build):
        if title:
            heading = Gtk.Label(xalign=0, margin_top=6)
            heading.set_markup(f"<b>{title}</b>")
            page.pack_start(heading, False, False, 0)
        frame = Gtk.Frame()
        rows = Gtk.ListBox(selection_mode=Gtk.SelectionMode.NONE)
        rows.set_header_func(lambda row, before: before and row.set_header(Gtk.Separator()))
        frame.add(rows)
        page.pack_start(frame, False, False, 0)
        self._sections.append({"list": rows, "value": value, "build": build, "shown": None})


class ShortcutButton(Gtk.ToggleButton):
    """Records the next key combination while it is pressed in."""

    def __init__(self, app, name, changed):
        super().__init__(label=app.shortcut(name) or "Off", width_request=150)
        self._app, self._name, self._changed = app, name, changed
        self.connect("toggled", self._toggled)
        self.connect("key-press-event", self._press)
        self.connect("focus-out-event", lambda *_: self.set_active(False))

    def _toggled(self, _):
        if self.get_active():
            self._app.release_shortcuts()  # Or the keys of another one would never arrive here.
            self.set_label("Press keys…")
        else:
            self._app.bind_shortcuts()
            self.set_label(self._app.shortcut(self._name) or "Off")
            self._changed()

    def _press(self, _, event):
        if not self.get_active():
            return False
        modifiers = event.state & Gtk.accelerator_get_default_mod_mask()
        if event.keyval == Gdk.KEY_Escape:
            self.set_active(False)
        elif event.keyval == Gdk.KEY_BackSpace and not modifiers:
            self._save("")
        elif Gtk.accelerator_valid(event.keyval, modifiers) and (
                modifiers & ~Gdk.ModifierType.SHIFT_MASK or Gdk.KEY_F1 <= event.keyval <= Gdk.KEY_F35):
            # Shortcuts are bound to the keys of the first keyboard layout, whichever one is active.
            _, key, *_ = Gdk.Keymap.get_for_display(self.get_display()).translate_keyboard_state(event.hardware_keycode, 0, 0)
            self._save(Gtk.accelerator_name(key, modifiers))
        return True

    def _save(self, keys):
        """Whichever other one had these keys goes without."""
        shortcuts = {name: "" if keys and other == keys else other for name, other in self._app.config["shortcuts"].items()}
        self._app.config.change(shortcuts={**shortcuts, self._name: keys})
        self.set_active(False)


def complain(window, text):
    dialog = Gtk.MessageDialog(transient_for=window, modal=True, message_type=Gtk.MessageType.WARNING,
                               buttons=Gtk.ButtonsType.CLOSE, text="That didn't work", secondary_text=text)
    dialog.connect("response", lambda dialog, _: dialog.destroy())
    dialog.present()


def _row(rows, title, detail, *controls):
    row = Gtk.Box(spacing=10, margin=12)
    text = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=3, valign=Gtk.Align.CENTER)
    if title:
        text.pack_start(Gtk.Label(label=title, xalign=0, ellipsize=Pango.EllipsizeMode.MIDDLE), False, False, 0)
    if detail:
        text.pack_start(_dim(detail), False, False, 0)
    row.pack_start(text, True, True, 0)
    for control in controls:
        control.set_valign(Gtk.Align.CENTER)
        row.pack_start(control, False, False, 0)
    rows.add(Gtk.ListBoxRow(child=row, activatable=False))


def _dim(text):
    label = Gtk.Label(label=text, xalign=0, wrap=True)
    label.get_style_context().add_class("dim-label")
    return label


def _button(title, clicked, style=None, icon=None, tooltip=None, sensitive=True):
    button = Gtk.Button(label=title) if title else Gtk.Button.new_from_icon_name(icon, Gtk.IconSize.BUTTON)
    button.set_tooltip_text(tooltip)
    button.set_sensitive(sensitive)
    if style:
        button.get_style_context().add_class(style)
    button.connect("clicked", clicked)
    return button


def _switch(on, changed):
    switch = Gtk.Switch(active=on)
    switch.connect("notify::active", lambda switch, _: changed(switch.get_active()))
    return switch


def _choice(choices, current, changed):
    combo = Gtk.ComboBoxText()
    for choice in choices:
        combo.append(choice["id"], choice["name"])
    combo.set_active_id(current)
    combo.connect("changed", lambda combo: changed(combo.get_active_id()))
    return combo


def _checklist(choices, chosen, changed):
    """A button that drops down a list of check boxes. It reports once, when the list closes."""
    names = [choice["name"] for choice in choices if choice["id"] in chosen]
    title = Gtk.Label(label=", ".join(names) or "Automatic", ellipsize=Pango.EllipsizeMode.END, max_width_chars=24)
    items = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, margin=8)
    boxes = {choice["id"]: Gtk.CheckButton(label=choice["name"], active=choice["id"] in chosen) for choice in choices}
    for box in boxes.values():
        items.pack_start(box, False, False, 0)
    scroll = Gtk.ScrolledWindow(hscrollbar_policy=Gtk.PolicyType.NEVER, min_content_height=260, propagate_natural_width=True)
    scroll.add(items)
    scroll.show_all()
    popover = Gtk.Popover()
    popover.add(scroll)

    def closed(_):
        now = [name for name, box in boxes.items() if box.get_active()]
        if set(now) != set(chosen):
            changed(now)

    popover.connect("closed", closed)
    button = Gtk.MenuButton(popover=popover)
    button.add(title)
    return button
