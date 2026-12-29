defmodule Vole do
  @moduledoc """
  Windows that all processes of a program share. Each process shows its own picture in a window, a list of items (see `Vole.Items`).

      {:ok, _} = Vole.open(supervisor: MyApp.Supervisor, title: "My program", size: {900, 600})
      Vole.show([{:rect, 40, 40, 300, 200, fill: "f1ece0", shadow: [{{0, 3}, 3, "422c0e29"}]}, {:text, 60, 80, 18, "2b2118", "Hello", []}], layer: 1)
      wait = fn wait -> receive do {:vole, {:key, :down, :escape}} -> Vole.close(); {:vole, _} -> wait.(wait) end end
      wait.(wait)

  - The last picture of each process counts. It goes when its process ends. An empty list shows nothing. `:main` belongs to no process, so it stays open, black, until `close/0`.
  - A wrong item raises in the process that sent it.
  - The process that called `open/1` or `subscribe/1` gets `{:vole, event}`. `Vole.Event` has the events. It must receive all of them, also those
    that it does not use, or its mailbox grows.
  - When nothing moves, no frame is drawn. A program that draws all the time asks for each refresh of the screen with `beat/1`.
  - The card can lose the program (a new driver, a hang). Then `Vole` makes everything again and shows the same pictures.
    While a driver installs, it tries for a minute. At the 4th loss in 10 minutes it sends `{:vole, :lost}` and ends, because one of
    the pictures can be the cause.
  - `Vole` can also crash. Its supervisor starts it again, with new windows and the same pictures. A process that waits in a call to
    `Vole` at that moment exits, so give the supervisor of such processes enough restarts.
  - On Linux the window needs its compositor. When that ends, `Vole` sends `{:vole, :lost}` and ends, and its supervisor does not start it again.
  - `window/2` opens more windows. Each one has a name, and `:main` is the first one. `set/2` changes an open window: its title, size, state and more.
    With `grab/2` the person moves it by its inside. `screens/0` and `theme/0` say what the person has.
  - `access/2` says what the picture shows, for a person with a screen reader.
  - After a lost card or a crash, each listener gets `{:vole, :new_card}`. The pictures are there again, and also a scene of `Vole.Card` with its buffers and images.
    A scene that is a function (`scene/2`) is not. What the program made itself with `card/2` belongs to the old device.
  - The first supervisor keeps the pictures, so it must live as long as the program.
  - A driver can end the whole BEAM. A program with important state must give `Vole` a BEAM of its own.

  ## What happens when

  | When | What you do |
  |---|---|
  | the supervisor of `supervisor:` ends, also because `Vole` crashed more often than its limit (3 times in 5 seconds when you set none) | `Vole` and all pictures are gone, also when the supervisor starts again. No event says so for `:main`, and a call raises an `ArgumentError`. Call `open/1` and `show/2` again. `Process.monitor(Vole)` tells you the moment |
  | two programs in one BEAM call `open/1` | they share one `Vole`, with the options and `fonts:` of the first one. A `close/0` or the end of its supervisor ends it for both, so take a supervisor that lives as long as both. Give windows names such as `{MyApp, :settings}` |
  | the supervisor is `:one_for_all` or `:rest_for_one` | when another child makes it start `Vole` again, the pictures and the listeners are gone. Take `:one_for_one`, or a `DynamicSupervisor` |
  | you want `Vole` in the list of children of a supervisor | do not put it there, because it needs helpers beside it. Call `open/1` from a process that starts after the supervisor, such as in `handle_continue` |
  | there is no driver | `open/1` raises, your supervisor lives on, and you can call it again later. `pdf/3` and `svg/4` work without a card |
  | another node wants to draw | call `Vole` on its own node, for example `:erpc.call(node, Vole, :read, [])`. A process that shows a picture must be on that node, and one of another node can listen with `subscribe/2` |
  | the native part was built again while the program runs | the old one goes on until you start the program again. The modules of Vole can load again at any time |

  ## A program that draws by itself

  `Vole.Card` draws with your own shaders, buffers and images, and it needs no Vulkan. Start there. This part is for programs that make their own Vulkan calls.

  A game draws its own frames with `scene/2`, and the pictures are on top. `card/2` makes what these frames need, and `mouse/1` gives them the mouse.
  Each of its buffers, images and pipelines belongs to one device, and with another device it can end the BEAM. So the first call of `card/2` also returns `screen.id`, and
  each later call that touches such an object has `on:` with this id. `{:error, :new_card}` means that this device is gone and that nothing ran: make all objects again.
  Here `vertex` and `fragment` are the SPIR-V of two shaders (`Vole.Shader`) that read the address of the time block. No Elixir runs in a frame.

      # The input block (`Vole.Vk.Door.mouse_lock/3`): the write number and two sums, no limit in x, -900 to 900 in y, and the speed for the shader.
      {keep, input} = Vole.Vk.Door.hold(64)
      Vole.Vk.Door.poke(input, <<0::192, 1::little-64, 0::64, -900::signed-little-64, 900::little-64, 0.002::float-little-64>>)
      # After `{:vole, :new_card}` or `{:error, :new_card}`, go on from here.
      {id, {pipe, layout}} = Vole.card(&{&1.id, Vole.Screen.pipeline(&1, vertex, fragment, 8)})
      Vole.scene(fn %{list: l, size: {w, h}} = frame ->
        area = %{extent: %{width: w, height: h}}
        [
          {:vkCmdBeginRendering, [l, %{renderArea: area, layerCount: 1, pColorAttachments: [%{imageView: frame.view,
            imageLayout: :VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL, loadOp: :VK_ATTACHMENT_LOAD_OP_CLEAR, storeOp: :VK_ATTACHMENT_STORE_OP_STORE}]}]},
          {:vkCmdSetViewport, [l, 0, 1, [%{width: w, height: h, maxDepth: 1.0}]]},
          {:vkCmdSetScissor, [l, 0, 1, [area]]},
          {:vkCmdBindPipeline, [l, :VK_PIPELINE_BIND_POINT_GRAPHICS, pipe]},
          {:vkCmdPushConstants, [l, layout, [:VK_SHADER_STAGE_VERTEX_BIT, :VK_SHADER_STAGE_FRAGMENT_BIT], 0, 8, <<frame.time::little-64>>]},
          {:vkCmdDraw, [l, 3, 1, 0, 0]},
          {:vkCmdEndRendering, [l]}
        ]
      end, on: id, input: {keep, input, 64})
      Vole.mouse(keep)
      # At the end, before `Vole.close`:
      Vole.scene(nil)
      Vole.card(fn s -> Vole.Vk.vkDestroyPipeline(s.device, pipe, nil); Vole.Vk.vkDestroyPipelineLayout(s.device, layout, nil) end, on: id)
  """
  # `terminate` can wait for work of a program and 30 s for the frame thread. A kill before its end leaves the window and the device.
  use GenServer, restart: :transient, shutdown: 90_000
  alias Vole.{Access, Arena, Drawing, Emoji, Event, Helpers, Items, Layers, Leftover, Names, Paint, Paints, Route, Screen, Screens, Sums, TitleBar, Vk, Window}
  alias Vole.Card.{Desk, Passes}
  alias Vole.Vk.Door

  # Longer than the time that `again` tries. After it, the caller exits. A request that waited does not run then, but one that runs goes on to its end.
  @wait 90_000
  # Results of the frame thread that need new images only: out of date, and suboptimal.
  @new_images [-1_000_001_004, 1_000_001_003]
  @losses 3
  # The new title bars of a window in a minute.
  @bars 3
  # The alpha is 0 where no item is.
  @clear {0.0, 0.0, 0.0, 0.0}

  @doc """
  Starts the graphics process under `supervisor:` if it does not run yet, and subscribes the caller: `{:ok, pid}`. The first call
  decides the options, and a later one needs none. Do not call it in an `init` that the same supervisor waits for.

  Options: `title:`, `size: {w, h}` of the inside of the window and `at: {x, y}` of the whole window, both in real pixels, or the size in units with `scale: true`, `fonts:` a map from a name to a TrueType or OpenType file
  (or to `{:file, path, index}` for one font of a collection), in place of `:reg` and `:bold` (Segoe UI on Windows, and on Linux the first `sans-serif` font of the system, see `Vole.Text.font/2`), `focus: false` for a window that does not take the focus, `layer: true` for the validation layer
  (its messages go to the log), `features:` more device features for the program, by the struct of Vulkan 1.1 to 1.4 that has them, and `core:` for the first ones:
  `[core: %{shaderInt64: true}, VkPhysicalDeviceVulkan12Features: %{drawIndirectCount: true}]`. A new device after a lost card has them too.
  `log: n` writes down the times of the last `n` frames for `log/0` (16 to 1,000,000, 80 bytes each).

  `min:`, `max:`, `state:`, `screen:`, `on_top:`, `frame:`, `attention:`, `cursor:`, `icon:` and `clear:` are those of `set/2`, which also changes the window later. `app_id: "org.example.letter"` is the name of the program for
  a compositor of Linux, which finds the icon and the group in the taskbar with it: the name of the `.desktop` file without its end. It counts for all windows, and does nothing on Windows.

  `open` takes a separate card before one inside the processor. A card needs Vulkan 1.4, `VK_KHR_swapchain` and the features of `features:`. When no card has all of it,
  `open` raises, and the text names each card and what it lacks.

  On Linux the window needs a Wayland compositor, which can give it another size. The compositor chooses the place and the focus, so
  `at:` and `focus:` count for nothing.

  `window: false` opens no window, and it needs no `VK_KHR_swapchain`. `size:` is then the size of the picture, and `title:`, `at:`, `focus:`, `app_id:` and the options of `set/2` count for nothing.
  `show/2`, `scene/2` and `card/2` work as with a window, and `read/0` draws the picture of its moment. No frame is drawn without it, no event of a window comes,
  and `mouse/1` raises. With `log: n`, `log/1` says how long the card needed for each `read/0`. A Linux with no fonts needs `fonts:` for text:

      {:ok, _} = Vole.open(supervisor: MyApp.Supervisor, window: false, size: {900, 420}, fonts: %{reg: "DejaVuSans.ttf"})
      :ok = Vole.show([{:rect, 0, 0, 900, 420, fill: "f1ece0"}, {:text, 60, 80, 18, "2b2118", "Hello", []}])
      {900, 420, pixels} = Vole.read()

  `scale: true` gives a program with one set of numbers the right size on each screen. Without it, all numbers are real pixels, and the same window looks smaller on a screen with 150 %.

  - Take it for a window with text and controls. Real pixels are better for a game, for pixel art, for an image that must show pixel by pixel, and for passes of `Vole.Card` that must fit the items.
  - A unit is 1.5 pixels on a screen with 150 %, and 1 pixel on one with 100 %. The items, `size:`, `min:`, `max:`, the places in events, the caret of `typing/2`, the boxes of `access/3` and the `at:` of a popup are in units. Text is as sharp as before, and its rows break at the same letters on each screen.
  - Real pixels stay for `read/1`, `picture/3`, `scene/2` with its `frame.size`, `Vole.Card`, `mouse/1`, the pictures of `cursor:` and `icon:`, `screens/0` and the `at:` of a window on the desktop.
  - `{:factor, 1.5}` says how many pixels a unit has. It comes right after the first `{:size, w, h}` and at each change, in place of `{:scale, 1.5}`. Most programs do not need it.
  - Sizes and places in events are whole units. A line of one unit is 1.25 pixels wide at 125 %, so its edges are soft there. With the `k` of the last `{:factor, k}`,
    `{:rect, x, round(y * k) / k, w, round(k) / k, fill: color}` is a sharp line: one pixel at 125 %, two at 150 %. In a group that moves, turns or grows, its place is another one, and it can be soft again.
  - When the window comes to a screen with another scale, Vole makes its pictures again by itself, also those with an image of `Vole.Card.image/2`. Only a picture with an emoji waits for the next `show/2`, and the tree of `access/3` keeps its old boxes until the program gives it again. So a program that uses one of these does it at `{:factor, k}`.
  - An image grows with its item. One of 64 x 64 pixels at 64 x 64 units is a little soft at 150 %, so give a larger one.
  - Do not give `scale:` to a `Vole.Field` in such a window.
  - Each window of `window/2` has its own `scale:`, false at the start, and it stays as it was. A popup has the one of the window under it.
  - With `window: false` a unit is one pixel, or as many as a number says: `scale: 1.5` makes the picture of a screen with 150 %, for a test.
  - On Linux the compositor needs `wp_viewporter` and `wp_fractional_scale_manager_v1`. Without them a unit is one pixel, and the compositor stretches the window.

  `color: :p3` and `color: :hdr` show more than sRGB, in all windows. `:srgb` is the one when nothing is given, and it costs nothing.

  - Take `:p3` for stronger colors, and `:hdr` for light that is brighter than white.
  - `:p3` shows the colors of Display P3, such as `{:p3, 1, 0, 0, 1}`. `:hdr` also shows light over white: `{:linear, 4, 4, 4, 1}` is four times as bright as `"ffffff"`, up to what the screen can do. All other colors look as before.
  - `open` raises when the screen has no format for it, and the text says what it has. Windows has one for HDR only while HDR is on. A window that comes to such a screen later shows sRGB there.
  - Nits say how bright a screen is. White has 203 of them with `:hdr`, and with `:p3` on a screen that takes its colors only as HDR. On a screen that takes only half floats, the system says how bright white is.
  - Half floats are numbers of 16 bits that can be under 0 and over 1.
  - Each frame has one pass more, and each window an image of 8 bytes for each pixel. When the card has no room for this image, the log says so, and the window shows nothing until it has another size.
  - A scene that is a function raises, because it draws into the image of the screen by itself. A list of passes can do it: the numbers that it draws have the curve of sRGB, and they can be under 0 and over 1.
  - `clear: true` takes half floats first, and Windows shows their white darker, with 80 nits, while HDR is on. On a screen with only 10 bits for a color, the alpha has four steps.
  - `read/1` gives the numbers for the screen with 8 bits each. With `window: false`, these are always the ones of Display P3, or for `:hdr` the ones that a screen with HDR takes: the colors of BT.2020, a standard with more colors than Display P3, on the curve PQ, which gives each number its nits.

  `without:` is for tests: the card then looks like a smaller one. It is a list with names of extensions that Vole uses, `:second_queue`, `:anisotropy` and `:blocks` (the BC formats).
  """
  def open(opts \\ []) do
    {supervisor, opts} = Vole.Options.pop!(opts, :supervisor, nil)
    # With `window: false` the card says which sizes it takes.
    opts |> Keyword.take([:title, :at, :focus, :log, :app_id | if(opts[:window] == false, do: Window.more(), else: [:size | Window.more()])]) |> Names.values()
    case GenServer.whereis(Vole) || start(supervisor, opts) do
      # A wrong option, or something that this computer does not have.
      {:error, {{%ArgumentError{} = e, _}, _}} -> raise ArgumentError, "the graphics process did not start: #{Exception.message(e)}"
      {:error, {{%{__exception__: true} = e, _}, _}} -> raise "the graphics process did not start: #{Exception.message(e)}"
      {:error, reason} -> raise "the graphics process did not start: #{Exception.format_exit(reason)}"
      pid -> subscribe(); {:ok, pid}
    end
  end
  defp start(nil, _), do: raise(ArgumentError, "the first Vole.open needs supervisor:, the pid or the name of a supervisor of your program. {:ok, pid} = Supervisor.start_link([], strategy: :one_for_one) starts one")
  # The modules that `Vole` and a picture with text, a path, a shadow and an image need. Loaded together they cost less than one by one. A release has them all at its start, and then this does nothing.
  @first for n <- ~w(Arena Blends Card Card.Desk Card.Memory Card.Passes Drawing Emoji Exif Filters Font Font.Glyf Font.Vary Helpers ItemShaders ItemShaders.Item ItemShaders.LayerPush ItemShaders.LinePush ItemShaders.Paint
    ItemShaders.Place ItemShaders.Push ItemShaders.Stop ItemShaders.Sum Items Layers Leftover Letters Paint Paints Path Path.Stroke Png Profile Raster Screen Shader Shader.Type Sums Text Text.Fonts Text.Index Text.Layout Text.Runs Text.Shape
    Text.Unicode TitleBar Units Vk Vk.Call Vk.Commands Vk.Const Vk.Door Vk.Layout Vk.Pack), do: Module.concat(Vole, n)
  # The supervisor takes one call after the other, so two callers at the same moment get the same process.
  defp start(supervisor, opts) do
    supervisor?(supervisor)
    :code.ensure_modules_loaded(@first)
    with(pid when is_pid(pid) <- start(supervisor, Helpers, []), do: start(supervisor, Vole, opts))
  end
  # Another process would never answer, or end.
  defp supervisor?(given) do
    pid = if is_pid(given), do: given, else: (try do GenServer.whereis(given) rescue _ -> nil end)
    first = is_pid(pid) and node(pid) == node() && with({:dictionary, all} <- Process.info(pid, :dictionary), do: all[:"$initial_call"])
    match?({module, _, _} when module in [:supervisor, DynamicSupervisor], first) ||
      raise ArgumentError, "supervisor: is the pid or the name of a supervisor that runs on this node, and not #{inspect(given, limit: 5, printable_limit: 80)}"
  end
  defp start(supervisor, module, opts) do
    # A DynamicSupervisor takes another message, and the one for a Supervisor ends it.
    kind = if(GenServer.whereis(supervisor) && is_struct(:sys.get_state(supervisor, :infinity), DynamicSupervisor), do: DynamicSupervisor, else: Supervisor)
    case kind.start_child(supervisor, {module, opts}) do
      {:ok, pid} -> pid
      {:error, {:already_started, pid}} -> pid
      {:error, :already_present} -> Supervisor.delete_child(supervisor, module); start(supervisor, module, opts)
      other -> other
    end
  end

  @doc """
  Shows the picture of the calling process in place of its last one. A higher `layer:` is on top (0). Equal layers keep the order in which they came. It raises when the letters of all pictures do not fit into one image (see the README).

  The same items as the last time draw nothing, so a program can call it after each event. An image and a buffer of `Vole.Card` and a shader of the program can change by themselves, so items with one of these always draw.
  The same items are those that are equal with `===`, and each `Vole.Text.layout/2` gives another layout. So keep a layout as long as its text stays, or show the text as a `:text`.
  """
  def show(items, opts \\ []) do
    opts = Vole.Options.check!(opts, window: :main, layer: 0)
    {name, layer} = {opts[:window], opts[:layer]}
    is_number(layer) || raise ArgumentError, "not a layer: #{inspect(layer, limit: 5, printable_limit: 80)}. layer: is a number, and the picture with the higher one is on top"
    there = :ets.whereis(Vole) != :undefined
    size = with true <- there, [{_, size}] <- :ets.lookup(Vole, {:size, name}), do: [size: size], else: ([{_, size, k}] -> [size: size, scale: k]; _ -> [])
    wide = there and wide?()
    keep = {:show, name}
    # All that a drawing comes from. After a crash another process has this name, and the images can be gone.
    from = {items, layer, size, wide, Process.whereis(Vole)}
    # A window that closed took the picture along, also when a new one has its name.
    if there and Process.get({Vole, keep}) === from and :ets.member(Vole, {:pic, name, self()}) do
      :ok
    else
      Process.delete({Vole, keep})
      make = fn -> Drawing.make(items, [keep: keep] ++ size) end
      drawing = if(wide, do: Paints.wide(true, make), else: make.())
      # A window with a scale can come to another screen, and then `Vole` makes the picture again. The items stay here until then, see `items/4`, because a copy loses what they share:
      # 200 items with one layout would have 200 layouts.
      drawing = if(size[:scale], do: %{drawing | from: {make_ref(), size[:scale]}}, else: drawing)
      with :ok <- ask({:show, name, drawing, layer}) do
        with({ref, _} <- drawing.from, do: Process.put({Vole.Units, keep}, {ref, items}))
        if Drawing.same?(drawing, keep), do: Process.put({Vole, keep}, from)
        Emoji.keep(keep, drawing.images, drawing.plain)
      end
    end
  end
  @doc false
  # Is it open with `color: :p3` or `:hdr`?
  def wide?, do: :ets.member(Vole, :color)
  # The format of what the windows are drawn into.
  defp own_format, do: if(wide?(), do: :rgba16f, else: :bgra8)

  @doc """
  Draws frames of the program's own under the pictures. There are two forms:

  - A list of passes, with `live:` as its only option. The docs of `Vole.Card` are its guide. It needs no Vulkan, and it comes back after a lost card.
  - A function that returns Vulkan calls. The rest of this text is about it.

  `fun` gets a map for each image of the window and returns calls for `Vole.Vk.Call.play/1`, only ones
  that write into the command list (`vkCmd...`):

  - `screen` (`Vole.Screen`), `list` the command list, `index` the number of the image (0 to 15), `image`, `view`, `size: {w, h}`
  - `time` the address for shaders of the time block of this image: the time in microseconds at 0 (32 bits, `now/0`), the sums of the mouse at 16, the limits
    at 32, and the program's part of the input block at 64

  The image is in `COLOR_ATTACHMENT_OPTIMAL`, and the calls leave it so, outside of a rendering. They must fill all of it. It also takes copies
  (`TRANSFER_DST`) when the window allows that. Two frames can overlap on the card, so calls that write to something that the images share begin with a barrier.
  The image is ready at the stage `COLOR_ATTACHMENT_OUTPUT`. So when the calls start with a copy or a compute shader, the source stage of their first barrier has this stage in it.
  With a scene, a frame comes at each refresh of the screen, also when nothing moves.

  `on: id` is the device of the objects in `fun` (`card/2`). When the device of now is another one, nothing runs, and the answer is `{:error, :new_card}`. Without `on:`, `fun`
  must use no objects of its own. `Vole` never runs `fun` again after its device is gone.

  `input: {keep, address, size}` is an input block: the two terms of `Vole.Vk.Door.hold/1` and its whole size, 56 bytes or more (`Vole.Vk.Door.mouse_lock/3`). Each frame gets its
  newest numbers. `Vole` keeps the memory as long as the scene lives. An address that is not the one of `keep` ends the BEAM.

  - In a window with `clear: true` the alpha counts that the scene writes. The colors must have their alpha in them: red at one half is `{0.5, 0.0, 0.0, 0.5}`, and `{0.0, 0.0, 0.0, 0.0}` shows what is behind the window.
    A list of passes needs `clear: {0.0, 0.0, 0.0, 0.0}` for that, because its passes begin with black.
  - `fun` runs in the graphics process, for each image, each time any process shows a new picture and at each new size of the window. So it must be quick,
    only return calls, and never call `Vole`.
  - At a new size, `fun` runs before the program can make images of that size. Until then it can only clear the window. After it, the program calls `scene/2` again.
  - The first run is inside this call, and an error of it raises here. Then the old scene stays. With a minimized window, the first run comes later.
  - An error in a later run ends the scene. The owner gets `{:vole, {:scene, :failed, fun}}`, the reason is in the log, and the pictures stay.
    It names the function that failed, because it can still wait in the mailbox when the next scene is there.
  - A `blend:` that reads what is below it and a `behind:` (`Vole.Items`) cannot read what `fun` draws. In a picture that shows already, such a group is drawn with `:over` and with no `behind:`, and the log has one line. It can read a list of passes.
  - The calling process owns the scene, and the scene ends with it. While it lives, another process gets an `ArgumentError`.
  - `window: name` is another window (`window/2`), and the scene ends when that window closes. Only a listener (`subscribe/2`) gets `{:vole, name, :closed}`, so a process that does not listen hears nothing.
  - The owner replaces its scene with a new call, and `scene(nil)` ends it. After `:ok` or `:failed`, the card no longer uses the old one, so its buffers can go.
  - After `{:vole, :new_card}` the scene is over. Make new objects and call this again. Only a listener (`subscribe/1`) gets it. When the card is lost inside this
    call, the scene is over too, and the answer is `{:error, :new_card}` (`scene(nil)` still answers `:ok`).
  """
  def scene(fun, opts \\ [])
  def scene(passes, opts) when is_list(passes) do
    opts = Vole.Options.check!(opts, [:live, window: :main])
    live = opts[:live]
    checked = Passes.check!(passes, :scene, &Desk.object/1)
    input = if live do
      bytes = Passes.live(live, &Desk.object/1, Passes.ids(checked))
      size = 56 + byte_size(bytes)
      {keep, at} = Door.hold(size)
      Door.poke(at + 56, bytes)
      {keep, at, size}
    end
    ask({:scene, opts[:window], checked, input})
  end
  def scene(fun, opts) do
    opts = Vole.Options.check!(opts, [:input, :on, window: :main])
    input = opts[:input]
    fun == nil or is_function(fun, 1) || raise ArgumentError, "not a scene: #{inspect(fun, limit: 5, printable_limit: 80)}. A scene is a list of passes (see Vole.Card), a function that takes the frame, or nil for none"
    input == nil or match?({keep, at, size} when is_reference(keep) and is_integer(at) and at > 0 and size in 56..1_048_576, input) || raise ArgumentError, "not an input block: #{inspect(input, limit: 5, printable_limit: 80)}. input: is {keep, address, bytes} with the two of Vole.Vk.Door.hold/1 and 56 to 1048576 bytes"
    input == nil or elem(input, 2) <= Door.held(elem(input, 1)) || raise ArgumentError, "the input block is larger than its memory: #{inspect(input)}"
    ask({:scene, opts[:window], fun, input}, on(opts))
  end

  @doc false
  # The scenes of all windows take the shaders of now, for `Vole.Shader.reload/1`: `:ok` or `{:error, text}`.
  def renew do
    if Process.whereis(Vole), do: for([name] <- :ets.match(Vole, {{:scene, :"$1"}, :_}), do: ask({:shaders, name}))
    :ok
  rescue
    e -> {:error, Exception.message(e)}
  end

  @doc """
  Runs `fun.(screen)` in the graphics process and returns its result: the place to make and free the buffers, images and pipelines of a program.
  `screen` is a `Vole.Screen`, and `screen.id` is the id of its device. With `on: id`, `fun` runs only on this device. When the device of now is another one, nothing runs, and
  the answer is `{:error, :new_card}`. Each call that touches an object needs `on:`, also the one that frees it, because an object on another device can end the BEAM.

  - For copies, use its queue `uploads`, only inside `fun`, and wait with a fence (`vkWaitForFences`) or with `vkQueueWaitIdle` for this queue. The other queue (`queue`, number 0)
    belongs to the frame thread, which uses it at the same time. So never use that one, and never call `vkDeviceWaitIdle`, because it touches both. `Vole.scene(nil)` waits for the
    frames of a scene.
  - Many cards have one queue only. There, `uploads` and `queue` are the same one, and each call of `Vole.Vk` that uses it takes turns with the frame thread. The program does nothing for
    this. But a wait for the queue also waits for the frames that the card has, and holds up the next one. A fence waits for the copy only.
  - After a lost card or a crash of `Vole`, the old device is gone with all of its objects, and there is nothing to free.
  - So the device, its command lists and the address `host` of a buffer are valid only inside `fun`. Outside of it `Vole` can crash at any time, and then a call of `Vole.Vk` with an old
    device or list, or `Vole.Vk.Door.poke/2` and `peek/2` at an old address, can end the BEAM.

  An error of `fun` raises here, and `Vole` goes on. While `fun` runs, no process can show a picture, so do long work outside of it.
  When the answer takes over 90 s, the caller exits, but a `fun` that runs goes on to its end. Do not call it again then: it makes its objects twice. `scene/2` is the same.
  `Vole` does not know what `fun` made. Free it when nobody needs it any more, also when a process of the program ends. What is left goes with the card in `close/0`.
  The calls of `Vole.Vk` end only what they made, see `Vole.Vk.Door.play/3`. What another library made on this device must end there too.
  """
  def card(fun, opts \\ []) when is_function(fun, 1), do: ask({:card, fun}, opts |> Vole.Options.check!([:on]) |> on())

  # The device that the objects of the caller need, or nil. A nil from the caller is a mistake, because nothing would check it.
  defp on(opts) do
    case Keyword.fetch(opts, :on) do
      {:ok, id} when is_reference(id) -> id
      {:ok, other} -> raise ArgumentError, "not the id of a device: #{inspect(other, limit: 5, printable_limit: 80)}. on: is the id of the screen that the function of Vole.card/2 got"
      :error -> nil
    end
  end

  @doc """
  Gives the mouse to the window: the pointer hides, and the moves go into the input block `keep`, the first term of `Vole.Vk.Door.hold/1`. `nil` gives it back.
  The answer of the system comes as `{:vole, {:mouse, :locked}}` or `{:vole, {:mouse, :unlocked}}`. The window must be in front for it, and on Linux the pointer must be over the window.
  When the window loses the focus, the lock ends, and the program asks again after `{:vole, {:focus, true}}`.
  The lock belongs to the calling process until `nil`, and it ends with that process. While it lives, another process gets an `ArgumentError`.
  """
  def mouse(keep, opts \\ []) when is_reference(keep) or is_nil(keep), do: ask({:mouse, window(opts), keep})
  defp window(opts), do: Vole.Options.check!(opts, window: :main)[:window]

  @doc """
  Switches the input method (IME) of the window on, for languages with more characters than keys. `nil` switches it off. Each window has its own.
  Call it when a text field gets the focus, and again each time the caret or the text near it moves. It costs little when nothing changed.

      Vole.typing(:main, caret: {x, y, 1, 20}, before: "Hello ", after: "")
      receive do
        {:vole, {:typing, change}} -> change   # %{delete: {0, 0}, insert: "", draft: "にほ", marks: [{0, 6, :line}], caret: {6, 6}}
        {:vole, {:char, c}} -> c
      end
      Vole.typing(:main, nil)

  - `caret: {x, y, w, h}`: where the caret is, in pixels of the window, or in units with `scale: true`. The list of the input method opens near it.
  - `before:`, `after:` and `selected:`: the text around the selection, and the selection. Only the nearest 1,900 bytes of each side go out, and a selection that does not fit goes out empty.
    Without these three, the input method knows no text, and it can delete nothing.
  - `kind:` is `:text` (the start), `:password`, `:number`, `:url` or `:email`. For `:password` no text goes out, and on Windows it has no input method.
  - `lines: true`: the text can have more than one line.

  Each change of the input method comes as `{:vole, {:typing, change}}`, or as `{:vole, name, {:typing, change}}` for another window than `:main`. The program does this, in this order:

  1. Take away the old draft, and the selection.
  2. Delete `{before, after}` bytes on the two sides of the caret.
  3. Insert `insert`.
  4. Show `draft` at the caret. It is not part of the text yet, and the next change replaces it. Draw a line below the parts in `marks` with `:line`, and a stronger one below those with `:strong`, the part that the person chooses now.
     `caret: {from, to}` is the place in the draft, and nil hides the caret. An empty draft has `{0, 0}`.
  5. Call `typing/2` with the new caret and the new text, without the draft.

  All places are bytes, and never inside of a character. Keys that the input method does not take come as `{:char, c}` and `{:key, ...}`, as before, and the keys that it takes do not come.
  When the person goes from one text field to another, call it with nil between the two. That ends an open draft. On Windows a click ends the draft too: its text comes before the click.
  After `{:vole, :new_card}`, and after `window/2` opened the window again, call it again, because a new window starts without it.

  The answer is `:ok`, or `{:error, :no_ime}` when the compositor of Linux has no input method for programs, or when there is no window. The keys then work as before.
  Before the first call, Windows shows the draft in a small window of its own, and the finished text comes as `{:char, c}`.
  """
  def typing(name, opts), do: ask({:typing, name, Vole.Typing.check(opts)})

  @doc """
  Puts something into the clipboard, in one form or in more forms of the same thing.

      :ok = Vole.copy(text: "Hello")
      :ok = Vole.copy([{{:type, "text/html"}, "<b>Hello</b>"}, text: "Hello"])
      {:ok, "Hello"} = Vole.paste(:text)

  - `text:` is UTF-8.
  - `image: {width, height, pixels}` has red, green, blue and alpha for each pixel, from the top left. Other programs get a PNG file, and on Windows also a DIB.
  - `{{:type, name}, bytes}` is any other form. The name is a MIME type on Linux, and the name of a registered format on Windows.

  The answer is `:ok` or `{:error, why}`:

  | Error | What |
  |---|---|
  | `:no_input` | on Linux, the compositor asks for a key or a click in a window of the program first |
  | `:no_focus` | on Linux, no window of the program has the focus |
  | `:busy` | another program holds the clipboard, or another process of this one is at work with it. On Linux only a paste gives it: another paste is not over, or there are too many open files |
  | `:timeout` | another program did not answer for 5 seconds |
  | `:no_clipboard` | there is no window, or the compositor has no clipboard |
  | `:no_memory` | Windows has no room for the bytes |

  On Linux the copy goes when the program or `Vole` ends, and also after a crash of `Vole`. A second window does not end it. On Windows it stays.
  """
  defdelegate copy(all), to: Vole.Clipboard

  @doc """
  What the clipboard has of one kind: `:text`, `:image`, `:files` or `{:type, name}`. `Vole.Clipboard.kinds/0` says what is there.

      with {:ok, text} <- Vole.paste(:text), do: insert(text)
      {:ok, png} = Vole.paste(:image, limit: 20_000_000)

  - `:text` is UTF-8, and each line ends with `\\n`. All other characters stay, also control characters. A line end can hide in a text, so look at it before it goes to a terminal.
  - `:image` is a PNG file, not checked by Vole. A small file can name a very large size, so read the width and the height before you make room for the pixels.
  - `:files` is a list of whole paths on this computer. Vole opens none of them, and does not look if they are there. A file of another computer does not count.
  - `{:type, name}` gives the bytes as they are.

  `limit:` is the largest number of bytes: 64 MB for text, 256 MB for an image, 1 MB for a list of files and 16 MB for others, when you do not say it.

  The call waits for the program that copied: 5 seconds with nothing new, and on Linux 60 seconds in all. Windows go on in that time. The errors are those of `copy/1`, and these:
  `:empty` (nothing of this kind), `:too_large` and `:bad_data` (not UTF-8, no picture, or no file of this computer).
  After `:timeout` on Windows, the next calls can give `:busy` until Windows ends its wait, 30 seconds after the start.
  """
  def paste(kind, opts \\ []), do: Vole.Clipboard.paste(kind, opts)

  @doc """
  Says what can fall onto the window now, or `nil` for nothing. Call it for each `{:drop, :over, ...}`, or nothing can fall. The name is that of the window below the pointer, and a call for another one does nothing.

      receive do
        {:vole, {:drop, :over, x, y, kinds}} -> Vole.accept(:main, if(:files in kinds and x < 300, do: :files))
        {:vole, {:drop, :files, x, y, paths}} -> open(paths)
        {:vole, {:drop, :leave}} -> :nothing
      end

  Another window than `:main` sends `{:vole, name, {:drop, ...}}`. A window that closes, also when `window/2` opens it again, sends no `:leave`.

  - `{:drop, :over, x, y, kinds}`: a person drags something over the window. `kinds` is a list as in `Vole.Clipboard.kinds/0`, and the place is in pixels of the window, or in units with `scale: true`.
  - `{:drop, kind, x, y, data}`: it fell. The data is that of `paste/2`, with the same limits and the same care. It is a copy, and the other program keeps its own.
  - `{:drop, :leave}`: it left the window, or it fell and the data was too large, wrong or did not come.
  """
  defdelegate accept(name, kind), to: Vole.Clipboard

  @doc """
  Says what the picture of a window shows, for a person who does not see it. A screen reader takes this tree, says it, and presses its buttons. Vole draws nothing from it.

  On Linux, the readers get it over AT-SPI, with no other program or library. On Windows, they get it over UI Automation. Tests that ask as a reader does ran on both, but no person with a real screen reader has tried it yet.

  This is a window with a text and a button. `page` has the text as a `Vole.Text` layout, and the same layout is in the picture:

      defmodule Notes do
        def tree(page, saved) do
          {:window, :root, "notes.txt", [], [
            {:button, :save, "Save", [box: {700, 8, 80, 28}, disabled: saved]},
            {:text_field, :page, "Text", [box: {20, 50, 760, 500}, focus: true, lines: true, layout: {20, 50, page.layout}, selection: {page.caret, page.caret}]},
            {:status, :state, if(saved, do: "Saved", else: "Not saved"), [box: {20, 560, 200, 24}, live: true]}
          ]}
        end

        def loop(page, saved) do
          # The picture comes here too, with `Vole.show/2`.
          Vole.access(:main, tree(page, saved))
          receive do
            {:vole, {:access, :press, :save}} -> loop(page, true)
            {:vole, {:access, :select, :page, {_, caret}}} -> loop(%{page | caret: caret}, saved)
            {:vole, :close} -> {page, saved}
            # Also `{:access, :on}`: a reader is there now, and it needs the tree.
            {:vole, _} -> loop(page, saved)
          end
        end
      end

  Each call gives the whole tree of the window, and Vole finds what is new in it. The last tree counts, so one process gives it, also when more processes draw into the window.

  While no reader is there, the call only looks into a table: it does not check the tree and sends nothing. So a program can call it after each change. One with a large tree can wait for `{:access, :on}`, and stop at `{:access, :off}`.
  A wrong tree raises an `ArgumentError` with the id of the node and the reason, but only while a reader is there. `always: true` checks it each time, for the tests of a program: `Vole.access(:main, tree, always: true)`.

  ## A node

  A node is `{role, id, name, options}` or `{role, id, name, options, children}`. The children are in the order in which a person reads them. The first node is a `:window` or a `:dialog`. A tree has 10,000 nodes and 64 levels at most.

  - The role is `:window`, `:group`, `:text`, `:button`, `:check`, `:radio`, `:link`, `:text_field`, `:list`, `:item`, `:tree`, `:menu`, `:menu_item`, `:tab`, `:slider`, `:progress`, `:image`, `:table`, `:row`, `:cell`, `:dialog` or `:status`.
  - The id is any term but nil, and only one node of the tree has it. The same thing keeps its id in the next tree, or the reader loses its place.
  - The name is what the reader says, such as the word on the button, or what an image shows. 16 KB of it count.

  | Option | What |
  |---|---|
  | `box: {x, y, width, height}` | where it is, in pixels of the window, or in units with `scale: true`. Without it, the node does not show now, such as a row that is scrolled away |
  | `focus: true` | the keys go to this node. Only one has it |
  | `checked: true`, `false` or `:mixed` | for what a person can check |
  | `selected: true` or `false` | for what a person can select |
  | `open: true` or `false` | for what opens and closes, such as a menu or an item of a tree |
  | `disabled: true` | it shows, and nobody can press or change it |
  | `value: {now, min, max}` | three numbers, for a slider or the progress of something |
  | `help: text` | a longer explanation. 16 KB of it count |
  | `live: true` | the reader says the node when its name, value or text changes, also when the person is elsewhere |

  An option that is nil is the same as none.

  ## Text

  A `:text_field` needs its text, and a `:text` can have one, so that the person can go through it by letter, word and row. Each place is a number of bytes from the start of the text, and never inside of a character.

  | Option | What |
  |---|---|
  | `layout: {x, y, layout}` | the text as `Vole.Text.layout/2` made it, at the same place as in the picture. It has the text, its rows and the place of each letter |
  | `text: text` | the text without a layout. The reader then knows no places of letters |
  | `rows: places` | only with `text:`, the places where a row starts. The start of the text and each place after a line end count by themselves |
  | `selection: {from, to}` | the caret is at `to`. Without a selection, both are the same |
  | `lines: true` | the text can have more than one line |
  | `password: true` | the reader says that it is a password. The text is one `•` (U+2022) for each letter, and another one raises |
  | `first: place` | `text:` is only a part of the text and starts at this place. All other places still count from the start of the whole text. Give whole lines |

  For a program with one layout for each paragraph, `layout:` is a list of `{x, y, layout, first}`, where `first` is the place at which the layout starts, and `text:` has the whole text.

  Every program of the person that listens to screen readers can read this text. For a password, give `password: true` and one dot for each letter, never the password itself. `Vole.Field.access/3` does it for you, and it makes the node of each other field too.

  The text can have any size, but the reader gets only the 256 KB around the caret, or less. A name is still good for a `:text_field`: it says what the field is for.

  ## What the reader wants

  These events come as `{:vole, event}`, or as `{:vole, name, event}` for another window than `:main`. The program does it, and its next tree is the answer. It can also do nothing.

  | Event | What |
  |---|---|
  | `{:access, :on}` | a reader is there and has no tree. It can come again, such as after a crash in Vole, and to a process that subscribes while a reader is there |
  | `{:access, :off}` | no reader is there any more. On Windows it comes 60 to 90 seconds after the last question, and never while any program listens to UI Automation, as some do all the time |
  | `{:access, :press, id}` | do what a click does |
  | `{:access, :focus, id}` | give it the keyboard |
  | `{:access, :show, id}` | scroll until it shows |
  | `{:access, :value, id, number}` | the value is this now. The number is from `min` to `max` |
  | `{:access, :select, id, {from, to}}` | the selection of the text, with the caret at `to` |
  | `{:access, :text, id, text}` | the field has this text now, in place of all of its text. It is UTF-8 and can have line ends |

  An event can be about a node that the last tree does not have any more, because the program can change it in the same moment.
  The id is one that the program gave, but the text and the moment come from another program. Take them as you take the keys of a person.
  """
  def access(name, tree, opts \\ []), do: Access.put(name, tree, opts)

  @doc """
  Lets the screen reader say one sentence, such as `Vole.say(:main, "3 files copied")`. It is for something that no node of `access/2` shows. For one that does, take `live: true`.
  Without a reader, nothing happens. 16 KB of the text count.
  """
  def say(name, text), do: Access.say(name, text)

  @doc false
  # An error of the graphics process that belongs to the caller raises here.
  def ask(message, on \\ nil) do
    case call(message, on) do
      :ok -> :ok
      {:ok, result} -> result
      {:error, :new_card} = error -> error
      {:error, :no_window} -> closed?(message) || raise ArgumentError, "there is no window #{inspect(elem(message, 1))}"; :ok
      {:error, :no_window, under} ->
        {:window, name, opts, _} = message
        closed?({:show, under}) || raise ArgumentError, "the window under the popup is not there"
        # As when the system does not open the popup.
        send(self(), {:vole, name, :closed})
        {:ok, name, Window.missing(opts, opts, nil)}
      {:error, kind, e, trace} -> :erlang.raise(kind, e, trace)
    end
  end

  @doc false
  # The person can close a popup at any time. When the message about it still waits, the caller could not know it. After `close/1`, no message comes.
  def closed?({:close, name}), do: (receive do {:vole, ^name, :closed} -> true after 0 -> false end)
  def closed?(message) when elem(message, 0) in [:show, :scene, :mouse, :typing, :accept, :set, :grab, :access], do: {:vole, elem(message, 1), :closed} in elem(Process.info(self(), :messages), 1)
  def closed?(_), do: false

  @doc false
  def gone!, do: raise(ArgumentError, "Vole does not run. Call Vole.open/1 first. After a crash its supervisor starts it again, and then the same call works a moment later")
  @doc false
  # A call to one of its helpers.
  def helper(name, message) do
    GenServer.call(name, message, :infinity)
  catch
    :exit, {:noproc, _} -> gone!()
  end

  defp call(message, on) do
    GenServer.call(Vole, {System.monotonic_time(:millisecond) + @wait, on, message}, @wait)
  catch
    :exit, {:noproc, _} -> gone!()
    :exit, {:timeout, _} = why ->
      # The only trace of a wait with no end. Each door call that waits is on a dirty scheduler, so this look does not wait for it.
      with pid when is_pid(pid) <- Process.whereis(Vole), {_, stack} <- Process.info(pid, :current_stacktrace) do
        :logger.error("the graphics process gave no answer in #{div(@wait, 1000)} s, it is here:\n#{Exception.format_stacktrace(stack)}")
      end
      :erlang.raise(:exit, why, __STACKTRACE__)
  end

  @doc """
  Sends the events of the window `:main` to a process, first the size of its inside, and then `{:state, state}` when that is not `:normal`. With `window: name` it is another window, and its events are `{:vole, name, event}`.
  """
  def subscribe(pid \\ self(), opts \\ []) when is_pid(pid), do: ask({:subscribe, window(opts), pid})

  @doc """
  Asks for one message at the next refresh of the screen: `{:vole, {:beat, at, step}}`, or `{:vole, name, {:beat, at, step}}` with `window: name`. It returns `:ok` at once. A program that draws
  all the time calls it one time for each picture:

      defp loop(x, last) do
        receive do
          {:vole, {:beat, at, _}} ->
            # The time since the last picture in seconds, and no more than a tenth.
            x = x + 200 * min(at - last, 100_000) / 1_000_000
            Vole.show([{:rect, x, 40, 60, 60, fill: "f1ece0"}])
            Vole.beat()
            loop(x, at)
          {:vole, {:key, :down, :escape}} -> Vole.close()
          {:vole, _} -> loop(x, last)
        end
      end

      Vole.beat()
      loop(0.0, System.monotonic_time(:microsecond))

  `at` is the moment of the refresh on the clock of `System.monotonic_time(:microsecond)`, and `step` the microseconds between two refreshes of the screen. `round((at - last) / step)` says how many
  refreshes passed, so it is 2 when the last picture came one too late. `step` belongs to the screen, so never use it as the step of a game: the game would run faster on a faster screen.

  A game with fixed steps collects the time, and makes one step for each part of it. What is left waits for the next picture. This is a whole program:

      defmodule Ball do
        # The time of one step in microseconds, the same on each screen.
        @step 16_667

        def run do
          {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Ball.Supervisor)
          {:ok, _} = Vole.open(supervisor: Ball.Supervisor, title: "Ball", size: {400, 300})
          Vole.beat()
          loop({0, 3}, System.monotonic_time(:microsecond), 0)
        end

        defp loop(ball, last, left) do
          receive do
            {:vole, {:beat, at, _}} ->
              # After a long wait the game goes on with a tenth of a second at most.
              {{x, _} = ball, left} = steps(ball, left + min(at - last, 100_000))
              Vole.show([{:circle, x + 20, 150, 20, fill: "f1ece0"}])
              Vole.beat()
              loop(ball, at, left)
            {:vole, {:key, :down, :escape}} -> Vole.close()
            {:vole, :close} -> Vole.close()
            {:vole, :lost} -> :ok
            {:vole, _} -> loop(ball, last, left)
          end
        end

        defp steps(ball, time) when time >= @step, do: ball |> step() |> steps(time - @step)
        defp steps(ball, time), do: {ball, time}

        defp step({x, speed}) when x + speed in 0..360, do: {x + speed, speed}
        defp step({x, speed}), do: {x, -speed}
      end

      Ball.run()

  - Each call gives one message, so a slow program gets fewer beats and its mailbox does not fill. A second call before the message changes nothing. Any process can call it, and only that process gets the message.
  - A picture that the program shows after a beat goes to the system at once. The system can show it at the next refresh or one later. While a scene (`scene/2`) or a motion runs, the frame of the beat goes
    out with the last picture, and the new picture goes out one refresh later.
  - The beat comes also when the program shows nothing, or the same picture. No frame is drawn for it.
  - A window that is minimized has 10 beats in a second, and one that nobody sees too when the compositor of Linux stops its frames. So a game goes on slowly and takes no time of the processor. A game that must stand still
    then listens to `{:size, 0, 0}` and `{:focus, false}`.
  - While the screen is off on Windows, about 120 beats come in a second, with the `step` of the screen. So take the time from `at`, and never count the beats.
  - Each window has its own beat, that of the screen that it is on. With screens of different rates, `step` can be the one of another screen for the first beats, and in a program that does not take each refresh.
  - With `window: false` there is no refresh, and the beats come 60 times in a second. `at` is then a whole number of steps, and the message comes up to 2 ms after it. `read/1` draws the picture.
  - The message comes also when the window closes or `Vole` crashes in between, 0.1 s later at most. After the end of the window a call raises as `show/2` does, or returns `:ok` with no message when
    `{:vole, name, :closed}` waits in the mailbox. While no `Vole` runs, it raises an `ArgumentError`.
  """
  def beat(opts \\ []) do
    name = window(opts)
    hwnd = Names.handle(name)
    cond do
      is_integer(hwnd) and Door.frame_beat(hwnd, self(), name, periods()) == :ok -> :ok
      Process.whereis(Vole) == nil -> gone!()
      name == :main or hwnd != nil -> even(name)
      closed?({:show, name}) -> :ok
      true -> raise ArgumentError, "there is no window #{inspect(name)}"
    end
  end
  defp periods, do: (case :ets.lookup(Vole, :periods) do [{_, periods}] -> periods; [] -> "" end)
  # No window has a refresh for it: with `window: false`, and while `Vole` opens a window again after a crash.
  @even 16_667
  defp even(name) do
    timer = Process.get({Vole, :beat, name})
    if timer == nil or Process.read_timer(timer) == false do
      at = (Integer.floor_div(System.monotonic_time(:microsecond), @even) + 1) * @even
      event = {:beat, at, @even}
      Process.put({Vole, :beat, name}, Process.send_after(self(), if(name == :main, do: {:vole, event}, else: {:vole, name, event}), -Integer.floor_div(-at, 1000), abs: true))
    end
    :ok
  end

  @doc "The time for `{:move, from, start, ms, items}`, in microseconds."
  def now do
    {ticks, second} = Door.clock()
    div(ticks * 1_000_000, second)
  end

  @doc """
  What the window shows, read back from the card: `{width, height, pixels}`, 4 bytes (red, green, blue, alpha) for each pixel, or
  nil when the window is minimized or the card is lost in this moment. With a window it is for tests: it makes the images of the window again, so some frames are lost.
  With `window: false` it loses nothing.

  The colors have their alpha in them (multiplied): red at one half over nothing is 128, 0, 0, 128, and 0, 0, 0, 0 is a pixel with nothing in it. `clear: true` of `set/2` changes none of these bytes,
  and what is behind the window is not in them. `Vole.Png.straight/1` takes the alpha out of the colors.

  `format:` is the order of the bytes: `:rgba8`, the one when nothing is given, or `:bgra8` for blue, green, red, alpha, as in `picture/3`.
  """
  def read(opts \\ []) do
    [format: format, window: window] = opts |> Vole.Options.check!(window: :main, format: :rgba8) |> Enum.sort()
    format in [:rgba8, :bgra8] || raise ArgumentError, "format: is :rgba8 or :bgra8, and not #{inspect(format, limit: 5, printable_limit: 80)}"
    # The same turn is the way there and the way back.
    with {w, h, pixels} when format == :bgra8 <- ask({:read, window}), do: {w, h, Screen.rgba(pixels, :bgra8)}
  end

  @doc """
  Draws `items` into a picture of this size and returns its bytes, 4 for each pixel: blue, green, red, alpha. That is the order of `xrgb8888` in the shared memory of Wayland,
  so a program can put the bytes on a surface of its own, for example a bar or a title bar. For a PNG file there is `png/3`.

      bytes = Vole.picture([{:rect, 0, 0, 640, 40, fill: "f1ece0"}, {:text, 12, 26, 16, "2b2118", "12:30", []}], {640, 40})

  - `clear:` is the color where no item is, as in `Vole.Items`. When nothing is given, all four numbers are 0 there.
  - `format: :rgba8` gives the same bytes in the order red, green, blue, alpha, as `read/1`. This is the order that most other programs and image libraries take.
  - `format: :rgba16f` gives 8 bytes for each pixel: red, green, blue, alpha, each as a `float-little-16`. This is for colors outside of sRGB, for more than 256 steps between two colors, and for a
    program that goes on with the numbers. They have the curve of sRGB, so 1 is the 255 of the other formats. A color outside of sRGB, such as `{:p3, 1, 0, 0, 1}` or `{:srgb, 2, 2, 2, 1}`, has numbers
    under 0 or over 1 there, from -100 to 100. `:rgba8` and `:bgra8`, the format when nothing is given, cut them to 0 to 1. The filter `{:colors, numbers}` cuts them in each format.

  The colors have their alpha in them (multiplied) in each format, as in `read/1`: red at one half over nothing is 128, 0, 0, 128 in `:rgba8`. A program that wants the alpha beside the color takes it out:

      pixels = Vole.picture([{:rect, 0, 0, 8, 8, fill: "ff000080"}], {8, 8}, format: :rgba8)
      <<128, 0, 0, 128, _::binary>> = pixels
      <<255, 0, 0, 128, _::binary>> = Vole.Png.straight(pixels)

  The window and the pictures of `show/2` do not change. A wave or a motion is as in this moment. It needs `open/1`, with a window or with `window: false`, and any number of
  processes can call it. A wrong item, a wrong option, a wrong size and an error of the card raise here, and `Vole` goes on.
  """
  def picture(items, size, opts \\ []) do
    match?({w, h} when is_integer(w) and is_integer(h), size) || raise ArgumentError, "not a size for a picture: #{inspect(size, limit: 5, printable_limit: 80)}. It is {width, height} in whole pixels"
    %{clear: clear, format: format} = opts |> Vole.Options.check!(format: :bgra8, clear: "00000000") |> Map.new()
    format in [:bgra8, :rgba8, :rgba16f] || raise ArgumentError, "format: is :bgra8, :rgba8 or :rgba16f, and not #{inspect(format, limit: 5, printable_limit: 80)}"
    wide = format == :rgba16f
    # The kept rows of letters have their colors in them.
    keep = if(wide, do: :wide, else: :picture)
    {drawing, clear} = Paints.wide(wide, fn -> {Drawing.make(items, keep: keep, size: size), Drawing.color(clear)} end)
    # The card has no `:rgba8` of its own, so its programs are made one time for both orders.
    picture = ask({:picture, drawing, size, {if(wide, do: :rgba16f, else: :bgra8), clear}})
    Emoji.keep(keep, drawing.images, drawing.plain)
    if(format == :rgba8, do: Screen.rgba(picture, :bgra8), else: picture)
  end

  @doc """
  Draws items into a picture of this size, as `picture/3`, and returns the bytes of a PNG file. `size` is `{width, height}` in whole pixels.

      sun = {:circle, 60, 60, 50, fill: "f1c40f"}
      bytes = Vole.png([sun], {120, 120})
      <<137, "PNG", _::binary>> = bytes

  `Vole.png(items, {120, 120}, "sun.png", clear: "ffffff")` writes the file.

  - `clear:` is the color where no item is, as in `picture/3`. Without it, the picture is clear there, and the file has the alpha of each pixel. The alpha stands beside the color in the file, as PNG wants it, and is not multiplied.
  - For a sharp picture on a phone, take a group with a scale and a larger size: `Vole.png([{:group, [scale: 2], items}], {240, 240})`.
  - It needs `open/1`, with a window or with `window: false`, and draws all that `picture/3` draws. `svg/3` and `pdf/2` have paths in place of pixels, and need no card.
  """
  def png(items, size, opts \\ [])
  def png(items, size, opts) when is_list(opts) do
    opts = Vole.Options.check!(opts, clear: "00000000")
    pixels = picture(items, size, [format: :rgba8] ++ opts)
    Vole.Png.pack(elem(size, 0), Vole.Png.straight(pixels))
  end
  def png(items, size, path) when is_binary(path), do: png(items, size, path, [])
  @doc "Writes the bytes of `png/3` into a file."
  def png(items, size, path, opts) when is_binary(path), do: File.write!(path, png(items, size, opts))

  @doc """
  Writes pages as a PDF, with paths and not with pixels, so they are sharp at each size. `pages` is a list of `{items, {width, height}}`, and one pixel of the items is one point, which is 1/72 of an inch. A4 is `{595, 842}`.

      star = Vole.Path.points(for i <- 0..4, do: {60 + 50 * :math.sin(i * 2.5133), 60 - 50 * :math.cos(i * 2.5133)})
      bytes = Vole.pdf([{[{:path, star, fill: "f1c40f", stroke: {2, "2b2118"}}], {120, 120}}], title: "A star")
      <<"%PDF-1.7", _::binary>> = bytes

  `Vole.pdf(pages, "star.pdf", title: "A star")` writes the file. The options are `title:`, `author:`, `lang:` (such as `"en-US"`) `date:` (a `DateTime`) and `fonts:` as in `open/1`, for the names in a `:text`. The same pages and options give the same bytes.

  - A `:move` is written at its end. The paper is below the items, so give a page a `:rect` for another color.
  - A `:text` and a `:layout` are text in the file too, for search and copy, and are sharp at each size. The file has the outlines of the letters that it needs, one time for all pages. Without `fonts:`, the names are those of `open/1`,
    and with no window `:reg` and `:bold` of the system. A font can say that it must not go into a file, and then this raises.
  - An emoji is in color, and search and copy find its characters. One from `COLR` becomes paths and gradients, and one from `CBDT` or `sbix` an image. The file has each of them one time, for all places and sizes.
    A few blends of `COLR` that a PDF does not have are written as near ones, and a gradient around a point as one color. An emoji that is wrong, or that needs too much time or memory, is a letter with one color, with a line in the log.
  - An image needs its card, see `Vole.Card.image/2`, and has the format `:rgba8` or `:bgra8`. All else needs no card and no `open/1`.
  - These raise an `ArgumentError`: a wave, a sweep gradient, a gradient between two circles that touch with `extend: :repeat` or `:mirror`, `shadow:`, `filter:`, `behind:`, a `matrix:` with 16 numbers, clear `:triangles`, places of `:many` in a buffer, a color that is not white for a place of `:many` with an image or an emoji, each color for one with a gradient or clear `:triangles`, and the blends that are not in this list:
    `:multiply`, `:screen`, `:overlay`, `:darken`, `:lighten`, `:color_dodge`, `:color_burn`, `:hard_light`, `:soft_light`, `:difference`, `:exclusion`, `:hue`, `:saturation`, `:color`, `:luminosity`. `picture/3` and `Vole.Card.image/2` can make an image of such an item.
  - A group with `link:` opens an address with a click, see `Vole.Items`.
  - A file has at most 256 MB of paths and images before they are packed, a page at most 14,400 points on a side, 1,048,576 letters, and as many images at places of `:many`. One with `slice:` is up to nine images.
  """
  def pdf(pages, opts \\ [])
  def pdf(pages, opts) when is_list(opts), do: Vole.Pdf.write(pages, opts)
  def pdf(pages, path) when is_binary(path), do: pdf(pages, path, [])
  @doc "Writes the bytes of `pdf/2` into a file."
  def pdf(pages, path, opts) when is_binary(path), do: File.write!(path, Vole.Pdf.write(pages, opts))

  @doc """
  Writes items as an SVG file, with paths and not with pixels, so they are sharp at each size. `size` is `{width, height}`. A browser shows the file, and it can also stand inside of a page of HTML.

      sun = {:gradient, {:circle, {60, 60}, 50}, [{0, "f1c40f"}, {1, "e67e22"}], []}
      bytes = Vole.svg([{:circle, 60, 60, 50, fill: sun}], {120, 120}, title: "The sun")
      true = String.ends_with?(bytes, "</svg>\n")

  `Vole.svg(items, {120, 120}, "sun.svg", title: "The sun")` writes the file. The options are `title:`, `lang:` (such as `"en-US"`) and `fonts:` as in `open/1`, for the names in a `:text`. The same items and options give the same bytes.

  - A `:move` is written at its end. What no item covers is clear, so give the picture a `:rect` for the paper.
  - The letters of a `:text` and a `:layout` are paths, so they look the same in each program and need no font there. Each one is in the file one time. Beside them, each row is there as a `<text>` that nobody sees, for search
    and for a reader of the screen. As in `pdf/2`, a font can say that it must not go into a file, and then this raises.
  - An emoji is in color, one time in the file for all places and sizes. The rest of `pdf/2` about emoji is true here too.
  - `filter:` with `{:blur, 4}` and `{:shadow, {0, 6}, 8, color}`, and `shadow:` of a rectangle and a circle, are filters of SVG. A gradient can have each `extend:`.
  - An image needs its card, see `Vole.Card.image/2`, and has the format `:rgba8` or `:bgra8`. The file has it as a PNG. All else needs no card and no `open/1`.
  - These raise an `ArgumentError`: a wave, a sweep gradient, a gradient between two circles that touch or when none is inside of the other, the filters `:colors` and `:shader`, `behind:`, a `matrix:` with 16 numbers, `:triangles` that are clear or have more than one color, places of `:many` in a buffer, a color that is not white for a place of `:many` with an image or an emoji, each color for one with a gradient or clear `:triangles`, and the blends that `pdf/2` does not have.
    `picture/3` and `Vole.Card.image/2` can make an image of such an item.
  - A group with `link:` opens an address with a click, see `Vole.Items`.
  - The file has no script and no address of another file. The strings of the items, `title:` and `lang:` can come from a stranger: they stay text, and a character that XML forbids becomes U+FFFD.
  - A file has at most 256 MB of paths and images, a side of at most 14,400, and 1,048,576 letters. For images at places of `:many`, the limit of `pdf/2` is true here too.

  Blends, masks and shadows need a program with newer CSS, such as a browser. An older one can leave them out.
  """
  def svg(items, size, opts \\ [])
  def svg(items, size, opts) when is_list(opts), do: Vole.Svg.write(items, size, opts)
  def svg(items, size, path) when is_binary(path), do: svg(items, size, path, [])
  @doc "Writes the bytes of `svg/3` into a file."
  def svg(items, size, path, opts) when is_binary(path), do: File.write!(path, Vole.Svg.write(items, size, opts))

  @doc """
  The times of the last frames, the oldest first. `open/1` needs `log: n` for it, and there are up to 9 frames less than `n`. The frames go on while this reads.
  Each frame is a map with its number `id` and these microseconds on the clock of `now/0`: `awake` (the refresh woke the frame thread, or a picture did when it stood still), `free` (the image was free),
  `submitted` (the card has the work) and `presented` (the system has the frame). `card` is the microseconds that the card needed for the scene and the pictures, or nil
  when they are not known yet. `work` is the microseconds that the process of `Vole` worked on the picture that was the newest one at `awake`, or nil. So all frames of one picture have the same number.

  The newest frame is missing until the next one is there, because the frame thread can still write it. A window that stands still draws no next one, so a program that waits here for the frame of its last `show/2`
  waits with no end. For the time of a frame take `beat/1`: `at` is the refresh, a picture that the program shows then goes to the system at once, and the message comes also while nothing moves.

  It does not say when a frame came on the screen, or if the system showed it. New images start a new log: a new size, a scene with an input block of another size,
  `read/0` and a lost card. A minimized window gives `[]`.

  A program can show the time of the card while it runs. The last frames have none yet:

      ms = Vole.log() |> Enum.reverse() |> Enum.find_value(0, & &1.card) |> Kernel./(1000)

  With `window: false` a frame is one `read/1`, and the last one is there at once with its `card`: `List.last(Vole.log()).card`. `awake`, `free` and `submitted` are then the moment when the drawing began, and `presented` is
  the one when its pixels were there. Up to `n` frames are in the list. `Vole.Card.times/1` has the parts of a scene, one for each pass, but only with a window.
  """
  def log(opts \\ []) do
    {rows, n, ns, works} = ask({:log, window(opts)})
    {_, second} = Door.clock()
    us = &div(&1 * 1_000_000, second)
    frames = for <<id::little-64, awake::little-64, submitted::little-64, presented::little-64, from::little-64, to::little-64, free::little-64, _::binary-24 <- rows>>, id > 0 do
      %{id: id, awake: us.(awake), free: us.(free), submitted: us.(submitted), presented: us.(presented), card: if(from > 0 and to > 0, do: (to - from) * ns / 1000)}
    end
    last = frames |> Enum.map(& &1.id) |> Enum.max(fn -> 0 end)
    # The frame thread writes while the rows are copied: the newest one can be half done, and the oldest ones can have new numbers in them.
    # shortcut: room for 8 new frames in one copy. More is needed for a log of 1,000,000 frames or for thousands of frames per second.
    # Without a window nobody writes in this moment.
    frames = frames |> Enum.filter(&(n == nil or (&1.id < last and &1.id > last - n + 8))) |> Enum.sort_by(& &1.id)
    frames |> Enum.map_reduce({nil, Enum.sort(works)}, fn f, works -> {work, _} = works = newest(works, f.awake); {Map.put(f, :work, work), works} end) |> elem(0)
  end
  defp newest({_, [{at, work} | rest]}, awake) when at <= awake, do: newest({work, rest}, awake)
  defp newest(works, _), do: works

  @doc """
  Opens one more window, or changes the one with this name: `{:ok, name, missing}`. `missing` has the options that do nothing on this system. The name is any term, and
  `:main` is the window of `open/1`, which must run.

      {:ok, :settings, _} = Vole.window(:settings, title: "Settings", size: {480, 360}, parent: :main)
      :ok = Vole.show([{:rect, 0, 0, 480, 360, fill: "f1ece0"}], window: :settings)
      wait = fn wait -> receive do {:vole, :settings, :close} -> Vole.close(:settings); {:vole, :settings, _} -> wait.(wait) end end
      wait.(wait)

  A menu is a window with `popup:`:

      rows = [open: "Open", close: "Close"]
      {:ok, :menu, _} = Vole.window(:menu, popup: :main, at: {12, 0, 40, 28}, side: :below, size: {220, 60})
      texts = for {{_, text}, n} <- Enum.with_index(rows), do: {:text, 12, 20 + 30 * n, 16, "2b2118", text, []}
      :ok = Vole.show([{:rect, 0, 0, 220, 60, fill: "f1ece0"} | texts], window: :menu)
      receive do
        {:vole, :menu, {:mouse, :up, :left, x, y}} when x in 0..219 and y in 0..59 -> Vole.close(:menu); rows |> Enum.at(div(y, 30)) |> elem(0)
        {:vole, :menu, :closed} -> nil
      end

  - `title:`, `size:`, `at:`, `focus:` and `log:` are those of `open/1`, with the same start values.
  - `scale: true`: the numbers of this window are units of its screen, see `open/1`.
  - `parent: name`: the window stays in front of that one and closes with it.
  - The calling process owns the window, and gets its events as `{:vole, name, event}`, first the size. When this process ends, its window closes. While it lives, only this process can change or
    close the window, and another one gets an `ArgumentError`.
  - Each process can show a picture in it, with `window: name` in `show/2`. `scene/2`, `mouse/2`, `read/1`, `log/1`, `subscribe/2` and `Vole.Card.live/2` take `window:` too. Without it, they mean `:main`.
    `typing/2` and `accept/2` take the name first.
    A name that is not there raises an `ArgumentError`.
  - The other options of `set/2` count here too, when the window opens and later.
  - A second call of the owner changes the options that it names, as `set/2`. With no new value, nothing happens.
    Only for another `parent:` or `clear:` the window opens again, with its pictures, its scene and its listeners, and so do the windows that have it as `parent:`.
    Each of them keeps the size that it has now, and on Windows its place. One that is maximized, minimized or in fullscreen has the `size:` and the `at:` of its options when it is normal again.
    When it had the keyboard, `{:focus, false}` comes first, and `{:mouse, :unlocked}` when it had the mouse.
  - The person can ask for the end of the window. That is the event `:close`, and the program closes the window. When nobody listens, only this window closes. With `:main`, `Vole` ends.
  - After a lost card or a crash of `Vole`, the window is there again with its name, its options and its pictures, and each listener gets `{:vole, name, :new_card}`.
    After a crash, a window whose owner is gone does not come back. One that the system does not open then is closed, and the others go on.
  - `{:vole, name, :closed}` says that the window is gone: its owner or its parent went, a popup closed, or `Vole` ended. When `Vole` ends with `{:vole, :lost}`, `{:vole, name, :lost}` comes in its place.
    Receive it before you open the window again. While it waits, this function opens nothing and gives `{:ok, name, []}`. With `popup:` it takes the message out and opens the popup.

  For a popup:

  - `popup: name` is the window under it, and that one can be a popup too, for a submenu. `at: {x, y, width, height}` is the rectangle in that window that the popup belongs to,
    from the top left of its inside, in real pixels, or in units when that window has `scale: true`. `side:` is `:below` (the start), `:above`, `:right` or `:left` of the rectangle. `size:` is the inside of the popup.
    `log:`, `cursor:` and `clear:` count too, and the other options do nothing. `popup:` stays as it was, and a change of `at:` or `side:` names it again and opens the popup again. A popup cannot be the `parent:` of a window.
  - Do not count on its place. With no room on this side, the system turns it to the other side or slides it along the edge of the screen, and Vole does not say where it is.
  - While it is open, the keys go to it, and the window under it sends no `{:focus, false}` for that. Open it in answer to a press or a key. Without one before it, Linux gives it no keys,
    and a click in another program does not close it.
  - It closes when the person presses outside of it, presses Escape or goes to another program, and with the window under it. Its owner gets `{:vole, name, :closed}`, and never `:close`.
    The answer of this function is `{:ok, name, missing}` also when the system does not open the popup. Then `:closed` comes at once.
  - While `:closed` waits in the mailbox of the caller, `show/2`, `scene/2`, `mouse/2`, `typing/2` and `accept/2` do nothing and give `:ok`. `close/1` does the same, and takes the message out.
  - There is one chain of popups at a time. A new popup, a press in a window of the program and a window that opens again close each popup that is not this window or under it, the topmost one first.
  - After a lost card it stays, as each window. After a crash of `Vole` it does not come back, and its owner gets `:closed`.

  A press on the title of an open menu is a press outside of the popup. So the menu closes, and then the press comes to the window under it, as each other one.
  A program that opens the menu at a press there opens it again at once, and the person cannot close it with its title. So take this press out of the mailbox when the menu closes:

      defmodule Menu do
        # The title of the menu in the picture of `:main`.
        defguardp title(x, y) when x >= 12 and x < 52 and y >= 0 and y < 28
        def loop(open) do
          receive do
            {:vole, {:mouse, :down, :left, x, y}} when title(x, y) and not open ->
              {:ok, :menu, _} = Vole.window(:menu, popup: :main, at: {12, 0, 40, 28}, size: {220, 60})
              :ok = Vole.show([{:rect, 0, 0, 220, 60, fill: "f1ece0"}], window: :menu)
              loop(true)
            {:vole, :menu, :closed} ->
              # The press that closed the menu comes right after this message. After Escape there is none.
              receive do {:vole, {:mouse, :down, :left, x, y}} when title(x, y) -> :ok after 50 -> :ok end
              loop(false)
            {:vole, :close} -> Vole.close()
            {:vole, _} -> loop(open)
            {:vole, :menu, _} -> loop(open)
          end
        end
      end

  When the program closes the menu itself, with `close/1`, no `:closed` comes, and it goes on with `loop(false)`.

  There are at most 64 windows, with `:main`. One more raises, and so does a call after `open/1` with `window: false`.
  """
  def window(name, opts) do
    opts = Names.check!(name, opts)
    # What `show/2` kept for windows that closed by themselves.
    for {{Drawing, {:show, old}}, _} when old != :main <- Process.get(), Names.handle(old) == nil, do: Drawing.forget({:show, old})
    # A new window needs a second call. Before it, each `:closed` of the window that had this name is in the mailbox.
    with :none <- ask({:window, name, opts, false}) do
      cond do
        is_map_key(opts, :popup) -> closed?({:close, name}); ask({:window, name, opts, true})
        closed?({:show, name}) -> {:ok, name, []}
        true -> ask({:window, name, opts, true})
      end
    end
  end

  @doc """
  Changes an open window: `{:ok, missing}`. `missing` has the options that have no effect on this system or with this compositor, and a program can ignore it. `:main` is the window of `open/1`.

      {:ok, _} = Vole.set(:main, title: "Letter 2", min: {400, 300}, state: :maximized)

  - `title:` a text
  - `at: {x, y}`: the place of the whole window on the screen. Not on Linux
  - `size: {w, h}`: the inside of the window. A compositor that places the windows side by side can choose another one. A maximized window has the size when it is normal again.
  - `min:`, `max:`: the limits `{w, h}` for the inside when the person changes the size. A 0 is no limit. On Windows they also hold the size that the program sets, and a new limit changes a window that does not fit at once.
  - `state: :normal | :maximized | :fullscreen | :minimized`. The event `{:state, state}` says when the window changed. Linux does not say when a window is minimized, and `:normal` does not end that there.
  - `screen: name`: the screen for `:fullscreen`, by the name that the system gives it, such as `"DP-1"` or `"\\\\\\\\.\\\\DISPLAY1"`. Without it the system takes the screen with the window. In another state it waits for the next `:fullscreen`.
  - `on_top: true`: in front of the windows of all programs. Not on Linux. A window with `parent:` is there too while its parent is.
  - `frame: false`: no title bar and no border. On Windows the inside then has the size of the whole window. On Linux, when the compositor draws no title bar, Vole draws one:
    the title and the buttons to minimize, maximize and close. It moves the window, a double click maximizes it, and the edges around change its size. It stands above the inside, so `size:` and the places of the mouse
    do not count it. A normal window keeps its inside when this bar comes or goes, and a maximized one its outside. A compositor without `wl_subcompositor` or `wl_shm` has no bar, and then `frame: true` is in `missing`.
  - `attention: true`: a mark for the person, such as a color in the taskbar, until the window has the focus
  - `focus: true`: asks for the focus. The system can refuse, and then shows a mark at most.
  - `cursor:`: the pointer of the mouse over the inside of the window. It is `:arrow` at the start. The others are `:hand`, `:text`, `:cross`, `:wait`, `:progress`, `:help`, `:no`, `:move`,
    `:left_right`, `:up_down`, `:left_up`, `:right_up`, which are the directions of an edge or a corner, and `:none` for no pointer.
    `{w, h, rgba, {x, y}}` is a picture with the place of its tip, in real pixels. A compositor without shapes for the pointer takes only a picture and `:none`, and keeps the old pointer for the other names.
    So after `:none` or a picture, no name brings the pointer of the system back there, also not `:arrow`. Only another picture shows one again.
    Each window needs a picture of its own there. A window without one has the pointer of another window, or none.
  - `icon:`: the picture `{w, h, rgba}` of the window in the taskbar and in the title bar, a list of the same picture in more sizes, or nil for that of the system. On Linux only with a compositor that takes icons.
    A picture that is not a square gets empty pixels around it. All windows of the program get an icon with `app_id:` of `open/1` too.
  - `clear: true`: the person sees what is behind the window where nothing is drawn in it, and an item with an opacity mixes with that. Without it the window is black there. For `:main` it is an option of `open/1`,
    and another value raises here. Another window opens again for a change, with the size of now, as for another `parent:` in `window/2`. When the card or the system shows each window without its alpha, `:clear` is in `missing`, and the window is as without the option.
    A new card can differ. After `:new_card`, `Vole.set(name, clear: true)` says again if the option works.
    The whole rectangle of the window takes the mouse as before, also where nothing is drawn and with `frame: false`. A scene has to write the right alpha, see `scene/2`.

  A picture has 1 to 256 pixels on each side, and `rgba` has 4 bytes for each of them. The colors are not multiplied with alpha:

      red = :binary.copy(<<255, 0, 0, 255>>, 32 * 32)
      {:ok, _} = Vole.set(:main, cursor: {32, 32, red, {16, 16}}, icon: {32, 32, red})

  All numbers are real pixels, but in a window with `scale: true` (`open/1`) `size:`, `min:` and `max:` are in units. Each process can change `:main`, and only its owner another window. The change is at the system when the call returns, but the title bar that Vole draws comes and goes a moment later. When the system does not answer for a window, only the calls that change a window wait.

  After a lost card or a crash of `Vole`, the window has the last value of each option, and the last state that the program or the person gave it. `attention:` and `focus:` do not come back,
  and a window of Linux that was minimized is not minimized then.

  In a popup only `size:`, `cursor:` and `clear:` count, and the popup opens again for a new size and for another `clear:`. A new place of a popup is for `window/2`, and `at:` raises here.
  """
  def set(name, opts) do
    opts = opts |> Vole.Options.check!(Window.options()) |> Names.values()
    # A popup that the person closed.
    with {:ok, _, missing} <- ask({:set, name, opts}), do: {:ok, missing}, else: (:ok -> {:ok, []})
  end

  @doc """
  The screens that the person has on now, as a list of maps:

      largest = Enum.max_by(Vole.screens(), fn %{size: {w, h}} -> w * h end)
      {:ok, _} = Vole.set(:main, state: :fullscreen, screen: largest.name)

  - `name`: the name that `screen:` of `set/2` takes, such as `"DP-1"` or `"\\\\\\\\.\\\\DISPLAY1"`
  - `at`: the place `{x, y}` of its top left, as `at:` of `set/2` counts. nil on Linux, where a window has no place
  - `size`: `{w, h}` in real pixels, as the person sees it, also when the screen is turned
  - `work`: the part `{x, y, w, h}` that the taskbar leaves free, or nil on Linux
  - `scale`: 1.5 for a screen that shows all things at 150 %. Linux says a whole number here, 2.0 for that screen, and the event `{:scale, 1.5}` of a window has the true one.
  - `hz`: how often the screen shows a new picture in one second, or nil when the system does not know it. Windows says a whole number here.
  - `main`: true for the screen with the main taskbar, and nil on Linux

  nil is what the system does not say. An old compositor can have no `name` and no `scale` too.

  When a screen comes, goes or changes, each listener of `:main` gets `{:vole, :screens}`, one time for changes of the same moment. With `window: false`, the list is empty and no event comes.
  Ask again after `:new_card`, because a change during a crash of `Vole` can bring no event.
  """
  def screens, do: Screens.screens()

  @doc """
  The theme that the person chose for programs: `:light`, `:dark` or `:unknown`. With `window: false` it is always `:unknown`.

      paper = if(Vole.theme() == :dark, do: "2b2118", else: "f1ece0")
      :ok = Vole.show([{:rect, 0, 0, 900, 600, fill: paper}])

  On Linux it comes from the settings of the desktop, over D-Bus (`org.freedesktop.portal.Settings`). It is `:unknown` when the person has no wish, which is also the light theme of some desktops,
  and when the desktop has no such service. In the first second of a window the call can wait for the desktop. One that is slower brings the event below.

  When the person changes it, each listener of `:main` gets `{:vole, {:theme, theme}}`. `Vole` changes no color by itself, only that of the title bars that it draws on Linux.
  Ask again after `:new_card`, because a change during a crash of `Vole` can bring no event.
  """
  def theme, do: Screens.theme()

  @doc """
  The person holds the window by its inside from now on: `:move` moves it with the pointer, and the others change its size as that edge or corner does. For a window that draws its own title bar and border:

      receive do
        {:vole, {:mouse, :down, :left, _, y}} when y < 32 -> Vole.grab(:main, :move)
      end

  `place` is `:move`, `:top`, `:left`, `:right`, `:bottom`, `:top_left`, `:top_right`, `:bottom_left` or `:bottom_right`. Call it while the left button is down that went down in this window.
  Then the answer is `{:ok, []}`. It is `{:ok, [:grab]}`, and nothing happens, when that button is up again, in a popup, in fullscreen, while `mouse/1` keeps the mouse, and for a window that is gone.

  The system has the mouse then, so `{:mouse, :free}` comes and no `:up`. End each press at `:free`. The system can also refuse without a word, and then the `:up` comes as always.

  The first finger on a window is the left mouse button, so it can hold the window too.
  Each process can grab `:main`, and only its owner another window.
  """
  def grab(name, place) do
    Names.values(grab: place)
    # A window that is gone.
    with :ok <- ask({:grab, name, place}), do: {:ok, [:grab]}
  end

  @doc "Closes one window that the calling process owns, with its pictures and the windows that have it as `parent:` or `popup:`. `:main` is the same as `close/0`."
  def close(:main), do: close()
  def close(name) do
    # It raises for the window of another process, and the pictures there stay.
    with :ok <- ask({:close, name}), do: Drawing.forget({:show, name})
  end

  @doc "Closes all windows and forgets all pictures. The calling process gets no `{:vole, name, :closed}`, and those that wait in its mailbox go."
  def close do
    try do GenServer.stop(Vole, :normal, @wait) catch :exit, {:noproc, _} -> gone!() end
    drop_closed()
    # shortcut: an `open/1` of another process in this moment loses its helpers. Programs that need that must take turns.
    if pid = Process.whereis(Helpers), do: Supervisor.stop(pid)
    :ok
  end

  defp drop_closed, do: (receive do {:vole, _, :closed} -> drop_closed() after 0 -> :ok end)

  @doc false
  def start_link(opts) do
    # This runs in the supervisor. The table is the supervisor's, so the pictures stay when the graphics process crashes.
    # `Vole.Names` has the rows of the windows. `{:losses, [time]}` is for all of them.
    :ets.whereis(Vole) != :undefined || :ets.new(Vole, [:named_table, :public])
    GenServer.start_link(Vole, opts, name: Vole)
  end

  # What belongs to one window, in `st.windows` with the name of the window as key. All else in the state belongs to all windows. `Vole.Names` has the options and the names.
  # The first five are those of `Vole.Screen.window/4`. With `window: false` they stay empty, and the chain is a target.
  # `id` is the newest order of this window. `st.id` counts the orders of all windows, so an order has one window.
  # `came` is the order in which the windows opened, so a parent comes before the windows that belong to it. `to` has the listeners, `count` the numbers of `works`, `sent` the moment of the last order, and `reads` the rows of the log with no window.
  # `state` is the last word of the system, and `opts` can have one that is not there yet.
  # `held`: is the left button down that went down in it, or a finger that is this button?
  # `focus`: does it have the keyboard? `said` is what its listeners know of that, and `wait` a reference while they do not know it, see `blur/2`.
  # `job` is the process of its last change, and `life` ends all that still works on the window, see `Vole.Window.change/3`.
  # `first` has the options that the window gets after its first images.
  # `bar` is the process of its title bar (`Vole.TitleBar`), and `bare` has the numbers of the last message 0x8013: does the compositor draw no frame, and what can it do?
  # `bars` has the times when it crashed in the last minute.
  # `packed` has the bytes of the calls of its last frame and no object of the card, see `Vole.Vk.Call.play_each/3`. It goes with the chain.
  # `grows` has `{height, reference, helper}` for each picture that asked for more rows, see `grow/2`.
  @window %{hwnd: nil, units: nil, hinstance: nil, surface: nil, stages: 0, alpha: nil, chain: nil, id: 0, orders: %{}, packed: [], dirty: false, scene: nil, mouse: nil, half: nil, fingers: %{}, held: false,
            focus: false, said: nil, wait: nil, state: :normal, pics: %{}, grows: %{}, work: 0, works: %{}, count: 0, sent: 0, reads: 0, owner: nil, came: 0, to: MapSet.new(), job: nil, life: nil, first: %{}, size: nil, bar: nil, bars: [], bare: {0, 0}, opts: Names.start()}

  @impl true
  def init(opts) do
    first(opts)
  rescue
    e ->
      # What `set/2` or the person changed on `:main` must not end each new start, so there is one try without it. A lost card has nothing to do with it.
      Names.main() != %{} and not (Exception.message(e) =~ "_LOST") || reraise e, __STACKTRACE__
      :logger.error("the first window did not open again with its last options, so it opens as at the start: #{Exception.message(e)}")
      :ets.delete(Vole, :main)
      first(opts)
  end
  defp first(opts) do
    start = Names.start()
    # With the usual limit of 0.4 MB for bytes, Erlang cleaned this process 5 times for each picture, 2 of them in full, and that took 1 ms. In words: 32 MB of
    # bytes and 4 MB of terms.
    Process.flag(:min_bin_vheap_size, 4_194_304)
    Process.flag(:min_heap_size, 524_288)
    fonts = case System.fetch_env("WINDIR") do
      {:ok, folder} -> %{reg: Path.join(folder, "Fonts/segoeui.ttf"), bold: Path.join(folder, "Fonts/segoeuib.ttf")}
      :error -> nil
    end
    opts = Vole.Options.check!(opts, [:focus, :layer, :features, :without, scale: false, window: true, color: :srgb, log: start.log, title: start.title, size: start.size, at: start.at, fonts: fonts] ++ [:app_id | Window.more()])
    cond do
      not is_boolean(opts[:window]) -> raise ArgumentError, "window: is true or false, and not #{inspect(opts[:window])}"
      why = Vole.Units.wrong(opts[:scale], opts[:window]) -> raise ArgumentError, "scale: is #{why}, and not #{inspect(opts[:scale], limit: 5, printable_limit: 80)}"
      opts[:color] not in [:srgb, :p3, :hdr] -> raise ArgumentError, "color: is :srgb, :p3 or :hdr, and not #{inspect(opts[:color])}"
      opts[:layer] not in [nil, true, false] -> raise ArgumentError, "layer: is true or false, and not #{inspect(opts[:layer])}"
      not (opts[:without] == nil or is_list(opts[:without]) and Enum.all?(opts[:without], &(is_binary(&1) or &1 in [:second_queue, :anisotropy, :blocks]))) -> raise ArgumentError, "without: is a list with names of extensions, :second_queue, :anisotropy and :blocks, and not #{inspect(opts[:without], limit: 5, printable_limit: 80)}"
      not (opts[:features] == nil or Keyword.keyword?(opts[:features]) and Enum.all?(opts[:features], fn {_, f} -> is_map(f) and Enum.all?(f, &match?({name, on} when is_atom(name) and is_boolean(on), &1)) end)) ->
        raise ArgumentError, "features: is a list such as [core: %{shaderInt64: true}], and not #{inspect(opts[:features], limit: 5, printable_limit: 80)}"
      opts[:log] != 0 and opts[:log] not in 16..1_000_000 -> raise ArgumentError, "not a number of frames for the log: #{inspect(opts[:log])}"
      length(losses()) > @losses -> {:stop, :device_lost_again_and_again}
      true ->
        Process.flag(:trap_exit, true)
        # What a graphics process that crashed left behind. The card is first, because its surfaces use the windows.
        late = Leftover.finish_dead()
        # Before `leave`, because after it no `Vole` may find these windows and close them.
        old = Names.closed()
        # Before a new window opens, so the old connection ends with all of its objects.
        Leftover.leave(late) || TitleBar.close_all(for {_, hwnd} <- old, do: hwnd)
        main = %{@window | opts: opts |> Keyword.take([:title, :size, :at, :focus, :log, :scale | Window.more()]) |> Enum.into(start) |> Map.delete(:attention) |> Map.merge(Names.main())}
        main = if(opts[:window] or opts[:scale] == false, do: main, else: %{main | units: if(opts[:scale] == true, do: 1, else: opts[:scale])})
        others = if(opts[:window], do: Names.kept(), else: %{})
        for {_, w} <- others, do: watch(w.owner)
        st = %{opts: opts, items: Items.new(opts[:fonts] || Vole.Text.Fonts.default(), :ets.member(Vole, :started)), letters: [],
               screen: nil, paint: nil, card: nil, arena: %Arena{}, id: 0, route: %{}, windows: others |> Map.new(fn {name, w} -> {name, Map.merge(@window, w)} end) |> Map.put(:main, main)}
        # For the texts, which the process that shows them lays out.
        :ets.insert(Vole, {:fonts, st.items.named})
        if(opts[:color] == :srgb, do: :ets.delete(Vole, :color), else: :ets.insert(Vole, {:color, opts[:color]}))
        # The pictures of `:main` are first, so they get their place in the image of the letters.
        rows = :ets.tab2list(Vole) |> Enum.sort_by(&(not match?({{:pic, :main, _}, _, _, _}, &1)))
        st = for({{:to, name, pid}} when is_map_key(st.windows, name) <- rows, do: {name, pid}) |> Enum.reduce(st, fn {name, pid}, st -> listen(st, name, pid) end)
        st = for({{:pic, name, pid}, came, layer, drawing} when is_map_key(st.windows, name) <- rows, do: {name, pid, came, layer, drawing}) |> Enum.reduce(st, fn {name, pid, came, layer, drawing}, st ->
          watch(pid)
          back(st, name, pid, came, layer, drawing)
        end)
        # A list of passes is data, so it comes back too.
        st = for({{:scene, name}, scene} when is_map_key(st.windows, name) <- rows, do: {name, scene}) |> Enum.reduce(st, fn {name, scene}, st -> watch(scene.pid); put_in(st.windows[name].scene, %{scene | fun: Passes.large(scene.fun)}) end)
        # `terminate` does not run after an error here, so the card and the windows go now.
        st = new_card(st, if(opts[:window], do: [&opened(&1, :main), &colored/1], else: []), fn st ->
          dead(st.windows.main)
          Screen.close(st.screen, Map.values(st.windows))
          for {_, hwnd} <- Names.closed(), do: drained(hwnd)
        end)
        Process.send_after(self(), :look_again, 1000)
        # Each other window by itself, so one that does not open takes only its own windows along.
        st = try do
          Enum.reduce(names(st) -- [:main], st, &again_open/2)
        catch
          # `gone` and `again` freed the card.
          :exit, why -> lost(); exit(why)
        end
        # From now on, a new start is one after a crash.
        :ets.insert(Vole, {:started, true})
        # Someone listens already, so this is not the first start.
        {:ok, st |> begun(:main) |> tell(:new_card) |> factor(:main)}
    end
  end

  # After a crash someone listens already, and then sRGB is better than no window.
  defp colored(st) do
    if wide?() and MapSet.size(st.windows.main.to) == 0, do: Screen.color!(st.screen, st.windows.main, st.opts[:color])
    st
  end
  # The messages of a window that closed, up to the last one. The next window can have the same handle.
  defp drained(hwnd) do
    receive do
      {:window, ^hwnd, 0x0002, _, _} -> :ok
      message when elem(message, 0) == :window and elem(message, 1) == hwnd -> drained(hwnd)
    after
      1000 -> :ok
    end
  end

  @impl true
  # `on` is the device whose objects the request uses.
  def handle_call({limit, on, message}, from, st) when is_integer(limit) do
    cond do
      # The caller gave up.
      System.monotonic_time(:millisecond) >= limit -> {:noreply, st}
      elem(message, 0) in [:show, :subscribe, :scene, :mouse, :typing, :log, :read, :close, :set, :grab] and not is_map_key(st.windows, elem(message, 1)) -> {:reply, {:error, :no_window}, st}
      on not in [nil, st.screen.id] -> {:reply, {:error, :new_card}, st}
      # After a new card, this waits until all objects are there again.
      st.card.making > 0 and (match?({:shaders, _}, message) or match?({:card_ask, _}, message) or match?({:scene, _, l, _} when is_list(l), message) or match?({:picture, %{images: [_ | _]}, _, _}, message)) -> me = self(); {:noreply, Desk.later(st, fn -> send(me, {:"$gen_call", from, {limit, on, message}}) end)}
      # The card has no pipeline yet for a shader in this picture. The same call comes again after that, so it finds the window and the card of then.
      new = unmade(message, st) -> {:noreply, Desk.pipelines(st, new, fn
        st, {:error, e} when e != :new_card -> Desk.answer(from, st, {:error, e})
        st, _ -> send(self(), {:"$gen_call", from, {limit, on, message}}); st
      end)}
      true -> handle_call(message, from, st)
    end
  end
  # `open`: can this call open a new window? Without it, the answer is `:none` when there is none with this name.
  def handle_call({:window, name, new, open}, {pid, _} = from, st) do
    old = st.windows[name]
    parent = Map.get(new, :parent, :main)
    opts = Map.merge(if(old && old.owner == pid, do: old.opts, else: Names.start()), new)
    opts = if(is_map_key(st.windows, opts[:popup]), do: scales(opts, st), else: opts)
    cond do
      not st.opts[:window] -> {:reply, wrong("Vole.open had window: false, so there are no windows"), st}
      old && taken?(old.owner, pid) -> {:reply, refused("the window"), st}
      # The message about the end of its owner comes later.
      old && old.owner != pid -> handle_call({:window, name, new, open}, from, shut(st, name, pid))
      old == nil and not open -> {:reply, {:ok, :none}, st}
      old == nil and map_size(st.windows) >= Names.most() -> {:reply, wrong("there are #{Names.most()} windows, and Vole opens no more"), st}
      not is_map_key(st.windows, parent) -> {:reply, wrong("the parent of the window is not there"), st}
      old != nil and is_map_key(new, :parent) and parent in family(st, name) -> {:reply, wrong("a window cannot belong to itself"), st}
      is_map_key(new, :parent) and is_map_key(opts, :popup) -> {:reply, wrong("a window has popup: or parent:, and not both"), st}
      is_map_key(st.windows[parent].opts, :popup) -> {:reply, wrong("a popup cannot be the parent: of a window"), st}
      is_map_key(new, :popup) and not is_map_key(st.windows, new.popup) -> {:reply, {:error, :no_window, new.popup}, st}
      old != nil and is_map_key(new, :popup) and Map.fetch(old.opts, :popup) != {:ok, new.popup} -> {:reply, wrong("popup: of an open window stays as it was"), st}
      is_map_key(opts, :popup) and tuple_size(opts.at) != 4 -> {:reply, wrong("a popup needs at: {x, y, width, height}, together with popup:"), st}
      why = Window.clash(opts) -> {:reply, wrong(why), st}
      old != nil and (old.opts[:scale] || false) != (opts[:scale] || false) -> {:reply, wrong("scale: of an open window stays as it was"), st}
      old != nil and not Window.again?(old.opts, opts) -> changed(st, name, new, Window.news(new, old.opts), from)
      true ->
        # A new popup, and a window that opens again, closes the popups that are not under it.
        st = cond do
          old != nil -> leave(st, name)
          is_map_key(opts, :popup) -> leave(st, opts.popup)
          true -> st
        end
        st = if old == nil do
          watch(pid)
          put_in(st.windows[name], %{@window | owner: pid, came: System.unique_integer([:monotonic]), to: MapSet.new([pid])})
        else
          # A new parent can be younger than the window. It must come before the window and all that belong to it.
          family = family(st, name)
          st = Enum.reduce(family, st, fn n, st -> update_in(st.windows[n].opts, &Map.merge(&1, Window.now(st.windows[n]) |> sized_out(k(st, n)))) end)
          st = family |> Enum.reverse() |> Enum.reduce(st, &closed(&2, &1))
          for n <- family, reduce: st do
            st -> st = put_in(st.windows[n].came, System.unique_integer([:monotonic])); Names.put(n, st.windows[n]); st
          end
        end
        opts = if(old, do: Map.merge(st.windows[name].opts, new), else: opts)
        st = put_in(st.windows[name].opts, Map.delete(opts, :attention))
        Names.put(name, st.windows[name])
        :ets.insert(Vole, {{:to, name, pid}})
        case open(st, family(st, name), pid) do
          {:ok, st} when is_map_key(st.windows, name) -> st |> begun(name) |> work(name, new, Map.take(Window.news(new, %{}), [:attention, :focus]), from)
          # The system did not open the popup.
          {:ok, st} -> {:reply, {:ok, {:ok, name, Window.missing(new, opts, nil)}}, st}
          {answer, st} -> {:reply, answer, st}
        end
    end
  end
  def handle_call({:set, name, new}, {pid, _} = from, st) do
    opts = Map.merge(st.windows[name].opts, new)
    cond do
      not st.opts[:window] -> {:reply, wrong("Vole.open had window: false, so there are no windows"), st}
      taken?(st.windows[name].owner, pid) -> {:reply, refused("the window"), st}
      why = Window.clash(opts) -> {:reply, wrong(why), st}
      # New images alone are not enough: a compositor can go on to take the window for one without alpha.
      name == :main and Window.again?(st.windows.main.opts, opts) -> {:reply, wrong("clear: of :main stays as Vole.open/1 made it"), st}
      is_map_key(opts, :popup) or Window.again?(st.windows[name].opts, opts) -> handle_call({:window, name, new, false}, from, st)
      true -> changed(st, name, new, new, from)
    end
  end
  def handle_call({:grab, name, place}, {pid, _} = from, st) do
    w = st.windows[name]
    cond do
      taken?(w.owner, pid) -> {:reply, refused("the window"), st}
      # Windows would take a window in fullscreen away from its place, and a compositor does not.
      w.held and w.mouse == nil and w.state != :fullscreen and not is_map_key(w.opts, :popup) -> {:noreply, change(st, name, %{grab: place}, &GenServer.reply(from, &1 || {:ok, {:ok, []}}))}
      true -> {:reply, {:ok, {:ok, [:grab]}}, st}
    end
  end
  def handle_call({:close, name}, {pid, _}, st) do
    if taken?(st.windows[name].owner, pid), do: {:reply, refused("the window"), st}, else: {:reply, :ok, shut(st, name, pid)}
  end
  def handle_call({:show, name, drawing, layer}, {pid, _}, st) do
    if Layers.ground?(drawing) and function?(st.windows[name].scene), do: {:reply, wrong("a blend: or behind: of a group reads what is below it, and Vole cannot read a scene that is a function. Give `Vole.scene/2` a list of passes"), st}, else: show(st, name, drawing, layer, pid)
  end
  # A picture of its own, that never shows. So it is in `pics` of `:main`, which is always there, only while its letters go to the card.
  def handle_call({:picture, drawing, size, how}, _, st) do
    st |> add(:main, :picture, 0, 0, drawing) |> paths()
  rescue
    e -> {:reply, {:error, :error, e, __STACKTRACE__}, st}
  else
    {image, new} ->
      {pic, new} = pop_in(new.windows.main.pics[:picture])
      new = letters(new, image, st)
      # The card has all of them for another format, see `unmade/2`.
      {made, new} = if(elem(how, 0) == own_format(), do: made(new, pic), else: {:ok, new})
      {answer, new} = with(:ok <- made, {:ok, done} <- tried(fn -> picture(new, pic, size, how) end), do: done, else: (error -> {error, new}))
      {:reply, answer, %{new | arena: Arena.release(new.arena, pic.shapes)}}
  end
  def handle_call({:subscribe, name, pid}, _, st) do
    :ets.insert(Vole, {{:to, name, pid}})
    {w, h} = inside(st, name)
    say(pid, name, units(st, name, {:size, w, h}))
    if k = st.windows[name].units, do: say(pid, name, {:factor, k})
    # It can come before the first listener.
    if st.windows[name].state != :normal, do: say(pid, name, {:state, st.windows[name].state})
    if st.windows[name].hwnd != nil and Access.on?(), do: say(pid, name, {:access, :on})
    {:reply, :ok, listen(st, name, pid)}
  end
  def handle_call({:scene, name, passes, input}, {pid, _} = from, st) when is_list(passes) do
    case tried(fn -> Desk.scene(st, name, passes) end) do
      {:ok, {list, uses}} ->
        # The pipelines can take long, so the objects are held until then.
        {ids, device} = {Map.keys(uses), st.screen.id}
        {:noreply, st |> Desk.hold(ids) |> Desk.pipelines(list, fn st, result ->
          {answer, st} = if result == :ok, do: Desk.settled(st, uses, &new_scene(&1, name, pid, %{pid: pid, fun: list, input: input, error: nil, uses: uses})), else: {result, st}
          st = Desk.answer(from, st, answer)
          # A card that was lost on the way has new counts.
          if st.screen.id == device, do: Desk.release(st, ids), else: st
        end)}
      error -> {:reply, error, st}
    end
  end
  def handle_call({:shaders, name}, from, st) do
    with %{scene: %{fun: list, pid: pid} = scene} when is_list(list) <- st.windows[name], {:ok, new} when new != list <- tried(fn -> Passes.renew(list) end) do
      {:noreply, Desk.pipelines(st, new, fn st, result ->
        cond do
          # Another scene or another card came on the way, or the window closed.
          result == {:error, :new_card} or st.windows[name][:scene] != scene -> send(self(), {:"$gen_call", from, {System.monotonic_time(:millisecond) + @wait, nil, {:shaders, name}}}); st
          result == :ok -> with({answer, st} <- new_scene(st, name, pid, %{scene | fun: new}), do: Desk.answer(from, st, answer))
          true -> Desk.answer(from, st, result)
        end
      end)}
    else
      {:error, _, _, _} = error -> {:reply, error, st}
      _ -> {:reply, :ok, st}
    end
  end
  def handle_call({:scene, name, fun, input}, {pid, _}, st) do
    if is_function(fun) and wide?() do
      {:reply, wrong("a scene that is a function draws into the image of the screen by itself, and with color: Vole does that. Give `Vole.scene/2` a list of passes"), st}
    else
      {answer, st} = new_scene(st, name, pid, fun && %{pid: pid, fun: fun, input: input, error: nil})
      {:reply, answer, st}
    end
  end
  def handle_call({:card_ask, message}, from, st) do
    Desk.handle(message, from, st)
  rescue
    e -> if Exception.message(e) =~ "_LOST", do: {:reply, {:error, :new_card}, again(st, Exception.message(e))}, else: {:reply, {:error, :error, e, __STACKTRACE__}, st}
  end
  def handle_call({:card, fun}, _, st), do: {:reply, tried(fn -> fun.(st.screen) end), st}
  def handle_call({:mouse, name, keep}, {pid, _}, st) do
    w = st.windows[name]
    cond do
      w.hwnd == nil -> {:reply, wrong("Vole has no window, so it cannot take the mouse"), st}
      taken?(w.mouse, pid) -> {:reply, refused("the mouse"), st}
      true ->
        case tried(fn -> Door.mouse_lock(w.hwnd, keep || 0, pid) end) do
          {:ok, :ok} = ok -> if keep, do: watch(pid); {:reply, ok, put_in(st.windows[name].mouse, keep && pid)}
          other -> {:reply, other, st}
        end
    end
  end
  def handle_call({:typing, name, opts}, _, st) do
    {answer, st} = typing(st, name, if(opts && opts.caret && st.windows[name].units, do: Map.put(opts, :units, opts.caret), else: opts))
    {:reply, {:ok, answer}, st}
  end
  def handle_call({:log, name}, _, st) do
    %{chain: chain, works: works, opts: opts} = st.windows[name]
    {:reply, cond do
      opts.log == 0 -> wrong(if(name == :main, do: "Vole.open had no log:", else: "Vole.window had no log:"))
      chain == nil -> {:ok, {"", 0, 0, []}}
      true -> {:ok, {Door.peek(elem(chain.log, 1), chain.log_len * 80), if(chain.swapchain, do: chain.log_len), st.screen.ns_per_tick, Map.values(works)}}
    end, st}
  end
  def handle_call({:read, name}, _, st) do
    # The lists of the pictures of this moment, also when an order for them did not go out yet.
    st = if(st.windows[name].chain, do: st |> on_card(&draw(&1, name)) |> over(name), else: st)
    w = st.windows[name]
    {ticks, _} = Door.clock()
    picture = w.chain && look(st, name)
    # Without a window there is no frame thread, so the log gets its row here.
    st = if(picture && w.hwnd == nil && w.opts.log > 0, do: (Screen.log(st.screen, w.chain, w.reads, ticks); update_in(st.windows[name].reads, &(&1 + 1))), else: st)
    {:reply, {:ok, picture}, if(w.hwnd && w.chain, do: new_chain(st, name), else: st)}
  end

  @impl true
  # The messages that came before this one are done by now, so many new pictures make one order.
  # The window can be closed when a message with its name comes.
  def handle_info({:draw, name}, st) when is_map_key(st.windows, name) do
    from = now()
    st = put_in(st.windows[name].dirty, false) |> grow(name) |> on_card(&draw(&1, name)) |> over(name)
    n = st.windows[name].opts.log
    {:noreply, update_in(st.windows[name], &%{&1 | work: 0, count: &1.count + 1, works: if(n == 0, do: %{}, else: Map.put(&1.works, rem(&1.count, n), {&1.sent, &1.work + now() - from}))})}
  end
  # Any process can end with such a reason, so only the reference of the helper counts.
  def handle_info({:DOWN, ref, _, _, {:grown, name, pid, drawing}} = down, st) do
    case st.windows do
      %{^name => %{grows: %{^pid => {_, ^ref, _}}}} -> {:noreply, grown(st, name, pid, drawing)}
      _ -> handle_info(put_elem(down, 4, :normal), st)
    end
  end
  # When nothing moves, no other call sees that the card was lost.
  # Only the timer sends `:look_again`. `Vole.Card.Desk` sends `:look`, which is one look more and starts no second timer.
  def handle_info(:look_again, st) do
    Process.send_after(self(), :look_again, 1000)
    handle_info(:look, st)
  end
  def handle_info(:look, st) do
    # With one queue, this wait would hold up the frames of all windows. While those of one go on, its frame thread sees a lost card by itself.
    if st.screen.queues == 1 and Enum.any?(st.windows, fn {_, w} -> w.hwnd != nil and w.chain != nil and moves?(w) end), do: {:noreply, st}, else: {:noreply, on_card(st, fn st -> Screen.play!([{:vkQueueWaitIdle, [st.screen.uploads]}]); st end)}
  end
  def handle_info({:frame, what, id, result}, st) when what in [:released, :stopped] do
    # The orders of all windows go with a lost card. So a thread that says it later has no order here, and that is no second loss.
    case Enum.find(st.windows, fn {_, w} -> is_map_key(w.orders, id) end) do
      nil -> {:noreply, st}
      {name, w} when what == :released ->
        {{lists, buffer, shapes}, st} = pop_in(st.windows[name].orders[id])
        Vk.vkFreeCommandBuffers(st.screen.device, w.chain.lists, length(lists), lists)
        Screen.free_buffer(st.screen, buffer)
        {:noreply, Desk.over(%{st | arena: Arena.release(st.arena, shapes)}, id)}
      {name, _} -> {:noreply, if(result in @new_images, do: new_chain(st, name), else: again(st, "the frame thread says #{result}"))}
    end
  end
  def handle_info({:card, pid, result}, st), do: {:noreply, if(is_map_key(st.card.jobs, pid), do: Desk.done(st, pid, result), else: st)}
  def handle_info({:DOWN, _, _, pid, why}, %{card: %{jobs: jobs}} = st) when is_map_key(jobs, pid), do: {:noreply, Desk.done(st, pid, Desk.died(why))}
  def handle_info({:frame, :slow, _, _}, st) do
    # Each window has such a thread, and one line is enough.
    Process.put(:slow, true) || :logger.warning("Windows refused the priority of a game for a frame thread")
    {:noreply, st}
  end
  # `Vole.Route` sees the messages of the window thread first.
  def handle_info(message, st) when elem(message, 0) in [:window, :wayland] do
    case Route.event(message, st) do
      :pass -> handle_info({:pass, message}, st)
      {:done, events} -> {:noreply, routed(st, events)}
      {:done, events, route} -> {:noreply, routed(%{st | route: route}, events)}
    end
  end
  def handle_info({:pass, {:window, hwnd, message, w, l}}, st) do
    case Enum.find(st.windows, fn {_, window} -> window.hwnd == hwnd end) do
      {name, _} -> message(st, name, message, w, l)
      nil -> {:noreply, st}
    end
  end
  def handle_info({:over, name, pid, mark}, st) when is_map_key(st.windows, name) do
    case st.windows[name].pics do
      %{^pid => %{mark: ^mark} = pic} -> {:noreply, st |> put(name, pid, pic.came, pic.layer, pic.drawing) |> later(name)}
      _ -> {:noreply, st}
    end
  end
  # The height of its title bar changed, and the limits count it.
  def handle_info({:bar, hwnd}, st) do
    case Enum.find(st.windows, fn {_, w} -> w.hwnd == hwnd end) do
      {name, %{opts: opts}} when is_map_key(opts, :min) or is_map_key(opts, :max) -> {:noreply, change(st, name, Map.take(opts, [:min, :max]), fn _ -> :ok end)}
      _ -> {:noreply, st}
    end
  end
  def handle_info({:bar, hwnd, :press}, st), do: {:noreply, Enum.find_value(st.windows, st, fn {name, w} -> w.hwnd == hwnd && leave(st, name) end)}
  # Its title bar ended by itself, so there is a new one, or none.
  def handle_info({{:bar, hwnd}, _, _, pid, why}, st) do
    case Enum.find(st.windows, fn {_, w} -> w.hwnd == hwnd and w.bar == pid end) do
      {name, %{bare: {bare, can}} = w} ->
        now = System.monotonic_time(:second)
        bars = for t <- w.bars, now - t < 60, do: t
        st = put_in(st.windows[name], %{w | bar: nil, bars: [now | bars]})
        st = cond do
          why == :normal -> st
          length(bars) < @bars -> bared(st, name, bare, can)
          true -> :logger.error("the title bar of the window #{inspect(name)} crashed again and again, so it has none until frame: true"); st
        end
        # The door still counts the old one.
        if st.windows[name].bar == nil, do: (Door.window_post(hwnd, 0x8013, 0, 1); send(self(), {:bar, hwnd}))
        {:noreply, st}
      nil -> {:noreply, st}
    end
  end
  # The focus did not come back, and no popup over the window has it.
  def handle_info({:blur, name, wait}, st) do
    case st.windows do
      %{^name => %{wait: ^wait, focus: false}} -> {:noreply, if(Enum.any?(over_it(st, name), &st.windows[&1].focus), do: st, else: blur(st, name))}
      _ -> {:noreply, st}
    end
  end
  def handle_info({:DOWN, _, _, pid, _}, st) do
    st = for({name, %{owner: ^pid}} <- st.windows, do: name) |> Enum.reduce(st, &shut(&2, &1))
    old = st.windows
    for {_, %{mouse: ^pid, hwnd: hwnd}} <- old, do: Door.mouse_lock(hwnd, 0, pid)
    st = each(st, fn st, name ->
      for kind <- [:pic, :to], do: :ets.delete(Vole, {kind, name, pid})
      {pic, st} = pop_in(grew(st, name, pid).windows[name].pics[pid])
      st = update_in(st.windows[name], &%{&1 | mouse: if(&1.mouse != pid, do: &1.mouse), to: MapSet.delete(&1.to, pid)})
      %{st | arena: Arena.release(st.arena, if(pic, do: pic.shapes, else: []))}
    end) |> Desk.ended(pid)
    {:noreply, each(st, fn st, name ->
      case st.windows[name].scene do
        %{pid: ^pid} -> st |> put_scene(name, nil) |> new_chain(name)
        _ -> if(is_map_key(old[name].pics, pid), do: later(st, name), else: st)
      end
    end)}
  end
  def handle_info({:vulkan, _, _, id, text}, st) do
    :logger.error("Vulkan's test layer: #{id} #{text}")
    {:noreply, st}
  end
  def handle_info(_, st), do: {:noreply, st}

  # A message of the thread of this window, which `Vole.Route` passed on.
  defp message(st, name, 0x8007, w, l) do
    {events, fingers} = Event.finger(w, l, st.windows[name].fingers)
    {:noreply, put_in(st.windows[name].fingers, fingers) |> press(name, events) |> routed(for(event <- events, do: {name, event}))}
  end
  defp message(st, name, 0x0007, _, _) do
    said = st.windows[name].said
    st = update_in(st.windows[name], &%{&1 | focus: true, said: true, wait: nil})
    {:noreply, if(said, do: st, else: tell(st, name, {:focus, true}))}
  end
  defp message(st, name, 0x0008, _, _) do
    st = put_in(st.windows[name].focus, false)
    {:noreply, if(over_it(st, name) == [], do: blur(st, name), else: soon(st, name))}
  end
  defp message(st, name, 0x8013, bare, can), do: {:noreply, bared(st, name, bare, can)}
  defp message(st, name, message, w, l) do
    {event, half} = Event.decode(message, w, l, st.windows[name].half)
    popup = is_map_key(st.windows[name].opts, :popup)
    st = put_in(st.windows[name].half, half) |> press(name, [event])
    st = if(event && not (popup and event == :close) && not match?({:size, _, _}, event), do: routed(st, for(e <- [event, Event.key_at(message, w, l)], e, do: {name, e})), else: st)
    case event do
      # While someone drags the edge, the sizes of old messages are no longer true. The window knows its size.
      {:size, w, h} ->
        st = st |> on_card(&if(&1.windows[name].chain == nil or Screen.size(&1.screen, &1.windows[name]) == inside(&1, name), do: &1, else: no_chain(&1, name))) |> full(name)
        # A window with no images has no size here: it is minimized, or the card cannot make them.
        {:noreply, sized(st, name, if(st.windows[name].chain, do: inside(st, name), else: {w, h}))}
      # The person can do it too, and after a crash the window has this state.
      {:state, state} ->
        st = put_in(st.windows[name].state, state) |> kept(name, Window.kept(%{state: state}))
        # When the person ended the fullscreen of Windows, a change without changes gives the window its frame and its limits back.
        {:noreply, if(state != :fullscreen and :ets.member(Vole, {:place, st.windows[name].hwnd}), do: change(st, name, %{}, fn _ -> :ok end), else: st)}
      # The compositor waits for a frame of the new size, or with the new state of the window.
      nil when message == 0x000F -> {:noreply, later(st, name)}
      nil when message == 0x8003 -> gone(st, w, l)
      # The person left the popup, or the system closed it.
      e when popup and e in [:close, {:key, :down, :escape}] -> {:noreply, shut(st, name)}
      # Nobody listens, so nobody will answer.
      :close -> cond do
        MapSet.size(st.windows[name].to) > 0 -> {:noreply, st}
        name == :main -> {:stop, :normal, st}
        true -> {:noreply, shut(st, name)}
      end
      _ -> {:noreply, st}
    end
  end
  # The windows that a popup is over, the nearest one first, and the popups over a window.
  defp under(st, name), do: (case st.windows[name].opts do %{popup: next} -> [next | under(st, next)]; _ -> [] end)
  defp over_it(st, name), do: for({popup, %{opts: %{popup: _}}} <- st.windows, name in under(st, popup), do: popup)
  # Closes the popups that are not this window or one under it.
  defp leave(st, name) do
    stay = [name | under(st, name)]
    for({popup, %{opts: %{popup: _}}} <- st.windows, popup not in stay, do: popup) |> Enum.reduce(st, &shut(&2, &1))
  end
  # The compositor closes a popup only for a press outside of the program.
  defp press(st, name, events) do
    st = put_in(st.windows[name].held, Enum.reduce(events, st.windows[name].held, fn
      {:mouse, what, :left, _, _}, _ -> what == :down
      {:mouse, :free}, _ -> false
      _, held -> held
    end))
    if(Enum.any?(events, &match?({:mouse, :down, _, _, _}, &1)), do: leave(st, name), else: st)
  end

  # The keyboard is gone from a window and from the popups over it. A popup closes then.
  defp blur(st, name) do
    %{said: said, opts: opts} = st.windows[name]
    if said != false, do: tell(st, name, {:focus, false})
    st = update_in(st.windows[name], &%{&1 | said: false, wait: nil})
    if is_map_key(opts, :popup), do: shut(st, name), else: st
  end
  # The keyboard goes to a popup or comes back from it, and the two messages about it do not come at the same time.
  defp soon(st, name) do
    wait = make_ref()
    Process.send_after(self(), {:blur, name, wait}, 100)
    put_in(st.windows[name].wait, wait)
  end

  # The listeners hear each size one time. The same pixels at another scale are another size in units.
  defp sized(st, name, {w, h}) do
    now = {w, h, st.windows[name].units}
    if(st.windows[name].size == now, do: st, else: put_in(st.windows[name].size, now) |> tell(name, {:size, w, h}))
  end
  # The size of the images of a window. A minimized one has none.
  defp inside(st, name), do: if(chain = st.windows[name].chain, do: chain.size, else: {0, 0})

  @impl true
  # `again` freed everything but the windows. `st` is from before the call, so only the table has a window that opened in it.
  def terminate({:shutdown, why}, _) when why == :device_lost_again_and_again or elem(why, 0) == :display_gone, do: lost()
  def terminate(reason, st) when reason in [:normal, :shutdown] or elem(reason, 0) == :shutdown do
    Screens.window(nil)
    Access.window(nil)
    Screen.close(empty(st, :end).screen, Map.values(st.windows))
    for {name, _} <- st.windows, name != :main, do: tell(st, name, :closed)
    :ets.delete_all_objects(Vole)
    last_words(st)
  end
  # After a crash it is not known what the card still has, but the door knows it. `Vole.Leftover` ends the card, and the next `init` closes the windows.
  def terminate(_, _), do: :ok

  # Closes the windows after `:lost`. The next `open/1` starts with `:main` only, because each listener heard that the others are gone.
  defp lost do
    :ets.delete(Vole, :started)
    Screens.window(nil)
    Access.window(nil)
    for {_, hwnd} <- Names.lost(), do: TitleBar.close(hwnd)
  end

  # What the validation layer said while everything closed.
  defp last_words(st) do
    receive do {:vulkan, _, _, _, _} = m -> handle_info(m, st); last_words(st) after 0 -> :ok end
  end

  defp listen(st, name, pid) do
    watch(pid)
    update_in(st.windows[name].to, &MapSet.put(&1, pid))
  end

  defp tell(st, event), do: each(st, &tell(&1, &2, event))
  defp tell(st, name, event) do
    told = units(st, name, event)
    if told, do: (for pid <- st.windows[name].to, do: say(pid, name, told))
    # The theme is news for `:main`, and for all bars.
    windows = if(match?({:theme, _}, event), do: Map.values(st.windows), else: [st.windows[name]])
    if event == :new_card or (is_tuple(event) and elem(event, 0) in [:size, :focus, :state, :scale, :theme]), do: for(%{bar: bar} when bar != nil <- windows, do: send(bar, event))
    st
  end
  defp sized_out(now, k), do: if(now[:size], do: %{now | size: Vole.Units.out(now.size, k)}, else: now)
  # The pixels of one unit of a window. `units` is nil for a window without `scale:`, and all events go out here.
  defp k(st, name), do: st.windows[name].units || 1
  # `{:scale, k}` says to a program that it multiplies its numbers, so one with units hears `{:factor, k}` from `factor/2`.
  defp units(st, name, event), do: if(k = st.windows[name].units, do: if(not match?({:scale, _}, event), do: Vole.Units.event(event, k)), else: event)
  defp factor(st, name) do
    %{units: k, to: to} = st.windows[name]
    if k, do: (for pid <- to, do: say(pid, name, {:factor, k}))
    st
  end
  # A popup counts as the window under it. On Windows it does so for its whole life, because its pixels come from that one, and the door gives it no other size.
  defp scales(%{popup: under} = opts, st), do: Map.put(opts, :scale, st.windows[under].opts[:scale] || false)
  defp scales(opts, _), do: opts
  defp unit(st, name, hwnd) do
    wayland = Window.wayland?()
    case st.windows[name].opts do
      %{scale: true} = opts when is_map_key(opts, :popup) and (hwnd == nil or not wayland) -> put_in(st.windows[name].units, k(st, opts.popup))
      %{scale: true} -> rescaled(st, name, if(hwnd, do: Window.factor(hwnd), else: Window.expected(st.windows[name].opts.at)))
      %{scale: k} when is_number(k) -> put_in(st.windows[name].units, k)
      _ -> st
    end
  end
  defp rescaled(st, name, k), do: if(st.windows[name].units == k, do: st, else: put_in(st.windows[name].units, k) |> known(name) |> remade(name))
  # The pictures of another scale are made again in a process as for the rows of a larger window, so no program has to show them again. They can be from before a move, a crash or new images,
  # or the scale changed while the program made one.
  defp remade(st, name) do
    %{units: k, chain: chain, pics: pics} = st.windows[name]
    for {pid, %{drawing: %{from: {mark, old}}}} <- pics, reduce: st do
      st ->
        case st.windows[name].grows do
          # The scale came back before the picture of another one was ready.
          %{^pid => {{:scale, _}, _, _}} when old == k -> grew(st, name, pid)
          %{^pid => {{:scale, ^k}, _, _}} -> st
          _ when old == k or chain == nil -> st
          _ ->
            st = grew(st, name, pid)
            {job, ref} = spawn_monitor(fn ->
              items = items(pid, name, mark)
              drawing = Paints.wide(wide?(), fn -> Drawing.make(items, size: chain.size, scale: k) end)
              # shortcut: the image of an emoji ends with this process, so such a picture waits for the next `show/2`.
              exit(if(not Enum.any?(drawing.images, &Vole.Emoji.own?([&1])), do: {:grown, name, pid, %{drawing | from: {mark, k}}}, else: :normal))
            end)
            put_in(st.windows[name].grows[pid], {{:scale, k}, ref, job})
        end
    end
  end
  # The items of the picture with this mark, from the process that showed it, also while that one is busy. It writes them down right after `Vole` has the picture.
  # Without them the picture waits for the next `show/2`, which is on its way then.
  defp items(pid, name, mark, tries \\ 100) do
    case Process.info(pid, {:dictionary, {Vole.Units, {:show, name}}}) do
      {_, {^mark, items}} -> items
      {_, _} when tries > 0 -> Process.sleep(10); items(pid, name, mark, tries - 1)
      _ -> exit(:normal)
    end
  end
  # `show/2` guesses the work of the card from the size.
  defp known(st, name) do
    w = st.windows[name]
    if w.chain, do: :ets.insert(Vole, if(w.units, do: {{:size, name}, w.chain.size, w.units}, else: {{:size, name}, w.chain.size}))
    st
  end
  # `units` in the options has the caret as the program gave it, for the next scale.
  defp typing(st, name, opts) do
    opts = if(opts[:units], do: %{opts | caret: Vole.Units.into(opts.units, k(st, name))}, else: opts)
    {answer, events, route} = Vole.Typing.set(name, opts, st)
    {answer, routed(%{st | route: route}, events)}
  end
  defp say(pid, :main, event), do: send(pid, {:vole, event})
  defp say(pid, name, event), do: send(pid, {:vole, name, event})
  # The same work for each window, one after the other: `work.(st, name)` gives the new state. A parent comes before the windows that belong to it.
  defp each(st, work), do: Enum.reduce(names(st), st, &work.(&2, &1))
  defp names(%{windows: %{main: _} = w}) when map_size(w) == 1, do: [:main]
  defp names(st), do: st.windows |> Enum.sort_by(fn {name, w} -> {name != :main, w.came} end) |> Enum.map(&elem(&1, 0))
  defp routed(st, events), do: Enum.reduce(events, st, fn {name, event}, st -> if(is_map_key(st.windows, name), do: st |> heard(name, event) |> tell(name, event), else: st) end)
  # A window came to another scale. On Linux only this function hears of it, because `Vole.Typing` takes the message.
  defp heard(st, name, {:scale, k}) do
    w = st.windows[name]
    st = if(w.opts[:scale] == true and w.units != k, do: st |> rescaled(name, k) |> factor(name), else: st)
    # The size comes after the scale, on each system.
    caret = Vole.Typing.opts(name, st)
    st = if(caret[:units], do: st |> typing(name, caret) |> elem(1), else: st)
    # The picture of the cursor is in units of the scale for Wayland, and so are the limits of a window without `scale:`. Windows has the limits in pixels.
    scaled(st, name)
  end
  defp heard(st, _, _), do: st

  # New options for an open window. The table has them first, so a crash after that loses nothing. `changes` are those of `new` that go to the system.
  defp changed(st, name, new, changes, from) do
    old = st.windows[name].opts
    st = kept(st, name, Window.kept(new))
    st = if(st.windows[name].opts.log != old.log, do: new_chain(st, name), else: st)
    work(st, name, new, changes, from)
  end
  defp kept(st, name, new) do
    st = update_in(st.windows[name].opts, &Map.merge(&1, new))
    Names.keep(name, st.windows[name], new)
    %{bar: bar, bare: {bare, can}} = st.windows[name]
    if bar, do: send(bar, {:options, Map.take(new, [:title, :max])})
    # A compositor with frames of its own answers to `frame: true`, and only then it is known who draws it.
    if(new[:frame] == false or (new[:frame] && bare == 2), do: bared(st, name, bare, can, true), else: st)
  end
  # The compositor said if it draws a frame, or the program changed `frame:` (`keeps`). A popup never comes here with a number over 0.
  defp bared(st, name, bare, can, keeps \\ false) do
    %{hwnd: hwnd, life: life, bar: bar, opts: opts} = w = st.windows[name]
    shows = bare != 0 and opts[:frame] != false
    if bar, do: send(bar, {:shows, shows, can, keeps})
    bar = bar || (shows && TitleBar.start(hwnd, life, can, %{title: opts.title, max: opts[:max], focus: w.said == true, state: w.state, keeps: keeps})) || nil
    put_in(st.windows[name], %{w | bar: bar, bare: {bare, can}})
  end
  # After the first opening, a state that does not come back is no option of the window any more. The options of the start still have it, so the table says `:normal`.
  defp begun(st, name) do
    state = Map.take(st.windows[name].opts, [:state])
    if(Window.kept(state) == state, do: st, else: kept(st, name, %{state: :normal}))
  end
  # The caller gets its answer from the process that makes the changes.
  defp work(st, name, new, changes, from) do
    opts = st.windows[name].opts
    %{hwnd: hwnd, alpha: alpha} = st.windows[name]
    changes = if(is_map_key(opts, :popup), do: Window.for_popup(changes), else: changes)
    {:noreply, change(st, name, changes, fn error -> GenServer.reply(from, error || {:ok, {:ok, name, Window.missing(new, opts, hwnd, alpha)}}) end)}
  end
  defp change(st, name, changes, answer) do
    w = st.windows[name]
    # The numbers go on as the program gave them: a compositor counts in its units, and on Windows the window can come to another scale on the way.
    job = %{hwnd: w.hwnd, opts: w.opts, focused: Enum.find_value(st.windows, fn {_, w} -> w.focus && w.hwnd end), last: w.job, life: w.life,
            tops: if(changes[:on_top] == false, do: tops(st, name), else: [])}
    put_in(st.windows[name].job, Window.change(changes, job, answer))
  end
  # The parents and the children of a window that are in front of all programs, each one after its parent.
  defp tops(st, name), do: for(n <- names(st), n != name, n in family(st, name) or name in family(st, n), %{hwnd: hwnd, opts: %{on_top: true}} <- [st.windows[n]], hwnd != nil, do: hwnd)
  defp scaled(st, name) do
    scaled = Window.scaled(st.windows[name].opts)
    if(scaled == %{}, do: st, else: change(st, name, scaled, fn _ -> :ok end))
  end

  # A window and all that belong to it, each one after its parent.
  defp family(st, name), do: [name | Enum.flat_map(names(st), &if(match?(%{opts: %{parent: ^name}}, st.windows[&1]) or match?(%{opts: %{popup: ^name}}, st.windows[&1]), do: family(st, &1), else: []))]
  # Opens the window of the system for each of these names. After an error they are all gone. The first one belongs to `pid`, which gets the error.
  defp open(st, [first | _] = names, pid) do
    Enum.reduce_while(names, {:ok, st}, fn name, {_, st} ->
      case window_and_images(st, name) do
        {:ok, st} -> {:cont, {:ok, put_in(st.windows[name].size, nil) |> sized(name, inside(st, name)) |> factor(name) |> later(name)}}
        {:no_popup, st} -> {:halt, {:ok, shut(st, name)}}
        {error, st} -> {:halt, {error, shut(st, first, pid)}}
      end
    end)
  end
  # After a crash. The window can be gone with its parent by now.
  defp again_open(name, st) when not is_map_key(st.windows, name), do: st
  defp again_open(name, st) do
    {answer, st} = open(st, [name], nil)
    with {:error, _, e, _} <- answer, do: :logger.warning("a window did not open again: #{Exception.message(e)}")
    st
  end
  # An exit goes on, because `gone` and `again` end `Vole` with it.
  defp window_and_images(st, name) do
    on_card(st, &opened(&1, name))
  rescue
    e -> {{:error, :error, e, __STACKTRACE__}, st}
  catch
    :no_popup -> {:no_popup, st}
  else
    # A card that was lost on the way comes back with the windows that were open by then.
    new -> if new.windows[name].hwnd == nil, do: window_and_images(new, name), else: images(new, name)
  end
  defp images(st, name) do
    if st.windows[name].chain, do: st, else: on_card(st, &with_chain(&1, name))
  rescue
    e -> {{:error, :error, e, __STACKTRACE__}, closed(st, name)}
  else
    st -> {:ok, on_card(st, &chained(&1, name))}
  end
  # The window of the system, with its surface.
  defp opened(st, name) do
    st = unit(st, name, nil)
    # The rectangle of a popup counts in the window under it.
    opts = st.windows[name].opts
    k = case opts do %{popup: under} -> k(st, under); _ -> k(st, name) end
    %{title: title, size: size, at: at, focus: focus} = opts = Vole.Units.into(opts, k)
    # The door adds the frame of a window with `parent:`.
    {w, h} = if(is_map_key(opts, :popup) or is_map_key(opts, :parent), do: size, else: Window.whole(size, opts))
    new = case opts do
      %{popup: under} -> Screen.window(st.screen, title, {0, 0, w, h}, popup: {st.windows[under].hwnd, at, Map.get(opts, :side, :below)})
      _ -> Screen.window(st.screen, title, {elem(at, 0), elem(at, 1), w, h}, focus: focus, parent: is_map_key(opts, :parent) && st.windows[opts.parent].hwnd)
    end
    Names.open(name, new.hwnd)
    if name == :main, do: (Vole.Clipboard.window(new.hwnd); Screens.window(new.hwnd); Access.window(new.hwnd)), else: (Vole.Clipboard.open(new.hwnd); Access.open(name, new.hwnd))
    st = update_in(st.windows[name], &Map.merge(&1, Map.put(new, :life, Window.life())))
    st = put_in(st.windows[name].first, Window.opening(st.windows[name].opts, st.opts[:app_id])) |> unit(name, new.hwnd)
    if opts[:scale] == true, do: Window.in_units(new.hwnd)
    if(Window.wayland?(), do: st |> frame(name) |> options(name), else: st)
  end
  # The first title bar comes before the first images, because a compositor can answer to them with a size that does not count it.
  defp frame(st, name) do
    hwnd = st.windows[name].hwnd
    receive do
      {:window, ^hwnd, 0x8013, bare, can} -> st |> bared(name, bare, can) |> frame(name)
    after
      0 ->
        if st.windows[name].bar, do: TitleBar.wait(hwnd)
        st
    end
  end
  # The changes that a new window still waits for.
  defp options(st, name) do
    {changes, st} = get_and_update_in(st.windows[name].first, &{&1, %{}})
    if(changes == %{}, do: st, else: change(st, name, changes, &lacks(name, &1)))
  end
  # No program waits for the changes of a window that opens.
  defp lacks(name, error), do: with({_, kind, e, trace} <- error, do: :logger.warning("the window #{inspect(name)} opened without all of its options: #{Exception.format_banner(kind, e, trace)}"))
  defp dead(w), do: w.life && Process.exit(w.life, :kill)
  # The window of the system goes, and its name stays with the pictures and the scene.
  defp closed(st, name) do
    dead(st.windows[name])
    case on_card(st, &no_chain(&1, name)) do
      # The card was lost in it, so there are new images.
      %{windows: %{^name => %{chain: chain}}} = st when chain != nil -> closed(st, name)
      st ->
        # The targets of its scene go too.
        st = Desk.resize(st, name)
        %{hwnd: hwnd, surface: surface, mouse: mouse, said: said} = st.windows[name]
        # `Vole.Route` drops the messages of the system about these two.
        if mouse, do: tell(st, name, {:mouse, :unlocked})
        if said, do: tell(st, name, {:focus, false})
        if surface, do: Vk.vkDestroySurfaceKHR(st.screen.instance, surface, nil)
        # `Vole.Route` drops what still comes from it.
        st = if hwnd do
          Names.closed(name)
          Vole.Clipboard.closed(hwnd)
          Access.closed(hwnd)
          {events, route} = Vole.Typing.closed(name, st)
          Route.close(hwnd, routed(%{st | route: route}, events))
        else
          st
        end
        update_in(st.windows[name], &%{&1 | hwnd: nil, hinstance: nil, surface: nil, mouse: nil, half: nil, fingers: %{}, held: false, focus: false, said: nil, wait: nil, state: :normal, job: nil, life: nil, bar: nil, bare: {0, 0}})
    end
  end
  # A window goes for good, after those that belong to it. `pid` closed this one, so it needs no message about it.
  defp shut(st, first, pid \\ nil) do
    # An owner can have both, and then the first one takes the other along.
    if(is_map_key(st.windows, first), do: st |> family(first) |> Enum.reverse(), else: []) |> Enum.reduce(st, fn name, st ->
      st = st |> put_scene(name, nil) |> closed(name)
      w = st.windows[name]
      for {_, {_, ref, job}} <- w.grows, do: (Process.demonitor(ref, [:flush]); Process.exit(job, :kill))
      Names.forget(name, if(name == first, do: pid))
      Access.forget(name)
      # The system gives the keyboard back to the window under a popup.
      st = for(n <- under(st, name), match?(%{said: true, focus: false}, st.windows[n]), do: n) |> Enum.reduce(st, &soon(&2, &1))
      %{st | arena: Enum.reduce(w.pics, st.arena, fn {_, pic}, arena -> Arena.release(arena, pic.shapes) end), windows: Map.delete(st.windows, name)}
    end)
    # The images for sums and groups are only as large as the windows that are left need them.
    |> on_card(fn st -> st |> sums(first) |> shared(first, nil) |> elem(1) end)
  end

  # One process owns the scene, and one the mouse. The message about its end can come after the first call of the next one.
  defp taken?(owner, pid), do: owner not in [nil, pid] and Process.alive?(owner)
  defp refused(what), do: wrong("#{what} belongs to another process")
  defp wrong(text), do: {:error, :error, %ArgumentError{message: text}, []}
  defp watch(pid), do: {:process, pid} in elem(Process.info(self(), :monitors), 1) || Process.monitor(pid)
  # Work of a program. Its errors never reach `on_card/2`. When the card was lost in it, `:look` sees that.
  defp tried(work) do
    {:ok, work.()}
  catch
    kind, e -> {:error, kind, e, __STACKTRACE__}
  end

  # Turns the drawing of a process for a window into records. It raises for a wrong font or string, before anything changed.
  defp put(st, name, pid, came, layer, drawing) do
    now = now()
    old = st.windows[name].pics[pid]
    {pieces, letters, kept} = Items.build(drawing, %{st.items | rows: Map.get(old || %{}, :rows, %{})}, now)
    left = drawing.until - now
    mark = make_ref()
    # A place keeps its motion, and the clock of the card comes back to the same time after 71 minutes. So the picture is drawn again without its motions
    # when the last one ended, and then the frame thread can sleep.
    if left > 0, do: Process.send_after(self(), {:over, name, pid, mark}, div(left, 1000) + 2)
    pic = %{came: came, layer: layer, drawing: drawing, pieces: pieces, places: kept.places, clips: drawing.clips, paints: drawing.paints, stops: drawing.stops, shapes: drawing.shapes, images: drawing.images, sums: drawing.sums, layers: drawing.layers, until: drawing.until, moves: drawing.wave or left > 0, mark: mark, rows: kept.rows}
    # The new paths first, so what both pictures have stays.
    arena = st.arena |> Arena.hold(pic.shapes) |> Arena.release(if(old, do: old.shapes, else: []))
    put_in(%{st | items: kept, letters: letters ++ st.letters, arena: arena}.windows[name].pics[pid], pic)
  end
  # `put` for `show`. When the image of the letters is full, it starts again with the letters of the pictures that show now in all windows, so their records are made
  # again too. When these pictures do not fit into an empty image, it raises as `put` does.
  # shortcut: after a crash, `init` puts the same letters into an empty image in another order. Pictures that nearly fill the image can fail to fit then.
  defp add(st, name, pid, came, layer, drawing) do
    {:same, put(st, name, pid, came, layer, drawing)}
  rescue
    e ->
      Items.full?(e) || reraise e, __STACKTRACE__
      all = for {n, w} <- st.windows, {p, pic} <- w.pics, {n, p} != {name, pid}, do: {n, p, pic.came, pic.layer, pic.drawing}
      # The rows of the old pictures have places in the old image.
      windows = Map.new(st.windows, fn {n, w} -> {n, %{w | pics: Map.new(w.pics, fn {p, pic} -> {p, %{pic | rows: %{}}} end)}} end)
      st = %{st | items: Items.empty(st.items), letters: [], windows: windows}
      {:new, Enum.reduce([{name, pid, came, layer, drawing} | all], st, fn {n, p, came, layer, drawing}, st -> put(st, n, p, came, layer, drawing) end)}
  end
  # After a crash. A picture of another window than `:main` does not hold up the start.
  defp back(st, name, pid, came, layer, drawing) do
    put(st, name, pid, came, layer, drawing)
  rescue
    e ->
      name != :main || reraise e, __STACKTRACE__
      :logger.warning("a picture did not come back: #{Exception.message(e)}")
      :ets.delete(Vole, {:pic, name, pid})
      st
  end
  defp shown(st, name, pid, came, layer, drawing) do
    st |> add(name, pid, came, layer, drawing) |> paths()
  rescue
    e -> {{:error, :error, e, __STACKTRACE__}, st}
  else
    {image, new} ->
      :ets.insert(Vole, {{:pic, name, pid}, came, layer, drawing})
      {:ok, if(image == :same, do: new |> letters(:same, st) |> later(name), else: letters(new, :new, st))}
  end
  # A window that grew can show rows of letters that its pictures did not make. Another process makes them, because one letter of a hostile font can take a second.
  # Mostly they come before the first frame of the new size, and else as a message. Each picture has at most one helper, and all of them together hold up the frame for at most 30 ms.
  # What `grows` has for a picture stays until the process shows another picture, so rows that do not fit are not made again in each frame.
  defp grow(st, name) do
    case st.windows[name] do
      %{chain: nil} -> st
      %{chain: %{size: {_, high}}} = w -> grow(st, name, w, high)
    end
  end
  defp grow(st, name, w, high) do
    new = for {pid, %{drawing: drawing}} <- w.pics, not match?(%{^pid => {{:scale, _}, _, _}}, w.grows), not match?(%{^pid => {^high, _, _}}, w.grows), Drawing.grows?(drawing, high) do
      grew(st, name, pid)
      {job, ref} = spawn_monitor(fn -> exit({:grown, name, pid, Paints.wide(wide?(), fn -> Drawing.grown(drawing, high) end)}) end)
      {pid, {high, ref, job}}
    end
    limit = now() + 30_000
    for {pid, {_, ref, _}} <- new, reduce: update_in(st.windows[name].grows, &Map.merge(&1, Map.new(new))) do
      st -> receive do {:DOWN, ^ref, _, _, {:grown, _, _, drawing}} -> grown(st, name, pid, drawing) after max(div(limit - now(), 1000), 0) -> st end
    end
  end
  defp grown(st, name, pid, drawing) do
    # A full image makes all pictures again, so this looks at the picture as it is now.
    pic = st.windows[name].pics[pid]
    {answer, st} = shown(st, name, pid, pic.came, pic.layer, drawing)
    case answer do
      # A picture at another scale can need more rows now. After an error its helper stays in `grows`, or the same one starts again and again.
      :ok -> if(match?(%{^pid => {{:scale, _}, _, _}}, st.windows[name].grows), do: st |> grew(name, pid) |> later(name), else: st)
      {:error, _, e, _} -> :logger.warning("a larger window does not show all rows: #{Exception.message(e)}"); st
    end
  end
  # Ends the helper of a picture that changes or goes.
  defp grew(st, name, pid) do
    {old, st} = pop_in(st.windows[name].grows[pid])
    with({_, ref, job} <- old, do: (Process.demonitor(ref, [:flush]); Process.exit(job, :kill)))
    st
  end
  # The passes with the shaders of a picture, when the card has no pipeline for one of them. The first picture of another format needs all.
  defp unmade({:show, _, drawing, _}, st), do: unmade(drawing, st)
  defp unmade({:picture, drawing, _, {format, _}}, st), do: unmade(if(format == own_format(), do: drawing, else: Paint.onto(Keyword.values(st.paint.all) ++ drawing.shaders, format)), st)
  defp unmade(%Drawing{shaders: all}, st), do: unmade(all, st)
  defp unmade([_ | _] = all, st), do: if(Passes.pipelines(all) -- Map.keys(st.card.pipes) != [], do: all)
  defp unmade(_, _), do: nil
  # Brings the new paths to the card. No frame reads their places, so the old pictures go on.
  defp paths({image, st}), do: {image, on_card(st, &Arena.fill/1)}
  # Brings the letters that `add` found to the card. `old` is the state before it.
  defp letters(st, :same, old), do: on_card(st, &Desk.add(&1, &1.paint.letters, Enum.take(&1.letters, length(&1.letters) - length(old.letters))))
  defp letters(st, :new, _), do: st |> on_card(&Paint.again/1) |> each(fn st, name -> st |> on_card(&draw(&1, name)) |> over(name) end)
  defp later(st, name) do
    if st.windows[name].dirty do
      st
    else
      send(self(), {:draw, name})
      put_in(st.windows[name].dirty, true)
    end
  end

  defp draw(st, name) do
    case st.windows[name] do
      %{chain: nil} -> st
      %{chain: %{shown: {_, _}} = chain} when not is_map_key(chain, :wide) -> st |> wide(name) |> draw(name)
      # A list of passes is not drawn while its objects are made again, or after an error of its pipelines.
      %{scene: %{fun: list, error: e}} when is_list(list) and e != nil -> st
      %{scene: %{fun: list}} when is_list(list) -> draw(st, name, if(st.card.making == 0, do: list))
      w -> draw(st, name, w.scene && w.scene.fun)
    end
  end
  # The image that a window with `color:` is drawn into. Without room for it, the window has no images, as in `imaged/2`.
  defp wide(st, name) do
    {image, st} = Desk.internal(st, st.windows[name].chain.size, :screen, [])
    put_in(st.windows[name].chain[:wide], image)
  rescue
    e ->
      if Exception.message(e) =~ "_LOST", do: reraise(e, __STACKTRACE__)
      nothing(name, e)
      no_chain(st, name)
  end
  # `scene` is a list of passes, a function or nil. The pictures are the last passes of the list, or they are drawn behind the function.
  defp draw(st, name, scene) do
    id = st.id + 1
    st = update_in(st.windows[name].pics, &Map.new(&1, fn {pid, p} -> {pid, left(p)} end))
    w = st.windows[name]
    # After a lost card nothing is in the images yet. At the end of `Desk.refill/1` each window is drawn again.
    ready = if(st.card.making == 0, do: & &1, else: &Paint.without(&1, &1.images))
    # What such a scene draws is on the screen already, and no blend can read it there. `new_scene/4` has the line in the log.
    below = if(is_function(scene), do: &Layers.over/1, else: & &1)
    pics = w.pics |> Map.values() |> Enum.map(&(&1 |> ready.() |> below.() |> seen(w.chain.size))) |> Enum.sort_by(&{&1.layer, &1.came})
    {st, pics} = sums(st, name, pics, w.chain.size)
    st = Paint.made(st, pics)
    {st, {bytes, draws}} = layers(st, name, w.chain.size, &Paint.bytes(pics, st.arena, now(), w.chain.size, st.card.most, &1))
    b = Screen.buffer(st.screen, max(byte_size(bytes), 16))
    Door.poke(b.host, bytes)
    pictures = if draws == [] and scene != nil, do: [], else: Paint.passes(st.paint, st.arena.handle, b.device, draws, if(scene, do: :keep, else: @clear), st.card.pipes)
    ground = is_list(scene) && Paint.ground(st.paint, draws)
    list = if(ground, do: Passes.onto(scene, ground, w.chain.size), else: scene)
    {list, pictures} = case w.chain do
      %{wide: wide, size: size} -> {list && Passes.onto(list, wide, size), Passes.onto(pictures, wide, size) ++ [Paint.shown(st.paint, w.chain)]}
      _ -> {list, pictures}
    end
    try do
      order(st, name, list, pictures, id)
    catch
      {:scene, kind, e, trace} -> no_order(st, name, scene, id, b, {kind, e, trace})
    else
      {calls, now} -> try do
        if is_list(scene), do: Screen.lists(st.screen, w.chain, {:same, fn _ -> [] end}, calls, w.packed), else: Screen.lists(st.screen, w.chain, calls, scene, w.packed)
      catch
        {:scene, kind, e, trace} -> no_order(now, name, scene, id, b, {kind, e, trace})
      else
        {lists, packed} ->
          # Before the order, because the frame thread can take it at once.
          sent = now()
          if w.hwnd do
            go(st, name, lists, id)
          else
            # Only `read/0` gives lists to the card then, and it waits for them. So the old ones are free now.
            for old <- Map.keys(w.orders), do: send(self(), {:frame, :released, old, 0})
          end
          # The frames of this order read these paths until its end.
          shapes = Enum.flat_map(pics, & &1.shapes)
          update_in(%{now | id: id, arena: Arena.hold(now.arena, shapes)}.windows[name], &%{&1 | id: id, sent: sent, packed: packed, orders: Map.put(&1.orders, id, {lists, b, shapes})})
      end
    end
  end
  # The image of the sums is as large as the largest window with an item of this way needs it. All windows share it, because each frame makes its sums again.
  # When the card has no room for it, the old one stays. Then `pics` of a window that is too large for it come back without these items.
  defp sums(st, name, pics, size) do
    st = sums(st, name)
    fits = fn -> with({{w, h}, {wide, high}} <- {summed(st, size, pics), st.paint.sums_size}, do: w <= wide and h <= high) end
    {st, for(p <- pics, do: if(p.sums == [] or fits.(), do: p, else: %{p | sums: [], pieces: Enum.reject(p.pieces, &(elem(&1, 0) in [:sum, :dyed]))}))}
  end
  defp sums(st, name) do
    sizes = for {name, %{chain: %{size: size}, pics: pics}} <- st.windows, Enum.any?(pics, fn {_, p} -> p.sums != [] end), into: %{}, do: {name, summed(st, size, Map.values(pics))}
    new = Paint.sums(st, if(sizes != %{}, do: {sizes |> Enum.map(fn {_, {w, _}} -> w end) |> Enum.max(), sizes |> Enum.map(fn {_, {_, h}} -> h end) |> Enum.max()}))
    if(new.paint.sums == st.paint.sums, do: new, else: others(new, sizes, name))
  end
  defp summed(st, size, pics), do: size |> Layers.whole(pics) |> Sums.image(st.card.most)
  # The other windows of this map draw again, because the last order of each one holds the images that went until then.
  defp others(st, windows, name), do: windows |> Map.keys() |> List.delete(name) |> Enum.reduce(st, &later(&2, &1))
  # The images for groups, when this window needs so many of them: `{fits, state}` as in `Paint.layers/3`.
  defp shared(st, name, need) do
    {fits, new} = Paint.layers(st, name, need)
    {fits, if(Tuple.to_list(st.paint.layers) -- Tuple.to_list(new.paint.layers) == [], do: new, else: others(new, new.paint.needs, name))}
  end
  # The bytes and steps of `make`, a function of the images for groups. They are made again when these images are new, or left out when there is no room for them.
  defp layers(st, name, size, make) do
    old = st.paint.layers
    {_, steps} = made = make.(old)
    case shared(st, name, Layers.need(steps, size)) do
      {true, %{paint: %{layers: ^old}} = st} -> {st, made}
      {true, st} -> {st, make.(st.paint.layers)}
      {false, st} -> {st, make.(nil)}
    end
  end
  # A picture without each `:many` whose buffer is free, and without each image that is. The frames before still have them.
  defp left(pic) do
    {left, gone} = Enum.split_with(pic.pieces, &(not match?({_, _, %{data: %{id: _}}}, &1) or Desk.here?(elem(&1, 2).data)))
    for {_, _, %{data: b}} <- gone, do: :logger.warning("a picture has a :many with the buffer #{b.id}, which is free now, so it is not drawn")
    lost = Enum.reject(pic.images, &Desk.here?/1)
    for i <- lost, do: :logger.warning("a picture has the image #{i.id}, which is free now, so it is not drawn")
    Paint.without(if(gone == [], do: pic, else: %{pic | pieces: left}), lost)
  end
  defp seen(pic, {_, h}), do: %{pic | pieces: Items.seen(pic.pieces, h)}
  defp order(st, name, scene, pictures, id) do
    Desk.order(st, name, if(is_list(scene), do: scene, else: []), pictures, id)
  rescue
    e -> if is_list(scene), do: throw({:scene, :error, e, __STACKTRACE__}), else: reraise(e, __STACKTRACE__)
  end
  # Nothing went out. The caller of `draw` ends this scene, because the chain must be new for that.
  # An error of a list belongs to its program too, but not the one of a lost card.
  defp no_order(st, name, scene, id, buffer, {kind, e, trace} = error) do
    is_list(scene) and Exception.format_banner(kind, e, trace) =~ "_LOST" && :erlang.raise(kind, e, trace)
    Screen.free_buffer(st.screen, buffer)
    put_in(Desk.over(st, id).windows[name].scene.error, error)
  end
  # Tick 1 is long over, so without a motion the frame thread draws one frame and sleeps.
  defp go(st, name, lists, id) do
    w = st.windows[name]
    :ok = Screen.show(st.screen, w.chain, lists, id: id, end: if(moves?(w), do: 0, else: 1), input: block(w.scene))
  end
  @doc false
  # The frames of a window go on after a stop with the newest lists. The card is done with all older ones.
  def again_order(st, name) do
    %{id: id, orders: orders} = st.windows[name]
    if is_map_key(orders, id), do: go(st, name, elem(orders[id], 0), id)
    for old <- Map.keys(orders), old != id, do: send(self(), {:frame, :released, old, 0})
    st
  end

  @doc false
  # The frames of a window stop, and its lists go, because an image in them goes. The next message brings new lists.
  def no_orders(st, name) do
    %{hwnd: hwnd, orders: orders} = st.windows[name]
    if hwnd, do: :ok = Screen.stop(hwnd)
    Enum.reduce(Map.keys(orders), st, fn id, st -> {:noreply, st} = handle_info({:frame, :released, id, 0}, st); st end) |> later(name)
  end

  # The scene of a window, and in the table when it is a list, for `Vole.Card.live/2` and for the next graphics process.
  defp put_scene(st, name, new) do
    old = st.windows[name].scene
    if new && is_list(new.fun), do: :ets.insert(Vole, {{:scene, name}, %{new | fun: Passes.small(new.fun)}}), else: :ets.delete(Vole, {:scene, name})
    ids = fn s -> Map.keys((s && s[:uses]) || %{}) end
    put_in(st.windows[name].scene, new) |> Desk.hold(ids.(new)) |> Desk.release(ids.(old))
  end
  # The window can close while the pipelines are made.
  defp new_scene(st, name, _, _) when not is_map_key(st.windows, name), do: {{:error, :no_window}, st}
  defp new_scene(st, name, pid, new) do
    old = st.windows[name].scene
    if taken?(old && old.pid, pid) do
      {refused("the scene"), st}
    else
      if new, do: watch(pid)
      next = put_scene(st, name, new)
      # The time blocks of a chain have one size.
      next = if room(new) == room(old), do: on_card(next, &draw(&1, name)), else: next |> on_card(&no_chain(&1, name)) |> fresh(name)
      case next.windows[name].scene do
        %{error: {kind, e, trace}} -> {{:error, kind, e, trace}, next |> put_scene(name, old) |> new_chain(name)}
        _ ->
          next = done(next, name, Map.keys(st.windows[name].orders))
          if function?(new) and Enum.any?(next.windows[name].pics, fn {_, p} -> Layers.ground?(p) end), do: :logger.warning("a picture has a blend: or a behind: that reads what is below it, and Vole cannot read a scene that is a function. So these groups are drawn with :over and with no behind:")
          # When the card was lost on the way, the scene is gone, but a list of passes comes back.
          {if(new && not is_list(new.fun) && next.screen.id != st.screen.id, do: {:error, :new_card}, else: :ok), next}
      end
    end
  end

  defp show(st, name, drawing, layer, pid) do
    pics = st.windows[name].pics
    came = case pics do
      %{^pid => pic} -> pic.came
      _ -> System.unique_integer([:monotonic])
    end
    from = now()
    # A write into an image that runs now ends first. Each later one finds the picture and stops its frames.
    {answer, new} = if(drawing.images == [], do: shown(st, name, pid, came, layer, drawing), else: Desk.settled(st, Map.new(drawing.images, &{&1.id, :read}), &shown(&1, name, pid, came, layer, drawing)))
    if answer == :ok and !is_map_key(pics, pid), do: watch(pid)
    new = if answer == :ok, do: new |> grew(name, pid) |> remade(name), else: new
    {:reply, answer, update_in(new.windows[name].work, &(&1 + now() - from))}
  end
  defp function?(scene), do: scene != nil and is_function(scene.fun)

  defp moves?(w), do: w.scene != nil or Enum.any?(w.pics, fn {_, p} -> p.moves end)

  # A new device with all that is on it. Each `work.(st)` in `first` can open windows, and `undo.(st)` ends what was there before the work that raised.
  # Without `strict`, one window that gets no images does not hold up the others. When no window gets some, it is the card.
  # shortcut: a program whose only window has a size that the card cannot make crashes a minute after a lost card, and its supervisor starts `Vole` again.
  defp new_card(st, first, undo, strict \\ true) do
    st = %{st | screen: Screen.open([own: true] ++ Keyword.take(st.opts, [:window, :layer, :features, :without, :color]))}
    st = Enum.reduce(first, st, &step(&2, undo, &1))
    # The images are first, because a wrong size raises there, and nothing else is on the device yet.
    {st, errors} = Enum.reduce(names(st), {st, []}, fn name, {st, errors} ->
      step(st, undo, fn st ->
        case tried(st, name) do
          {:ok, st} -> {chained(st, name), errors}
          {e, trace} -> if(strict or Exception.message(e) =~ "DEVICE_LOST", do: reraise(e, trace), else: {st, [{name, e} | errors]})
        end
      end)
    end)
    step(st, undo, fn st ->
      if(errors != [] and length(errors) == Enum.count(st.windows, fn {_, w} -> w.hwnd != nil end), do: raise(errors |> hd() |> elem(1)))
      for {name, e} <- errors, do: nothing(name, e)
      fill(st)
    end)
  end
  # Images that stay would hold the window, and then Windows gives it no new ones.
  defp step(st, undo, work) do
    work.(st)
  rescue
    e ->
      for {_, %{chain: chain}} when chain != nil <- st.windows, do: Screen.free(st.screen, chain)
      undo.(st)
      reraise e, __STACKTRACE__
  end
  # Everything on the card for a new device.
  defp fill(st) do
    # The second picture has the rows of `grow/2`, if the size is a new one.
    st |> Desk.open() |> Paint.open() |> each(&draw/2) |> Desk.refill() |> each(&later/2)
  end
  # The images of a window, or one image with `window: false`. A window that is not open yet has none.
  # On a new device an open window has no surface yet, and it gets both or none.
  defp with_chain(st, name) do
    old = st.windows[name]
    w = if(old.hwnd != nil and old.surface == nil, do: Screen.surface(st.screen, old), else: old)
    opts = [input: room(w.scene), log: w.opts.log, clear: w.opts.clear, color: st.opts[:color]]
    chain = try do
      cond do
        w.hwnd -> Screen.chain(st.screen, w, opts)
        st.opts[:window] -> nil
        true -> Screen.target(st.screen, Vole.Units.into(st.opts[:size], k(st, name)), opts)
      end
    rescue
      e ->
        if w.surface != old.surface, do: Vk.vkDestroySurfaceKHR(st.screen.instance, w.surface, nil)
        reraise e, __STACKTRACE__
    end
    put_in(st.windows[name], %{w | chain: chain}) |> known(name) |> remade(name)
  end
  # What follows new images. It ends objects that the state before it names, so nobody may rescue an error of it and go on with that state: `Vole` ends then, and starts again.
  # While Windows makes the first images of a window, the driver puts its own function for messages before the one of the door, and the messages of that moment are lost.
  # So the options that `opened/2` left come after it.
  defp chained(st, name), do: st |> Desk.resize(name) |> options(name)
  # Each step is work of its own, so `on_card` always gets a state that is true. Do not call these two inside `on_card`.
  defp new_chain(st, name), do: st |> on_card(&no_chain(&1, name)) |> full(name)
  defp full(st, name), do: st |> fresh(name) |> over(name)
  defp fresh(st, name), do: if(st.windows[name].chain, do: st, else: st |> imaged(name) |> grow(name) |> on_card(&draw(&1, name)))
  # A size that the card cannot make leaves the window without images, as a minimized one, until it has another size.
  defp imaged(st, name) do
    st
    |> on_card(fn st ->
      case tried(st, name) do
        {:ok, st} -> st
        {e, trace} -> if(Exception.message(e) =~ "_LOST", do: reraise(e, trace), else: (nothing(name, e); st))
      end
    end)
    |> on_card(&chained(&1, name))
  end
  defp tried(st, name) do
    {:ok, with_chain(st, name)}
  rescue
    e -> {e, __STACKTRACE__}
  end
  defp nothing(name, e), do: :logger.error("the window #{inspect(name)} shows nothing until it has another size: #{Exception.message(e)}")
  defp room(nil), do: nil
  defp room(%{input: input}), do: if(input, do: elem(input, 2), else: 0)
  # The state holds the first term, so the memory lives before the first order and after a stop.
  defp block(%{input: {_, at, size}}), do: {at, size}
  defp block(_), do: nil

  # A scene that failed in a later run. The card is done with it before its owner knows.
  defp over(st, name) do
    case st.windows[name].scene do
      %{error: {kind, e, trace}} ->
        :logger.error("the scene ended: #{Exception.format(kind, e, trace)}")
        st |> on_card(&no_chain(&1, name)) |> failed(name) |> full(name)
      _ -> st
    end
  end
  # `again` calls it too, so the owner gets this before `:new_card`.
  defp failed(st, name) do
    case st.windows[name].scene do
      %{error: {_, _, _}, pid: pid, fun: fun} -> say(pid, name, {:scene, :failed, fun}); put_scene(st, name, nil)
      _ -> st
    end
  end

  # Waits until the card is done with these orders of a window. When the frame thread does not answer, a new chain ends them too.
  defp done(st, name, old) do
    orders = st.windows[name].orders
    if Enum.any?(old, &is_map_key(orders, &1)) do
      receive do
        {:frame, what, id, _} = m when what in [:released, :stopped] and is_map_key(orders, id) -> {:noreply, st} = handle_info(m, st); done(st, name, old)
      after
        5000 -> new_chain(st, name)
      end
    else
      st
    end
  end

  # What a window shows now, or nil when the window or the card changed in this moment.
  defp look(st, name) do
    w = st.windows[name]
    {lists, _, _} = w.orders[w.id]
    <<micros::32>> = <<now()::32>>
    Screen.read(st.screen, w.chain, lists, micros, block(w.scene))
  rescue
    e -> :logger.warning("the picture was not read: #{Exception.message(e)}"); nil
  end

  # The answer with the bytes of a picture at this moment, and the state. The frames of the windows are in another queue, so this picture has its own image of the sums and its own images for groups.
  defp picture(%{screen: s} = st, pic, size, {format, clear}) do
    # This also checks the size.
    target = Screen.target(s, size, format: format)
    paint = if(format == own_format(), do: st.paint, else: Paint.as(st, format, pic.drawing.shaders))
    try do
      {sums, st} = if(pic.sums != [], do: Desk.internal(st, summed(st, size, [pic]), :r16f, []), else: {nil, st})
      {layers, st} = own_layers(st, pic, size, format)
      work = fn st -> tried(fn -> drawn(%{st | paint: %{paint | sums: sums || st.paint.sums, layers: layers}}, pic, size, target, clear) end) end
      {answer, st} = if(pic.images == [], do: {work.(st), st}, else: Desk.still(st, pic.images, work))
      {answer, Desk.let_go(st, for(i <- [sums | Tuple.to_list(layers || {})], i != nil, do: i.id))}
    after
      Screen.free(s, target)
    end
  end
  defp own_layers(st, %{layers: []}, _, _), do: {{}, st}
  defp own_layers(st, pic, size, format) do
    {_, steps} = Paint.bytes([seen(pic, size)], st.arena, now(), size, st.card.most)
    {size, count} = Layers.need(steps, size) || {size, 0}
    case Paint.layers(st, size, count, 0, format) do
      {:ok, all, st} -> {List.to_tuple(all), st}
      {:error, e, st} ->
        :logger.warning("the card has no room for #{count} layers of #{inspect(size)}, so a picture does not have its groups with a layer: #{Exception.message(e)}")
        {nil, st}
    end
  end
  defp drawn(%{screen: s} = st, pic, size, target, clear) do
    {bytes, draws} = Paint.bytes([seen(left(pic), size)], st.arena, now(), size, st.card.most, st.paint.layers)
    b = Screen.buffer(s, max(byte_size(bytes), 16))
    try do
      Door.poke(b.host, bytes)
      passes = Paint.passes(st.paint, st.arena.handle, b.device, draws, clear, st.card.pipes)
      <<micros::32>> = <<now()::32>>
      {lists, _} = Screen.lists(s, target, &Desk.calls(st, passes, &1))
      Screen.bytes(s, target, lists, micros)
    after
      Screen.free_buffer(s, b)
    end
  end

  # `Screen.free` stops the frame thread first, so the buffers of all orders are free too.
  defp no_chain(st, name), do: if(st.windows[name].chain, do: no_chain(st, name, st.windows[name]), else: st)
  defp no_chain(st, name, %{chain: chain, orders: orders}) do
    :ok = Screen.free(st.screen, chain)
    for {_, {_, buffer, _}} <- orders, do: Screen.free_buffer(st.screen, buffer)
    arena = Enum.reduce(orders, st.arena, fn {_, {_, _, shapes}}, arena -> Arena.release(arena, shapes) end)
    st = update_in(%{st | arena: arena}.windows[name], &%{&1 | chain: nil, orders: %{}, packed: []})
    st = Enum.reduce(Map.keys(orders), st, &Desk.over(&2, &1))
    if(wide = chain[:wide], do: Desk.let_go(st, [wide.id]), else: st)
  end
  # `how` is `:lost` when a new device follows, or `:end`.
  defp empty(st, how) do
    # The threads of all windows stop first, because each wait for the card after this is also one for their queue.
    for {_, %{hwnd: hwnd}} when hwnd != nil <- st.windows, do: :ok = Screen.stop(hwnd)
    %{(st |> each(&no_chain/2) |> Desk.close(how)) | paint: nil}
  end

  # Work with the card. When a call says that the device or the surface is lost, all of it is new after this.
  defp on_card(st, work) do
    work.(st)
  rescue
    e ->
      gone?(st)
      if Exception.message(e) =~ "_LOST", do: again(st, Exception.message(e)), else: reraise(e, __STACKTRACE__)
  end
  # Linux: the connection to the compositor ended, and with it all windows. Vulkan can notice it a moment before the window thread does.
  defp gone?(st) do
    all = for {_, %{hwnd: hwnd}} when hwnd != nil <- st.windows, into: %{}, do: {hwnd, true}
    receive do {:window, hwnd, 0x8003, error, code} when is_map_key(all, hwnd) -> gone(st, error, code) after if(all != %{} and match?({:unix, _}, :os.type()), do: 200, else: 0) -> :ok end
  end
  # A new start would find no compositor, so the supervisor does not try it.
  defp gone(st, error, code) do
    why = "the connection to the Wayland compositor ended (#{errno(error)}#{if code > 0, do: ", protocol error #{code}"})"
    :logger.error("Vole ends, because " <> why)
    st = tell(st, :lost)
    # After `again` freed all, there is nothing left here.
    if st.paint, do: Screen.drop(empty(st, :end).screen, Map.values(st.windows))
    exit({:shutdown, {:display_gone, why}})
  end
  defp errno(n) when n in [32, 104], do: "the compositor is gone"
  defp errno(71), do: "it says that Vole made a mistake"
  defp errno(n), do: "errno #{n}"
  # The pipelines of a picture. A card that is new after a loss has none of them, so they are made there again. An exit goes on, as in `window_and_images/2`.
  defp made(st, pic) do
    on_card(st, &Paint.made(&1, [pic]))
  rescue
    e -> {{:error, :error, e, __STACKTRACE__}, st}
  else
    new -> if(new.screen.id == st.screen.id, do: {:ok, new}, else: made(new, pic))
  end
  # What the failed work made itself goes with the lost device.
  defp again(st, why) do
    :logger.warning("the card lost this program, all of it is made again: #{why}")
    :ets.insert(Vole, {:losses, [System.monotonic_time(:second) | losses()]})
    st = empty(st, :lost)
    :ok = Screen.drop(st.screen, Map.values(st.windows))
    st = each(st, fn st, name ->
      st = failed(put_in(st.windows[name].surface, nil), name)
      # A function has objects of the old device in it. A list of passes comes back.
      if(match?(%{fun: list} when is_list(list), st.windows[name].scene), do: st, else: put_scene(st, name, nil))
    end)
    if length(losses()) > @losses do
      tell(st, :lost)
      exit({:shutdown, :device_lost_again_and_again})
    end
    st |> reopen(60) |> tell(:new_card)
  end
  # Once a second, because there is no driver for some time while a new one installs.
  defp reopen(st, tries) do
    # The first tries wait for all windows.
    new_card(st, [], &Screen.drop(&1.screen, Map.values(&1.windows)), tries > 57)
  rescue
    e ->
      gone?(st)
      # No error, because who rescues one goes on with a state of the old device.
      tries > 0 || exit({e, __STACKTRACE__})
      :logger.warning("the card is not back yet: #{e |> Exception.message() |> String.slice(0, 200)}")
      Process.sleep(1000)
      reopen(st, tries - 1)
  end
  defp losses do
    now = System.monotonic_time(:second)
    for {_, times} <- :ets.lookup(Vole, :losses), t <- times, now - t < 600, do: t
  end
end
