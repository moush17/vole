# The report of report.exs with Skia on the processor: python3 bench/report_skia.py <data> <out.png|out.pdf> <font.ttf> <times>
import json, math, sys, time
import skia

W, H = 1600, 2400
COLORS = ["2f80ed", "e67e22", "27ae60", "c0392b", "8e44ad", "16a085"]
INK, SOFT = "2b2118", "6b6157"
folder, out, font_file, times = sys.argv[1:5]


def paint(color, **more):
    n = int(color.ljust(8, "f"), 16)
    return skia.Paint(Color=((n & 255) << 24) | (n >> 8), AntiAlias=True, **more)


data = json.load(open(f"{folder}/report.json"))
pdf = out.endswith(".pdf")
face = skia.Typeface.MakeFromFile(font_file)
fonts = {size: skia.Font(face, size) for size in (10, 12, 14, 30)}
for font in fonts.values():
    font.setSubpixel(True)
    font.setHinting(skia.FontHinting.kNone)
inks = {color: paint(color) for color in COLORS + [INK, SOFT, "ffffff", "f6f2ea", "8e44ad80", "1e8449"]}
images = [skia.Image.MakeFromEncoded(skia.Data.MakeFromFileName(f"{folder}/{name}")).withDefaultMipmaps() for name in data["images"]]
smooth = skia.SamplingOptions(skia.FilterMode.kLinear, skia.MipmapMode.kLinear)
shadow = paint("2b211850", MaskFilter=skia.MaskFilter.MakeBlur(skia.kNormal_BlurStyle, 6))
grid_line = paint("e4dccb", Style=skia.Paint.kStroke_Style, StrokeWidth=1)
line = paint("27ae60", Style=skia.Paint.kStroke_Style, StrokeWidth=2.5, StrokeJoin=skia.Paint.kRound_Join)
edge = paint("ffffff", Style=skia.Paint.kStroke_Style, StrokeWidth=2)


def fade(a, b):
    ends = [skia.Point(0, 46), skia.Point(0, 210)]
    return skia.Paint(AntiAlias=True, Shader=skia.GradientShader.MakeLinear(ends, [paint(a).getColor(), paint(b).getColor()]))


bar, area = fade("2f80ed", "9ec5f8"), fade("27ae6090", "27ae6008")

# The library of Skia for long texts, with HarfBuzz and ICU.
T = skia.textlayout
provider = T.TypefaceFontProvider()
provider.registerTypeface(face, "bench")
collection = T.FontCollection()
collection.setDefaultFontManager(provider)
unicode = skia.Unicodes.ICU.Make()


def paragraph(text, rtl):
    style = T.TextStyle()
    style.setFontFamilies(["bench"])
    style.setFontSize(14)
    style.setColor(inks[INK].getColor())
    how = T.ParagraphStyle()
    how.setTextStyle(style)
    if rtl:
        how.setTextAlign(T.TextAlign.kRight)
        # The package has no way to say the direction of a paragraph, so the text says it.
        text = "\u2067" + text
    builder = T.ParagraphBuilder.make(how, collection, unicode)
    builder.pushStyle(style)
    builder.addText(text)
    done = builder.Build()
    done.layout(474)
    return done


def card(c, x, y, w, h):
    c.drawRRect(skia.RRect.MakeRectXY(skia.Rect.MakeXYWH(x, y + 3, w, h), 8, 8), shadow)
    c.drawRRect(skia.RRect.MakeRectXY(skia.Rect.MakeXYWH(x, y, w, h), 8, 8), inks["ffffff"])


# `align` is 0 for left, 0.5 for the middle and 1 for right.
def text(c, words, x, y, size=12, color=INK, align=0):
    font = fonts[size]
    c.drawString(words, x - align * font.measureText(words) if align else x, y, font, inks[color])


def grid(c):
    for i in range(5):
        y = 210 - i * 41
        c.drawLine(48, y, 360, y, grid_line)
        text(c, str(i * 250), 42, y + 4, 10, SOFT, 1)


def chart(c, kind, values, labels):
    if kind == "ring":
        total, at = sum(values), -90
        for i, (v, label) in enumerate(zip(values, labels)):
            turn = v / total * 360
            path = skia.Path()
            path.arcTo(skia.Rect.MakeLTRB(46, 52, 214, 220), at, turn, True)
            path.arcTo(skia.Rect.MakeLTRB(82, 88, 178, 184), at + turn, -turn, False)
            path.close()
            c.drawPath(path, inks[COLORS[i]])
            c.drawPath(path, edge)
            c.drawRect(skia.Rect.MakeXYWH(246, 70 + i * 24, 12, 12), inks[COLORS[i]])
            text(c, f"{label} {math.floor(v * 100 / total + 0.5)}%", 266, 81 + i * 24)
            at += turn
        return
    grid(c)
    step, first = 52, 50
    if kind == "bars":
        step, first = 26, 63
        for i, v in enumerate(values):
            c.drawRect(skia.Rect.MakeXYWH(54 + i * 26, 210 - v * 0.164, 18, v * 0.164), bar)
    elif kind == "line":
        points = [skia.Point(50 + i * 5.2, 210 - v * 0.164) for i, v in enumerate(values)]
        c.drawPath(skia.Path.Polygon([skia.Point(50, 210)] + points + [skia.Point(50 + 59 * 5.2, 210)], True), area)
        c.drawPath(skia.Path.Polygon(points, False), line)
    else:
        step = 60
        for x, y in values:
            c.drawCircle(52 + x * 0.3, 208 - y * 0.16, 3.5, inks["8e44ad80"])
    for i, label in enumerate(labels):
        text(c, label, first + i * step, 226, 10, SOFT, 0.5)


def table(c, x, y, rows, n):
    card(c, x, y, 376, 1112)
    for head, at in (("No.", 14), ("Name", 54), ("City", 130), ("Amount", 248), ("Change", 316)):
        text(c, head, x + at, y + 26, 12, SOFT)
    for i in range(0, 50, 2):
        c.drawRect(skia.Rect.MakeXYWH(x + 8, y + 37 + i * 21, 360, 21), inks["f6f2ea"])
    for i, (number, name, city, cents, change) in enumerate(rows):
        base = y + 55 + i * 21
        cents, change = (cents * 7 + n * 9973) % 1_000_000, (change + n * 13) % 200 - 100
        text(c, str(number), x + 14, base)
        text(c, name, x + 54, base)
        text(c, city, x + 130, base)
        text(c, f"{cents // 100}.{cents % 100:02}", x + 292, base, align=1)
        text(c, f"{'-' if change < 0 else '+'}{abs(change) // 10}.{abs(change) % 10}%", x + 362, base, 12, "c0392b" if change < 0 else "1e8449", 1)


def report(c, n):
    c.drawColor(paint("f1ece0").getColor())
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
        c.drawImageRect(image, skia.Rect.MakeXYWH(34 + i % 20 * 77, 868 + i // 20 * 74, 70, 70), smooth)
    for i, one in enumerate(data["texts"]):
        card(c, 24 + i * 523, 1038, 506, 212)
        paragraph(f"{n} {one['text']} {one['text']} {one['text']}", one["rtl"]).paint(c, 40 + i * 523, 1052)
    for i in range(4):
        table(c, 24 + i * 392, 1266, data["rows"][i * 50 : i * 50 + 50], n)


surface = None if pdf else skia.Surface.MakeRasterN32Premul(W, H)
results = []
for n in range(1, int(times) + 1):
    start = time.perf_counter()
    if pdf:
        stream = skia.DynamicMemoryWStream()
        with skia.PDF.MakeDocument(stream) as document:
            with document.page(W, H) as canvas:
                report(canvas, n)
            drawn = time.perf_counter()
        file = stream.detachAsData()
    else:
        report(surface.getCanvas(), n)
        drawn = time.perf_counter()
        file = surface.makeImageSnapshot().encodeToData(skia.kPNG, 100)
    done = time.perf_counter()
    open(out if n == 1 else out + ".last", "wb").write(bytes(file))
    results.append([0, round((drawn - start) * 1e6), round((done - drawn) * 1e6), round((done - start) * 1e6), file.size()])
print(json.dumps(results))
