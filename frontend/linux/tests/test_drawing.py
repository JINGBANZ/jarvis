import itertools
import random
import unittest

import cairo
import jarvis  # noqa: F401  picks the versions of the libraries below
from gi.repository import PangoCairo

from jarvis.diagram import Plan
from jarvis.document import Document, _shares

SURFACE = cairo.ImageSurface(cairo.FORMAT_ARGB32, 800, 2000)
CONTEXT = PangoCairo.create_context(cairo.Context(SURFACE))


def draw(markdown, graph=None, width=500, height=300):
    page = Document(markdown, graph).fit(CONTEXT, width, height, 18)
    page.draw(cairo.Context(SURFACE))
    return page


class DocumentTest(unittest.TestCase):
    def test_every_kind_of_block_draws(self):
        page = draw("# Title\n\ntext **bold *both*** `a<b` ~~no~~ [link](http://x) a<br>b ![pic](y)\n\n"
                    "1. one\n   - inner\n2. two\n\n> quote\n\n---\n\n```diff\n-a\n+b\n```\n\n    indented\n\n"
                    "| a | b |\n|--|:-:|\n| `x\\|y` | 2 |\n\n<b>html</b>\n")
        self.assertGreater(page.height, 200)

    def test_text_that_looks_like_markup_shows_as_written(self):
        for text in ("List<Integer> & Map<K, V>", "a &lt; b", "</span>", "x < y > z", "*", "", "```", "|", "```python\n'<&\"\n```"):
            with self.subTest(text):
                draw(text)

    def test_text_shrinks_until_it_fits(self):
        short, long = draw("one line"), draw("\n\n".join(["a paragraph of some length"] * 9))
        self.assertLess(long._size, short._size)
        self.assertLessEqual(long.height, 300)

    def test_columns_share_what_the_narrow_ones_leave(self):
        self.assertEqual(_shares([50, 60], 200), [50, 60])
        self.assertEqual(_shares([50, 500, 400], 350), [50, 150, 150])


class DiagramTest(unittest.TestCase):
    def test_boxes_stay_apart_and_arrows_stay_inside(self):
        chance = random.Random(7)
        for round_ in range(300):
            count = chance.randint(2, 9)
            nodes = [{"id": str(index), "label": f"Node {index}"} for index in range(count)]
            pairs = chance.sample([(a, b) for a, b in itertools.permutations(range(count), 2)], min(count + 2, count * (count - 1)))
            edges = [{"from": str(a), "to": str(b), "dashed": False, "width": 1.5}
                     | ({"label": "label"} if chance.random() < 0.4 else {}) for a, b in pairs]
            graph = {"direction": chance.choice(["right", "down"]), "nodes": nodes, "edges": edges}
            room = chance.choice([230, 320, 520, 900])
            with self.subTest(round=round_, room=room, graph=graph):
                plan = Plan(graph, room, (144, 36), (100, 20), 16)
                for a, b in itertools.combinations(plan.boxes.values(), 2):
                    self.assertFalse(a.meets(b))
                for box in plan.boxes.values():
                    self.assertTrue(box.x >= 0 and box.y >= 0 and box.right <= plan.width and box.bottom <= plan.height)
                for x, y in (point for arrow in plan.arrows for point in arrow.points):
                    self.assertTrue(0 <= x <= plan.width and 0 <= y <= plan.height, (x, y, plan.width, plan.height))
                draw("```mermaid\nx\n```", graph, room)


if __name__ == "__main__":
    unittest.main()
