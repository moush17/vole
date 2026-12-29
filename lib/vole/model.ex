defmodule Vole.Model do
  @moduledoc """
  A 3D model from a glTF 2.0 file, `.glb` or `.gltf`, on the card. `new/2` makes one from the numbers of your program, with no file.

      helmet = Vole.Model.load!("helmet.glb")
      {{left, down, back}, {right, up, front}} = helmet.box

  One buffer has the corners and the indices of all parts. Your own shaders can draw it with these fields. The order in the buffer can change before version 1.0:

  - `buffer`: a buffer of `Vole.Card`. `box`: the least and the most place, `{{x, y, z}, {x, y, z}}`, in meters with y up. It can be a bit too large when a node is turned
  - `parts`: a list of maps, one for each piece with one material at one place. `first` and `count` are its indices, for `indices: model.buffer` of a draw. They start at 0 for the corners of each part
  - `places`, `normals`, `colors`, `uv0`, `uv1` and `tangents` of a part: the first word (4 bytes) of its corners in the buffer. All but `places` can be nil.
    A place and a normal are 3 words. A color is 2 words, four numbers of 16 bits where 65535 is 1.0. A place in a texture is 2 words, and only what a texture of the part reads is there. A tangent is 4 words
  - `matrix` of a part: `{a, b, c, x, d, e, f, y, g, h, i, z}`, three rows that move a place into the model. `mirrored`: true when it turns left into right, and then the front has its corners clockwise
  - `box` of a part: as that of the model, with the matrix in it. For a part that moves it holds the part as the file stands at rest, and a clip can leave it
  - `material` of a part: `color` as `{r, g, b, a}` in linear light with the alpha beside it, `metallic`, `roughness`, `emissive` as `{r, g, b}`, `double_sided`, `normal_scale` and `occlusion_strength`.
    `alpha` is `:opaque`, `:mask` (nothing is there where the alpha is under `cutoff`) or `:blend`. With `unlit: true` the color is shown as it is, with no light on it
  - `textures` of a material: a map with those of `:color`, `:metallic_roughness`, `:normal`, `:occlusion` and `:emissive` that the file has.
    Each one is `%{image: image, sampler: sampler, set: 0}` for a shader, and `set` 1 reads with `uv1`. `images` of the model has all images. The alpha of a color is beside it
  - `moves` of a part: nil, or the first word of 30 floats, six for each of these five textures in this order. A place `{u, v}` of a texture with `{a, b, x, c, d, y}` becomes `{a * u + b * v + x, c * u + d * v + y}`

  - `lights`: the lamps and suns of the file, such as `{:lamp, {0.0, 2.4, 0.0}, light: 3.2, color: {:linear, 1.0, 0.8, 0.6, 1.0}}`, as `Vole.World` takes them. Their places are those in the model.
    `light:` is the candela or lux of the file over pi, so the picture is as in other viewers. `lights: true` of a `{:model, _, _}` puts them in the world. A light that is wrong in the file is left out
  - `clips`: a map from the name of each clip to its length in seconds. A clip with no name, or with one that another clip has, has its number in the file as text, from `"0"`
  - `node` of a part: the number of the node that carries it, when a clip can move that node, or nil. `corners`: how many corners it has
  - `skin` of a part: nil, or `%{joints: joints, count: count, first: first, sets: sets}`. Then `matrix` moves nothing, because the joints say where each corner stands
  - `targets` of a part: nil, or `%{first: first, count: count, weights: weights}` for its morph targets
  - `move`: nil when nothing in the model can move, or the first words of the tables for clips, joints and targets. `lib/vole/model.ex` has them word by word

  A texture is a PNG, JPEG, WebP or KTX2 file (UASTC or ETC1S of Basis Universal), in the model or beside it. Its sampler counts, but the filter for near counts for far too.
  These extensions work: `KHR_materials_unlit`, `KHR_materials_emissive_strength`, `KHR_texture_transform`, `KHR_mesh_quantization`, `KHR_texture_basisu`, `KHR_lights_punctual` and `EXT_texture_webp`.
  A file that requires another one gives an error with its name. Vole leaves out points and lines. `play:` of `Vole.World` plays the clips.
  """
  # The movement for the shaders. A word is 32 bits, and a number in capitals is a whole one. All words that lead to others are checked, so a shader that keeps to the counts stays in the buffer.
  #
  # - `move.nodes`, `{first, count}`: 16 words for each node, parents before children. PARENT (0xFFFFFFFF for none), KIND, WEIGHTS, COUNT of weights, then 12 floats.
  #   With the kind 0 they are place (3), turn (4, length 1, `w` last), scale (3) and two of 0. With the kind 1 they are a matrix as `matrix` of a part, and no clip moves that node
  # - `move.weights`, `{first, count}`: the weights at rest of all targets, a float for each. WEIGHTS of a node and `weights` of `targets` count from here
  # - `move.joints`, `{first, count}`: 2 words for each joint of all skins, its NODE and the first WORD of its matrix from the corners to the joint (12 floats, three rows). `skin.joints` counts from here, and `skin.count` is for the skin
  # - `move.clips`, name => `{first, count}`: 8 words for each channel, sorted by the node. NODE, WAY (0 place, 1 turn, 2 scale, 3 weights), KIND (0 linear, 1 step, 2 cubic spline),
  #   KEYS (1 or more), first WORD of the times, first WORD of the values, SIZE of a value (3, 4, 3, or the count of weights), 0
  # - times: a float for each key, rising from 0 or more, at most 1.0e9. The last one can be 0. Values: SIZE floats for each key. A cubic spline has three times SIZE: the tangent before the key, the value, the tangent after it.
  #   Turns have the length 1. Those of a spline have a length over 0, but between two keys it can be 0
  # - `skin.first`: 6 words for each of the `sets` (1 or 2) of a corner, then the next corner. Four JOINTS with 16 bits, the first one low, each under `skin.count`. Then four floats. All weights of a corner add up to 1
  # - `targets.first`: 3 words for each target, the first WORDS of what it adds to the places, normals and tangents of the corners, 3 floats each, or 0xFFFFFFFF
  alias Vole.{Card, Gltf, Ktx2, Mesh, Options}
  alias Vole.Card.Desk
  defstruct [:buffer, :box, :parts, :move, images: [], clips: %{}, lights: []]

  @doc """
  Reads a model, `{:ok, model}` or `{:error, text}`.

  The file can come from a stranger. A `.gltf` can only name files below its own folder.
  `max_bytes:` is the most memory for the bytes of the file and of the model together, with the pixels of its images and one copy of the corners that move (1 GB). To unpack the images it takes up to four times as much for a moment, and many large ones can take minutes. `owner:` is the process that the model goes with (the caller).
  To give it back early, call `free/1`. After a lost card Vole reads the files again, so leave them where they are.
  """
  def load(path, opts \\ []) do
    o = Options.check!(opts, [:owner, max_bytes: 1024 * 1024 * 1024])
    is_binary(path) || raise ArgumentError, "a model is the path of its file as text, and not #{inspect(path, limit: 5)}"
    max = o[:max_bytes]
    is_integer(max) and max > 0 || raise ArgumentError, "max_bytes: is a number of bytes over 0, and not #{inspect(max, limit: 5)}"
    with {:ok, %{bytes: bytes, box: box, parts: parts, images: images} = read} <- Gltf.read(path, max), {:ok, buffer} <- buffer(path, max, bytes, places(read), o[:owner]) do
      case images(images, o[:owner]) do
        {:ok, images} -> {:ok, %__MODULE__{buffer: buffer, box: box, parts: Enum.map(parts, &with_images(&1, images)), images: Map.values(images), clips: read.clips, move: read.move, lights: read.lights}}
        error -> Card.free(buffer); error
      end
    end
  end

  @doc "The same as `load/2`, but it gives the model or raises an `ArgumentError`."
  def load!(path, opts \\ []) do
    case load(path, opts) do
      {:ok, model} -> model
      {:error, text} -> raise ArgumentError, text
    end
  end

  @doc """
  Makes a model from a list of parts, for hills, charts and shapes that no file has. A wrong value raises an `ArgumentError`.

      hill = Vole.Model.new([%{places: [{0, 0, 0}, {1, 0, 0}, {0, 1, 0}], faces: [{0, 1, 2}], color: "5a8f3c", roughness: 0.9}])

  - `places:` has `{x, y, z}` for each corner, and `faces:` has `{a, b, c}`, its corners counted from 0 and against the clock as seen from the front. Large ones are faster as a binary: three little-endian floats of 32 bits for a corner, three whole numbers of 32 bits for a face
  - `normals:` in the form of `places:`. Without them each corner gets the mean of its faces by their size, so a ball is smooth, and a box needs own corners for each side
  - `colors:` one such as `"ff8800"` for each corner, or a binary of four floats in linear light, red, green, blue and alpha. They multiply `color: "ffffff"`. An alpha under 1 in one of them makes the part clear
  - `metallic: 0`, `roughness: 1`, `glow: "000000"`, and `both_sides: false`, where `true` shows the back of the faces too

  `owner:` is as in `load/2`. For a new card after a lost one, Vole keeps the bytes in the memory of the program: 24 for each corner, 8 more with `colors:`, and 12 for each face.
  """
  def new(parts, opts \\ []) do
    o = Options.check!(opts, [:owner])
    {bytes, model} = parts |> Mesh.new() |> Map.pop!(:bytes)
    struct!(__MODULE__, Map.put(model, :buffer, Card.buffer(bytes, owner: o[:owner])))
  end

  @doc """
  Gives a model back, its buffer and its images. The memory goes when no frame uses it.

      :ok = Vole.Model.free(helmet)
  """
  def free(%__MODULE__{} = model), do: Enum.each([model.buffer | model.images], &Card.free/1)
  def free(other), do: raise(ArgumentError, "a model is one of Vole.Model.load/2 or new/2, and not #{inspect(other, limit: 5, printable_limit: 40)}")

  defp buffer(path, max, bytes, places, owner) do
    {:ok, made(bytes, fn -> again(path, max, places) end, &Card.buffer(&1, owner: owner))}
  rescue
    e in RuntimeError -> if(e.message =~ "the card has no room", do: {:error, "the model #{path} is too large: #{e.message}"}, else: reraise(e, __STACKTRACE__))
  end

  # A reader takes up to 17 bytes for a pixel, so at most four of them work.
  # The tasks unpack the images, and this process brings each one to the card when its turn comes. So only as many as there are tasks wait in the memory.
  # After a failure those before it go back, and the end of the stream ends the other tasks.
  defp images(images, owner) do
    images |> Task.async_stream(&{&1, pixels(&1)}, max_concurrency: min(System.schedulers_online(), 4), timeout: :infinity) |> Enum.reduce_while({:ok, %{}}, fn {:ok, {one, pixels}}, {:ok, done} ->
      case with({:ok, pixels} <- pixels, do: image(one, pixels, owner)) do
        {:ok, image} -> {:cont, {:ok, Map.put(done, one.key, image)}}
        error -> for({_, image} <- done, do: Card.free(image)); {:halt, error}
      end
    end)
  end
  defp pixels(one) do
    {:ok, Gltf.pixels(one)}
  rescue
    e -> {:error, Exception.message(e)}
  end
  defp image(one, pixels, owner) do
    # A KTX2 file sets its format, and the card makes no smaller copies of blocks. With one level there are none.
    how = case pixels do
      %Ktx2{format: f, levels: levels} -> [mipmaps: one.mipmaps and (levels > 1 or not Desk.blocks?(f))]
      _ -> [format: one.format, mipmaps: one.mipmaps]
    end
    {:ok, made(pixels, fn -> Gltf.pixels(one) end, &Card.image(&1, [owner: owner] ++ how))}
  rescue
    # The card has no room, or it takes no image of this size.
    e in [ArgumentError, RuntimeError] -> {:error, "#{one.name} does not go onto the card: #{e.message}"}
  end

  # `Vole.Card` calls the source here for the first time, so it finds the bytes that are ready. For a new card another process calls it, and `again` reads the file one more time.
  # The function must not hold the bytes, because Vole keeps it.
  defp made(bytes, again, make) do
    ready = make_ref()
    Process.put(ready, bytes)
    try do
      make.(fn -> Process.delete(ready) || again.() end)
    after
      Process.delete(ready)
    end
  end

  defp with_images(part, images) do
    textures = Map.new(part.material.textures, fn {kind, t} -> {kind, %{image: images[t.key], sampler: Card.sampler(t.sampler), set: t.set}} end)
    %{part | material: %{part.material | textures: textures}}
  end

  # The program has the places of the parts. In other bytes they could lead a shader behind the end.
  defp again(path, max, places) do
    case Gltf.read(path, max, images: false) do
      {:ok, %{bytes: bytes} = read} -> if(places(read) == places, do: bytes, else: raise("the model #{path} has other parts now"))
      {:error, text} -> raise text
    end
  end
  defp places(%{parts: parts, move: move, clips: clips}), do: {move, clips, Enum.map(parts, &Map.take(&1, [:first, :count, :places, :normals, :colors, :uv0, :uv1, :tangents, :moves, :corners, :node, :skin, :targets]))}
end
