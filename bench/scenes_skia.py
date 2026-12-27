# The scenes of scenes.exs with Skia: python3 bench/scenes_skia.py <folder> <font.ttf> <frames> <gl|raster> <0|4|dynamic> <scene>...
# gl is Ganesh on OpenGL, and needs glfw for a hidden window and PyOpenGL for the clock of the card. 0 or 4 is the count of samples for each pixel of the target. dynamic is the dynamic MSAA of Ganesh: more samples only where a path needs them.
# BENCH_BUSY=<ms>: the card works that long before each frame, see scenes.py.
# For each scene it prints a line of JSON with a list for each frame, all in milliseconds:
#   make: Python makes a skia.Picture of the frame. A program in C++ does not have most of this time. draw: Skia plays it and gives its work to the card. card: the time of the card.
import json, math, os, sys, time
import skia

folder, font_file, frames, backend, samples = sys.argv[1:6]
W, H = 1920, 1080
LETTERS = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"
WORDS = "all human beings are born free and equal in dignity and rights they are endowed with reason and conscience and should act towards one another in a spirit of brotherhood".split()
os.makedirs(folder, exist_ok=True)


# The same numbers from 0 to 1 as in scenes.exs.
def u(i, k):
    v = math.sin(i * 12.9898 + k * 78.233) * 43758.5453
    return v - math.floor(v)


def paint(color, **more):
    n = int(color.ljust(8, "f"), 16)
    return skia.Paint(Color=((n & 255) << 24) | (n >> 8), AntiAlias=True, **more)


INK, WHITE, BACK = paint("2b2118"), paint("ffffff"), paint("f1ece0").getColor()
COLORS = [paint(c) for c in ("c0392b", "0a5a61", "8e6c1f", "2b2118", "4b6b2f", "6a3f7a")]
face = skia.Typeface.MakeFromFile(font_file)


def places(numbers, far):
    return [(u(i, 2), u(i, 3), 6.28 * u(i, 4), 4 * u(i, 5) - 2, far * u(i, 6)) for i in numbers]


def move(x, y, a, speed, far, t):
    return 40 + 1840 * x + far * math.cos(t + a), 40 + 1000 * y + far * math.sin(t + a), a + speed * t


# Each scene is a function that makes what stays, and gives a function that draws one moment.
def curves():
    shapes = []
    for s in range(100):
        points = [(r * math.cos(j * math.pi / 8), r * math.sin(j * math.pi / 8)) for j in range(16) for r in [13 + 8 * u(s * 16 + j, 1)]]
        middles = [((x + a) / 2, (y + b) / 2) for (x, y), (a, b) in zip(points, points[1:] + points[:1])]
        path = skia.Path()
        path.moveTo(*middles[-1])
        for (x, y), (a, b) in zip(points, middles):
            path.quadTo(x, y, a, b)
        path.close()
        shapes.append((path, COLORS[s % 6], places(range(s * 100, s * 100 + 100), 15)))

    return shapes


# With dynamic, the 100 places of a shape are one path: 9 ms in place of 19 for Skia. With 0 or 4 samples that takes 46 to 144 ms.
def paths():
    shapes = curves()

    def each(c, t):
        for path, color, all in shapes:
            for place in all:
                x, y, turn = move(*place, t)
                c.save()
                c.translate(x, y)
                c.rotate(math.degrees(turn))
                c.drawPath(path, color)
                c.restore()

    def together(c, t):
        for path, color, all in shapes:
            one = skia.Path()
            for place in all:
                x, y, turn = move(*place, t)
                one.addPath(path, skia.Matrix.Translate(x, y).preRotate(math.degrees(turn)))
            c.drawPath(one, color)

    return together if samples == "dynamic" else each


# The same shapes, each drawn one time into a cell of one image: 128 x 128 pixels for 64 x 64.
def sprites():
    shapes = curves()
    size = skia.ImageInfo.MakeN32Premul(1280, 1280)
    sheet = skia.Surface.MakeRenderTarget(context, skia.Budgeted.kNo, size) if context else skia.Surface.MakeRaster(size)
    for k, (path, color, _) in enumerate(shapes):
        with skia.AutoCanvasRestore(sheet.getCanvas()):
            sheet.getCanvas().translate(k % 10 * 128 + 64, k // 10 * 128 + 64)
            sheet.getCanvas().scale(2, 2)
            sheet.getCanvas().drawPath(path, color)
    image = sheet.makeImageSnapshot()
    image = image.makeTextureImage(context, skia.GrMipmapped.kYes) if context else image.withDefaultMipmaps()
    all = [place for _, _, some in shapes for place in some]
    cells = [skia.Rect.MakeXYWH(k % 10 * 128, k // 10 * 128, 128, 128) for k in range(100) for _ in range(100)]
    smooth = skia.SamplingOptions(skia.FilterMode.kLinear, skia.MipmapMode.kLinear)

    def draw(c, t):
        turns = [skia.RSXform.MakeFromRadians(0.5, turn, x, y, 64, 64) for x, y, turn in (move(*place, t) for place in all)]
        c.drawAtlas(image, turns, cells, [], skia.BlendMode.kSrcOver, smooth)

    return draw


def letters():
    font = skia.Font(face, 18)
    font.setSubpixel(True)
    font.setBaselineSnap(False)  # else each letter jumps from one row of pixels to the next
    font.setHinting(skia.FontHinting.kNone)  # Vole has none. So both draw the same picture
    text = "".join(LETTERS[i * 7 % 52] for i in range(5000))
    at = [(20 + i % 125 * 15, 24 + i // 125 * 26.5, i * 0.3) for i in range(5000)]
    return lambda c, t: c.drawTextBlob(skia.TextBlob.MakeFromPosText(text, [skia.Point(x + 4 * math.cos(3 * t + a), y + 6 * math.sin(3 * t + a)) for x, y, a in at], font), 0, 0, INK)


def shadows():
    cards = [(30 + 1700 * u(i, 2), 30 + 900 * u(i, 3), 6.28 * u(i, 4)) for i in range(200)]
    shadow = paint("2b211866", MaskFilter=skia.MaskFilter.MakeBlur(skia.kNormal_BlurStyle, 12))

    def draw(c, t):
        for x, y, a in cards:
            card = skia.RRect.MakeRectXY(skia.Rect.MakeXYWH(x + 20 * math.cos(t + a), y + 20 * math.sin(t + a), 160, 100), 12, 12)
            c.drawRRect(card.makeOffset(0, 6), shadow)
            c.drawRRect(card, WHITE)

    return draw


def images():
    pixels = bytearray()
    for y in range(512):
        for x in range(512):
            k, dx, dy = y // 64 * 8 + x // 64, x % 64 - 31.5, y % 64 - 31.5
            a = min(max(28 - math.sqrt(dx * dx + dy * dy), 0), 1)
            pixels += bytes((round(a * (40 + k * 3)), round(a * (200 - k * 2)), round(a * (60 + x % 64 * 3)), round(255 * a)))
    atlas = skia.Image.frombytes(bytes(pixels), (512, 512), skia.kRGBA_8888_ColorType, skia.kPremul_AlphaType).withDefaultMipmaps()
    if context:
        atlas = atlas.makeTextureImage(context, skia.GrMipmapped.kYes)
    all = [place for k in range(64) for place in places(range(k, 20000, 64), 30)]
    parts = [skia.Rect.MakeXYWH(k % 8 * 64, k // 8 * 64, 64, 64) for k in range(64) for _ in range(k, 20000, 64)]
    smooth = skia.SamplingOptions(skia.FilterMode.kLinear, skia.MipmapMode.kLinear)

    def draw(c, t):
        turns = [skia.RSXform.MakeFromRadians(0.375, a + speed * t, 1920 * x + far * math.cos(t + a), 1080 * y + far * math.sin(t + a), 32, 32) for x, y, a, speed, far in all]
        c.drawAtlas(atlas, turns, parts, [], skia.BlendMode.kSrcOver, smooth)

    return draw


# Skia lays the text out one time, and each frame plays the same picture at another place.
def page():
    T = skia.textlayout
    provider = T.TypefaceFontProvider()
    provider.registerTypeface(face, "bench")
    collection = T.FontCollection()
    collection.setDefaultFontManager(provider)
    style = T.TextStyle()
    style.setFontFamilies(["bench"])
    style.setFontSize(16)
    style.setHeight(19 / 16)
    style.setHeightOverride(True)
    style.setColor(INK.getColor())
    how = T.ParagraphStyle()
    how.setTextStyle(style)
    builder = T.ParagraphBuilder.make(how, collection, skia.Unicodes.ICU.Make())
    builder.pushStyle(style)
    builder.addText("".join(" ".join(WORDS[(i * 7 + p) % len(WORDS)] for i in range(150)) + "\n" for p in range(30)))
    text = builder.Build()
    text.layout(1200)
    recorder = skia.PictureRecorder()
    text.paint(recorder.beginRecording(skia.Rect.MakeWH(1200, 4000)), 0, 0)
    picture = recorder.finishRecordingAsPicture()

    def draw(c, t):
        c.save()
        c.translate(360, 20 - 150 * t)
        c.drawPicture(picture)
        c.restore()

    return draw


context = None
info = skia.ImageInfo.MakeN32Premul(W, H)
if backend == "gl":
    import glfw
    from OpenGL import GL

    glfw.init() or sys.exit("no OpenGL here")
    glfw.window_hint(glfw.VISIBLE, False)
    window = glfw.create_window(64, 64, "bench", None, None) or sys.exit("no window for OpenGL")
    glfw.make_context_current(window)
    print("OpenGL", GL.glGetString(GL.GL_RENDERER).decode(), GL.glGetString(GL.GL_VERSION).decode(), file=sys.stderr)
    context = skia.GrDirectContext.MakeGL() or sys.exit("Skia takes no OpenGL here")
    props = skia.SurfaceProps(int(skia.SurfaceProps.kDynamicMSAA_Flag) if samples == "dynamic" else 0, skia.PixelGeometry.kUnknown_PixelGeometry)
    surface = skia.Surface.MakeRenderTarget(context, skia.Budgeted.kNo, info, 0 if samples == "dynamic" else int(samples), props)
    clock = GL.glGenQueries(3)
    busy_ms, loops = float(os.environ.get("BENCH_BUSY", "0")), 200
    if busy_ms:
        shader = GL.glCreateShader(GL.GL_COMPUTE_SHADER)
        GL.glShaderSource(shader, """#version 430
            layout(local_size_x = 64) in; layout(std430, binding = 0) buffer Out { float o[1024]; }; layout(location = 0) uniform uint loops;
            void main() { uint i = gl_GlobalInvocationID.x; float x = float(i) * 0.001; for (uint k = 0u; k < loops; k++) x = sin(x * 1.7 + float(k)) + 0.5; o[i % 1024u] = x; }""")
        GL.glCompileShader(shader)
        work = GL.glCreateProgram()
        GL.glAttachShader(work, shader)
        GL.glLinkProgram(work)
        GL.glGetProgramiv(work, GL.GL_LINK_STATUS) or sys.exit(GL.glGetProgramInfoLog(work))
        out = GL.glGenBuffers(1)
        GL.glBindBuffer(GL.GL_SHADER_STORAGE_BUFFER, out)
        GL.glBufferData(GL.GL_SHADER_STORAGE_BUFFER, 4096, None, GL.GL_DYNAMIC_COPY)


    # The work of scenes.exs with the same name. Nobody waits for it here: so the card gets the whole frame while it still works, and the time of the card has no gaps in which it waits for Skia.
    def busy():
        GL.glUseProgram(work)
        GL.glBindBufferBase(GL.GL_SHADER_STORAGE_BUFFER, 0, out)
        GL.glUniform1ui(0, loops)
        GL.glDispatchCompute(4096, 1, 1)
        GL.glMemoryBarrier(GL.GL_ALL_BARRIER_BITS)
        GL.glFlush()
        context.resetContext()

else:
    surface = skia.Surface.MakeRaster(info)

canvas = surface.getCanvas()
for name in sys.argv[6:]:
    draw = {"paths": paths, "sprites": sprites, "letters": letters, "shadows": shadows, "images": images, "page": page}[name]()
    rows = []
    for n in range(1, int(frames) + 21):
        start = time.perf_counter()
        recorder = skia.PictureRecorder()
        c = recorder.beginRecording(skia.Rect.MakeWH(W, H))
        c.clear(BACK)
        draw(c, n / 60)
        picture = recorder.finishRecordingAsPicture()
        made = time.perf_counter()
        if context:
            GL.glQueryCounter(clock[2], GL.GL_TIMESTAMP)
            if busy_ms:
                busy()
        begin = time.perf_counter()
        if context:
            GL.glQueryCounter(clock[0], GL.GL_TIMESTAMP)
        canvas.drawPicture(picture)
        card = 0
        if context:
            context.flush()
            GL.glQueryCounter(clock[1], GL.GL_TIMESTAMP)
            context.submit()
        given = time.perf_counter()
        if context:
            GL.glFinish()
            first, last, before = (int(GL.glGetQueryObjectui64v(q, GL.GL_QUERY_RESULT)) for q in clock)
            card = (last - first) / 1e6
            if busy_ms:
                loops = round(min(max(loops * min(max(busy_ms * 1e6 / (first - before), 0.5), 2), 50), 200000))
        if n == 60:
            surface.makeImageSnapshot().makeRasterImage().save(f"{folder}/skia-{name}.png", skia.kPNG)
        if n > 20:
            rows.append([round(v, 4) for v in ((made - start) * 1000, (given - begin) * 1000, card)])
    print(json.dumps({"scene": name, "columns": ["make", "draw", "card"], "frames": rows}), flush=True)
