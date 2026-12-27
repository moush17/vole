# Makes the built doors, and door/doors.txt, the list of their SHA-256. It is for a release, and a program that uses Vole never needs it.
#
#   mix run --no-compile --no-start tools/doors.exs build <folder>    on Linux both files for Linux, on Windows the one for Windows
#   mix run --no-compile --no-start tools/doors.exs list <folder>     writes door/doors.txt for all files in <folder>
#
# On Linux it needs Zig 0.17.1, as `zig` on the PATH or as the file in VOLE_ZIG (`pip download ziglang==0.17.1` has it). It brings a C++ library of its own and the names of old
# versions of glibc, so one computer builds for each Linux since 2012 (glibc 2.17), also for arm64, and each computer makes the same bytes.
# On Windows it needs Visual C++. Two runs with the same version of it make the same bytes, also in another folder. Another version does not.
#
# An Erlang loads a file that was built for an older one, and not the other way. So the headers are those of OTP 27, the oldest that Elixir 1.20 runs on. They come from the
# repository of Erlang, and their numbers stand here.
defmodule Doors do
  @zig "0.17.1"
  @glibc "2.17"
  @headers [
    {"erl_nif.h", "beb942fe93d08ddc0d3014788bb5008f59b8f5e58d42f6523ca147d04fd15015"},
    {"erl_nif_api_funcs.h", "182774c90e4c3c730fa312e2c0c423e5c0017ff4726cbef14de5128265cabada"},
    {"erl_drv_nif.h", "eb95a13eafe45b5984893fc1ccddbc7151a2e81e67c21cc327e2d65b15d2b51c"}
  ]
  alias Mix.Tasks.Compile.VoleDoor

  def run(["build", folder]) do
    folder = Path.expand(folder)
    work = Path.join(folder, "work")
    File.mkdir_p!(folder)
    # It goes away at the end, so it must be a new one.
    File.mkdir!(work)
    headers(work)
    case :os.type() do
      {:unix, :linux} ->
        zig = System.get_env("VOLE_ZIG", "zig")
        {version, 0} = System.cmd(zig, ["version"])
        String.trim(version) == @zig || Mix.raise("this needs Zig #{@zig}, and #{zig} is #{version}")
        # Clang warns of the empty `enum` in door/src/protocols.h.
        for cpu <- ~w(x86_64 aarch64) do
          VoleDoor.linux(file(folder, "#{cpu}-linux-gnu.so"), [zig, "c++", "-target", "#{cpu}-linux-gnu.#{@glibc}", "-s", "-Wno-missing-declarations"], work)
        end
      {:win32, _} ->
        # No time, and no number of a .pdb file, which comes from the paths of this computer. These two variables stand after the options of mix.exs.
        map = for {path, name} <- [{File.cwd!(), "vole"}, {work, "work"}], do: ~s( "/pathmap:#{String.replace(path, "/", "\\")}=#{name}")
        System.put_env("_CL_", "/Brepro /experimental:deterministic#{map}")
        System.put_env("_LINK_", "/Brepro /DEBUG:NONE")
        VoleDoor.windows(file(folder, "x86_64-windows.dll"), work, work)
    end
    File.rm_rf!(work)
  end

  def run(["list", folder]) do
    files = Path.wildcard(Path.join(folder, "vole-#{version()}-*.{so,dll}"))
    files != [] || Mix.raise("no built door of version #{version()} is in #{folder}")
    lines = for {name, sum} <- [{"door/src", Vole.Built.source()} | Enum.map(files, &{Path.basename(&1), Vole.Built.sum(File.read!(&1))})], do: "#{sum}  #{name}\n"
    File.write!("door/doors.txt", lines)
    IO.write(lines)
  end

  defp version, do: Mix.Project.config()[:version]
  defp file(folder, system), do: Path.join(folder, "vole-#{version()}-#{system}")

  defp headers(work) do
    for {name, sum} <- @headers do
      {:ok, text} = Mix.Utils.read_path("https://raw.githubusercontent.com/erlang/otp/OTP-27.0/erts/emulator/beam/#{name}")
      Vole.Built.sum(text) == sum || Mix.raise("#{name} is not the file of OTP 27.0")
      File.write!(Path.join(work, name), text)
    end
    # The build of Erlang makes this one.
    long = if match?({:win32, _}, :os.type()), do: 4, else: 8
    File.write!(Path.join(work, "erl_int_sizes_config.h"), for({type, size} <- [CHAR: 1, SHORT: 2, INT: 4, LONG: long, LONG_LONG: 8, VOID_P: 8], do: "#define SIZEOF_#{type} #{size}\n"))
  end
end

Doors.run(System.argv())
