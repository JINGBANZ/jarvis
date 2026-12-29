"""Lays out and draws a reply's Markdown detail."""

import re
from html import escape

from gi.repository import Pango, PangoCairo
from markdown_it import MarkdownIt
from markdown_it.tree import SyntaxTreeNode

from . import diagram

SMALLEST = 12
MARGIN = 14
MONO = "Monospace"

TEXT, CODE, RULE = (1, 1, 1, 0.86), (0.94, 0.94, 0.94, 1), (1, 1, 1, 0.28)
CODE_PANEL, ADDED = (1, 1, 1, 0.05), (0.25, 0.18, 0.07, 1)

_HEADINGS = {"h1": 1.3, "h2": 1.18, "h3": 1.08}
_ALIGN = {"text-align:center": Pango.Alignment.CENTER, "text-align:right": Pango.Alignment.RIGHT}

_HASH_COMMENTS = {
    "python", "py", "python3", "ruby", "rb", "shell", "sh", "bash", "zsh", "fish",
    "perl", "pl", "yaml", "yml", "toml", "r", "make", "makefile", "cmake", "dockerfile",
}
_REST = (
    r"""|(?P<string>"(?:\\.|[^"\\\r\n])*"|'(?:\\.|[^'\\\r\n])*')"""
    r"|\b(?P<keyword>func|def|let|var|const|return|if|else|for|while|in|class|struct|enum|guard|import|from|public"
    r"|private|static|new|nil|null|true|false|None|True|False|async|await|throw|try|catch|break|continue)\b"
    r"|\b(?P<number>\d+(?:\.\d+)?)\b"
)
_SLASH, _HASH = re.compile(r"(?P<comment>//[^\n]*)" + _REST), re.compile(r"(?P<comment>//[^\n]*|#[^\n]*)" + _REST)
_COLORS = {"comment": "#9ebdad", "string": "#b0e0a6", "keyword": "#d1b8ff", "number": "#ffcf91"}

_parser = MarkdownIt("commonmark").enable(["table", "strikethrough"])


class Document:
    """A reply's detail, ready to be laid out at any width."""

    def __init__(self, markdown, graph):
        self._graph = graph
        self._tree = SyntaxTreeNode(_parser.parse(markdown or ""))

    def fit(self, context, width, height, largest, smallest=SMALLEST):
        """The biggest text that needs no scrolling, or else the smallest. A diagram scrolls instead."""
        if self._graph:
            text = Page(context, width, largest, self._graph).lay_out(self._tree)
            return Page(context, width, largest, self._graph, height - text.height).lay_out(self._tree)
        for size in range(largest, smallest - 1, -1):
            page = Page(context, width, size).lay_out(self._tree)
            if page.fits and page.height <= height:
                break
        return page


class Page:
    """`graph` replaces the Mermaid source it was made from. Without `room` for it, only the text is laid out."""

    def __init__(self, context, width, size, graph=None, room=None):
        self.height, self.fits = MARGIN, True
        self._context, self._width, self._size = context, width, size
        self._graph, self._room = graph, room
        self._sans = context.get_font_description().get_family()
        self._marks = []  # what to draw, each a function of the Cairo context

    def draw(self, cr):
        for mark in self._marks:
            mark(cr)

    def lay_out(self, tree):
        for node in tree.children:
            self._block(node, MARGIN, self._width - 2 * MARGIN)
        self.height += MARGIN - self._gap
        return self

    @property
    def _gap(self):
        return round(self._size * 0.6)

    def _block(self, node, x, width, tight=False):
        """Adds one block below the others, with a gap after it."""
        match node.type:
            case "paragraph" | "heading":
                scale = _HEADINGS.get(node.tag, 1)
                weight = Pango.Weight.SEMIBOLD if node.type == "heading" else Pango.Weight.NORMAL
                self._text(_inline(node.children[0]), x, width, scale, weight)
            case "bullet_list" | "ordered_list":
                self._list(node, x, width)
                return
            case "fence" if self._graph and node.info.strip() == "mermaid":
                self._diagram(x, width)
            case "fence" | "code_block":
                self._code(node, x, width)
            case "table":
                self._table(node, x, width)
            case "blockquote":
                top = self.height
                for child in node.children:
                    self._block(child, x + self._size, width - self._size)
                self._fill(RULE, x, top, 3, self.height - self._gap - top)
                return
            case "hr":
                self._fill(RULE, x, self.height + self._gap // 2, width, 1)
                self.height += self._gap
            case "html_block":
                self._text(_breaks(node.content.strip()), x, width)
        self.height += self._gap // 3 if tight else self._gap

    def _list(self, node, x, width):
        number = int(node.attrs.get("start", 1))
        indent = round(self._size * (1.2 if node.type == "bullet_list" else 1.8))
        for item in node.children:
            marker = "•" if node.type == "bullet_list" else f"{number}."
            self._mark(self._layout(marker), x, self.height)
            top = self.height
            for child in item.children:
                self._block(child, x + indent, width - indent, tight=child.hidden)
            self.height = max(self.height, top + self._gap)
            number += 1
        self.height += self._gap - self._gap // 3

    def _diagram(self, x, width):
        graph, self._graph = self._graph, None  # Only the first one was parsed.
        if self._room is not None:
            drawing, top = diagram.Drawing(self._context, graph, width, self._room), self.height
            self._marks.append(lambda cr: drawing.draw(cr, x, top))
            self.height += drawing.height

    def _code(self, node, x, width):
        language = (node.info or "").split(" ")[0].lower()
        source = node.content.strip("\n")
        layout = self._layout(_diff(source) if language == "diff" else _highlighted(source, language), family=MONO)
        self.fits &= layout.get_pixel_size().width <= width - 20
        layout.set_width((width - 20) * Pango.SCALE)
        layout.set_wrap(Pango.WrapMode.WORD_CHAR)
        height = layout.get_pixel_size().height
        self._fill(CODE_PANEL, x, self.height, width, height + 14, radius=6)
        self._mark(layout, x + 10, self.height + 7, CODE)
        self.height += height + 14

    def _table(self, node, x, width):
        rows = [[self._layout(_inline(cell.children[0]), weight=weight) for cell in row.children]
                for part, weight in zip(node.children, (Pango.Weight.SEMIBOLD, Pango.Weight.NORMAL))
                for row in part.children]
        gap = self._size
        natural = [max(cell.get_pixel_size().width for cell in column) + 1 for column in zip(*rows)]
        widths = _shares(natural, width - gap * (len(natural) - 1))
        aligned = [_ALIGN.get(cell.attrs.get("style"), Pango.Alignment.LEFT) for cell in node.children[0].children[0].children]
        for index, row in enumerate(rows):
            left, height = x, 0
            for cell, column, alignment in zip(row, widths, aligned):
                cell.set_width(column * Pango.SCALE)
                cell.set_wrap(Pango.WrapMode.WORD_CHAR)
                cell.set_alignment(alignment)
                self._mark(cell, left, self.height + 4)
                left += column + gap
                height = max(height, cell.get_pixel_size().height + 8)
            self.height += height
            if index < len(rows) - 1:
                self._fill(RULE if index == 0 else (1, 1, 1, 0.1), x, self.height, left - gap - x, 1)

    def _text(self, markup, x, width, scale=1, weight=Pango.Weight.NORMAL):
        layout = self._layout(markup, scale, weight)
        layout.set_width(width * Pango.SCALE)
        layout.set_wrap(Pango.WrapMode.WORD_CHAR)
        self._mark(layout, x, self.height)
        self.height += layout.get_pixel_size().height

    def _layout(self, markup, scale=1, weight=Pango.Weight.NORMAL, family=None):
        layout = Pango.Layout(self._context)
        font = Pango.FontDescription(family or self._sans)
        font.set_absolute_size((self._size - (family == MONO)) * scale * Pango.SCALE)
        font.set_weight(weight)
        layout.set_font_description(font)
        layout.set_markup(markup, -1)
        return layout

    def _mark(self, layout, x, y, color=TEXT):
        def draw(cr):
            cr.set_source_rgba(*color)
            cr.move_to(x, y)
            PangoCairo.show_layout(cr, layout)

        self._marks.append(draw)

    def _fill(self, color, x, y, width, height, radius=0):
        def draw(cr):
            cr.set_source_rgba(*color)
            diagram.rounded(cr, x, y, width, height, radius)
            cr.fill()

        self._marks.append(draw)


def _inline(node):
    """Pango markup for a run of text."""
    parts = []
    for child in node.children:
        match child.type:
            case "text" | "text_special":
                parts.append(escape(child.content))
            case "code_inline":
                parts.append(f'<span font_family="{MONO}" size="94%" alpha="94%">{escape(child.content)}</span>')
            case "strong":
                inner = _inline(child)
                color = ' color="#80d9ee"' if inner in ("Ask AI", "Ask AI:") else ""
                parts.append(f'<span weight="semibold"{color}>{inner}</span>')
            case "em":
                parts.append(f"<i>{_inline(child)}</i>")
            case "s":
                parts.append(f"<s>{_inline(child)}</s>")
            case "link":
                parts.append(_inline(child))
            case "image":
                parts.append(escape(child.content))
            case "softbreak":
                parts.append(" ")
            case "hardbreak":
                parts.append("\n")
            case "html_inline":
                parts.append(_breaks(child.content))
    return "".join(parts)


def _breaks(html):
    """Only `<br>` is a tag here; anything else shows as written, because `List<Integer>` looks like HTML too."""
    return "\n".join(escape(part) for part in re.split(r"<br\s*/?>", html, flags=re.IGNORECASE))


def _highlighted(source, language):
    """One pass, so keywords inside strings and comments keep the color of what they are in."""
    out, end = [], 0
    for match in (_HASH if language in _HASH_COMMENTS else _SLASH).finditer(source):
        out.append(escape(source[end:match.start()]))
        out.append(f'<span color="{_COLORS[match.lastgroup]}">{escape(match.group())}</span>')
        end = match.end()
    return "".join(out) + escape(source[end:])


def _diff(source):
    looks = {"+": 'background="#402e12"', "-": 'alpha="45%" strikethrough="true"'}
    return "\n".join(f"<span {looks[line[0]]}>{escape(line)}</span>" if line[:1] in looks else escape(line)
                     for line in source.split("\n"))


def _shares(natural, space):
    """Columns that fit keep their width; the others split what is left."""
    widths, waiting = {}, set(range(len(natural)))
    while waiting:
        fair = max(1, space // len(waiting))
        settled = {column for column in waiting if natural[column] <= fair}
        for column in settled or waiting:
            widths[column] = min(natural[column], fair)
            space -= widths[column]
        waiting = waiting - settled if settled else set()
    return [widths[column] for column in range(len(natural))]
