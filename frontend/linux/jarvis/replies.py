"""The session's replies, and which of their details is on show."""


class Replies:
    def __init__(self):
        self._replies, self._cleared = {}, None
        self._shown = None
        self.held = self.rolled = False

    @property
    def hints(self):
        return [reply for key, reply in self._replies.items() if key != self._cleared]

    @property
    def details(self):
        return [reply for reply in self._replies.values() if _has_detail(reply)]

    @property
    def shown(self):
        return self._replies.get(self._shown)

    @property
    def position(self):
        return next((index for index, reply in enumerate(self.details) if reply["id"] == self._shown), -1)

    def put(self, reply):
        """Adds a reply, or the next part of one. A new detail shows itself unless another is held."""
        key = reply["id"]
        is_new = _has_detail(reply) and not _has_detail(self._replies.get(key))
        self._replies[key] = reply
        if is_new and not (self.held and self.shown):
            self._shown, self.held, self.rolled = key, False, False

    def withdraw(self, key):
        self._replies.pop(key, None)
        if key == self._shown:
            details = self.details
            self._shown, self.held = details[-1]["id"] if details else None, False

    def step(self, by):
        """Going back holds that detail, so a new one doesn't take its place; the newest is never held by it."""
        details = self.details
        target = self.position + by
        if details and 0 <= target < len(details):
            self._shown, self.rolled = details[target]["id"], False
            self.held = target < len(details) - 1

    def clear(self):
        """Empties the box, except for a detail the user is holding."""
        kept = self.shown if self.held else None
        self._replies = {kept["id"]: kept} if kept else {}
        self._cleared = self._shown = kept and kept["id"]

    def reset(self):
        self.__init__()


def _has_detail(reply):
    return bool(reply and (reply.get("detail") or reply.get("diagram")))
