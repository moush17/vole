# What a hostile program can send through the clipboard or a drop. No window and no card. `wayland_test.exs` has the rest for Linux.
# `clipboard.ps1` has the rest for Windows: it starts this file with `VOLE_STATION` in a window station of its own, which has its own clipboard.
station = System.get_env("VOLE_STATION") != nil and match?({:win32, _}, :os.type())
if station do
  # Before anything else: in the station WinSta0 the clipboard is that of the person, so nothing may run there.
  alias Vole.Vk.Door
  call = fn name, args, more ->
    n = length(args)
    places = for {:at, i} <- Enum.with_index(args), into: "", do: <<i * 8::little-32, n * 8::little-32>>
    block = for(a <- args, into: "", do: <<if(a == :at, do: 0, else: a)::little-64>>) <> more
    {<<result::little-64>>, block} = Door.play(<<Door.symbol("user32", name)::little-64, n::little-32, 0::32>>, block, places)
    {result, binary_part(block, n * 8, byte_size(more))}
  end
  name = try do
    # A call needs one argument at least.
    {handle, _} = call.("GetProcessWindowStation", [0], "")
    # 2 is UOI_NAME. The result is a BOOL, so only its low half counts.
    {result, bytes} = call.("GetUserObjectInformationW", [handle, 2, :at, 512, 0], <<0::size(514 * 8)>>)
    {:ok, name} = Vole.Clipboard.Windows.decode(:text, 13, bytes, 1000)
    if handle != 0 and Bitwise.band(result, 0xFFFFFFFF) != 0, do: name, else: ""
  rescue
    error -> IO.inspect(error); ""
  end
  IO.puts("the window station is #{inspect(name)}")
  if name == "" or String.upcase(name) == "WINSTA0" do
    IO.puts("refused: this is the clipboard of a person, or nobody knows")
    System.halt(3)
  end
end

defmodule Vole.ClipboardTest do
  use ExUnit.Case
  alias Vole.{Clipboard, Pipe, Png}
  alias Vole.Clipboard.{Wayland, Windows}

  @station station
  @linux :os.type() == {:unix, :linux}
  @pixels <<1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16>>

  # Runs `partner` with the other end of a pipe, and returns {result of ours, milliseconds}.
  defp read(partner, limit, limits \\ {100, 500}) do
    {read, write} = Pipe.open()
    task = Task.async(fn -> partner.(write) end)
    {time, result} = :timer.tc(fn -> Pipe.read(read, limit, limits) end)
    Task.await(task)
    {result, div(time, 1000)}
  end
  # Another process of the tests can close a file in between, so fewer is right too.
  defp files, do: length(File.ls!("/proc/self/fd"))
  defp utf16(text), do: :unicode.characters_to_binary(text, :utf8, {:utf16, :little})

  if @linux do
    # fcntl of the C library, with whole numbers.
    defp fcntl(fd, what, value) do
      {<<result::native-signed-32, _::32>>, _} = Vole.Vk.Door.play(<<Vole.Vk.Door.symbol("libc", "fcntl")::native-64, 3::native-32, 0::32>>, <<fd::native-64, what::native-64, value::native-64>>, "")
      result
    end
    # Makes the calls of an open file wait again, all the time, as a program can do with its own copy of the descriptor. 4 is F_SETFL.
    defp blocking(fd), do: spawn_link(fn -> Stream.repeatedly(fn -> fcntl(fd, 4, 0); Process.sleep(1) end) |> Stream.run() end)

    test "the other side makes the pipe wait again" do
      before = files()
      for side <- [:write, :read] do
        {read, write} = Pipe.open()
        {ours, theirs} = if side == :write, do: {write, read}, else: {read, write}
        # 1030 is F_DUPFD_CLOEXEC. For a write, the other program made the pipe, so it can have both ends. For a read, Vole made it and gave only the end for writing.
        copy = fcntl(if(side == :write, do: ours, else: theirs), 1030, 0)
        bad = blocking(copy)
        task = Task.async(fn -> if side == :write, do: Pipe.write(ours, :binary.copy("a", 5_000_000), {100, 500}), else: Pipe.read(ours, 1000, {100, 500}) end)
        result = Task.yield(task, 2000)
        Process.unlink(bad)
        Process.exit(bad, :kill)
        # Ends a call that hangs.
        for fd <- [theirs, copy], do: Pipe.close(fd)
        if result == nil, do: Task.await(task)
        assert {side, result} == {side, {:ok, {:error, :timeout}}}
      end
      assert files() <= before
    end

    test "a write goes only into a pipe" do
      before = files()
      path = Path.join(System.tmp_dir!(), "vole-pipe-#{System.pid()}")
      File.touch!(path)
      {:ok, file} = :file.open(path, [:raw, :write])
      {:ok, all} = File.ls("/proc/self/fd")
      fd = Enum.find(all, &(File.read_link("/proc/self/fd/#{&1}") == {:ok, path})) |> String.to_integer()
      assert Pipe.write(fcntl(fd, 1030, 0), "a") == {:error, :closed}
      :file.close(file)
      assert File.read!(path) == ""
      File.rm!(path)
      assert files() <= before
    end

    test "a sender that never ends, sends slowly, sends nothing or closes early" do
      before = files()
      endless = :binary.copy("a", 50_000_000)
      :erlang.garbage_collect()
      memory = :erlang.memory(:binary)
      assert {{:error, :too_large}, _} = read(&Pipe.write(&1, endless), 1_000_000, {5000, 9000})
      :erlang.garbage_collect()
      # Much less than the 50 MB of the sender. Other processes of the test have a few MB.
      assert :erlang.memory(:binary) - memory < 10_000_000
      # One byte now and then is no stop, but the end of all comes.
      drip = fn write -> for(_ <- 1..12, do: (File.write("/proc/self/fd/#{write}", "a"); Process.sleep(50))); Pipe.close(write) end
      assert {{:error, :timeout}, time} = read(drip, 1000)
      assert time in 500..900
      assert {{:error, :timeout}, time} = read(fn write -> Process.sleep(200); Pipe.close(write) end, 1000)
      assert time in 100..190
      assert {{:ok, ""}, time} = read(&Pipe.close/1, 1000)
      assert time < 90
      assert {{:ok, "abc"}, _} = read(&Pipe.write(&1, "abc"), 3)
      assert {{:error, :too_large}, _} = read(&Pipe.write(&1, "abcd"), 3)
      assert files() <= before
    end

    test "a reader that never reads, or closes early" do
      before = files()
      big = :binary.copy("a", 5_000_000)
      {read, write} = Pipe.open()
      {time, result} = :timer.tc(fn -> Pipe.write(write, big, {100, 500}) end)
      assert result == {:error, :timeout} and time in 100_000..400_000
      Pipe.close(read)
      {read, write} = Pipe.open()
      Pipe.close(read)
      assert {time, {:error, :closed}} = :timer.tc(fn -> Pipe.write(write, big) end)
      assert time < 90_000
      {read, write} = Pipe.open()
      task = Task.async(fn -> Pipe.write(write, big) end)
      assert Pipe.read(read, 1000) == {:error, :too_large}
      assert Task.await(task, 1000) == {:error, :closed}
      assert files() <= before
    end
  end

  test "a very large number of formats, and long names" do
    names = Enum.reduce(1..1000, [], &Clipboard.name(&2, "x/#{&1}"))
    assert length(names) == 64 and List.last(names) == "x/1"
    assert Clipboard.name([], String.duplicate("a", 257)) == []
    assert Clipboard.name([], String.duplicate("a", 256)) == [String.duplicate("a", 256)]
    # Each name goes to the program, which can give it back to `paste/2` and `accept/2`. So these names do not count.
    for bad <- ["", <<0xFF>>, "a\0b"], do: assert Clipboard.name(["x"], bad) == ["x"]
    # The door of Windows sends 64 at most, and Elixir drops the long names.
    all = for(n <- 1..63, do: {0xC000 + n, String.duplicate("a", 200 + n)}) ++ [{13, ""}]
    {[{:say, 5, {:drop, :over, 7, -2, kinds}}], _} = apply(Windows, :event, [Windows.window(5), {:window, 5, 0x800E, 1, 0xFFFE0007, all}])
    assert length(kinds) == 57 and hd(kinds) == :text
  end

  test "text that is no text" do
    for bad <- [<<0xFF>>, <<0xC3>>, <<0xC0, 0x80>>, <<0xED, 0xA0, 0x80>>, utf16("abc") <> <<0xFF>>], do: assert Wayland.decode(:text, bad) == {:error, :bad_data}
    # Vole repairs nothing and drops nothing, also no NUL and no control character.
    assert Wayland.decode(:text, "a\0b\r\nc\rd\e[1m") == {:ok, "a\0b\nc\rd\e[1m"}
    text = &Windows.decode(:text, 13, &1, &2)
    assert text.(utf16("é𝄞\r\nb") <> <<0, 0>> <> "junk", 99) == {:ok, "é𝄞\nb"}
    # With no zero at the end, and with nothing at all.
    assert text.(utf16("ab"), 99) == {:ok, "ab"}
    assert text.("", 99) == {:ok, ""}
    # Halves of a pair, and half of a character at the end.
    for bad <- [<<0x00, 0xD8, 0, 0>>, <<0x00, 0xDC, 0x41, 0, 0, 0>>, <<0x41, 0, 0x42>>], do: assert text.(bad, 99) == {:error, :bad_data}
    assert text.(utf16("ééé"), 5) == {:error, :too_large}
  end

  test "a wrong or a huge picture" do
    for bad <- ["", "GIF89a", <<137, "PNG">>], module <- [Wayland, Windows] do
      assert (if module == Wayland, do: module.decode(:image, bad), else: module.decode(:image, "PNG", bad, 99)) == {:error, :bad_data}
    end
    [{"PNG", png}, {17, dib}] = Windows.encode(:image, {2, 2, @pixels})
    assert Windows.decode(:image, 17, dib, 99) == {:ok, png}
    # The PNG file can be larger than the DIB, and the limit is for what the program gets.
    assert Windows.decode(:image, 17, dib, byte_size(png) - 1) == {:error, :too_large}
    # The color masks again behind the header, as Windows can make them from a CF_DIB that has them.
    <<header::binary-124, rows::binary>> = dib
    assert Windows.from_dib(header <> binary_part(header, 40, 12) <> rows) == {:ok, png}
    # Without room for them they are pixels.
    assert Windows.from_dib(header <> binary_part(header, 40, 12) <> "abcd") == {:ok, Png.pack(2, <<0, 0, 255, 0, "cbad", 255, 0, 0, 0, 0, 255, 0, 0>>)}
    # Each header that is cut, and one byte too few of the pixels.
    for n <- 0..(byte_size(dib) - 1), do: assert Windows.from_dib(binary_part(dib, 0, n)) == {:error, :bad_data}
    # {place, bits, value}: the size of the header, width, height, bits, form, colors and masks.
    wrong = [{0, 32, 0}, {0, 32, 41}, {0, 32, 0xFFFFFFFF}, {4, 32, 0}, {4, 32, -1}, {4, 32, 3}, {4, 32, 16385}, {4, 32, 0x7FFFFFFF}, {8, 32, 0}, {8, 32, 3}, {8, 32, 16385}, {8, 32, -0x80000000},
             {14, 16, 0}, {14, 16, 1}, {14, 16, 16}, {14, 16, 0xFFFF}, {16, 32, 1}, {16, 32, 4}, {32, 32, 1}, {32, 32, 0xFFFFFFFF}, {40, 32, 0}, {40, 32, 0x7C00}, {40, 32, 0xFF000000}]
    for {at, bits, v} <- wrong do
      <<a::binary-size(^at), _::size(^bits), b::binary>> = dib
      assert {at, v, Windows.from_dib(<<a::binary, v::little-size(bits), b::binary>>)} == {at, v, {:error, :bad_data}}
    end
    # 16384 x 16384 is too much in all, and it says so before it looks at a pixel.
    <<_::binary-12, rest::binary>> = dib
    assert Windows.from_dib(<<124::little-32, 16384::little-32, 16384::little-32, rest::binary>>) == {:error, :bad_data}
    # The forms that other programs send: 24 bits with the highest row first, and 32 bits with no alpha.
    head = fn h, bits -> <<40::little-32, 1::little-32, h::little-32, 1::little-16, bits::little-16, 0::192>> end
    assert Windows.from_dib(head.(-2, 24) <> <<3, 2, 1, 0, 6, 5, 4, 0>>) == {:ok, Png.pack(1, <<1, 2, 3, 255, 4, 5, 6, 255>>)}
    assert Windows.from_dib(head.(2, 32) <> <<3, 2, 1, 0, 6, 5, 4, 0>>) == {:ok, Png.pack(1, <<4, 5, 6, 255, 1, 2, 3, 255>>)}
  end

  test "a picture of 4K takes no more memory than it needs" do
    [_, {17, dib}] = Windows.encode(:image, {3840, 2160, :binary.copy(<<1, 2, 3, 255>>, 3840 * 2160)})
    # In words of 8 bytes: 160 MB for the process, without the binaries.
    {pid, ref} = :erlang.spawn_opt(fn -> {:ok, _} = Windows.from_dib(dib) end, [:monitor, max_heap_size: %{size: 20_000_000, kill: true, error_logger: false}])
    assert_receive {:DOWN, ^ref, _, ^pid, :normal}, 10_000
  end

  test "names of files that are no files of this computer" do
    files = &Wayland.decode(:files, &1)
    assert files.("# x\r\nfile:///a%20b\r\nfile://localhost/c\nfile:///d/../e") == {:ok, ["/a b", "/c", "/d/../e"]}
    for bad <- ["", "file://evil/x", "file:////evil/x\0", "file:///a%00b", "/etc/passwd", "file:a", "http://localhost/x", "file://localhost.evil/x", <<0xFF>>], do: assert {bad, files.(bad)} == {bad, {:error, :bad_data}}
    drop = fn from, wide, names -> Windows.decode(:files, 15, <<from::little-32, 0::96, wide::little-32, names::binary>>, 0) end
    assert drop.(20, 1, utf16("C:\\a é.txt\0D:/b\0\0junk")) == {:ok, ["C:\\a é.txt", "D:/b"]}
    # The last name has no zero.
    assert drop.(20, 1, utf16("C:\\a")) == {:ok, ["C:\\a"]}
    for {from, wide, names} <- [{20, 1, utf16("\\\\evil\\x\0\0")}, {20, 1, utf16("\\\\?\\C:\\x\0\0")}, {20, 1, utf16("x.txt\0C:x\0\0")}, {20, 1, <<0x00, 0xD8, 0, 0, 0, 0>>}, {20, 1, ""}, {20, 1, "C"},
                                {21, 1, ""}, {0xFFFFFFFF, 1, utf16("C:\\a\0\0")}, {20, 0, "C:\\a\0\0"}], do: assert {from, names, drop.(from, wide, names)} == {from, names, {:error, :bad_data}}
    assert Windows.decode(:files, 15, "short", 0) == {:error, :bad_data}
  end

  test "a drop that nobody asked for" do
    new = Windows.window(5)
    leave = [{:say, 5, {:drop, :leave}}]
    # Without a start, for another window, and with things that are no list.
    for message <- [{:window, 5, 0x800E, 3, 0, {13, "a"}}, {:window, 5, 0x800E, 2, 0, 0}, {:window, 5, 0x800E, 0, 0, 0}, {:window, 6, 0x800E, 1, 0, [{13, ""}]}, {:window, 5, 0x800E, 1, 0, 0}, {:window, 5, 0x800E, 99, 0, 0}, :other] do
      assert Windows.event(new, message) == {[], new}
    end
    {_, over} = Windows.event(new, {:window, 5, 0x800E, 1, 0, [{13, ""}, {15, ""}]})
    # A format that is not the accepted one, or no accepted one.
    for id <- [0, 13], do: assert {^leave, %{drag: nil}} = Windows.event(over, {:window, 5, 0x800E, 3, 0, {id, "a"}})
    accepted = put_in(over.drag, %{over.drag | kind: :text, name: 13, id: 13})
    assert {^leave, _} = Windows.event(accepted, {:window, 5, 0x800E, 3, 0, {15, "a"}})
    assert {[{:drop, 5, :text, {0, 0}, nil, work}], %{drag: nil}} = Windows.event(accepted, {:window, 5, 0x800E, 3, 0, {13, utf16("a")}})
    assert work.() == {:ok, "a"}
    # Nothing came, or too much.
    for none <- [:too_large, :empty], do: assert {^leave, %{drag: nil}} = Windows.event(accepted, {:window, 5, 0x800E, 3, 0, {13, none}})
    # The same for Wayland, with an offer that never came.
    new = Wayland.new()
    for message <- [{:wayland, 7, "wl_data_offer", "offer", ["x"]}, {:wayland, 7, "wl_data_source", "cancelled", []}, {:wayland, 7, "wl_data_device", "drop", []}], do: assert Wayland.event(new, message) == {[], new}
  end

  test "a drop on Windows with two windows" do
    formats = [{13, ""}]
    two = Windows.window(5) |> Windows.open(6) |> Windows.open(6)
    {[{:say, 6, {:drop, :over, 1, 2, [:text]}}], over} = Windows.event(two, {:window, 6, 0x800E, 1, 0x00020001, formats})
    # What comes for the other window is no part of this drag.
    for message <- [{:window, 5, 0x800E, 2, 0, 0}, {:window, 5, 0x800E, 0, 0, 0}, {:window, 5, 0x800E, 3, 0, {13, "a"}}], do: assert Windows.event(over, message) == {[], over}
    accepted = put_in(over.drag, %{over.drag | kind: :text, name: 13, id: 13})
    assert {[{:drop, 6, :text, {1, 2}, nil, _}], %{drag: nil}} = Windows.event(accepted, {:window, 6, 0x800E, 3, 0x00020001, {13, utf16("a")}})
    # One window closes: only its own drag ends, and what comes late does nothing.
    assert Windows.closed(over, 5).drag == over.drag
    closed = Windows.closed(over, 6)
    assert closed == Windows.window(5)
    for message <- [{:window, 6, 0x800E, 1, 0, formats}, {:window, 6, 0x800E, 3, 0, {13, "a"}}], do: assert Windows.event(closed, message) == {[], closed}
  end

  test "wrong arguments fail in the caller" do
    for bad <- [[], [text: <<0xFF>>], [text: 1], [image: {2, 2, "short"}], [image: {0, 0, ""}], [{{:type, "a\0b"}, "x"}], [{{:type, ""}, "x"}], [files: ["/a"]]], do: assert_raise(ArgumentError, fn -> Vole.copy(bad) end)
    for {kind, opts} <- [{:sound, []}, {:text, [limit: 0]}, {:text, [limit: 1.5]}, {:text, [size: 1]}, {{:type, <<0xFF>>}, []}], do: assert_raise(ArgumentError, fn -> Vole.paste(kind, opts) end)
    assert_raise ArgumentError, fn -> Vole.accept(:other, :text) end
  end

  if @station do
    alias Vole.Vk.Door

    # The next event of a drop. The messages of the window go to the clipboard, as from `Vole.Route`.
    defp dropped(hwnd) do
      receive do
        {:window, ^hwnd, :drop, event} -> event
        message when elem(message, 0) == :window -> Clipboard.event(message, nil); dropped(hwnd)
      after
        5000 -> flunk("no event of a drop came")
      end
    end
    # A step of `test_drop` in clipboard.cpp: 1 it comes, 2 it moves, 3 it falls, 0 it leaves. It drags what the clipboard holds.
    defp drag(hwnd, step, x, y), do: :ok = Door.window_post(hwnd, 0x8010, step, y * 65536 + x)
    defp accept(kind) do
      Vole.accept(:main, kind)
      # The answer comes after the message to the window went out.
      Clipboard.kinds()
    end

    setup do
      {hwnd, _} = Door.window_open(self(), "Vole clipboard test", 0, 0, 400, 300, 4)
      assert hwnd != 0
      # The clipboard keeps the focus there.
      :ets.new(Vole, [:named_table, :public])
      start_supervised!({Clipboard, self()})
      Clipboard.window(hwnd)
      on_exit(fn -> Door.window_post(hwnd, 0x8001, 0, 0) end)
      %{hwnd: hwnd}
    end

    test "Windows: copy and paste", %{hwnd: hwnd} do
      assert Vole.copy(text: "é\n𝄞") == :ok
      assert Clipboard.kinds() == [:text]
      assert Vole.paste(:text) == {:ok, "é\n𝄞"}
      {13, bytes} = Door.clipboard_read(hwnd, [13], 100)
      assert String.starts_with?(bytes, utf16("é\r\n𝄞\0"))
      assert Vole.paste(:text, limit: 2) == {:error, :too_large}
      for kind <- [:image, :files, {:type, "vole/none"}], do: assert Vole.paste(kind) == {:error, :empty}
      for n <- [1, 1_000_000, 60_000_000] do
        bytes = :binary.copy("a", n)
        {copy, :ok} = :timer.tc(fn -> Vole.copy(text: bytes) end)
        {paste, result} = :timer.tc(fn -> Vole.paste(:text) end)
        IO.puts("text of #{n} bytes: copy #{div(copy, 1000)} ms, paste #{div(paste, 1000)} ms")
        assert result == {:ok, bytes}
      end
      # Text of another program that is wrong.
      :ok = Door.clipboard_write(hwnd, [{13, <<0x00, 0xD8, 0, 0>>}])
      assert Vole.paste(:text) == {:error, :bad_data}

      picture = <<1, 2, 3, 255, 5, 6, 7, 255, 9, 10, 11, 255, 13, 14, 15, 255>>
      assert Vole.copy(image: {2, 2, picture}) == :ok
      assert Clipboard.kinds() == [:image]
      assert Vole.paste(:image) == {:ok, Png.pack(2, picture)}
      # The form of older programs, which Windows makes itself, and a wrong one.
      {8, dib} = Door.clipboard_read(hwnd, [8], 10_000)
      assert Windows.decode(:image, 8, dib, 10_000) == {:ok, Png.pack(2, picture)}
      # Only CF_DIB with color masks (BI_BITFIELDS) from another program. Windows makes the CF_DIBV5, and can put the masks behind its header.
      rows = <<11, 10, 9, 255, 15, 14, 13, 255, 3, 2, 1, 255, 7, 6, 5, 255>>
      :ok = Door.clipboard_write(hwnd, [{8, <<40::little-32, 2::little-32, 2::little-32, 1::little-16, 32::little-16, 3::little-32, 16::little-32, 0::128, 0xFF0000::little-32, 0xFF00::little-32, 0xFF::little-32>> <> rows}])
      {17, dib5} = Door.clipboard_read(hwnd, [17], 10_000)
      IO.puts("CF_DIBV5 from CF_DIB with masks: #{byte_size(dib5)} bytes, a header of #{:binary.decode_unsigned(binary_part(dib5, 0, 4), :little)}, and then #{inspect(binary_part(dib5, 124, byte_size(dib5) - 124), limit: 50)}")
      assert Windows.decode(:image, 17, dib5, 10_000) == {:ok, Png.pack(2, picture)}
      assert Vole.paste(:image) == {:ok, Png.pack(2, picture)}
      :ok = Door.clipboard_write(hwnd, [{17, binary_part(dib, 0, 40)}])
      assert Vole.paste(:image) == {:error, :bad_data}

      assert Vole.copy([{{:type, "vole/test"}, <<0, 255>>}, text: "a"]) == :ok
      assert Clipboard.kinds() == [:text, {:type, "vole/test"}]
      assert {:ok, <<0, 255, _::binary>>} = Vole.paste({:type, "vole/test"})
      # More formats than count.
      :ok = Door.clipboard_write(hwnd, for(n <- 1..70, do: {"vole/#{n}", "x"}))
      assert Clipboard.kinds() == for(n <- 1..64, do: {:type, "vole/#{n}"})
    end

    test "Windows: a drop", %{hwnd: hwnd} do
      :ok = Door.clipboard_write(hwnd, [{15, <<20::little-32, 0::96, 1::little-32>> <> utf16("C:\\a é.txt\0\\\\evil\\x\0\0")}])
      assert Vole.paste(:files) == {:ok, ["C:\\a é.txt"]}
      drag(hwnd, 1, 100, 100)
      assert {:drop, :over, x, y, [:files]} = dropped(hwnd)
      accept(:files)
      drag(hwnd, 2, 110, 105)
      assert dropped(hwnd) == {:drop, :over, x + 10, y + 5, [:files]}
      drag(hwnd, 3, 110, 105)
      assert dropped(hwnd) == {:drop, :files, x + 10, y + 5, ["C:\\a é.txt"]}
      # Nobody took it, a kind that is not there, a program that changed its mind, and a pointer that goes away.
      for {kinds, last} <- [{[], 3}, {[:text], 3}, {[:files, nil], 3}, {[:files], 0}] do
        drag(hwnd, 1, 100, 100)
        assert {:drop, :over, ^x, ^y, [:files]} = dropped(hwnd)
        for kind <- kinds, do: accept(kind)
        drag(hwnd, last, 100, 100)
        assert dropped(hwnd) == {:drop, :leave}
      end
      # More than the limit of a list of files.
      :ok = Door.clipboard_write(hwnd, [{15, :binary.copy(<<0>>, 1_100_000)}])
      drag(hwnd, 1, 100, 100)
      dropped(hwnd)
      accept(:files)
      drag(hwnd, 3, 100, 100)
      assert dropped(hwnd) == {:drop, :leave}
    end
  end
end
