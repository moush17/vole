# Licenses

Vole has the MIT license, see `LICENSE` in the main folder. The files in `registry/` are from the Khronos Group and keep their own headers: the Vulkan files are "Apache-2.0 OR MIT", and `spirv.json` is MIT, see `registry/LICENSE`.
`gen/gen.exs` makes the tables of `Vole.Vk` from them.
The files in `registry/wayland/` are from the Wayland project. Each one has its own copyright and license in its first lines. `gen/wayland.exs` makes `door/src/protocols.h` from them.
`registry/unicode.bin` has data of Unicode 18.0.0 with the Unicode License V3, see `registry/UNICODE-LICENSE.txt`. `tools/unicode.exs` makes it.
The tables in `lib/vole/webp/tables.ex` are from RFC 6386, copyright Google Inc., with a BSD license, see `registry/WEBP-LICENSE.txt`.
The two tables in `registry/use/` are from Microsoft with the MIT license, see `registry/use/MICROSOFT-LICENSE.txt`.
The syllables of the scripts of India, Thai, Lao, Khmer, Myanmar and the Universal Shaping Engine follow the source of HarfBuzz, which has the "Old MIT" license, and a list of Microsoft with the MIT license, see `registry/HARFBUZZ-LICENSE.txt`.
The fonts in `test/fonts/` are DejaVu Sans, two small parts of Noto Color Emoji and two of Noto Sans and Noto Serif, with their licenses beside them. Only the tests use them.
The pictures in `test/images/` are drawn by a formula and written with libjpeg, libpng and libwebp, and they have the license of this repository.
