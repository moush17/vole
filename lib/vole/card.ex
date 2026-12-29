defmodule Vole.Card do
  @moduledoc """
  Buffers, images and passes on the graphics card. You write what the card draws or computes as a list, and Vole does the rest: memory, waiting, order and cleaning.
  You need no Vulkan for it. The small programs that run on the card are shaders, and `Vole.Shader` makes them from Elixir code.

  ## The three things

  - A buffer is a row of bytes on the card. A shader reads it as a list of numbers or structs, and it can write it too. The card cannot see the memory of Elixir, so your data goes into a buffer first.
  - An image is a rectangle of pixels on the card. A shader reads it as a texture, and a pass can draw into it.
  - A pass is one step of work. `{:render, draws, options}` draws triangles into an image or on the screen. `{:compute, shader, options}` runs a shader many times to change buffers and images.
    `{:mipmaps, image}` makes the smaller copies of an image that a pass drew.

  A list of passes is played from the first to the last, and each pass sees what those before it did. `Vole.scene/2` shows a list in each frame, and `run/1` plays a list one time.

  ## A triangle

  This is a whole program. Save it as `triangle.exs` in a project that has Vole, and start it with `mix run triangle.exs`. It opens a window on Windows and on Linux with Wayland. For a computer with no screen, see "Without a window" below.

      defmodule Triangle do
        use Vole.Shader

        @corners [{0.0, -0.5}, {0.5, 0.5}, {-0.5, 0.5}]
        @colors [{1.0, 0.0, 0.0}, {0.0, 1.0, 0.0}, {0.0, 0.0, 1.0}]

        defgpustruct Corner, position: vec4, color: vec3

        defshader :vertex, corner() do
          i = vertex_index()
          %Corner{position: vec4(@corners[i], 0.0, 1.0), color: @colors[i]}
        end

        defshader :fragment, paint(corner :: Corner), do: vec4(corner.color, 1.0)
      end

      {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Example)
      {:ok, _} = Vole.open(supervisor: Example, title: "Triangle", size: {800, 600})

      :ok = Vole.scene([
        {:render, [{:draw, Triangle.corner(), Triangle.paint(), count: 3}]}
      ])

      wait = fn wait ->
        receive do
          {:vole, :close} -> Vole.close()
          {:vole, :lost} -> :ok
          {:vole, _} -> wait.(wait)
        end
      end
      wait.(wait)

  - `{:draw, vertex, fragment, options}` is one draw of a render pass. The vertex shader runs `count:` times and says where each corner is. Three corners make one triangle, so 6 make two.
    The fragment shader runs for each pixel of the triangle and gives its color.
  - `{-1, -1}` is the top left of the picture, `{1, 1}` the bottom right and `{0, 0}` the middle. The third number is the depth, and the fourth is 1.0 for flat pictures.
  - A color is red, green, blue and alpha from 0.0 to 1.0. The numbers go into the picture as they are, with no sRGB step: 0.5 becomes the byte 128.
  - `Triangle.corner()` is the shader for the pass. SPIR-V of another compiler goes there too, as a binary.
  - No Elixir code runs in a frame. The scene stays until the process calls `Vole.scene/2` again or ends. `Vole.scene(nil)` ends it. A picture of `Vole.show/2` lies above it.
  - One process has the scene of a window at one time. Each window can have a scene of another process.

  ## Data from a buffer

  This shader draws many boxes. Their places and colors are in a buffer. Save it as `lib/boxes.ex` in your project, so Mix compiles it.
  In one script with its module, a struct such as `%Boxes.Push{}` works only inside of another `defmodule`, and not in the lines outside of all modules. The shaders of the next sections go into files of `lib` too.

      defmodule Boxes do
        use Vole.Shader

        # Two triangles make one box.
        @corners [{0.0, 0.0}, {0.0, 1.0}, {1.0, 0.0}, {1.0, 0.0}, {0.0, 1.0}, {1.0, 1.0}]

        # `place` is left, top, width and height in pixels.
        defgpustruct Box, place: vec4, color: vec4
        defgpustruct Push, boxes: address(Box), size: vec2
        defgpustruct Corner, position: vec4, color: vec4

        defshader :vertex, corner(p :: push(Push)) do
          box = p.boxes[instance_index()]
          at = box.place.xy + @corners[vertex_index()] * box.place.zw
          %Corner{position: vec4(at / p.size * 2 - 1, 0.0, 1.0), color: box.color}
        end

        defshader :fragment, paint(corner :: Corner), do: corner.color
      end

  The program puts the bytes into a buffer and gives the buffer to the draw. In `triangle.exs`, put this in the place of the call of `Vole.scene/2`. The lines that open Vole and that wait stay:

      floats = fn list -> for x <- list, into: <<>>, do: <<x::float-little-32>> end
      boxes = Vole.Card.buffer(floats.([
        40, 40, 200, 100,    1, 0.5, 0, 1,
        280, 40, 80, 220,    0, 0.5, 1, 1
      ]), name: "boxes")

      :ok = Vole.scene([
        {:render, [{:draw, Boxes.corner(), Boxes.paint(), count: 6, instances: 2, push: %Boxes.Push{boxes: boxes, size: :size}}], clear: {0.1, 0.1, 0.1, 1.0}}
      ])

  - The bytes have the order of the struct, with no names in them. `Box` has two `vec4`, which are 8 floats of 32 bits, so one box is 32 bytes.
    A `vec2` is 8 bytes and a `vec3` is 12, with no space after them. Only an address and a number of 64 bits begin at a multiple of 8.
    `Vole.Shader.pack/1` makes these bytes from a struct or from a list of structs, for example from `[%Boxes.Box{place: {40, 40, 200, 100}, color: {1, 0.5, 0, 1}}]`.
  - `instances: 2` plays the 6 corners two times. `instance_index()` is 0 and then 1.
  - `push:` holds the few values that all runs of a shader share, as the struct that the shader names in `push(...)`. There is room for 256 bytes. Both shaders of a draw get the same ones.
    A shader names them only when it needs them: `corner` has `p :: push(Push)` and `paint` does not. A fragment shader can also have only `p :: push(Push)`.
    A field that you leave out is 0, and a shader that reads a buffer at the address 0 can end the whole BEAM.

  | In `push:` | The type of the field |
  |---|---|
  | a buffer | `address(Box)`, or `address(vec4)` and so on for plain values |
  | an image | `texture2d` to read, `image2d(rgba8)` to write |
  | a sampler | `sampler` |
  | `:size`, the width and height of the target in pixels. In a compute pass of a scene, those of the screen (`run/1` has none) | `vec2` |
  | `:time`, a place with the time in microseconds | `address(u32)`, read with `p.time[0]`. It starts again at 0 after 71 minutes |
  | `:live`, the place of the values of `live:` | `address(Live)` |
  | `1.0`, `1` | `f32`, `u32` or `i32` |
  | `{0.5, 1.0}`, and tuples of 3 or 4 numbers | `vec2`, `vec3`, `vec4` |
  | a binary | its bytes as they are |

  `push:` also takes a list of the values in the order of the fields: `push: [boxes, :size]`. It is for shaders of other compilers. A whole number in a list is never a float: for an `f32`, write `1.0` and not `1`.

  ## Data that changes while a scene shows

  There are three ways, and none of them stops the scene.

  1. `write/3` changes a part of a buffer or of an image. This makes the second box green, because its color begins at the byte 48:

          :ok = Vole.Card.write(boxes, floats.([0, 1, 0, 1]), 48)

     When `write/3` returns, the card has the bytes, and the next frame and the next `Vole.read/0` show them. While the card copies, a scene or a `:many` that uses the object waits, so one or two frames can come late.
  2. `live/1` changes the values of `live:` for the next frame. It costs almost nothing, so take it for what changes all the time: a camera, the mouse, a speed. There is room for 1 MB.
     The scene gives the first values in `live:`, for example `live: %Paint.Live{color: {0.0, 1.0, 0.0, 1.0}}`. The shader reads them at an address in `push:`, with `defgpustruct Live, color: vec4` and `defgpustruct Push, live: address(Live)`.
     The draw has `push: %Paint.Push{live: :live}`, and the shader takes `p.live.color`. Then `Vole.Card.live(%Paint.Live{color: {1.0, 0.0, 0.0, 1.0}})` gives `:ok`, and the frames that start after it are red. The whole program in "A compute pass" has it too.
  3. A new call of `Vole.scene/2` takes the place of the old list, for other passes or another number of instances. Vole keeps the shaders that it knows, so this is quick.

  ## A shader that changes while a scene shows

  Keep the shaders in a file of your project that Mix compiles, change the file, and call this from any process, for example in `iex -S mix`:

  `Vole.Shader.reload(Boxes)`

  The next frames have the new shader, and the scene does not stop. With a mistake in the file, the answer is `{:error, text}`, and the scene goes on with the old shader.
  When the types in `push(...)` or in a buffer changed, call `Vole.scene/2` with new values.

  ## A compute pass

  A compute pass moves 1000 snowflakes in each frame, and a render pass draws them from the same buffer.

      defmodule Snow do
        use Vole.Shader

        @corners [{-1.0, -1.0}, {-1.0, 1.0}, {1.0, -1.0}, {1.0, -1.0}, {-1.0, 1.0}, {1.0, 1.0}]

        defgpustruct Flake, place: vec2, speed: vec2
        defgpustruct Live, wind: f32
        defgpustruct Move, flakes: address(Flake), live: address(Live), count: u32
        defgpustruct Show, flakes: address(Flake), size: vec2

        defshader :compute, fall(p :: push(Move)), size: 64 do
          i = global_id().x
          if i < p.count do
            flake = p.flakes[i]
            place = flake.place + flake.speed + vec2(p.live.wind, 0.0)
            # What leaves at one side comes in at the other one.
            store(p.flakes[i].place, select(place > 1, place - 2, select(place < -1, place + 2, place)))
          end
        end

        # A white square of 4 x 4 pixels for each flake.
        defshader :vertex, corner(p :: push(Show)) do
          vec4(p.flakes[instance_index()].place + @corners[vertex_index()] * 4 / p.size, 0.0, 1.0)
        end

        defshader :fragment, paint(), do: vec4(1.0)
      end

      n = 1000
      start = fn ->
        for _ <- 1..n, into: <<>> do
          {x, y} = {:rand.uniform() * 2 - 1, :rand.uniform() * 2 - 1}
          <<x::float-little-32, y::float-little-32, 0.0::float-little-32, 0.002::float-little-32>>
        end
      end
      flakes = Vole.Card.buffer(start, name: "flakes")

      :ok = Vole.scene([
        {:compute, Snow.fall(), groups: {div(n + 63, 64), 1, 1}, push: %Snow.Move{flakes: flakes, live: :live, count: n}, writes: [flakes], name: "fall"},
        {:render, [{:draw, Snow.corner(), Snow.paint(), count: 6, instances: n, push: %Snow.Show{flakes: flakes, size: :size}}], name: "draw"}
      ], live: %Snow.Live{wind: 0.0})

      # Later, at any time: wind from the left.
      Vole.Card.live(%Snow.Live{wind: 0.003})

  - `size: 64` in the shader says that one group is 64 runs, and `groups:` says how many groups run. 1000 flakes need 16 groups, and the `if` stops the runs that have no flake.
    For an image, `groups: {:each, image, 8}` gives one group for each 8 x 8 pixels of it, for a shader with `size: {8, 8}`.
  - `writes:` names all that the shader changes. Vole needs it to let the next pass wait. What a pass only reads stands in `push:`, and that is enough.
  - `live:` takes a struct or a list of values, as `push:` does. A buffer, `:time`, `:live` and `:size` do not go there. Each call of `live/1` gives all values again, with the same number of bytes. Only the process of the scene can call it.
  - The source of this buffer is a function, see "What comes back by itself" below.

  ## Images, and more passes

  The first pass draws the triangle into an image. The second one draws this image on the screen, with left and right the other way around.

      defmodule Mirror do
        use Vole.Shader

        defgpustruct Push, image: texture2d, smooth: sampler
        defgpustruct Corner, position: vec4, uv: vec2

        # One triangle that is larger than the picture, so it covers all of it.
        defshader :vertex, corner() do
          uv = vec2(vertex_index() &&& 1, vertex_index() >>> 1) * 2
          %Corner{position: vec4(uv * 2 - 1, 0.0, 1.0), uv: uv}
        end

        defshader :fragment, paint(corner :: Corner, p :: push(Push)) do
          sample(p.image, p.smooth, vec2(1 - corner.uv.x, corner.uv.y))
        end
      end

      first = Vole.Card.image(:screen, name: "first")

      :ok = Vole.scene([
        {:render, [{:draw, Triangle.corner(), Triangle.paint(), count: 3}], to: first},
        {:render, [{:draw, Mirror.corner(), Mirror.paint(), count: 3, push: %Mirror.Push{image: first, smooth: Vole.Card.sampler()}}]}
      ])

  - `:screen` in the place of a size makes an image as large as the window `:main`, also for a scene of another window. When `:main` has a new size, Vole makes the image again, and the scene goes on. `{:screen, 0.5}` is half of it.
  - `Vole.Card.image({:file, "wall.png"}, mipmaps: true)` reads a picture file. `image/2` has the other sources.
  - A sampler says how a shader reads between two pixels and beside the edge, see `sampler/1`.
  - An image that a compute shader writes needs `written: true`.
  - A pass cannot read the image that it draws into. Take a second one.
  - An image can also stand inside a buffer or in `live:`, as its number `image.slot` (32 bits). Vole cannot see it there, so name it in `reads:` of the pass that uses it. An image in `live:` that no pass names raises.

  ## Without a window

  With `window: false` there is no window, and `Vole.read/0` gives the picture of the scene. With `Triangle` from above:

      {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Example)
      {:ok, _} = Vole.open(supervisor: Example, window: false, size: {800, 600})

      :ok = Vole.scene([
        {:render, [{:draw, Triangle.corner(), Triangle.paint(), count: 3}]}
      ])

      {width, _height, pixels} = Vole.read()
      Vole.Png.write("triangle.png", width, pixels)

  Each call of `Vole.read/0` is one frame. A pixel is 4 bytes: red, green, blue and alpha.

  `run/1` plays a list one time and waits for its end. It needs no scene, and it works with a window and without one. Here the card computes 1000 squares:

      defmodule Squares do
        use Vole.Shader

        defgpustruct Push, numbers: address(f32), count: u32

        defshader :compute, all(p :: push(Push)), size: 64 do
          i = global_id().x
          if i < p.count, do: store(p.numbers[i], p.numbers[i] * p.numbers[i])
        end
      end

      numbers = Vole.Card.buffer(for i <- 1..1000, into: <<>>, do: <<i::float-little-32>>)
      :ok = Vole.Card.run([{:compute, Squares.all(), groups: {div(1000 + 63, 64), 1, 1}, push: %Squares.Push{numbers: numbers, count: 1000}, writes: [numbers]}])
      squares = for <<x::float-little-32 <- Vole.Card.read(numbers)>>, do: x

  `run/1` can draw too. It has no screen, so the pass names an image, and `:time` and `:live` do not work:

      small = Vole.Card.image({64, 48}, name: "small")
      :ok = Vole.Card.run([{:render, [{:draw, Triangle.corner(), Triangle.paint(), count: 3}], to: small}])
      {64, 48, pixels} = Vole.Card.read(small)
      Vole.Png.write("small.png", 64, pixels)

  ## All options

  `{:render, draws, options}`:

  | Option | What it is |
  |---|---|
  | `to: :screen` | where the pass draws: `:screen`, an image, or a list of different images of one size. Most cards take 8 at one time. At least one pass of a scene draws to `:screen` |
  | `clear: {0.0, 0.0, 0.0, 1.0}` | the color from before the first draw. `:keep` leaves what is there. In a window with `clear: true` (`Vole.set/2`), `{0.0, 0.0, 0.0, 0.0}` shows what is behind the window |
  | `depth: nil` | `true` lets near things hide far ones. An image of the format `:depth` does the same, and a later pass can read it. With such an image, `to: []` draws no color |
  | `clear_depth: 1.0` | the depth from before the first draw. With `0.0` and draws with `depth: :greater`, 1.0 is near and 0.0 is far. A float is finest near 0, so far things then keep a fine depth |
  | `samples: 1` | `4` makes smooth edges. Each card has 1 and 4, and some have 2 and 8. It does not go with `clear: :keep` |
  | `reads: []` | images and buffers that a shader finds without `push:` |
  | `name: nil` | a text for `times/1`, errors and graphics debuggers |

  `{:draw, vertex, fragment, options}`:

  | Option | What it is |
  |---|---|
  | `count:` | the number of corners, 3 for each triangle. It must be there |
  | `first: 0` | the first index, or without `indices:` the first `vertex_index()`. So many draws can share one buffer |
  | `instances: 1` | how many times the corners are drawn |
  | `indices: nil` | a buffer of whole numbers of 32 bits. `vertex_index()` takes the numbers from it, and `count:` says how many |
  | `counts: nil` | `{buffer, n}` in place of `count:`, `first:` and `instances:`: the draw plays the command `n` of the buffer, so a compute shader can write it. A command has 5 whole numbers of 32 bits: the count of indices, the instances, the first index, a number to add to each index, and 0. It needs `indices:`. A wrong number from your shader can end the program |
  | `push: []` | the values for both shaders |
  | `blend: :none` | `:alpha` mixes with the color below, `:add` adds to it, and `:screen` adds light but never gets over 1. The color must have its alpha in it: red at one half is `{0.5, 0.0, 0.0, 0.5}` |
  | `cull: :none` | `:back` leaves out the triangles whose corners go clockwise on the screen |
  | `depth: :less` | which depth wins, when the pass has `depth:`. 0.0 is near and 1.0 is far. Also `:less_equal`, `:equal`, `:greater`, `:always`, or `{:less, :read}`, which leaves the depth as it was |

  In a pass with `to: []`, `fragment` can be nil.

  `{:compute, shader, options}` has `groups: {x, y, z}` or `{:each, image, pixels}`, `writes:`, `push:`, `reads:` and `name:`. The first two must be there.

  A wrong option raises in the process that made the call, and the old scene stays.

  ## Who has an object, and when it goes

  - A buffer or an image belongs to the process that made it, or to the one in `owner:`. It goes when this process ends, as an ETS table does, or with `free/1`.
  - `free/1` is safe at any time. When a scene still uses the object, it goes after the scene.
  - `buffer/2`, `image/2`, `write/3`, `read/1` and `run/1` return when the card is done. Only the caller waits, and the frames go on. So load large things in a task, and give them to your own process:
    `me = self()` and then `Task.async(fn -> Vole.Card.image({:file, "wall.png"}, owner: me) end)`.
  - When `Vole` closes, all objects are gone, and a call that still waits exits.

  ## What comes back by itself

  A card can lose a program, for example while a new driver installs. Vole then starts again on the new card:

  - All buffers and images are back, and each handle and each `slot` stays good. Vole fills them from their source: the bytes, the file or the function that you gave. An object made from a size is full of zeros.
  - The scene is back. It is empty until all objects are there. A picture of `Vole.show/2` is back at once, and each of its images comes when its source is ready.
  - What `write/3`, `run/1` or a compute pass changed is not back. The owner of these objects gets `{:vole, {:reset, objects}}` with a list of them, and writes its changes again. When a source fails, its object is empty and in this list too.
  - A call of `run/1`, `read/1`, `write/3` or `Vole.scene/2` that was on the way can answer `{:error, :new_card}`. Call it again.

  ## Rules

  - A function that is a source must not call `Vole.Card`. After a lost card, such a call waits 90 seconds for Vole, and Vole waits for the function. Only `address/1` works there.
  - The bytes of `buffer(bytes)` and `image({width, height, bytes})` stay in the memory of the BEAM too, for the next card. With a file or a function as the source, only the card has them. So take one of these for large data.
  - A graphics debugger, such as RenderDoc, shows the names of passes and images and the shaders of a pipeline when `Vole.open/1` has `layer: true`. A buffer has no name there, because Vole puts many into one buffer of Vulkan.
  - `name:` is a text, and not an atom. `owner:` is a process, and not its name.
  - An image of the size of `:screen` gets a new size with the window `:main`, and it is empty then. While that window is minimized, the image stays as it was. When the card has no room for it, it keeps the old size, and the log says so.
    A pass of another window than `:main` does not draw into such an image together with `:screen`, because the two sizes are not the same.
  - An image in `live:` must stand in `reads:`, in `push:` or in another option of a pass of the scene.
  - A shader that reads behind the end of a buffer can end the whole BEAM. Vole does not see the numbers that a shader uses, so give the shader the count.
  - For `depth: true` and `samples:`, `run/1` makes images of its own and keeps them only for a next call with the same size and format. A program that takes turns between two sizes makes them again each time.
    With its own image as `depth:` and no `samples:`, nothing is made.
  """
  alias Vole.Card.{Buffer, Desk, Image, Passes, Sampler}
  alias Vole.Vk.Door

  defmodule Buffer do
    @moduledoc "A buffer on the card, see `Vole.Card.buffer/2`."
    defstruct [:id, :name]
  end
  defmodule Image do
    @moduledoc "An image on the card, see `Vole.Card.image/2`. `slot` is its number for shaders, and it stays the same on a new card."
    defstruct [:id, :slot, :format, :name]
  end
  defmodule Sampler do
    @moduledoc "How a shader reads an image, see `Vole.Card.sampler/1`."
    defstruct [:slot]
  end

  @doc """
  Makes a buffer. The source is bytes, a size in bytes (then it is full of zeros), `{:file, path}` for the bytes of a file, or a function that gives bytes. It returns when the bytes are on the card.

  Options: `name:` a text for errors, and `owner:` the process that the buffer goes with (the caller).
  """
  def buffer(source, opts \\ []) do
    o = Vole.Options.check!(opts, [:name, :owner])
    Passes.name!(o[:name])
    owner!(o[:owner])
    size? = is_integer(source) and source > 0
    bytes = if size?, do: nil, else: load(source, nil)
    bytes == "" && Passes.bad("the source of this buffer has no bytes, and the card has no empty buffer. For an empty list, make a buffer with room for one, for example Vole.Card.buffer(16)")
    size? or is_binary(bytes) || Passes.bad("a buffer needs bytes, a size over 0, {:file, path} or a function that gives bytes, and not #{inspect(source, limit: 5)}")
    ask({:make, %{kind: :buffer, name: o[:name], owner: o[:owner], source: if(size?, do: nil, else: source), size: if(size?, do: source, else: byte_size(bytes)), format: nil}, bytes})
  end

  @image [format: :rgba8, mipmaps: false, written: false, multiply: true, profile: nil, name: nil, owner: nil]
  @doc """
  Makes an image. It returns when the pixels are on the card. The source is one of these:

  - `{width, height, bytes}`, row after row from the top left, `{:file, path}` for a PNG, a JPEG, a WebP or a KTX2 file, or a function that gives `{width, height, bytes}`
    A PNG file can be of any kind. A JPEG file can be baseline or progressive, gray, YCbCr or RGB. CMYK, 12 bits, lossless, arithmetic coding and samplings such as 3 to 2 raise.
    A WebP file can be lossy or lossless, with or without alpha. Of an animation the first picture is taken.
    The turn that a camera wrote into the Exif data of a file is done.
    The first bytes of the file say what it is, not its name. A file has at most 100 million pixels, and a broken one raises an `ArgumentError` with its path. The process that calls reads the file, see `Vole.Png.read/2`, `Vole.Jpeg.read/2` and `Vole.Webp.read/2`
    A few bytes can hold a picture of 100 million pixels, which takes over 1 GB and up to some minutes. So read a file of a stranger in a process of its own, and end that process when it takes too long
    A KTX2 file has one 2D image in the formats BC1 to BC7 or in UASTC or ETC1S of Basis Universal, also packed with Zstandard (Erlang/OTP 28) or ZLIB, and with its smaller copies, which are always used. The first row of the file is the top. It stays packed on the card, so it takes a quarter to an eighth of the memory.
    UASTC and ETC1S become BC7, or `:rgba8` on a card without BC, and `:bc7_srgb` or `:srgba8` when the file says sRGB
    The file sets the format, so `format:` raises. BC pixels cannot change: no pass draws into them, `mipmaps: true` raises when the file has no smaller copies, and `multiply:` and `profile:` do nothing.
    When a KTX2 file has clear pixels, multiply the alpha into the color before you pack it, or do it in your shader
    A file in a format with `_srgb` gives linear light to a shader, as `:srgba8` does. That is right for 3D, and too dark for an `{:image, ...}` of a scene: pack the file without sRGB for that
  - `{width, height}`, `:screen` for the size of the window `:main`, or `{:screen, 0.5}` for a part of it. Then the image is full of zeros

  Options:

  - `format:` what a pixel is: `:rgba8` (when nothing is given), `:srgba8`, `:bgra8`, `:r8`, `:rg8` with 8 bits for each number, `:r16f`, `:rg16f`, `:rgba16f`, `:r32f`, `:rgba32f` with floats,
    or `:depth` with one float for `depth:` of a pass
  - `mipmaps: true` for smaller copies, so an image that is drawn small does not flicker. After a pass drew the image, `{:mipmaps, image}` makes them again
  - `written: true` when a compute shader writes the image. It does not go with `:depth`, `:srgba8` and `:bgra8`
  - `multiply: false` for a file that is data and no picture. A PNG file has the alpha beside the color. Pictures, `blend: :alpha` and smooth filters need the alpha in the color, so Vole multiplies it in when it reads the file.
    With `false` the pixels stay as they are in the file, when `profile:` is not `true`. Give it for a normal map, heights or other data also when the file has no alpha, because a color profile changes these numbers too.
    Bytes from the program always stay as they are
  - `profile: false` leaves the numbers of a file as they are, also when the file has a color profile. When nothing is given it is what `multiply:` is.
    With `true` the colors of a file with a profile, such as Display P3 or Adobe RGB, become those of sRGB, and a color outside of sRGB gets the nearest numbers there.
    Vole reads a profile that has a matrix and curves, or one curve for gray in a PNG or JPEG file. One that it cannot use writes one line into the log, and the numbers stay. They also stay when the profile moves no color by more than 2 of 255
  - `name:` and `owner:` as in `buffer/2`
  """
  def image(source, opts \\ []) do
    o = Map.new(Vole.Options.check!(opts, @image))
    Passes.name!(o.name)
    owner!(o.owner)
    for k <- [:multiply, :written, :mipmaps], do: is_boolean(o[k]) || Passes.bad("#{k}: is true or false, and not #{inspect(o[k], limit: 5)}")
    o = Map.update!(o, :profile, &if(&1 == nil, do: o.multiply, else: &1))
    is_boolean(o.profile) || Passes.bad("profile: is true or false, and not #{inspect(o.profile, limit: 5)}")
    is_map_key(Desk.formats(), o.format) || Passes.bad("format: is one of #{inspect(Map.keys(Desk.formats()))}, and not #{inspect(o.format)}")
    written!(o)
    o.mipmaps and o.format == :depth && Passes.bad("an image of the format :depth has no mipmaps")
    {o, ask, bytes} = case source do
      :screen -> {o, {:screen, 1}, nil}
      {:screen, part} when is_number(part) and part > 0 -> {o, source, nil}
      {w, h} when is_integer(w) and is_integer(h) and w > 0 and h > 0 -> {o, source, nil}
      _ -> case load(source, o.format, o.multiply, o.profile) do
        {w, h, bytes} when is_integer(w) and is_integer(h) and w > 0 and h > 0 and is_binary(bytes) -> {o, {w, h}, bytes}
        %Vole.Ktx2{levels: levels} = file ->
          opts[:format] && Passes.bad("a KTX2 file sets the format of its image, here #{inspect(file.format)}, so leave out format:")
          written!(%{o | format: file.format})
          o.mipmaps and levels == 1 and Desk.blocks?(file.format) && Passes.bad("the KTX2 file of this image has one level, and the card cannot make the others in the format #{inspect(file.format)}. Leave out mipmaps:, or write the file with all levels")
          {Map.merge(o, %{format: file.format, mipmaps: o.mipmaps or levels > 1, stored: levels}), file.size, file.bytes}
        other -> Passes.bad("an image needs {width, height, bytes}, {width, height}, :screen, {:screen, part}, {:file, path} or a function that gives {width, height, bytes}, and not #{inspect(other, limit: 5)}")
      end
    end
    ask({:make, Map.merge(o, %{kind: :image, ask: ask, source: bytes && source}), bytes})
  end
  defp written!(%{written: true, format: f}) when f in [:depth, :srgba8, :bgra8], do: Passes.bad("a shader cannot write an image of the format #{inspect(f)}. Take another format, or draw into it")
  defp written!(%{written: w, format: f}), do: w and Desk.blocks?(f) && Passes.bad("a shader cannot write an image of the format #{inspect(f)}. Only its file has the pixels")

  @doc """
  How a shader reads an image. The same options give the same sampler, and it is never freed.

  - `filter: :linear` mixes the pixels beside the place, and `:nearest` takes the nearest one
  - `wrap: :clamp` goes on with the pixels of the edge, `:repeat` starts the image again, and `:mirror` too, with each second one turned around. `wrap: {:repeat, :clamp}` is one for x and one for y
  - `anisotropy: 1` up to 16 reads more pixels where a surface is seen at a flat angle, so it stays sharp there. It needs an image with mipmaps. A card that cannot do it leaves it out
  - `compare: :less` or `:less_equal` is for shadows: the shader compares with the depth in the image
  """
  def sampler(opts \\ []) do
    # All options in one order, because they are the key of the sampler.
    given = Vole.Options.check!(opts, filter: :linear, wrap: :clamp, compare: nil, anisotropy: 1)
    opts = for {k, all} <- [filter: [:linear, :nearest], wrap: [:clamp, :repeat, :mirror], compare: [nil, :less, :less_equal]] do
      v = case given[k] do {same, same} when k == :wrap -> same; v -> v end
      v in all or (k == :wrap and match?({_, _}, v) and elem(v, 0) in all and elem(v, 1) in all) || Passes.bad("#{k}: of a sampler is one of #{inspect(all)}#{if(k == :wrap, do: ", or two of them as {x, y}")}, and not #{inspect(v, limit: 5)}")
      {k, v}
    end
    most = given[:anisotropy]
    is_integer(most) and most in 1..16 || Passes.bad("anisotropy: of a sampler is a whole number from 1 to 16, and not #{inspect(most, limit: 5)}")
    opts = if(most == 1, do: opts, else: opts ++ [anisotropy: most])
    :ets.whereis(Vole) != :undefined || Vole.gone!()
    case :ets.lookup(Vole, {:sampler, opts}) do
      [{_, slot}] -> %Sampler{slot: slot}
      [] -> with slot when is_integer(slot) <- ask({:sampler, opts}), do: %Sampler{slot: slot}
    end
  end

  @doc "Puts bytes into a buffer from the byte `at` on (0), or into an image at `{x, y, width, height}` (the whole one). It returns when the card has them."
  def write(object, bytes, at \\ nil) when is_binary(bytes) do
    o = Desk.object(object)
    # `Vole` gets the rectangle of now, because a `:screen` image can have a new size on the way.
    at = case o do
      %{kind: :buffer} -> at = at || 0; is_integer(at) and at >= 0 and bytes != "" and at + byte_size(bytes) <= o.size || Passes.bad("#{Passes.name(object)} has #{o.size} bytes, so #{byte_size(bytes)} bytes at #{inspect(at)} do not fit"); at
      %{size: {w, h}} ->
        at = at || {0, 0, w, h}
        match?({_, _, _, _}, at) and Enum.all?(Tuple.to_list(at), &is_integer/1) || Passes.bad("the place in #{Passes.name(object)} is {x, y, width, height} in whole pixels, and not #{inspect(at, limit: 5)}")
        {x, y, pw, ph} = at
        x >= 0 and y >= 0 and pw > 0 and ph > 0 and x + pw <= w and y + ph <= h || Passes.bad("#{Passes.name(object)} has #{w} x #{h} pixels, so #{inspect(at)} does not fit")
        Desk.blocks?(o.format) && Passes.bad("#{Passes.name(object)} has the format #{inspect(o.format)}, and only its file has the pixels. Make a new image")
        need = Desk.bytes(o.format, pw, ph)
        byte_size(bytes) == need || Passes.bad("#{pw} x #{ph} pixels of #{inspect(o.format)} are #{need} bytes, and not #{byte_size(bytes)}")
        at
    end
    ask({:write, object, bytes, at})
  end

  @doc "The bytes of a buffer, or `{w, h, bytes}` of an image."
  def read(object), do: (Desk.object(object); ask({:read, object}))
  @doc "Plays a list of passes one time, and waits until the card is done."
  def run(passes), do: ask({:run, Passes.check!(passes, :run, &Desk.object/1)})
  @doc "Gives the object back. The memory goes when no frame uses it."
  def free(object), do: (Desk.object(object); ask({:free, object}))
  @doc "A map with the bytes in `used` and `reserved`, and the numbers of `blocks` of memory, `buffers`, `images` (also one for each emoji of a size that a text has in color), `pipelines` (shaders that are ready to draw) and `waiting` jobs."
  def stats, do: ask(:stats)
  @doc """
  `[{name, microseconds}]` of each pass in the last frame of the scene of a window, as the card measured it. `window:` is `:main` when you do not say it. A pass with no `name:` has its kind there, for example `:render`.
  It is `[]` until the card has done a frame of a new scene, or of the window after it got a new size or after `Vole.read/0`.
  With `window: false` it is always `[]`. `Vole.log/1` has the time of the whole picture, with and without a window.
  """
  def times(opts \\ []), do: ask({:times, Vole.Options.check!(opts, window: :main)[:window]})

  @doc "New values for the frames that follow, in the form of `live:` of `Vole.scene/2`. Only the owner of the scene writes them. `window:` is the one of the scene."
  def live(values, opts \\ []) do
    me = self()
    name = Vole.Options.check!(opts, window: :main)[:window]
    # The table lives longer than `Vole` after an end.
    :ets.whereis(Vole) != :undefined || Vole.gone!()
    case :ets.lookup(Vole, {:scene, name}) do
      [{_, %{pid: ^me, input: {_, _, size} = input, uses: uses}}] ->
        bytes = Passes.live(values, &Desk.object/1, Map.keys(uses))
        byte_size(bytes) == size - 56 || Passes.bad("live: of this scene has #{size - 56} bytes, and these are #{byte_size(bytes)}")
        put_live(input, bytes)
      _ -> Process.whereis(Vole) || Vole.gone!(); Passes.bad("this process has no scene with live:")
    end
  end
  @doc false
  # The bytes have the size of `input`. When its scene is over, nobody reads them.
  def put_live({keep, at, size}, bytes) when byte_size(bytes) == size - 56 do
    # An odd write number says that the values are in work, see `Vole.Vk.Door.mouse_lock/3`.
    <<n::little-64>> = Door.peek(at, 8)
    Door.poke(at, <<n + 1::little-64>>)
    Door.poke(at + 56, bytes)
    :ok = Door.poke(at, <<n + 2::little-64>>)
    # The memory lives as long as someone has `keep`, and `Vole` can end this scene while the bytes go in.
    if is_reference(keep), do: :ok
  end
  @doc false
  # The `input` of the scene that this process has in the window, or nil. The table would copy all draws of the scene, and this pattern leaves them there.
  def input(name) do
    if :ets.whereis(Vole) != :undefined do
      case :ets.select(Vole, [{{{:scene, name}, %{pid: self(), input: :"$1"}}, [], [:"$1"]}]) do [input] -> input; _ -> nil end
    end
  end

  # A name can go to another process, and no message about its end would find its objects.
  defp owner!(pid), do: pid == nil or is_pid(pid) || Passes.bad("owner: is a process, and not #{inspect(pid)}. `Process.whereis/1` gives the process of a name")
  defp ask(message), do: Vole.ask({:card_ask, message})

  @doc "The address of a buffer now, for data that holds addresses. Another card gives another one, so write it in the function that is the source of that data."
  def address(%Buffer{} = b), do: Desk.object(b).address

  @doc false
  # What a source gives: bytes for a buffer (`format` is nil), and `{width, height, bytes}` for an image.
  # `blocks` says if Basis becomes BC7. An image that is there keeps the format that it has, also on a new card.
  def load(source, format, multiply \\ nil, profile \\ nil, blocks \\ nil)
  def load(fun, format, multiply, profile, blocks) when is_function(fun, 0), do: load(fun.(), format, multiply, profile, blocks)
  def load({:file, path}, _, _, _, _) when not is_binary(path), do: Passes.bad("{:file, path} has the path as text, and not #{inspect(path, limit: 5)}")
  def load({:file, path}, nil, _, _, _), do: File.read!(path)
  def load({:file, path}, format, multiply, profile, blocks) do
    file = File.read!(path)
    if Vole.Ktx2.ktx2?(file), do: Vole.Ktx2.read(path, file, if(blocks == nil, do: Desk.blocks?(), else: blocks)), else: picture(path, file, format, multiply, profile)
  end
  def load({w, h, bytes}, format, _, _, _) when is_integer(w) and is_integer(h) and w > 0 and h > 0 and is_binary(bytes) and format != nil do
    need = Desk.bytes(format, w, h)
    byte_size(bytes) == need || Passes.bad("#{w} x #{h} pixels of #{inspect(format)} are #{need} bytes, and not #{byte_size(bytes)}")
    {w, h, bytes}
  end
  def load(source, _, _, _, _), do: source
  defp picture(path, file, format, multiply, profile) when format in [:rgba8, :srgba8] do
    {w, h, pixels} = case file do
      <<255, 0xD8, _::binary>> -> Vole.Jpeg.read(path, file, profile: profile)
      <<137, "PNG", _::binary>> -> Vole.Png.read(path, file, profile: profile)
      <<"RIFF", _::32, "WEBP", _::binary>> -> Vole.Webp.read(path, file, profile: profile)
      _ -> Passes.bad("#{path} is no PNG, JPEG, WebP or KTX2 file")
    end
    {w, h, if(multiply, do: Vole.Png.multiply(pixels, format == :srgba8), else: pixels)}
  end
  defp picture(_, _, format, _, _), do: Passes.bad("a picture file goes into an image of the format :rgba8 or :srgba8, and not #{inspect(format)}")
end
