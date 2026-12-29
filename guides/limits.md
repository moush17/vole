# Limits

This is version 0.6. Names and options can still change before 1.0.

## Not tested

- Windows 10, and any graphics card but one NVIDIA card.
- Linux with a real graphics card, and the desktops GNOME and KDE. The windows ran in river and in Weston, with Mesa's software driver.
- The native part for arm64.
- A person with a screen reader. The tests ask a window as a reader does, on both systems.
- A real gamepad.

## Windows

- There are no windows on macOS and X11. Vole compiles there, and `Vole.open` raises.
- One BEAM has at most 64 windows. One process draws for all of them, so a crash of it reaches each window.
- At the fourth lost card in 10 minutes, Vole sends `{:vole, :lost}` and ends.
- A fault in the driver, or a wrong address in your own Vulkan calls, can end the whole BEAM. When your program has important state, give Vole a BEAM of its own.
- Windows sometimes gives no new frame for 0.1 to 0.4 seconds, most often in the first second of a window. The cause is not known.
- Nothing can be dragged out of a window.
- On Linux, a screen reader gets places in the window and none on the screen, because Wayland does not tell them.
- On Windows, some other programs act as a screen reader all the time. Then `{:access, :on}` comes with no reader there.
- Gamepads on Windows are those of the Xbox kind, four at most.
- Vole has no sound.

## Text

- `Vole.Field` has no menu on the right button, and no paste with the middle button.
- These scripts have their letter forms and their order: Latin, Greek, Cyrillic, Hebrew, Arabic, Syriac, Chinese, Japanese, Korean, Thai, Lao, Khmer, Myanmar, nine scripts of India, and those of the Universal Shaping Engine. Some rare ones had no free font to compare with, such as Kawi and Old Uyghur.
- Mongolian and Phags-pa stand in rows and not in columns.
- Thai, Lao, Khmer and Myanmar break a line only at a space, or between two letters when a row is too long.
- A font needs a Unicode table (`cmap` in format 4, 6, 12 or 13). One for `fonts:` of `Vole.open` also needs outlines (`glyf`, `CFF ` or `CFF2`).
- Emoji have color when their font has `COLR`, `CBDT` or `sbix` pictures. The table `SVG ` is not read. New emoji take about 5 ms each, and a rare flag up to 1 s.
- All pictures that show have room for about 20,000 different small letters of size 18. When they do not fit, `Vole.show` raises, and the old pictures stay.
- Letters have smooth edges in gray, with no ClearType.

## 3D

- A world has one sun, at most 64 lamps, and a sky of two colors. It has no light from a picture.
- A lamp with no `shadow: true` also lights what is behind a wall. The shadows of all lamps take at most 24 images, six for a lamp to all sides and one for a cone. The card draws the world one more time for each image.
- Shadows have the pixels of their images. Where two surfaces meet, such as a box on a floor, a thin dark line can show on the lit side. At the foot of a wall with no thickness, a little light comes through. A larger `size:` or a smaller `to:` makes both thinner. Glass throws no shadow. For a sun, the card draws what throws a shadow up to five times, so a very large model is faster with `shadow: false`.
- `Vole.Model` reads glTF 2.0 files. It leaves out their cameras, and their points and lines. A file that needs a compressed form (Draco, meshopt) gives an error.
- With `lights: true`, the lamps of a file stay where they are at rest, also when a clip moves their node. The edge of each cone has the softness of Vole, and not that of the file. `{:many, model, places}` has no `lights:`.
- A texture of a model has one filter for near and far. When its file asks for two, Vole takes the one for near.
- Clear parts stand in order by the middle of their box, so two that go through each other can be in the wrong order. They do not bend what is behind them.
- All `{:model, model}` with the same model share one draw for each part. Those that a clip moves have draws of their own, and so have mirrors. A clear part is one draw for each thing.
- A world has at most 21,841 parts, or 21,829 with shadows, counted for each thing. A thing that moves takes the room of four parts more, a lamp that of one, and each image for the shadow of a lamp that of three.
- Each part of the model in `{:many, model, places}` is one draw for all places, and it takes the room of two parts. A group takes the room of two parts more. All corners at all places are at most 268,435,456 in a world.
- Glass of one `{:many, ...}` is drawn in the order of its places, and the whole group stands in the order of clear parts as one. With `play:`, the parts that a clip can move are also drawn out of view.
- The places in a buffer of `Vole.Card` need `camera:`. With `flat:`, they show up to 1,000 times the height of the view from `to:`.
- A clip that turns a part with no bones into its mirror shows the inside of that part.

## Pictures

- Vole reads PNG, JPEG, WebP, and KTX2 with BC1 to BC7, UASTC or ETC1S. It takes the first picture of an animation. A JPEG with CMYK, 12 bits, lossless or arithmetic coding raises, and so does a file with more than 100 million pixels.
- A KTX2 image has at most 32,768 pixels in each direction. One that is packed with Zstandard needs Erlang/OTP 28. When a card is lost and the next one has no BC, Vole ends if an image needs BC.
- An image has no ASTC or ETC2 format. `filter: :cubic` works for an `{:image, ...}` without `slice:`, and not for an image as a paint.
- A PDF has no blur and no shadows. `Vole.pdf/3` says which items raise.
- A gradient mixes in sRGB, in linear light or in OKLab, and not in other spaces.
- "Limits" in the docs of `Vole.Items` says how large a picture can be.
- RenderDoc shows names only with `Vole.open(layer: true)`, which needs the validation layer of the Vulkan SDK.
