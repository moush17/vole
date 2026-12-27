defmodule Vole.Pipe do
  @moduledoc false
  # Pipes of Linux to and from other programs, by calls of the C library that never wait. The other program can be slow, stop or never end.
  # The process that calls read/3 or write/3 owns the descriptor and closes it. Nobody may kill that process: it ends by itself after the limits below.
  # A port is not used here: a port that ends keeps the bytes that it could not write, and can write them to the next file with the same number.
  import Bitwise
  alias Vole.Vk.Door

  # 5 s with no new byte, or 60 s in all.
  @limits {5_000, 60_000}
  # What a new pipe holds.
  @chunk 0x10000
  # Room for more, so that fewer pauses are needed. Linux gives each program this much, and without it the pipe is only slower.
  @room 0x100000
  # O_CLOEXEC, F_SETPIPE_SZ, F_SETFL, O_NONBLOCK and O_WRONLY, for x64 and arm64.
  @cloexec 0x80000
  @resize 1031
  @set 4
  @no_wait 0x800
  @only_write 1

  @doc "The two ends {read, write} of a new pipe, or nil when the program has too many files."
  def open do
    case call("pipe2", [:bytes, @cloexec], <<0::64>>) do
      {0, <<read::native-32, write::native-32>>} -> {read, write}
      _ -> nil
    end
  end

  def close(fd), do: call("close", [fd])

  @doc "All bytes until the other side closes: {:ok, bytes}, {:error, :too_large} or {:error, :timeout}."
  def read(fd, limit, limits \\ @limits), do: owned(fd, limits, &read(fd, limit, "", call(&1, [fd, :bytes, @chunk], <<0::size(@chunk * 8)>>), &1, &2), "read")
  # One text that grows. A list of parts would keep a whole block of memory for each of them, also for one byte.
  defp read(_, _, all, {0, _}, _, _), do: {:ok, :binary.copy(all)}
  defp read(_, limit, all, {n, _}, _, _) when n > 0 and byte_size(all) + n > limit, do: {:error, :too_large}
  defp read(fd, limit, all, {n, bytes}, at, times) do
    all = if n > 0, do: <<all::binary, binary_part(bytes, 0, n)::binary>>, else: all
    with {_, _, _, _} = times <- wait(times, n), do: read(fd, limit, all, call(at, [fd, :bytes, @chunk], <<0::size(@chunk * 8)>>), at, times)
  end

  @doc "Writes all bytes: :ok, {:error, :closed} when the other side is gone or `fd` is no pipe, or {:error, :timeout}."
  def write(fd, bytes, limits \\ @limits) do
    case again(fd) do
      nil -> {:error, :closed}
      own -> owned(own, limits, &send_all(own, bytes, &1, &2), "write")
    end
  end
  # The end of a pipe that another program made, with an open file of our own. O_NONBLOCK belongs to the open file, so the other program can take it away from the one that came,
  # and then a write waits for ever. A read needs none of this: `open/0` made that pipe, its two ends are two open files, and only the end for writing goes out.
  # The name is "pipe:[number]" only for a pipe of pipe2. A named one can be on a file system of the other program, where the open can wait. Without /proc there is no name, so nothing is written.
  defp again(fd) do
    path = "/proc/self/fd/#{fd}"
    with {:ok, "pipe:[" <> _} <- File.read_link(path), {own, _} when own >= 0 <- call("open", [:bytes, @only_write + @no_wait + @cloexec], path <> <<0>>), do: own, else: (_ -> nil)
  after
    close(fd)
  end
  defp send_all(_, "", _, _), do: :ok
  defp send_all(fd, bytes, at, times) do
    part = binary_part(bytes, 0, min(byte_size(bytes), @chunk))
    {n, _} = call(at, [fd, :bytes, byte_size(part)], part)
    with false <- n <= 0 and gone?(fd), {_, _, _, _} = times <- wait(times, n), do: send_all(fd, binary_part(bytes, max(n, 0), byte_size(bytes) - max(n, 0)), at, times)
  end

  # Nobody has the other end: poll/3 says POLLERR (8), also when it was asked for nothing. The number of the error itself belongs to a thread of the BEAM.
  defp gone?(fd), do: match?({1, <<_::48, 8::native-16>>}, call("poll", [:bytes, 1, 0], <<fd::native-32, 0::32>>)) && {:error, :closed}

  defp owned(fd, {idle, all}, work, name) do
    call("fcntl", [fd, @set, @no_wait])
    call("fcntl", [fd, @resize, @room])
    now = System.monotonic_time(:millisecond)
    work.(Door.symbol("libc", name), {idle, now + idle, now + all, 1})
  after
    close(fd)
  end

  # The next times, after a pause when nothing went through. {length of a stop, end of this stop, end of all, pause}
  # :stop comes from the monitor in `Vole.Clipboard`: nobody waits for the bytes now.
  defp wait({idle, stop, last, pause}, n) do
    now = System.monotonic_time(:millisecond)
    cond do
      now > last or (n <= 0 and now > stop) -> {:error, :timeout}
      n > 0 -> {idle, now + idle, last, 1}
      true -> receive do {:stop, _, _, _, _} -> {:error, :closed} after pause -> {idle, stop, last, min(pause * 2, 16)} end
    end
  end

  @doc "Calls the C library. The bytes come after the arguments, and :bytes is their address. Returns the low 32 bits of the result, and the bytes."
  def call(name, args, bytes \\ "")
  def call(name, args, bytes) when is_binary(name), do: call(Door.symbol("libc", name), args, bytes)
  def call(at, args, bytes) do
    n = length(args)
    places = for {:bytes, i} <- Enum.with_index(args), into: "", do: <<i * 8::native-32, n * 8::native-32>>
    block = for(a <- args, into: "", do: <<if(a == :bytes, do: 0, else: a)::native-64>>) <> bytes
    {<<result::native-signed-32, _::32>>, block} = Door.play(<<at::native-64, n &&& 0xFF::native-32, 0::native-32>>, block, places)
    {result, binary_part(block, n * 8, byte_size(bytes))}
  end
end
