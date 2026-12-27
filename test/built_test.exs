# The built doors of door/built.exs, with a server on 127.0.0.1 in place of GitHub. The "door" is any bytes here, because only the last test loads one.
Code.require_file("support/setup.ex", __DIR__)
defmodule Vole.BuiltTest do
  use ExUnit.Case
  alias Vole.{Built, Vk.Door}

  @bytes "the bytes of a door"

  setup do
    tmp = Path.expand(Vole.TestSetup.out("built-#{System.unique_integer([:positive])}"))
    env = %{"XDG_CACHE_HOME" => tmp <> "/cache", "LOCALAPPDATA" => tmp <> "/cache", "VOLE_DOORS" => nil, "VOLE_BUILD_DOOR" => nil}
    old = for {name, _} <- env, do: {name, System.get_env(name)}
    System.put_env(env)
    Mix.shell(Mix.Shell.Process)
    on_exit(fn -> System.put_env(old); Mix.shell(Mix.Shell.IO); File.rm_rf!(tmp) end)
    File.mkdir_p!(tmp)
    name = "vole-0.2.0-#{Built.system()}.so"
    %{tmp: tmp, door: tmp <> "/priv/door.so", name: name, sum: Built.sum(@bytes)}
  end

  # Answers each request with the file of this name in `files`, or with 404.
  defp server(files) do
    {:ok, listen} = :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false, packet: :http_bin])
    spawn_link(fn -> serve(listen, files) end)
    {:ok, port} = :inet.port(listen)
    System.put_env("VOLE_DOORS", "http://127.0.0.1:#{port}/some/place")
    listen
  end
  defp serve(listen, files) do
    with {:ok, socket} <- :gen_tcp.accept(listen) do
      {:ok, {:http_request, :GET, {:abs_path, "/some/place/" <> name}, _}} = :gen_tcp.recv(socket, 0)
      {code, body} = if files[name], do: {"200 OK", files[name]}, else: {"404 Not Found", ""}
      :gen_tcp.send(socket, "HTTP/1.1 #{code}\r\ncontent-length: #{byte_size(body)}\r\nconnection: close\r\n\r\n#{body}")
      :gen_tcp.close(socket)
      serve(listen, files)
    end
  end

  test "a door comes over the network one time, and then from the folder of the user", c do
    listen = server(%{c.name => @bytes})
    assert Built.take(c.door, c.name, c.sum) == {:ok, []}
    assert File.read!(c.door) == @bytes and File.read!(c.door <> ".md5") == :erlang.md5(@bytes)
    assert Built.take(c.door, c.name, c.sum) == :noop
    :gen_tcp.close(listen)
    # Another build folder, and one with a damaged door.
    File.rm_rf!(Path.dirname(c.door))
    assert Built.take(c.door, c.name, c.sum) == {:ok, []}
    File.write!(c.door, "the bytes of a d00r")
    assert Built.take(c.door, c.name, c.sum) == {:ok, []}
    assert File.read!(c.door) == @bytes
    # A build that ended between the two files.
    File.write!(c.door <> ".md5", "")
    assert Built.take(c.door, c.name, c.sum) == {:ok, []}
    assert File.read!(c.door <> ".md5") == :erlang.md5(@bytes)
    assert Path.wildcard(Path.dirname(c.door) <> "/*.new") == []
  end

  test "a changed byte is an error, on the server and in the folder of the user, and nothing comes into the build", c do
    server(%{c.name => "the bytes of a d00r"})
    text = assert_raise(Mix.Error, fn -> Built.take(c.door, c.name, c.sum) end).message
    assert text =~ "Vole does not load http://127.0.0.1" and text =~ c.sum and text =~ Built.sum("the bytes of a d00r") and text =~ "VOLE_BUILD_DOOR=1"
    refute File.exists?(c.door)
    kept = Path.join([:filename.basedir(:user_cache, "vole"), "doors", c.name])
    refute File.exists?(kept)
    File.mkdir_p!(Path.dirname(kept))
    File.write!(kept, "the bytes of a d00r")
    assert_raise Mix.Error, fn -> Built.take(c.door, c.name, c.sum) end
    refute File.exists?(c.door)
  end

  test "without a network, and with a file that is not there, the error says what to do", c do
    :gen_tcp.close(server(%{}))
    text = assert_raise(Mix.Error, fn -> Built.take(c.door, c.name, c.sum) end).message
    assert text =~ "Vole could not get its native part http://127.0.0.1" and text =~ "econnrefused"
    for word <- ~w(HTTPS_PROXY VOLE_DOORS VOLE_BUILD_DOOR=1), do: assert text =~ word
    server(%{})
    assert_raise Mix.Error, ~r/404/, fn -> Built.take(c.door, c.name, c.sum) end
    refute File.exists?(c.door)
  end

  test "VOLE_DOORS can be a folder", %{tmp: tmp} = c do
    System.put_env("VOLE_DOORS", tmp)
    assert_raise Mix.Error, ~r/there is no such file/, fn -> Built.take(c.door, c.name, c.sum) end
    File.write!(Path.join(tmp, c.name), @bytes)
    assert Built.take(c.door, c.name, c.sum) == {:ok, []}
  end

  test "the list says when a build from source is right", %{tmp: tmp} = c do
    File.mkdir_p!(tmp <> "/src")
    File.write!(tmp <> "/src/door.cpp", "int a;\nint b;\n")
    assert Built.find(tmp) == :no_list
    write = fn name -> File.write!(tmp <> "/doors.txt", "#{Built.source(tmp)}  door/src\n#{c.sum}  #{name}\n") end
    write.(c.name)
    assert Built.find(tmp) == {:ok, c.name, c.sum}
    File.write!(tmp <> "/src/door.cpp", "int a;\r\nint b;\r\n")
    assert Built.find(tmp) == {:ok, c.name, c.sum}
    System.put_env("VOLE_BUILD_DOOR", "1")
    assert Built.find(tmp) == :asked
    System.put_env("VOLE_BUILD_DOOR", "0")
    File.write!(tmp <> "/src/door.cpp", "int a;\nint c;\n")
    assert Built.find(tmp) == :changed
    write.("vole-0.2.0-s390x-linux-gnu.so")
    assert Built.find(tmp) == {Built.system(), :no_door}
  end

  test "a package needs a list with all systems, of this version and of these sources", %{tmp: tmp} = c do
    File.mkdir_p!(tmp <> "/src")
    File.write!(tmp <> "/src/door.cpp", "int a;\n")
    write = fn version, systems -> File.write!(tmp <> "/doors.txt", ["#{Built.source(tmp)}  door/src\n" | for(s <- systems, do: "#{c.sum}  vole-#{version}-#{s}\n")]) end
    all = ~w(aarch64-linux-gnu.so x86_64-linux-gnu.so x86_64-windows.dll)
    assert_raise Mix.Error, ~r/doors.exs/, fn -> Built.whole!("0.2.0", tmp) end
    write.("0.2.0", all)
    assert Built.whole!("0.2.0", tmp) == nil
    assert_raise Mix.Error, fn -> Built.whole!("0.3.0", tmp) end
    write.("0.2.0", tl(all))
    assert_raise Mix.Error, fn -> Built.whole!("0.2.0", tmp) end
    write.("0.2.0", all)
    File.write!(tmp <> "/src/door.cpp", "int b;\n")
    assert_raise Mix.Error, fn -> Built.whole!("0.2.0", tmp) end
  end

  test "the password of an address does not stand in an error", c do
    System.put_env("VOLE_DOORS", "http://me:secret@127.0.0.1:1/x")
    text = assert_raise(Mix.Error, fn -> Built.take(c.door, c.name, c.sum) end).message
    assert text =~ "http://127.0.0.1:1/x/" and not (text =~ "secret")
  end

  test "without a compiler, a build from source says what to install", c do
    assert_raise Mix.Error, ~r/Install g\+\+ or clang/, fn -> Mix.Tasks.Compile.VoleDoor.linux(c.door, ["no-such-compiler"]) end
  end

  test "a door that changed on the disk is not loaded", %{tmp: tmp} do
    door = Application.app_dir(:vole, "priv/door")
    [end_] = for e <- ~w(.so .dll), File.exists?(door <> e), do: e
    bytes = File.read!(door <> end_)
    say = fn ->
      code = "IO.puts(try do Vole.Vk.Door.clock() |> tuple_size() rescue e -> Exception.message(e) end)"
      {said, 0} = System.cmd(System.find_executable("erl"), ["-noshell", "-pa", Path.dirname(to_string(:code.which(Door))), "-pa", to_string(:filename.join(:code.lib_dir(:elixir), ~c"ebin")),
        "-eval", ~s|'Elixir.Code':eval_string(<<"#{code}">>), halt().|], env: %{"VOLE_DOOR" => tmp <> "/door"}, stderr_to_stdout: true)
      String.trim(said)
    end
    File.write!(tmp <> "/door" <> end_, bytes)
    File.write!(tmp <> "/door" <> end_ <> ".md5", :erlang.md5(bytes))
    assert say.() == "2"
    <<first, rest::binary>> = bytes
    File.write!(tmp <> "/door" <> end_, <<first + 1, rest::binary>>)
    assert say.() =~ "the native part of Vole is damaged, so it was not loaded"
  end
end
