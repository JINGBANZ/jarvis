import unittest

from jarvis.replies import Replies


def reply(key, detail="text"):
    return {"id": key, "at": 0, "hint": key, "detail": detail, "final": True}


class RepliesTest(unittest.TestCase):
    def setUp(self):
        self.replies = Replies()

    def put(self, *keys):
        for key in keys:
            self.replies.put(reply(key))

    def shown(self):
        return self.replies.shown and self.replies.shown["id"]

    def test_the_newest_detail_shows_itself(self):
        self.put("a", "b")
        self.assertEqual(self.shown(), "b")

    def test_a_hint_alone_changes_nothing_below(self):
        self.put("a")
        self.replies.put(reply("b", detail=None))
        self.assertEqual(self.shown(), "a")
        self.assertEqual(len(self.replies.hints), 2)

    def test_more_text_for_an_older_reply_does_not_bring_it_back(self):
        self.put("a", "b")
        self.replies.put(reply("a", detail="longer"))
        self.assertEqual(self.shown(), "b")

    def test_going_back_holds_and_reaching_the_newest_lets_go(self):
        self.put("a", "b")
        self.replies.step(-1)
        self.put("c")
        self.assertEqual((self.shown(), self.replies.held), ("a", True))
        self.replies.step(1)
        self.replies.step(1)
        self.assertEqual((self.shown(), self.replies.held), ("c", False))
        self.put("d")
        self.assertEqual(self.shown(), "d")

    def test_a_new_detail_opens_a_dismissed_pane(self):
        self.put("a")
        self.replies.rolled = True
        self.put("b")
        self.assertFalse(self.replies.rolled)

    def test_clearing_keeps_only_a_held_detail(self):
        self.put("a", "b")
        self.replies.step(-1)
        self.replies.clear()
        self.assertEqual((self.replies.hints, self.shown()), ([], "a"))
        self.replies.held = False
        self.replies.clear()
        self.assertIsNone(self.shown())

    def test_withdrawing_the_shown_reply_falls_back_to_the_one_before(self):
        self.put("a", "b")
        self.replies.withdraw("b")
        self.assertEqual(self.shown(), "a")
        self.replies.withdraw("a")
        self.assertIsNone(self.shown())


if __name__ == "__main__":
    unittest.main()
