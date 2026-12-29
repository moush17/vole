defmodule Vole.Ktx2 do
  @moduledoc false
  # Reads a KTX2 file for `Vole.Card.image/2`: a 2D image in a BC format, or in a plain one that the card part has too, with its levels. The rules are those of the KTX File Format Specification 2.0.
  # The file can come from a stranger, so each number is checked before a byte is used. Its key/value data are not read, and its data format descriptor only when it says which kind of Basis the file has.
  import Bitwise
  alias Vole.Basis.{Etc1s, Uastc}
  alias Vole.Card.Desk
  alias Vole.Vk.Const
  # An older Erlang/OTP does not have it.
  @compile {:no_warn_undefined, :zstd}

  # `levels` is their number. `bytes` is a binary for one level, and a list with one for each level when there are more.
  defstruct [:size, :format, :levels, :bytes]

  # As in a WebP file. A few bytes of Zstandard can say that they are an image of any size.
  @most 100_000_000

  @doc "Do these first bytes say KTX2?"
  def ktx2?(file), do: match?(<<0xAB, "KTX 20", 0xBB, "\r\n", 0x1A, "\n", _::binary>>, file)

  @doc "The width and height in the head of a file, which nobody checked, or nil when the file is too short for them."
  def size(file), do: with(<<_::binary-20, w::little-32, h::little-32, _::binary>> <- file, do: {w, h}, else: (_ -> nil))

  # `blocks` says if the card reads BC. Basis becomes BC7 for it, and plain pixels for another one.
  # `light` is for an image of a model, which is Basis only: true for a color in the curve of sRGB, and false for plain numbers. The material knows that, so the data format descriptor does not count.
  def read(path, file, blocks \\ true, light \\ nil) do
    case file do
      <<_::binary-12, format::little-32, _::32, w::little-32, h::little-32, depth::little-32, layers::little-32, faces::little-32, levels::little-32, scheme::little-32,
        d::little-32, dn::little-32, k::little-32, kn::little-32, s::little-64, sn::little-64, rest::binary>> ->
        kind!(w, h, depth, layers, faces)
        basis = format == 0 or scheme == 1
        # `parts` is 0 for UASTC. ETC1S has 1 slice for each level, or 2 with alpha.
        {to, parts} = if basis, do: basis!(file, d, dn, scheme, blocks, light), else: {format!(format), 0}
        basis or light == nil || wrong("has the format #{inspect(to)}, and a KTX2 file of a model has UASTC or ETC1S of Basis")
        # A block of UASTC has 16 bytes, as one of BC7. One of ETC1S becomes as many.
        format = if basis, do: :bc7, else: to
        # A row of blocks costs memory too, however short it is, and no card takes more.
        max(w, h) <= 32768 || wrong("has #{w} x #{h} pixels, and Vole takes at most 32768 in each direction")
        w * h <= @most || wrong("has #{w} x #{h} pixels, and Vole takes at most 100 million")
        # Few bytes can say 100 million pixels of 16 bytes. This is what a PNG file with the most pixels needs. ETC1S needs more memory than its result, and a few bytes of it can be any image, so whole blocks count for it.
        most = if parts > 0, do: @most, else: 4 * @most
        Desk.bytes(format, w, h) <= most || wrong("has #{w} x #{h} pixels of #{inspect(format)}, which are #{Desk.bytes(format, w, h)} bytes, and Vole takes at most #{div(most, 1_000_000)} million")
        Enum.all?([{d, dn}, {k, kn}, {s, sn}], fn {at, n} -> at + n <= byte_size(file) end) || broken("it ends too early")
        # 0 is one level too. The program that wrote the file then leaves the others to the reader.
        levels = max(levels, 1)
        levels <= length(Integer.digits(max(w, h), 2)) || broken("#{w} x #{h} pixels cannot have #{levels} levels")
        byte_size(rest) >= 24 * levels || broken("it ends too early")
        index = for <<at::little-64, n::little-64, full::little-64 <- binary_part(rest, 0, 24 * levels)>>, do: {at, n, full}
        all = for {{at, n, full}, level} <- Enum.with_index(index) do
          need = Desk.bytes(format, max(w >>> level, 1), max(h >>> level, 1))
          parts > 0 or full == need and (scheme != 0 or n == need) || broken("level #{level} needs #{need} bytes, and the file says #{if(full == need, do: n, else: full)}")
          at + n <= byte_size(file) || broken("it ends too early")
          {size, bytes} = {{max(w >>> level, 1), max(h >>> level, 1)}, binary_part(file, at, n)}
          cond do
            parts > 0 -> {bytes, size}
            not basis -> unpacked(scheme, bytes, need)
            to in [:bc7, :bc7_srgb] -> scheme |> unpacked(bytes, need) |> Uastc.bc7()
            true -> scheme |> unpacked(bytes, need) |> Uastc.pixels(size)
          end
        end
        # The levels of ETC1S share the global data.
        all = if parts > 0, do: Etc1s.read(binary_part(file, s, sn), all, parts == 2, if(to in [:bc7, :bc7_srgb], do: :bc7, else: :pixels)), else: all
        %__MODULE__{size: {w, h}, format: to, levels: levels, bytes: if(levels == 1, do: hd(all), else: all)}
      _ -> broken("it ends too early")
    end
  catch
    {__MODULE__, why} -> raise ArgumentError, "#{path} #{why}"
  end

  def wrong(why), do: throw({__MODULE__, why})
  def broken(why), do: wrong("is a broken KTX2 file: #{why}")

  defp kind!(0, _, _, _, _), do: broken("it is 0 pixels wide")
  defp kind!(_, 0, _, _, _), do: wrong("is a 1D image, and Vole takes 2D images only")
  defp kind!(_, _, depth, _, _) when depth > 0, do: wrong("is a 3D image, and Vole takes 2D images only")
  defp kind!(_, _, _, _, 6), do: wrong("is a cube of six images, and Vole takes one 2D image only")
  defp kind!(_, _, _, layers, _) when layers > 1, do: wrong("is an array of #{layers} images, and Vole takes one 2D image only")
  defp kind!(_, _, _, _, faces), do: faces == 1 || broken("it has #{faces} faces")

  # All kinds of Basis have the format 0, and ETC1S has a scheme of its own too. The numbers are those of the Khronos Data Format Specification: the model of the color, and how the light is stored.
  # ETC1S and the scheme 1 only come together.
  @kinds %{163 => "ETC1S", 166 => "UASTC"}
  defp basis!(file, d, dn, scheme, blocks, light) do
    case file do
      <<_::binary-size(^d), ^dn::little-32, 0::32, _::16, size::little-16, model, _, said, _, sides::binary-4, _::binary>> when size >= 24 and size <= dn - 4 and d + dn <= byte_size(file) ->
        light = case light do nil -> said; true -> 2; false -> 1 end
        case model do
          m when m in [163, 166] and (m == 163) != (scheme == 1) -> broken("its data format descriptor says #{@kinds[m]}, and it is packed in the way #{scheme}")
          m when m in [163, 166] and sides != <<3, 3, 0, 0>> -> broken("its #{@kinds[m]} blocks are not 4 x 4 pixels")
          163 when size not in [40, 56] -> broken("its data format descriptor is wrong")
          m when m in [163, 166] and light in [1, 2] -> {%{{true, 1} => :bc7, {true, 2} => :bc7_srgb, {false, 1} => :rgba8, {false, 2} => :srgba8}[{blocks, light}], if(m == 163, do: div(size - 24, 16), else: 0)}
          m when m in [163, 166] -> wrong("has #{@kinds[m]} with the transfer function #{light}, and Vole takes sRGB and linear")
          167 -> wrong("has the format UASTC HDR of Basis, and Vole reads UASTC with 8 bits and ETC1S only. Write the file with BC6H")
          _ -> wrong("has a format that Vulkan does not know (the color model #{model}). This file needs UASTC, ETC1S or a BC format, such as BC7")
        end
      _ -> broken("its data format descriptor is wrong")
    end
  end
  defp format!(n), do: Enum.find_value(Desk.stored(), fn {name, {vk, _}} -> Const.get(vk) == n && name end) || wrong("has the format #{Const.name(:VkFormat, n)}, and Vole takes BC1 to BC7 and the formats of format: in Vole.Card.image/2")

  defp unpacked(0, data, _), do: data
  defp unpacked(2, data, need) do
    Code.ensure_loaded?(:zstd) || wrong("is packed with Zstandard, which needs Erlang/OTP 28. This is Erlang/OTP #{System.otp_release()}")
    {:ok, z} = :zstd.context(:decompress)
    try do
      pieces(data, need, fn data -> case :zstd.stream(z, data) do {:continue, rest, out} -> {rest, out}; {:continue, out} -> {"", out} end end)
    after
      :zstd.close(z)
    end
  end
  defp unpacked(3, data, need) do
    z = :zlib.open()
    try do
      :zlib.inflateInit(z)
      pieces(data, need, fn data -> case :zlib.safeInflate(z, data) do {kind, out} when kind in [:continue, :finished] -> {"", out}; _ -> broken("its ZLIB data needs a dictionary") end end)
    after
      :zlib.close(z)
    end
  end
  defp unpacked(scheme, _, _), do: wrong("is packed in the way #{scheme}, and Vole reads Zstandard and ZLIB")

  # A few bytes can unpack to gigabytes, so they come in small pieces, and it ends at the first one that is too much.
  defp pieces(data, need, step, all \\ [], size \\ 0) do
    {rest, out} = try do step.(data) rescue e in ErlangError -> broken("its packed data is wrong (#{inspect(e.original)})") end
    more = IO.iodata_length(out)
    cond do
      size + more > need -> broken("a level unpacks to more than its #{need} bytes")
      more > 0 or rest != data -> pieces(rest, need, step, [all, out], size + more)
      size < need -> broken("a level unpacks to #{size} bytes, and needs #{need}")
      true -> IO.iodata_to_binary(all)
    end
  end
end
