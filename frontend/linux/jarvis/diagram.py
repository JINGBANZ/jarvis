"""Lays out and draws a reply's diagram the way the macOS app does: boxes in ranks, joined by square arrows."""

from dataclasses import dataclass, replace
from math import hypot, pi

from gi.repository import Pango, PangoCairo


@dataclass(frozen=True)
class Box:
    x: float
    y: float
    width: float
    height: float

    right = property(lambda self: self.x + self.width)
    bottom = property(lambda self: self.y + self.height)
    center_x = property(lambda self: self.x + self.width / 2)
    center_y = property(lambda self: self.y + self.height / 2)

    def grown(self, by_x, by_y):
        return Box(self.x - by_x, self.y - by_y, self.width + 2 * by_x, self.height + 2 * by_y)

    def meets(self, other):
        return self.x < other.right and other.x < self.right and self.y < other.bottom and other.y < self.bottom

    def turned(self):
        return Box(self.y, self.x, self.height, self.width)


@dataclass
class Arrow:
    points: list
    label: tuple


class Drawing:
    """The diagram at the largest readable size for the room there is. It may be taller than that room."""

    def __init__(self, context, graph, width, height):
        self._graph, self._context = graph, context
        self._fit(15, width)
        for size in (14, 13):
            if len(graph["nodes"]) < 5 or self._plan.width <= width and self._plan.height <= height:
                break
            best = self.__dict__.copy()
            self._fit(size, width)
            if self._plan.height >= best["_plan"].height:
                self.__dict__ = best
        self._scale = max(1, min(max(1, width) / self._plan.width, max(1, height) / self._plan.height))
        self._left = max(0, width - self._plan.width * self._scale) / 2
        self.height = self._plan.height * self._scale

    def _fit(self, size, room):
        ratio = size / 15
        self._size, self._label_size, self._padding = size, (size + 9) / 2, 8 * ratio
        margin = min(16 * ratio, max(0, (room - 1) / 2))
        width = min(144 * ratio, max(1, room - margin * 2))
        label_width = min(100 * ratio, max(1, room - self._padding * 2))

        def plan(box_width, label_width):
            boxes = max(36 * ratio, self._tallest(self._graph["nodes"], box_width - self._padding * 2, size)
                        + self._padding * 2)
            self._label = label_width, max(20 * ratio, self._tallest(self._graph["edges"], label_width, self._label_size))
            return Plan(self._graph, room, (width, boxes), self._label, margin)

        self._plan = plan(width, label_width)
        narrowest = min(box.width for box in self._plan.boxes.values())
        if narrowest < width:
            self._plan = plan(narrowest, min(label_width, narrowest))

    def _tallest(self, things, width, size):
        return max((self._layout(thing["label"], width, size).get_pixel_size().height
                    for thing in things if thing.get("label")), default=0)

    def _layout(self, text, width, size):
        layout = Pango.Layout(self._context)
        font = Pango.FontDescription(self._context.get_font_description().get_family())
        font.set_weight(Pango.Weight.MEDIUM)
        font.set_absolute_size(size * Pango.SCALE)
        layout.set_font_description(font)
        layout.set_alignment(Pango.Alignment.CENTER)
        layout.set_width(int(max(1, width) * Pango.SCALE))
        layout.set_wrap(Pango.WrapMode.WORD_CHAR)
        layout.set_text(text, -1)
        return layout

    def draw(self, cr, x, y):
        cr.save()
        cr.translate(x + self._left, y)
        cr.scale(self._scale, self._scale)
        edges = list(zip(self._graph["edges"], self._plan.arrows))
        for edge, arrow in edges:
            self._draw_arrow(cr, edge, arrow.points)
        width, height = self._label
        for edge, arrow in edges:
            if edge.get("label"):
                left = min(max(0, arrow.label[0] - width / 2), max(0, self._plan.width - width))
                color = _rgb(edge)
                ground = 0.9 if edge.get("color") and _brightness(color) < 0.5 else 0.1
                self._draw_text(cr, edge["label"], Box(left, arrow.label[1] - height / 2, width, height),
                                self._label_size, color if edge.get("color") else (1, 1, 1), (ground,) * 3)
        for node in self._graph["nodes"]:
            box = self._plan.boxes[node["id"]]
            rounded(cr, box.x, box.y, box.width, box.height, 7)
            cr.set_source_rgb(0.12, 0.22, 0.30)
            cr.fill_preserve()
            cr.set_source_rgb(0.4, 0.75, 0.9)
            cr.set_line_width(1.5)
            cr.stroke()
            self._draw_text(cr, node["label"], box.grown(-self._padding, -self._padding), self._size, (1, 1, 1))
        cr.restore()

    def _draw_text(self, cr, text, box, size, color, ground=None):
        layout = self._layout(text, box.width, size)
        height = layout.get_pixel_size().height
        top = box.center_y - height / 2
        if ground:
            ink = layout.get_pixel_extents().logical_rect
            rounded(cr, box.x + ink.x - 3, top, ink.width + 6, height, 3)
            cr.set_source_rgb(*ground)
            cr.fill()
        cr.set_source_rgb(*color)
        cr.move_to(box.x, top)
        PangoCairo.show_layout(cr, layout)

    @staticmethod
    def _draw_arrow(cr, edge, points):
        cr.set_source_rgb(*_rgb(edge))
        cr.set_line_width(edge["width"])
        cr.set_dash([6, 4] if edge["dashed"] else [])
        cr.move_to(*points[0])
        for point in points[1:]:
            cr.line_to(*point)
        cr.stroke()
        (from_x, from_y), (x, y) = points[-2:]
        length = hypot(x - from_x, y - from_y)
        if length:
            dx, dy = (x - from_x) / length, (y - from_y) / length
            cr.set_dash([])
            cr.move_to(x - dx * 8 - dy * 5, y - dy * 8 + dx * 5)
            cr.line_to(x, y)
            cr.line_to(x - dx * 8 + dy * 5, y - dy * 8 - dx * 5)
            cr.stroke()


class Plan:
    """Where every box and arrow goes. Ranks run down, or to the right when that was asked for and fits."""

    def __init__(self, graph, room, box, label, margin):
        nodes, edges = [node["id"] for node in graph["nodes"]], graph["edges"]
        rank = _ranks(nodes, edges)
        groups = _ordered([[node for node in nodes if rank[node] == level]
                           for level in range(max(rank.values()) + 1)], edges)
        backwards = [edge for edge in edges if rank[edge["to"]] <= rank[edge["from"]]]

        def gaps(rows, extent):
            """Room below each row for the labels of the arrows that leave it."""
            labels = [max(sum(edge["from"] == node and "label" in edge for edge in edges) for node in row) for row in rows]
            return [max(28, count * (extent + 8) + 8) + 16 for count in labels]

        broadest = max(map(len, groups))
        columns_gaps = gaps(groups, label[0])
        jumps = sum(rank[edge["to"]] != rank[edge["from"]] + 1 for edge in edges)
        self.width = margin * 2 + len(groups) * box[0] + sum(columns_gaps[:-1]) + (columns_gaps[-1] if backwards else 0)
        self.height = margin * 2 + broadest * (box[1] + 16) - 16 + jumps * 8
        self.horizontal = graph["direction"] == "right" and self.width <= room
        if self.horizontal:
            self.boxes, x = {}, margin
            for group, gap in zip(groups, columns_gaps):
                top = (self.height - len(group) * (box[1] + 16) + 16) / 2
                for index, node in enumerate(group):
                    self.boxes[node] = Box(x, top + index * (box[1] + 16), *box)
                x += box[0] + gap
        else:
            self._stack(groups, edges, backwards, room, box, label, margin, gaps)
        self._route(edges, label)

    def _stack(self, groups, edges, backwards, room, box, label, margin, gaps):
        compact = max(map(len, groups)) <= 3 and room >= 300
        between, narrowest = (12, min(box[0], 80)) if compact else (24, box[0])
        gutters = room >= box[0] + 2 * (label[0] + 24)
        left = label[0] + 24 if gutters and backwards else margin

        def fitting(right):
            return max(1, int((room - left - right + between) / (narrowest + between)))

        columns = min(max(map(len, groups)), fitting(margin))
        while True:
            rows = [group[start:start + columns] for group in groups for start in range(0, len(group), columns)]
            row_of = {node: index for index, row in enumerate(rows) for node in row}
            outside = sum(row_of[edge["to"]] != row_of[edge["from"]] + 1 for edge in edges)
            right = (label[0] + 24 if gutters and outside else margin) + outside * 8
            if fitting(right) >= columns:
                break
            columns = fitting(right)
        # The outer lanes come first, so arrows that go back stay inside the pane.
        right = min(right, max(margin, room - box[0] - left))
        width = min(box[0], max(1, (room - left - right - (columns - 1) * between) / columns))
        self.width = left + right + columns * (width + between) - between

        def centered(center):
            return min(self.width - right - width, max(left, center - width / 2))

        self.boxes, y = {}, margin
        for row, gap in zip(rows, gaps(rows, label[1])):
            start = (self.width - right + left - len(row) * (width + between) + between) / 2
            for index, node in enumerate(row):
                x = start + index * (width + between)
                parents = [self.boxes[edge["from"]].center_x for edge in edges
                           if edge["to"] == node and edge["from"] in self.boxes]
                if len(row) == 1 and parents:
                    x = centered(sum(parents) / len(parents))
                self.boxes[node] = Box(x, y, width, box[1])
            y += box[1] + gap
        self.height = y + margin - (0 if any(edge["from"] in rows[-1] for edge in edges) else gap)
        for row in reversed(rows):
            for node in row:
                here = self.boxes[node]
                children = [child for child in (self.boxes[edge["to"]] for edge in edges if edge["from"] == node)
                            if child.y > here.bottom]
                if children and len({child.y for child in children}) == 1:
                    moved = replace(here, x=centered(sum(child.center_x for child in children) / len(children)))
                    if not any(self.boxes[other].grown(between / 2, 0).meets(moved) for other in row if other != node):
                        self.boxes[node] = moved

    def _route(self, edges, label):
        """Worked out as if ranks ran down; a diagram that runs to the right is turned before and after."""
        boxes = {node: box.turned() for node, box in self.boxes.items()} if self.horizontal else self.boxes
        extent = label[0] if self.horizontal else label[1]
        breadth = self.height if self.horizontal else self.width
        inner_left, inner_right = min(box.x for box in boxes.values()), max(box.right for box in boxes.values())

        def shift(box):
            row = sorted((other for other in boxes.values() if other.y == box.y), key=lambda other: other.x)
            return row.index(box) * 8 / max(1, len(row) - 1)

        drafts = []
        for index, edge in enumerate(edges):
            source, target = boxes[edge["from"]], boxes[edge["to"]]
            start, end = (source.center_x, source.bottom), (target.center_x, target.y)
            earlier = sum(other["from"] == edge["from"] and "label" in other for other in edges[:index])
            siblings = [boxes[other["to"]] for other in edges if other["from"] == edge["from"]]
            split = (not self.horizontal and len(siblings) > 1
                     and all(sibling.y == target.y and sibling.y > source.bottom for sibling in siblings)
                     and sum(other["to"] == edge["to"] for other in edges) == 1)
            offset = 4 + (earlier + 0.5) * (extent + 8) if "label" in edge else 12
            track = start[1] + (12 if split else offset + shift(source))
            path = [start, (start[0], track), (end[0], track), end]
            blocked = any(_segment(a, b).meets(box.grown(-1, -1)) for node, box in boxes.items()
                          if node not in (edge["from"], edge["to"]) for a, b in zip(path, path[1:]))
            place = (end[0], track + label[1] / 2 + 8) if split and not blocked else (start[0], track)
            drafts.append((edge, target, path, track, place, blocked or end[1] <= track, target.y <= source.y,
                           end[1] - 12 + shift(target)))

        around = sum(draft[5] for draft in drafts)
        lanes, returns, labels, self.arrows = 0, 0, [], []
        for edge, target, path, track, place, outside, returning, arrival in drafts:
            if outside:
                gutter = inner_left if returning else breadth - inner_right
                roomy = not self.horizontal and gutter >= label[0] + 16
                if returning:
                    lane = max(4, (inner_left / 2 if roomy else inner_left - 8) - returns * 4)
                    returns += 1
                else:
                    if roomy:
                        spacing = min(8, max(0, gutter - label[0] - 16) / max(1, around - 1))
                        lane = inner_right + label[0] / 2 + 8 + lanes * spacing
                    else:
                        spacing = min(8, max(0, breadth - 12 - inner_right) / max(1, around - 1))
                        lane = min(breadth - 4, inner_right + 8 + lanes * spacing)
                    lanes += 1
                if roomy and "label" in edge:
                    top = min(track, arrival) + label[1] / 2 + 4
                    bottom = max(track, arrival) - label[1] / 2 - 4
                    y = (top + bottom) / 2
                    while y <= bottom:
                        spot = Box(lane - label[0] / 2, y - label[1] / 2, label[0], label[1] + 8)
                        if not any(spot.meets(taken) for taken in labels):
                            labels.append(spot)
                            place = lane, y
                            break
                        y += label[1] + 8
                start, end = path[0], path[-1]
                path = [start, (start[0], track), (lane, track), (lane, arrival), (end[0], arrival), end]
                side = (target.x if returning else target.right, target.center_y)
                approach = Box(min(lane, side[0]), side[1] - 0.5, abs(side[0] - lane), 1)
                if not self.horizontal and not any(
                        approach.meets(box.grown(-1, -1)) for box in boxes.values() if box is not target):
                    path = [start, (start[0], track), (lane, track), (lane, side[1]), side]
            path = _straightened(path)
            if self.horizontal:
                path, place = [point[::-1] for point in path], place[::-1]
            self.arrows.append(Arrow(path, place))


def _ranks(nodes, edges):
    remaining, ranks = list(nodes), {}
    while remaining:
        # In a cycle the first node listed goes first, and the arrow that closes it points back.
        ready = next((node for node in remaining
                      if all(edge["from"] in ranks for edge in edges if edge["to"] == node)), remaining[0])
        ranks[ready] = max((ranks[edge["from"]] + 1 for edge in edges
                            if edge["to"] == ready and edge["from"] in ranks), default=0)
        remaining.remove(ready)
    return ranks


def _ordered(groups, edges):
    """Moves every node towards the middle of what points to it, which avoids most crossings."""
    for above, group in zip(groups, groups[1:]):
        def middle(item, above=above):
            parents = [above.index(edge["from"]) for edge in edges if edge["to"] == item[1] and edge["from"] in above]
            return sum(parents) / len(parents) if parents else item[0]

        group[:] = [node for _, node in sorted(enumerate(group), key=middle)]
    return groups


def _segment(a, b):
    return Box(min(a[0], b[0]), min(a[1], b[1]), max(0.1, abs(a[0] - b[0])), max(0.1, abs(a[1] - b[1])))


def _straightened(path):
    points = []
    for point in path:
        if points and points[-1] == point:
            continue
        if len(points) > 1:
            (ax, ay), (bx, by) = points[-2:]
            if (ax == bx == point[0] and (by - ay) * (point[1] - by) >= 0
                    or ay == by == point[1] and (bx - ax) * (point[0] - bx) >= 0):
                points.pop()
        points.append(point)
    return points


def _rgb(edge):
    color = edge.get("color")
    return tuple(int(color[index:index + 2], 16) / 255 for index in (1, 3, 5)) if color else (0.75, 0.75, 0.75)


def _brightness(color):
    return 0.299 * color[0] + 0.587 * color[1] + 0.114 * color[2]


def rounded(cr, x, y, width, height, radius):
    if not radius:
        cr.rectangle(x, y, width, height)
        return
    cr.new_sub_path()
    for corner_x, corner_y, turn in ((x + width - radius, y + radius, -pi / 2), (x + width - radius, y + height - radius, 0),
                                     (x + radius, y + height - radius, pi / 2), (x + radius, y + radius, pi)):
        cr.arc(corner_x, corner_y, radius, turn, turn + pi / 2)
    cr.close_path()
