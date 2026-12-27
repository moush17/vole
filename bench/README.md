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

Measured on 2026-12-26 on Linux with a processor of 12 threads, held to 3 of them, `LP_NUM_THREADS=2` and `ERL_FLAGS="+S 2:2"`. Other programs ran on this computer, so each number has its spread. Vole of this tree with Elixir 1.20.5, OTP 28 and Mesa 25.2.8 (llvmpipe). skia-python 144.1 with its raster backend. Cairo 1.18.0, Pango 1.52.1 and pycairo 1.25.1. Python 3.12.3. The middle, and the lowest to the highest:

| PNG | New program to its file, ms | 100th picture in a server, ms | build / draw / file, ms | Memory, 1 picture / 100, MB | Bytes | Lines |
|---|---|---|---|---|---|---|
| Vole | 2059 (1922 to 2434) | 486 (475 to 551) | 8 / 297 / 180 | 470 / 620 | 1,114,338 | 90 |
| Skia | 715 (631 to 940) | 327 (326 to 335) | 0 / 53 / 274 | 75 / 85 | 1,183,292 | 145 |
| Cairo | 916 (718 to 1090) | 232 (220 to 233) | 0 / 33 / 200 | 77 / 77 | 1,072,000 | 192 |

| PDF | New program to its file, ms | 100th picture in a server, ms | Memory, 1 picture / 100, MB | Bytes | Lines |
|---|---|---|---|---|---|
| Vole | 1598 (1517 to 1774) | 393 (382 to 416) | 340 / 363 | 1,174,481 | 90 |
| Skia | 464 (425 to 557) | 146 (137 to 152) | 62 / 72 | 1,302,371 | 145 |
| Cairo | 607 (548 to 728) | 109 (105 to 110) | 62 / 62 | 1,171,289 | 192 |

Vole needs the fewest lines, and the most time and memory. The lines of Vole are longer: compare the bytes of the programs too.
The software driver runs the shaders of a card for each pixel. In an earlier run with 1, 2 and 4 threads, the drawing took 674, 472 and 329 ms.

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

Measured on 2026-12-26 on Windows 11 with an NVIDIA GeForce RTX 3090 Ti, driver 621.01, and 4 threads of a desktop processor. Vole of this tree with Elixir 1.20.4 and OTP 29. skia-python 144.1, Ganesh on OpenGL 4.6, Python 3.13.17. The middle and 99 of 100 of 500 frames, each the middle of 3 runs. The middle frames of the three runs differ by 7% at most, or by 0.01 ms:

| Scene | | Make | Draw | Make and draw | Card | Clock in the runs, MHz |
|---|---|---|---|---|---|---|
| paths | Vole | 1.16, 1.55 | 1.40, 2.09 | 2.56, 3.59 | 0.87, 0.92 | 2070, 2055, 2040 |
| paths | Skia | 13.48, 14.48 | 18.96, 20.46 | 32.46, 35.41 | 1.62, 4.78 | 2055, 2055, 2055 |
| paths | Skia, dynamic MSAA | 21.22, 22.23 | 9.19, 9.64 | 30.40, 31.59 | 1.59, 1.95 | 2055, 2055, 2055 |
| sprites | Vole | 1.19, 2.06 | 1.28, 1.80 | 2.47, 3.73 | 1.16, 1.17 | 2070, 2055, 2040 |
| sprites | Skia | 6.84, 8.16 | 0.25, 0.35 | 7.10, 8.51 | 0.22, 0.22 | 2055, 2055, 2040 |
| sprites | Skia, dynamic MSAA | 6.84, 7.72 | 0.28, 0.38 | 7.12, 8.05 | 0.28, 0.28 | 2055, 2055, 2040 |
| letters | Vole | 0.55, 0.71 | 0.84, 1.45 | 1.39, 2.12 | 0.16, 0.17 | 2070, 2040, 2040 |
| letters | Skia | 2.51, 2.81 | 0.32, 0.38 | 2.84, 3.18 | 0.02, 0.03 | 2055, 2040, 2040 |
| letters | Skia, dynamic MSAA | 2.50, 2.88 | 0.32, 0.41 | 2.82, 3.30 | 0.02, 0.03 | 2055, 2040, 2040 |
| shadows | Vole | 0.02, 0.02 | 0.78, 1.32 | 0.80, 1.61 | 0.07, 0.08 | 2055, 2040, 2040 |
| shadows | Skia | 0.30, 0.36 | 0.74, 0.88 | 1.04, 1.23 | 0.07, 0.07 | 2055, 2040, 2040 |
| shadows | Skia, dynamic MSAA | 0.30, 0.35 | 0.75, 0.91 | 1.05, 1.25 | 0.06, 0.07 | 2055, 2040, 2040 |
| images | Vole | 2.22, 3.30 | 1.02, 3.35 | 3.24, 5.64 | 0.43, 0.43 | 2055, 2040, 2040 |
| images | Skia | 10.64, 12.69 | 0.73, 0.88 | 11.37, 13.58 | 0.16, 0.16 | 2055, 2055, 2040 |
| images | Skia, dynamic MSAA | 10.58, 12.32 | 0.75, 0.93 | 11.33, 13.19 | 0.22, 0.22 | 2055, 2055, 2055 |
| page | Vole | 0.00, 0.00 | 1.19, 1.75 | 1.19, 1.76 | 0.06, 0.06 | 2055, 2040, 2040 |
| page | Skia | 0.01, 0.04 | 0.12, 0.22 | 0.14, 0.26 | 0.03, 0.04 | 2055, 2040, 2040 |
| page | Skia, dynamic MSAA | 0.01, 0.03 | 0.12, 0.18 | 0.14, 0.20 | 0.03, 0.03 | 2040, 2040, 2040 |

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
| paths | 0.69 | 0.44% | the edges |
| sprites | 0.60 | 0.02% | the edges |
| letters | 2.98 | 3.1% | the edges of the letters. Skia is a little darker and puts a letter on a quarter of a pixel, Vole on its exact place |
| shadows | 1.09 | 0.00% | the soft part, 19 at most |
| images | 1.13 | 0.00% | the edges |
| page | 4.06 | 4.3% | the letters. Vole puts them on whole pixels, so some stand one pixel apart, such as the w |

What it does not show: a window, Skia on Vulkan or with Graphite, the time of a C++ program around Skia, a card of another maker, and Linux with a card.
