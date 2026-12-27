defmodule Vole.Clipboard.Windows do
  @moduledoc false
  # The clipboard and the drops of Windows. `Vole.Vk.Door.clipboard_read/3` and the messages 0x800E and 0x800F have the native half.
  # All bytes come from another program. So each number in them is checked here before it is used, and nothing is read by an address.
  import Bitwise
  alias Vole.{Clipboard, Png}
  alias Vole.Vk.Door

  # CF_UNICODETEXT, CF_DIB, CF_HDROP and CF_DIBV5.
  @text 13
  @dib 8
  @files 15
  @dib5 17
  @table [text: [@text], image: ["PNG", @dib5, @dib], files: [@files]]

  # `window` is `:main`, for the clipboard. `windows` has all of them.
  def new, do: %{window: nil, windows: [], drag: nil}
  def window(hwnd), do: %{new() | window: hwnd, windows: [hwnd]}
  def open(s, hwnd), do: %{s | windows: Enum.uniq([hwnd | s.windows])}
  def closed(s, hwnd), do: %{s | windows: List.delete(s.windows, hwnd), drag: if(not match?(%{window: ^hwnd}, s.drag), do: s.drag)}

  # How long a caller waits for another program. Windows ends that wait after 30 s, and until then the clipboard is busy.
  def patience, do: 5_000

  def encode(:text, text), do: [{@text, text |> String.replace("\r\n", "\n") |> String.replace("\n", "\r\n") |> Kernel.<>(<<0>>) |> :unicode.characters_to_binary(:utf8, {:utf16, :little})}]
  def encode(:image, {w, h, pixels}), do: [{"PNG", Png.pack(w, pixels)}, {@dib5, dib(w, h, pixels)}]
  def encode({:type, name}, bytes), do: [{name, bytes}]

  def kinds(%{window: nil}), do: []
  def kinds(_), do: Door.clipboard_formats() |> names() |> Enum.map(&elem(&1, 0)) |> Clipboard.kinds(@table)
  # Windows takes "png" and "PNG" as one name.
  defp names(all), do: for({id, name} <- all, byte_size(name) <= 256, do: {cond do name == "" -> id; String.upcase(name) == "PNG" -> "PNG"; true -> name end, id})

  def copy(%{window: nil} = s, _), do: {{:error, :no_clipboard}, s}
  def copy(s, all), do: {{:work, fn -> with(why when why != :ok <- Door.clipboard_write(s.window, all), do: {:error, why}) end}, s}

  def paste(%{window: nil} = s, _, _), do: {{:error, :no_clipboard}, s}
  def paste(s, kind, limit) do
    {{:work, fn ->
      case Door.clipboard_read(s.window, Clipboard.formats(kind, @table), room(kind, limit)) do
        {format, bytes} -> decode(kind, format, bytes, limit)
        why -> {:error, why}
      end
    end}, s}
  end
  # The bytes that Windows can have for a text of this size. A line end has two characters there, so a text of only line ends counts as twice as large.
  defp room(:text, limit), do: limit * 2 + 2
  defp room(_, limit), do: limit

  def accept(%{drag: %{kind: old} = drag} = s, kind) when old != kind do
    name = kind && Clipboard.pick(Map.keys(drag.names), kind, @table)
    id = if name, do: drag.names[name], else: 0
    Door.window_post(drag.window, 0x800F, id, if(kind, do: room(kind, Clipboard.limit(kind)), else: 0))
    %{s | drag: %{drag | kind: kind, name: name, id: id}}
  end
  def accept(s, _), do: s

  def dropped(s, _, _), do: s

  # 0 it left, 1 it came, with the formats, 2 it moved, 3 it fell, with the bytes of the format that `accept/2` chose.
  def event(s, {:window, window, 0x800E, 1, l, all}) when is_list(all) do
    names = names(all)
    if window in s.windows, do: over(%{s | drag: %{window: window, names: Map.new(names), kinds: names |> Enum.map(&elem(&1, 0)) |> Clipboard.kinds(@table), kind: nil, name: nil, id: 0}}, l), else: {[], s}
  end
  def event(%{drag: %{window: window}} = s, {:window, window, 0x800E, 2, l, _}), do: over(s, l)
  def event(%{drag: %{window: window, kind: kind, name: name, id: id}} = s, {:window, window, 0x800E, 3, l, {id, bytes}}) when id != 0 and is_binary(bytes) do
    {[{:drop, window, kind, place(l), nil, fn -> decode(kind, name, bytes, Clipboard.limit(kind)) end}], %{s | drag: nil}}
  end
  def event(%{drag: %{window: window}} = s, {:window, window, 0x800E, what, _, _}) when what in [0, 3], do: {[{:say, window, {:drop, :leave}}], %{s | drag: nil}}
  def event(s, _), do: {[], s}

  defp over(s, l) do
    {x, y} = place(l)
    {[{:say, s.drag.window, {:drop, :over, x, y, s.drag.kinds}}], s}
  end
  defp place(l) do
    <<y::signed-16, x::signed-16>> = <<l::32>>
    {x, y}
  end

  @doc "The bytes of another program as the value for this one."
  def decode(:text, _, bytes, limit) do
    with text when is_binary(text) <- utf8(until_zero(bytes)), {:ok, text} <- Clipboard.text(text) do
      if byte_size(text) > limit, do: {:error, :too_large}, else: {:ok, text}
    else
      _ -> {:error, :bad_data}
    end
  end
  def decode(:image, "PNG", bytes, _), do: Clipboard.png(bytes)
  # The PNG file can be larger than the DIB.
  def decode(:image, _, bytes, limit), do: with({:ok, png} when byte_size(png) > limit <- from_dib(bytes), do: {:error, :too_large})
  # The struct DROPFILES: where the names start, a place, and if they are UTF-16. Then one name after the other, each with a zero, and one more zero.
  def decode(:files, _, <<from::little-32, _::binary-12, wide::little-32, _::binary>> = bytes, _) when wide != 0 and from <= byte_size(bytes) do
    files = for file <- paths(binary_part(bytes, from, byte_size(bytes) - from)), is_binary(file), file =~ ~r/^[A-Za-z]:[\\\/]/, do: file
    if files == [], do: {:error, :bad_data}, else: {:ok, files}
  end
  def decode({:type, _}, _, bytes, _), do: {:ok, bytes}
  def decode(_, _, _, _), do: {:error, :bad_data}

  # A half of a surrogate pair gives no text.
  defp utf8(bytes), do: :unicode.characters_to_binary(bytes, {:utf16, :little})
  # The bytes before the first zero, or all of them.
  defp until_zero(bytes), do: binary_part(bytes, 0, zero(bytes, 0))
  defp zero(<<0::16, _::binary>>, at), do: at
  defp zero(<<_::16, rest::binary>>, at), do: zero(rest, at + 2)
  # An odd byte at the end stays, and then this is no text.
  defp zero(<<_>>, at), do: at + 1
  defp zero("", at), do: at
  defp paths(bytes) do
    case until_zero(bytes) do
      "" -> []
      name -> [utf8(name) | paths(binary_part(bytes, min(byte_size(name) + 2, byte_size(bytes)), max(byte_size(bytes) - byte_size(name) - 2, 0)))]
    end
  end

  # BITMAPV5HEADER with the color masks of BGRA, sRGB and LCS_GM_IMAGES. The lowest row comes first, because some programs take no other order.
  defp dib(w, h, pixels) do
    rows = for <<row::binary-size(^w * 4) <- pixels>>, reduce: [], do: (all -> [for(<<r, g, b, a <- row>>, into: <<>>, do: <<b, g, r, a>>) | all])
    IO.iodata_to_binary([<<124::little-32, w::little-32, h::little-32, 1::little-16, 32::little-16, 3::little-32, w * h * 4::little-32, 0::128, 0xFF0000::little-32, 0xFF00::little-32, 0xFF::little-32, 0xFF000000::little-32,
      0x73524742::little-32, 0::384, 4::little-32, 0::96>> | rows])
  end

  @doc "A picture with no file header (CF_DIB and CF_DIBV5) as a PNG file."
  # shortcut: only 24 and 32 bits for each pixel, with whole bytes for the colors. Older forms need a palette or RLE: add them when a program still sends them.
  def from_dib(<<size::little-32, w::little-signed-32, h::little-signed-32, _::16, bits::little-16, form::little-32, _::binary-12, colors::little-32, _::32, more::binary>> = bytes)
      when size in [40, 52, 56, 108, 124] and w in 1..16384 and h != 0 and abs(h) <= 16384 and w * abs(h) <= 64_000_000 and bits in [24, 32] and form in [0, 3] and colors <= 256 do
    # The masks belong to a longer header, or stand behind a short one.
    masks = case more do
      <<r::little-32, g::little-32, b::little-32, _::binary>> when form == 3 -> [r, g, b]
      _ -> [0xFF0000, 0xFF00, 0xFF]
    end
    alpha = case more do <<_::binary-12, a::little-32, _::binary>> when size >= 56 and bits == 32 -> a; _ -> 0 end
    places = for mask <- masks, do: Enum.find_index([0xFF, 0xFF00, 0xFF0000, 0xFF000000], &(&1 == mask))
    line = div(w * bits + 31, 32) * 4
    # Some programs put the masks of a longer header behind it one more time, and Windows can do it when it makes a CF_DIBV5. Only then are the same 12 bytes there, and room for them.
    twice = size > 40 and form == 3 and byte_size(bytes) >= size + 12 + colors * 4 + line * abs(h) and binary_part(bytes, 40, 12) == binary_part(bytes, size, 12)
    from = size + if((size == 40 and form == 3) or twice, do: 12, else: 0) + colors * 4
    if nil in places or 3 in places or byte_size(bytes) < from + line * abs(h) or (form == 3 and bits == 24) do
      {:error, :bad_data}
    else
      rows = for y <- 0..(abs(h) - 1), do: binary_part(bytes, from + line * if(h > 0, do: h - 1 - y, else: y), w * div(bits, 8))
      rows = if bits == 24, do: for(row <- rows, do: for(<<bgr::binary-3 <- row>>, into: <<>>, do: <<bgr::binary, 255>>)), else: rows
      # Many programs leave the alpha of each pixel at 0. Then it says nothing.
      clear = alpha != 0xFF000000 or not Enum.any?(rows, &alpha?/1)
      [r, g, b] = places
      # One binary for each row. In one piece, each pixel keeps a term until the end, and a picture of 4K takes over 1 GB.
      rows = for row <- rows do
        for <<pixel::little-32 <- row>>, into: <<>>, do: <<pixel >>> (r * 8), pixel >>> (g * 8), pixel >>> (b * 8), if(clear and bits == 32, do: 255, else: pixel >>> 24)>>
      end
      {:ok, Png.pack(w, IO.iodata_to_binary(rows))}
    end
  end
  def from_dib(_), do: {:error, :bad_data}
  defp alpha?(<<_::24, a, rest::binary>>), do: a != 0 or alpha?(rest)
  defp alpha?(""), do: false
end
