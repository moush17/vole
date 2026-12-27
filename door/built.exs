# The built doors: `mix compile` takes one in place of a compiler. `mix.exs` loads this file. It has no dependency, and it also runs when Vole is a dependency.
#
# door/doors.txt is the list of the built doors of this version. tools/doors.exs writes it, and `mix hex.build` refuses a package without it. It has a line `<SHA-256>  <name>`
# for each file, as `sha256sum` writes it, and one line for door/src, from which the files come. When door/src is not that one, as in a clone with a change, Mix builds from source.
defmodule Vole.Built do
  @source "door/src"
  # The files of a release.
  @files ~w(x86_64-linux-gnu.so aarch64-linux-gnu.so x86_64-windows.dll)

  @doc "The name and the SHA-256 of the built door for this system, or the reason for a build from source."
  def find(folder \\ __DIR__) do
    # Until the Elixir files compile, Mix can take away the applications of Erlang.
    Mix.ensure_application!(:crypto)
    with false <- System.get_env("VOLE_BUILD_DOOR", "0") not in ["", "0"] && :asked,
         {:ok, text} <- File.read(Path.join(folder, "doors.txt")),
         list = list(text),
         true <- list[@source] == source(folder) || :changed,
         system = system(),
         {name, "" <> sum} <- Enum.find(list, {system, :no_door}, fn {name, _} -> String.contains?(name, "-#{system}.") end) do
      {:ok, name, sum}
    else
      {:error, _} -> :no_list
      why -> why
    end
  end

  defp list(text), do: for(line <- String.split(text, ["\r", "\n"], trim: true), [sum, name] = String.split(line), into: %{}, do: {name, sum})

  @doc "Stops a package whose list is not the one of this version and this door/src, or lacks a system."
  def whole!(version, folder \\ __DIR__) do
    list = with({:ok, text} <- File.read(Path.join(folder, "doors.txt")), do: list(text), else: (_ -> %{}))
    names = [@source | Enum.map(@files, &"vole-#{version}-#{&1}")]
    if Enum.sort(Map.keys(list)) != Enum.sort(names) or list[@source] != source(folder) do
      Mix.raise("door/doors.txt is not the list for version #{version} and the files of door/src that are here. It needs these names: #{Enum.join(names, ", ")}. Make it with tools/doors.exs.")
    end
  end

  @doc "Puts the door into `file`, and its MD5 beside it for `Vole.Vk.Door.load/0`."
  def take(file, name, sum) do
    with {:ok, bytes} <- read(file, sum), {:ok, md5} <- File.read(file <> ".md5"), true <- md5 == :erlang.md5(bytes) do
      :noop
    else
      _ ->
        bytes = bytes(name, sum)
        File.mkdir_p!(Path.dirname(file))
        new = new(file)
        File.write!(new, bytes)
        put(new, file)
        File.write!(file <> ".md5", :erlang.md5(bytes))
        {:ok, []}
    end
  end

  # Two builds at one time do not write the same file.
  defp new(file), do: "#{file}.#{System.pid()}.new"

  @doc "A new file in place of the old one, because a program that runs can have the old one in its memory. Windows does not let go of such a file."
  def put(new, file) do
    with {:error, reason} <- File.rename(new, file) do
      Mix.raise("could not write #{file} (#{:file.format_error(reason)}). A program that runs with Vole holds this file. Close the program and compile again.")
    end
  end

  # A file of the user, so the next project and the next `mix clean` need no network. Its number is checked each time, so a damaged one only comes again.
  defp bytes(name, sum) do
    kept = Path.join([:filename.basedir(:user_cache, "vole"), "doors", name])
    with :error <- read(kept, sum) do
      bytes = get(name, sum)
      new = new(kept)
      with :ok <- File.mkdir_p(Path.dirname(kept)), :ok <- File.write(new, bytes), {:error, _} <- File.rename(new, kept), do: File.rm(new)
      bytes
    else
      {:ok, bytes} -> bytes
    end
  end

  defp get(name, sum) do
    version = Mix.Project.config()[:version]
    place = System.get_env("VOLE_DOORS", "")
    place = if place == "", do: "https://github.com/moush17/vole/releases/download/v#{version}", else: String.trim_trailing(place, "/")
    # Mix compiles a dependency in its own folder, so the whole path is what a person must see. The name and the password of an address do not go into a log.
    place = if place =~ ~r"^https?://", do: place, else: Path.expand(place)
    file = place <> "/" <> name
    from = String.replace(file, ~r"^(https?://)[^/]*@", "\\1")
    Mix.shell().info("Taking the built native part #{from}")
    case trust(file) || Mix.Utils.read_path(file) do
      {:ok, bytes} ->
        sum(bytes) == sum || Mix.raise("""
        Vole does not load #{from}, because it is not the file that belongs to Vole #{version}.
          SHA-256 of the file:  #{sum(bytes)}
          SHA-256 in the list:  #{sum}
        The file is damaged, or it is of another version, or someone changed it. Compile again. When the error stays, #{from_source()}
        """)
        bytes
      error ->
        why = case error do {_, text} -> text; :badpath -> "there is no such file" end
        Mix.raise("""
        Vole could not get its native part #{from}
        (#{String.trim(why)})
        Do one of these, and compile again:
          - Look if this computer has a network. Behind a proxy, set HTTPS_PROXY. If the proxy has a certificate of its own, set HEX_CACERTS_PATH to its file.
          - Take the file on another computer, put it into a folder, and set VOLE_DOORS to the whole path of that folder. VOLE_DOORS can also be an address of your own, such as https://example.com/vole.
          - Or #{from_source()}
        """)
    end
  end

  # Without the certificates of the system, the download ends in a crash with no text.
  defp trust(file) do
    if String.starts_with?(file, "https:") and System.get_env("HEX_CACERTS_PATH", "") == "" do
      Mix.ensure_application!(:public_key)
      try do
        :public_key.cacerts_get()
        nil
      catch
        _, _ -> {:remote, "this system has no certificates to check the server with. Install the package ca-certificates"}
      end
    end
  end

  defp from_source, do: "set VOLE_BUILD_DOOR=1 to build it from source, which needs a C++ compiler."

  defp read(file, sum) do
    with {:ok, bytes} <- File.read(file), true <- sum(bytes) == sum, do: {:ok, bytes}, else: (_ -> :error)
  end

  def sum(bytes), do: Base.encode16(:crypto.hash(:sha256, bytes), case: :lower)

  @doc "The SHA-256 of the files of door/src without the tests. Git can change the ends of the lines on Windows, so they do not count."
  def source(folder \\ __DIR__) do
    files = for f <- Enum.sort(Path.wildcard(Path.join(folder, "src/*"))), not String.ends_with?(f, "test.cpp"), do: [Path.basename(f), 0, String.replace(File.read!(f), "\r\n", "\n"), 0]
    sum(files)
  end

  @doc "The system of this BEAM, as in the names of the built doors."
  def system do
    arch = to_string(:erlang.system_info(:system_architecture))
    [cpu | _] = String.split(arch, "-")
    case :os.type() do
      # An Erlang before 29 says only "win32" here.
      {:win32, _} -> if cpu in ["win32", "x86_64"] and :erlang.system_info(:wordsize) == 8, do: "x86_64-windows", else: arch
      # Not musl, as on Alpine Linux.
      _ -> if String.ends_with?(arch, "linux-gnu"), do: "#{cpu}-linux-gnu", else: arch
    end
  end
end
