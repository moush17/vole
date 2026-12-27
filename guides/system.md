# What your system needs

- Elixir 1.20 or newer, with a 64-bit Erlang
- A driver for Vulkan 1.4

You need no C++ compiler and no Vulkan SDK.

## Windows

A new driver of the graphics card has Vulkan 1.4.

## Linux

On Debian 13 and on Ubuntu 24.04 with its updates, this is all of it:

```
apt-get install libvulkan1 mesa-vulkan-drivers fonts-dejavu-core
```

- Mesa has Vulkan 1.4 from version 25.0 on. It can draw on the processor too, so no graphics card is needed.
- A window needs a Wayland desktop with `libwayland-client.so.0` and `libxkbcommon.so.0`. There is no window for X11.
- Vole takes the `sans-serif` font of the system. For your own, use `Vole.open(fonts: %{reg: "DejaVuSans.ttf"}, ...)`.
- A program has no say in the place of its window, so `at:` and `focus:` count for nothing. When the compositor ends, the listeners get `{:vole, :lost}`, and Vole ends without a new start.

## The native part

Vole has a small part in C++. `mix compile` gets a ready one from the release on GitHub, for Windows and for Linux with glibc, and checks its SHA-256.

- `VOLE_DOORS` can name another place for the download: a folder, as a whole path, or an address of your own. So a computer with no internet can compile Vole too.
- `VOLE_BUILD_DOOR=1 mix deps.compile vole --force` builds it from source with a C++ compiler. In PowerShell, call `$env:VOLE_BUILD_DOOR = "1"` first.
- A system with no built part, such as Alpine Linux, always builds from source.
- The compiler for that is `g++` on Linux, and on Windows the [Visual Studio Build Tools](https://visualstudio.microsoft.com/downloads/) with "Desktop development with C++".
- With `MIX_TARGET`, as for Nerves, Vole builds no native part, and `VOLE_DOOR` names the file of one, without its `.so`.

## What the driver must have

`Vole.open` checks this list, and its error says what a card lacks:

- `VK_KHR_swapchain`, and graphics in the first queue family.
- From Vulkan 1.0: `shaderSampledImageArrayDynamicIndexing`, `shaderStorageImageArrayDynamicIndexing`, `shaderStorageImageExtendedFormats`.
- From Vulkan 1.2: `bufferDeviceAddress`, `scalarBlockLayout`, `runtimeDescriptorArray`, `hostQueryReset`, `shaderSampledImageArrayNonUniformIndexing`, `shaderStorageImageArrayNonUniformIndexing`,
  `descriptorBindingPartiallyBound`, `descriptorBindingSampledImageUpdateAfterBind`, `descriptorBindingStorageImageUpdateAfterBind`, `descriptorBindingUpdateUnusedWhilePending`.
- From Vulkan 1.3 and 1.4: `synchronization2`, `dynamicRendering`, `maintenance5`, `pushDescriptor`.

Vole uses these when they are there:

| Optional part | Without it |
|---|---|
| A second queue in the first family | Uploads and frames take turns. Your program does nothing for this |
| `samplerAnisotropy` | `anisotropy:` of a sampler does nothing, so the texture of a model is less sharp at a flat angle |
| `VK_KHR_present_mode_fifo_latest_ready` | Nothing changes when the card has the mode MAILBOX. Without both, Windows can drop frames in groups, and a frame can come about 30 ms late |
| `VK_KHR_present_id2`, `VK_KHR_calibrated_timestamps`, `VK_EXT_present_timing` | Only a program that uses `Vole.Screen` directly loses something: the times at which frames came on the screen |

On Linux, it also uses these parts of the desktop:

| Optional part | Without it |
|---|---|
| `wl_seat` in version 5 or newer | No keys and no mouse |
| `zxdg_decoration_manager_v1` | Vole draws the title bar, see `Vole.set/2`. This is so on GNOME |
| `wp_viewporter` | The scale is 1, and the window can have the old size for one frame after a new one. A strict compositor can end the connection for that when the window fills the screen. The title bar that Vole draws has no edges around the window, so they do not change its size |
| `wp_fractional_scale_manager_v1` | The scale is 1, and the compositor stretches the window |
| `wp_cursor_shape_manager_v1` | The pointer keeps the look that it had before it came over the window, and `Vole.mouse/1` does not hide it |
| `zwp_relative_pointer_manager_v1` and `zwp_pointer_constraints_v1` | `Vole.mouse/1` always gets the answer `:unlocked` |
