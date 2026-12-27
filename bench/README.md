# Vole beside Skia and Cairo

These programs draw the same thing with each renderer, so another person can run the comparison again. Each program is written as a user of that renderer writes it.

## A report on a server with no card

A picture of 1600 x 2400 with 12 charts, 200 rows, text in Latin, Cyrillic and Arabic, 40 images and 20 shadows, as a PNG and as a PDF.

You need `python3` with `skia-python`, `numpy`, `pycairo` and `PyGObject`, the libraries Pango and Cairo with their GObject files, the font DejaVu Sans where fontconfig finds it, and a driver for Vulkan. Then, in the folder of Vole:

```
MIX_ENV=prod mix compile
mix run --no-start bench/data.exs /tmp/bench/data
VOLE_EBIN=_build/prod/lib/vole/ebin python3 bench/report.py /tmp/bench
```

The last command runs all three in turn and prints two tables. The files of each side stay in the folder, so look at them. `python3 bench/report.py /tmp/bench 20 1` makes 20 pictures in one run, which is quicker.

Each program also runs alone, for example `elixir -pa $VOLE_EBIN -pa ${VOLE_EBIN%ebin}consolidated bench/report.exs /tmp/bench/data out.png test/fonts/DejaVuSans.ttf 10`. It prints for each picture the microseconds to build, to draw and to make the file, all of it, and the bytes of the file.

What each side does in its own way:

- Vole draws with the driver for Vulkan. With Mesa's software driver it uses as many threads as `LP_NUM_THREADS` says. Skia and Cairo draw with one thread.
- Vole shapes each text, with kerning. `drawString` of Skia and `show_text` of Cairo do not, and these two draw the labels and the table. The long texts are shaped on all three sides.
- Vole puts a small letter on a whole pixel. Skia and Cairo put it between two pixels.
- Cairo has no blur, so its program makes the shadow with numpy, one time for each size. A PDF of Vole has no blur either, so the program draws each shadow as an image first.
- The package of Skia has no way to say the direction of a paragraph, so a character of Unicode in the text says it.
- The PNG of Vole has 3 bytes for a pixel and no filter in its rows. The other two choose a filter for each row.

Measured on 2026-12-27 on Linux with a processor of 12 threads, held to 3 of them, `LP_NUM_THREADS=2` and `ERL_FLAGS="+S 2:2"`. Other programs ran on this computer, so each number has its spread. Vole of this tree with Elixir 1.20.5, OTP 28 and Mesa 25.2.8 (llvmpipe). skia-python 144.1 with its raster backend. Cairo 1.18.0, Pango 1.52.1 and pycairo 1.25.1. Python 3.12.3. The middle, and the lowest to the highest:

| PNG | New program to its file, ms | 100th picture in a server, ms | build / draw / file, ms | Memory, 1 picture / 100, MB | Bytes | Lines |
|---|---|---|---|---|---|---|
| Vole | 1533 (1419 to 1694) | 439 (437 to 450) | 7 / 270 / 163 | 435 / 578 | 1,114,338 | 90 |
| Skia | 562 (553 to 625) | 311 (296 to 340) | 0 / 50 / 262 | 75 / 85 | 1,183,292 | 145 |
| Cairo | 619 (603 to 716) | 224 (220 to 243) | 0 / 32 / 191 | 76 / 77 | 1,072,000 | 192 |

| PDF | New program to its file, ms | 100th picture in a server, ms | Memory, 1 picture / 100, MB | Bytes | Lines |
|---|---|---|---|---|---|
| Vole | 1424 (1216 to 1613) | 314 (310 to 326) | 281 / 305 | 1,174,481 | 90 |
| Skia | 460 (432 to 571) | 136 (135 to 142) | 62 / 72 | 1,302,371 | 145 |
| Cairo | 637 (533 to 692) | 103 (100 to 105) | 62 / 62 | 1,171,289 | 192 |

Vole needs the fewest lines, and the most time and memory. The lines of Vole are longer: compare the bytes of the programs too.
The software driver runs the shaders of a card for each pixel. In an earlier run with 1, 2 and 4 threads, the drawing took 674, 472 and 329 ms.
The first picture of a program also waits for the driver: 72 ms to make the pipelines that it needs, and then 230 ms to draw in place of 180, from a trace. With an empty cache of Mesa it takes 1.4 s more, because the driver compiles all shaders, so keep the folder `mesa_shader_cache` of the user on a server.

What it does not show: a card, a window, a program in C or C++ with Skia or Cairo, other fonts, a color space other than sRGB, and more than one picture at the same time.

## Scenes on a card

Vole is faster with paths that stay paths, and equal with shadows. Skia is faster with ready images, letters and a page of text.

Six scenes of 1920 x 1080 into a picture and not into a window. Each frame has new places for all that moves.

You need `python3` with `skia-python`, `numpy`, `glfw` and `PyOpenGL`, OpenGL 4.6 for Skia, and a driver for Vulkan. No other program may use the card. Then, in the folder of Vole:

```
MIX_ENV=prod mix compile
VOLE_EBIN=_build/prod/lib/vole/ebin python3 bench/scenes.py /tmp/scenes 500 3
```

It prints a table, and the picture of frame 60 of each scene stays in the folder, so look at them.

- Make: the program makes the frame. For Vole that is a list of items with the new places, in Elixir. For Skia it is a `skia.Picture`, recorded in Python. Most of that time is Python, so it is no measure for Skia in C++.
- Draw: for Vole `Vole.show/2` and the hand-over to the card. For Skia the picture is played and flushed. The commands of Skia are called from C++ here, not from Python.
- Card: the time between two time stamps of the card around the frame.
- A card that waits lowers its clock, and then each frame looks some times as slow. So before each frame the card works for 20 ms, outside of all times. The program of Vole waits for the end of this work, and that of Skia does not: Skia gives its commands in parts, and so the card never waits for the next part. Without that work, the card needed 14 ms for the paths of Skia in place of 1.6.
- Skia runs with no extra samples and with the dynamic MSAA of Ganesh. The text below takes the faster one for each scene.

Measured on 2026-12-27 on Windows 11 with an NVIDIA GeForce RTX 3090 Ti, driver 621.01, and 4 threads of a desktop processor. Vole of this tree with Elixir 1.20.4 and OTP 29. skia-python 144.1, Ganesh on OpenGL 4.6, Python 3.13.17. The middle and 99 of 100 of 500 frames, each the middle of 3 runs. The middle frames of the three runs differ by 7% at most, or by 0.01 ms:

| Scene | | Make | Draw | Make and draw | Card | Clock in the runs, MHz |
|---|---|---|---|---|---|---|
| paths | Vole | 1.16, 1.61 | 1.19, 1.80 | 2.35, 3.27 | 0.87, 0.93 | 2055, 2040, 2040 |
| paths | Skia | 13.32, 14.07 | 18.88, 20.44 | 32.42, 34.26 | 1.62, 4.71 | 2055, 2040, 2055 |
| paths | Skia, dynamic MSAA | 20.90, 22.55 | 9.33, 9.83 | 30.21, 31.78 | 1.60, 1.96 | 2055, 2055, 2040 |
| sprites | Vole | 1.14, 1.50 | 1.01, 1.67 | 2.15, 3.02 | 0.50, 0.50 | 2055, 2040, 2040 |
| sprites | Skia | 6.76, 7.48 | 0.25, 0.31 | 7.01, 7.77 | 0.22, 0.22 | 2055, 2040, 2040 |
| sprites | Skia, dynamic MSAA | 6.74, 7.64 | 0.28, 0.37 | 7.03, 7.96 | 0.28, 0.28 | 2055, 2055, 2040 |
| letters | Vole | 0.55, 0.63 | 0.80, 1.39 | 1.35, 1.94 | 0.16, 0.17 | 2055, 2040, 2040 |
| letters | Skia | 2.46, 2.75 | 0.32, 0.40 | 2.78, 3.11 | 0.02, 0.03 | 2055, 2040, 2040 |
| letters | Skia, dynamic MSAA | 2.46, 2.77 | 0.32, 0.39 | 2.79, 3.13 | 0.02, 0.03 | 2040, 2040, 2040 |
| shadows | Vole | 0.01, 0.02 | 0.79, 1.28 | 0.81, 1.30 | 0.07, 0.08 | 2055, 2040, 2040 |
| shadows | Skia | 0.30, 0.35 | 0.74, 0.86 | 1.04, 1.22 | 0.07, 0.07 | 2040, 2040, 2040 |
| shadows | Skia, dynamic MSAA | 0.30, 0.36 | 0.75, 0.85 | 1.05, 1.17 | 0.06, 0.07 | 2040, 2040, 2040 |
| images | Vole | 2.16, 2.81 | 0.79, 1.46 | 2.93, 3.91 | 0.21, 0.21 | 2055, 2040, 2040 |
| images | Skia | 10.36, 11.78 | 0.73, 0.83 | 11.08, 12.57 | 0.16, 0.16 | 2055, 2040, 2040 |
| images | Skia, dynamic MSAA | 10.52, 11.99 | 0.76, 0.92 | 11.28, 12.91 | 0.21, 0.22 | 2055, 2055, 2040 |
| page | Vole | 0.00, 0.00 | 0.69, 1.28 | 0.69, 1.28 | 0.06, 0.07 | 2055, 2040, 2040 |
| page | Skia | 0.01, 0.03 | 0.13, 0.19 | 0.14, 0.22 | 0.03, 0.04 | 2040, 2040, 2040 |
| page | Skia, dynamic MSAA | 0.01, 0.03 | 0.13, 0.22 | 0.14, 0.25 | 0.03, 0.04 | 2040, 2040, 2040 |

How Skia draws the paths, in ms for the program and the card, from a test of its own with 60 frames for each way:

| Way | Program | Card |
|---|---|---|
| each path with its matrix | 19.4 | 1.6 |
| the same, 4, 8 and 16 samples | 19.3 to 19.4 | 1.6 to 2.0 |
| the 100 places of a shape as one path, no samples | 144 | 111 |
| the same, 4, 8 and 16 samples | 46 to 48 | 24 to 25 |
| the same, dynamic MSAA (this one is in the table) | 9.3 | 1.6 |
| ready images with `drawAtlas` (the scene `sprites`), all kinds of samples | 0.3 to 0.4 | 0.2 to 0.8 |

A C++ program also has to put the 10,000 places into those paths. That took 1.3 ms on another computer, and the table does not have it.

The pictures of the two at frame 60, as the mean difference of a color from 0 to 255 and the part of the pixels that differ by more than 32:

| Scene | Mean | Over 32 | Where |
|---|---|---|---|
| paths | 0.67 | 0.40% | the edges |
| sprites | 0.60 | 0.02% | the edges |
| letters | 2.98 | 3.1% | the edges of the letters. Skia is a little darker and puts a letter on a quarter of a pixel, Vole on its exact place |
| shadows | 1.09 | 0.00% | the soft part, 19 at most |
| images | 1.13 | 0.00% | the edges |
| page | 4.06 | 4.3% | the letters. Vole puts them on whole pixels, so some stand one pixel apart, such as the w |

What it does not show: a window, Skia on Vulkan or with Graphite, the time of a C++ program around Skia, a card of another maker, and Linux with a card.
