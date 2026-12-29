# The tests

`mix test` in a clone of this repository runs the tests that need no window, on Windows and on Linux. What a PC lacks is skipped.
`test/wayland_test.exs` tests the window of Linux with a made-up compositor, so it needs no screen.
`test/dbus_test.exs` tests the theme of Linux on a bus of its own, when the program `dbus-daemon` is there. No test touches the settings or the bus of your desktop.
`test/world_look_test.exs` compares 3D pictures with those of three.js in `test/images/look/`. Its first lines say how they were made, and `registry/README.md` has the licenses.
`test/clipboard.ps1` tests the clipboard of Windows in a window station of its own, so your clipboard stays as it is. These variables turn on more:

- `VOLE_SCREEN=0,0,1920,1080`: the place of a screen, for the tests that open windows.
- `VOLE_DESKTOP=name`: for the tests with a screen reader on Windows, the name of a desktop of their own (`CreateDesktopW`) on which Elixir runs. Without it they do not run, because a reader can bring their window to the front.
- `VOLE_RESIZE`: on Linux, a program that gives the window a new size, for the test of that.
- `VOLE_LAYER=1`: the validation layer of the Vulkan SDK, for the window tests, `test/picture_test.exs` and `test/items_test.exs`.
- `VOLE_SPIRV_VAL`: the path of `spirv-val`, when it is not on the PATH.
- `VOLE_OUT`: a folder for the files that tests write.
- `VOLE_WITHOUT=second_queue`: the demo and the window tests then run as on a smaller card. It takes names of optional extensions too, with commas.

