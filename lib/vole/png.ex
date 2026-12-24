defmodule Vole.Png do
  @moduledoc "Writes a picture file, for tests: `pixels` holds red, green, blue and one more byte for each pixel, from the top left."
  def write(path, width, pixels) do
    raw = for <<row::binary-size(^width * 4) <- pixels>>, do: [0, for(<<rgb::binary-3, _ <- row>>, into: <<>>, do: rgb)]
    part = fn name, data -> [<<byte_size(data)::32>>, name, data, <<:erlang.crc32([name, data])::32>>] end
    height = div(byte_size(pixels), width * 4)
    File.write!(path, [<<137, "PNG\r\n", 26, 10>>, part.("IHDR", <<width::32, height::32, 8, 2, 0, 0, 0>>), part.("IDAT", :zlib.compress(raw)), part.("IEND", "")])
  end
end
