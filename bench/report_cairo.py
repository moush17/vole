# The report of report.exs with Cairo and Pango: python3 bench/report_cairo.py <data> <out.png|out.pdf> <name of the font> <times>
import io, json, math, sys, time
import cairo, gi, numpy

gi.require_version("Pango", "1.0")
gi.require_version("PangoCairo", "1.0")
from gi.repository import Pango, PangoCairo

W, H = 1600, 2400
COLORS = ["2f80ed", "e67e22", "27ae60", "c0392b", "8e44ad", "16a085"]
INK, SOFT = "2b2118", "6b6157"
folder, out, family, times = sys.argv[1:5]


def rgba(color):
    return [int(color.ljust(8, "f")[i : i + 2], 16) / 255 for i in (0, 2, 4, 6)]


data = json.load(open(f"{folder}/report.json"))
pdf = out.endswith(".pdf")
INKS = {color: rgba(color) for color in COLORS + [INK, SOFT, "ffffff", "f6f2ea", "8e44ad80", "1e8449", "e4dccb", "27ae60"]}
images = [cairo.ImageSurface.create_from_png(f"{folder}/{name}") for name in data["images"]]
options = cairo.FontOptions()
options.set_antialias(cairo.ANTIALIAS_GRAY)
options.set_hint_style(cairo.HINT_STYLE_NONE)
options.set_hint_metrics(cairo.HINT_METRICS_OFF)


def fade(a, b):
    g = cairo.LinearGradient(0, 46, 0, 210)
    g.add_color_stop_rgba(0, *rgba(a))
    g.add_color_stop_rgba(1, *rgba(b))
    return g


bar, area = fade("2f80ed", "9ec5f8"), fade("27ae6090", "27ae6008")


def rounded(c, x, y, w, h, r=8):
    c.new_sub_path()
    c.arc(x + w - r, y + r, r, -math.pi / 2, 0)
    c.arc(x + w - r, y + h - r, r, 0, math.pi / 2)
    c.arc(x + r, y + h - r, r, math.pi / 2, math.pi)
    c.arc(x + r, y + r, r, math.pi, math.pi * 1.5)
    c.close_path()


# Cairo has no blur. This one makes the shadow of a size one time, as a mask.
def blurred(w, h, sigma=6, pad=20):
    s = cairo.ImageSurface(cairo.FORMAT_A8, w + 2 * pad, h + 2 * pad)
    c = cairo.Context(s)
    rounded(c, pad, pad, w, h)
    c.fill()
    s.flush()
    kernel = numpy.exp(-(numpy.arange(-18, 19) ** 2) / (2 * sigma**2))
    kernel /= kernel.sum()
    pixels = numpy.ndarray((s.get_height(), s.get_stride()), numpy.uint8, s.get_data())
    a = pixels.astype(numpy.float32)
    for axis in (0, 1):
        a = sum(k * numpy.roll(a, i - 18, axis) for i, k in enumerate(kernel))
    pixels[:] = numpy.rint(a)
    s.mark_dirty()
    return s


masks = {}


def card(c, x, y, w, h):
    if (w, h) not in masks:
        masks[w, h] = blurred(w, h)
    c.set_source_rgba(*rgba("2b211850"))
    c.mask_surface(masks[w, h], x - 20, y - 17)
    rounded(c, x, y, w, h)
    c.set_source_rgba(1, 1, 1, 1)
    c.fill()


# `align` is 0 for left, 0.5 for the middle and 1 for right.
def text(c, words, x, y, size=12, color=INK, align=0):
    c.set_font_size(size)
    c.move_to(x - align * c.text_extents(words).x_advance if align else x, y)
    c.set_source_rgba(*INKS[color])
    c.show_text(words)


def paragraph(c, words, x, y):
    layout = PangoCairo.create_layout(c)
    font = Pango.FontDescription(family)
    font.set_absolute_size(14 * Pango.SCALE)
    layout.set_font_description(font)
    layout.set_width(474 * Pango.SCALE)
    layout.set_text(words, -1)
    c.set_source_rgba(*INKS[INK])
    c.move_to(x, y)
    PangoCairo.show_layout(c, layout)


def grid(c):
    for i in range(5):
        y = 210 - i * 41
        c.move_to(48, y)
        c.line_to(360, y)
    c.set_line_width(1)
    c.set_source_rgba(*INKS["e4dccb"])
    c.stroke()
    for i in range(5):
        text(c, str(i * 250), 42, 214 - i * 41, 10, SOFT, 1)


def chart(c, kind, values, labels):
    if kind == "ring":
        total, at = sum(values), -math.pi / 2
        for i, (v, label) in enumerate(zip(values, labels)):
            to = at + v / total * 2 * math.pi
            c.new_sub_path()
            c.arc(130, 136, 84, at, to)
            c.arc_negative(130, 136, 48, to, at)
            c.close_path()
            c.set_source_rgba(*INKS[COLORS[i]])
            c.fill_preserve()
            c.set_source_rgba(1, 1, 1, 1)
            c.set_line_width(2)
            c.stroke()
            c.set_source_rgba(*INKS[COLORS[i]])
            c.rectangle(246, 70 + i * 24, 12, 12)
            c.fill()
            text(c, f"{label} {math.floor(v * 100 / total + 0.5)}%", 266, 81 + i * 24)
            at = to
        return
    grid(c)
    # A text leaves a point behind, and the next line would start there.
    c.new_path()
    step, first = 52, 50
    if kind == "bars":
        step, first = 26, 63
        for i, v in enumerate(values):
            c.rectangle(54 + i * 26, 210 - v * 0.164, 18, v * 0.164)
        c.set_source(bar)
        c.fill()
    elif kind == "line":
        for i, v in enumerate(values):
            c.line_to(50 + i * 5.2, 210 - v * 0.164)
        curve = c.copy_path()
        c.line_to(50 + 59 * 5.2, 210)
        c.line_to(50, 210)
        c.close_path()
        c.set_source(area)
        c.fill()
        c.append_path(curve)
        c.set_source_rgba(*INKS["27ae60"])
        c.set_line_width(2.5)
        c.set_line_join(cairo.LINE_JOIN_ROUND)
        c.stroke()
        c.set_line_join(cairo.LINE_JOIN_MITER)
    else:
        step = 60
        c.set_source_rgba(*INKS["8e44ad80"])
        for x, y in values:
            c.arc(52 + x * 0.3, 208 - y * 0.16, 3.5, 0, 2 * math.pi)
            c.fill()
    for i, label in enumerate(labels):
        text(c, label, first + i * step, 226, 10, SOFT, 0.5)


def table(c, x, y, rows, n):
    card(c, x, y, 376, 1112)
    for head, at in (("No.", 14), ("Name", 54), ("City", 130), ("Amount", 248), ("Change", 316)):
        text(c, head, x + at, y + 26, 12, SOFT)
    for i in range(0, 50, 2):
        c.rectangle(x + 8, y + 37 + i * 21, 360, 21)
    c.set_source_rgba(*INKS["f6f2ea"])
    c.fill()
    for i, (number, name, city, cents, change) in enumerate(rows):
        base = y + 55 + i * 21
        cents, change = (cents * 7 + n * 9973) % 1_000_000, (change + n * 13) % 200 - 100
        text(c, str(number), x + 14, base)
        text(c, name, x + 54, base)
        text(c, city, x + 130, base)
        text(c, f"{cents // 100}.{cents % 100:02}", x + 292, base, align=1)
        text(c, f"{'-' if change < 0 else '+'}{abs(change) // 10}.{abs(change) % 10}%", x + 362, base, 12, "c0392b" if change < 0 else "1e8449", 1)


def report(c, n):
    c.set_font_options(options)
    c.select_font_face(family)
    c.set_source_rgba(*rgba("f1ece0"))
    c.paint()
    text(c, f"Report {n}", 24, 48, 30)
    for i, one in enumerate(data["charts"]):
        x, y = 24 + i % 4 * 392, 72 + i // 4 * 262
        card(c, x, y, 376, 246)
        c.save()
        c.translate(x, y)
        text(c, one["title"], 16, 26, 14)
        values = one["values"]
        turn = n % len(values)
        chart(c, one["kind"], values[turn:] + values[:turn], one["labels"])
        c.restore()
    card(c, 24, 858, 1552, 164)
    for i, image in enumerate(images):
        c.save()
        c.translate(34 + i % 20 * 77, 868 + i // 20 * 74)
        c.scale(70 / 160, 70 / 160)
        c.set_source_surface(image)
        c.paint()
        c.restore()
    for i, one in enumerate(data["texts"]):
        card(c, 24 + i * 523, 1038, 506, 212)
        paragraph(c, f"{n} {one['text']} {one['text']} {one['text']}", 40 + i * 523, 1052)
    for i in range(4):
        table(c, 24 + i * 392, 1266, data["rows"][i * 50 : i * 50 + 50], n)


page = None if pdf else cairo.ImageSurface(cairo.FORMAT_RGB24, W, H)
results = []
for n in range(1, int(times) + 1):
    start = time.perf_counter()
    file = io.BytesIO()
    surface = cairo.PDFSurface(file, W, H) if pdf else page
    report(cairo.Context(surface), n)
    surface.flush()
    drawn = time.perf_counter()
    surface.finish() if pdf else surface.write_to_png(file)
    done = time.perf_counter()
    open(out if n == 1 else out + ".last", "wb").write(file.getvalue())
    results.append([0, round((drawn - start) * 1e6), round((done - drawn) * 1e6), round((done - start) * 1e6), file.tell()])
print(json.dumps(results))
