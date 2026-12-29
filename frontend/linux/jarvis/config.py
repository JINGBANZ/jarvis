"""What only this frontend remembers. Everything else is saved by the server."""

import json
from pathlib import Path

from gi.repository import GLib

PATH = Path(GLib.get_user_config_dir()) / "jarvis/linux.json"

DEFAULTS = {
    "x": None, "y": None, "width": 520, "height": 440,
    "opacity": 0.8, "hint_size": 21, "detail_size": 16,  # X11 can't blur what is behind the box
    "transcript": False,
    "screen": "window",
    # The macOS keys, except where Linux desktops already use them.
    "shortcuts": {
        "hint": "<Primary><Alt>j",
        "explanation": "<Primary><Alt>e",
        "code": "<Primary><Alt>k",
        "previous": "<Primary><Alt>bracketleft",
        "next": "<Primary><Alt>bracketright",
        "collapse": "<Primary><Alt>comma",
        "manual": "<Primary><Alt>period",
        "restart": "<Primary><Alt>n",
    },
}


class Config(dict):
    def __init__(self):
        super().__init__(DEFAULTS)
        try:
            saved = json.loads(PATH.read_text())
        except (OSError, ValueError):
            saved = {}
        self.update({key: value for key, value in saved.items() if key in DEFAULTS})
        self["shortcuts"] = {**DEFAULTS["shortcuts"], **self["shortcuts"]}

    def change(self, **values):
        self.update(values)
        PATH.parent.mkdir(parents=True, exist_ok=True)
        PATH.write_text(json.dumps({key: value for key, value in self.items() if value != DEFAULTS[key]}, indent=2))
