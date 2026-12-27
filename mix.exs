defmodule Vole.MixProject do
  use Mix.Project

  def project do
    [app: :vole, version: "0.3.0", elixir: "~> 1.20", deps: deps(Mix.env()), compilers: [:vole_door | Mix.compilers()], aliases: ["hex.build": [&whole!/1, "hex.build"], "hex.publish": [&whole!/1, "hex.publish"]], test_ignore_filters: [~r"^test/support/", ~r"^test/card_speed.exs$"],
     description: "Windows and pictures for Elixir programs, drawn with Vulkan. For Windows and for Linux with Wayland.",
     # Vole is MIT, and the others are those of the files in registry/.
     package: [licenses: ["MIT", "MIT-Modern-Variant", "Unicode-3.0", "HPND-sell-variant", "BSD-3-Clause"], links: %{"GitHub" => "https://github.com/moush17/vole"}, files: files()],
     docs: docs()]
  end
  def application, do: [extra_applications: [:crypto, :logger, :xmerl]]
  # In the environment `docs`, Hex takes ex_doc as a need of the package. `mix hex.publish docs` is right there.
  # Mix gives the options only to the last part of an alias, so this one looks at the command itself.
  defp whole!(_), do: if(Mix.env() == :docs and "docs" not in System.argv(), do: Mix.raise("The package goes out without MIX_ENV=docs, because ex_doc is no part of it."), else: Vole.Built.whole!(project()[:version]))

  # Vole needs no other package. For the pages of its docs: `MIX_ENV=docs mix do deps.get + docs`. With `only: :docs`, Mix wants to install Hex in each environment.
  defp deps(:docs), do: [{:ex_doc, "~> 0.40", runtime: false}]
  defp deps(_), do: []

  defp docs do
    [main: "readme", source_url: "https://github.com/moush17/vole", source_ref: "v0.3.0", assets: %{"demo" => "demo"},
     extras: ~w(README.md guides/first-window.md guides/pictures-on-a-server.md guides/form-and-screen-reader.md guides/controls.md guides/game.md guides/shader.md guides/world.md guides/test-your-program.md guides/system.md guides/limits.md),
     groups_for_extras: [Guides: ~r"^guides/"],
     # The values that `Vole` itself puts beside those of a filter.
     filter_modules: fn module, _ -> module != Vole.Filter.Own end,
     groups_for_modules: [
       "Windows and what is in them": [Vole, Vole.Items, Vole.Event],
       "Text, paths and picture files": [Vole.Text, Vole.Font, Vole.Path, Vole.Png, Vole.Jpeg, Vole.Webp],
       "Text fields, clipboard and gamepads": [Vole.Field, Vole.Clipboard, Vole.Pad],
       "3D": [Vole.World, Vole.Model, Vole.Orbit],
       "Your own shaders": [~r"^Vole.Card", ~r"^Vole.Shader", ~r"^Vole.Filter"],
       "Your own calls of Vulkan": [~r"^Vole.Vk", Vole.Screen]
     ]]
  end

  # registry/registry and registry/include are only for gen/, and registry/wayland has the licenses of door/src/protocols.h.
  defp files do
    # demo/controls.ex is there to copy, see guides/controls.md.
    ~w(mix.exs README.md LICENSE guides lib demo/controls.ex door/built.exs door/doors.txt registry/README.md registry/LICENSE registry/UNICODE-LICENSE.txt registry/HARFBUZZ-LICENSE.txt registry/WEBP-LICENSE.txt registry/spirv.json registry/unicode.bin registry/wayland) ++
      # The categories of the scripts in Vole.Text.Universal, with their license.
      ["registry/use"] ++
      Enum.reject(Path.wildcard("door/src/*"), &String.ends_with?(&1, "test.cpp"))
  end
end

Code.require_file("door/built.exs", __DIR__)

# Puts the native part into the build folder: priv/door.dll on Windows and priv/door.so on Linux. It takes the built one when door/built.exs finds one for this system.
# Else it builds door/src, with Visual C++ on Windows and with `c++` on Linux. On other systems it does nothing.
# It is in this file so that it is also there when Vole is a dependency.
defmodule Mix.Tasks.Compile.VoleDoor do
  use Mix.Task.Compiler

  @sources ~w(door call cards say window clipboard access blank frame)
  # /MT: the C++ runtime is in the DLL. No warnings of headers in <>.
  @cl "cl /nologo /MP /std:c++20 /O2 /MT /EHsc /utf-8 /Z7 /W4 /external:anglebrackets /external:W0"
  @link "/link user32.lib gdi32.lib imm32.lib ole32.lib oleaut32.lib uuid.lib avrt.lib /DEBUG /OPT:REF /OPT:ICF /INCREMENTAL:NO"

  # The window is for Wayland. It loads the libraries for that when a window opens. -z nodelete: the library stays in memory until the BEAM ends, because Vulkan holds addresses in it.
  @linux ~w(door call cards say wayland frame)
  @cxx ~w(-std=c++20 -O2 -fPIC -shared -pthread -Wall -Wextra -Wno-missing-field-initializers -fvisibility=hidden -Wl,-z,nodelete)

  @impl true
  def run(args) do
    {build, file} = case :os.type() do
      {:win32, _} -> {&windows/1, "priv/door.dll"}
      {:unix, :linux} -> {&linux/1, "priv/door.so"}
      _ -> {nil, ""}
    end
    file = Path.join(Mix.Project.app_path(), file)
    with true <- build != nil, :host <- Mix.target(), {:ok, name, sum} <- Vole.Built.find() do
      Vole.Built.take(file, name, sum)
    else
      false -> :noop
      target when is_atom(target) and target not in [:asked, :no_list, :changed] ->
        Mix.shell().error("Vole has no native part for MIX_TARGET=#{target}. Build door/src with the compiler of that system, and set VOLE_DOOR on it to the file without its .so.")
        :noop
      why ->
        # A built door has an .md5 beside it.
        if "--force" in args or File.exists?(file <> ".md5") or Mix.Utils.stale?(Path.wildcard("door/src/*"), [file]) do
          reason = case why do
            {system, :no_door} -> "Vole has no built native part for #{system}"
            :no_list -> "This copy of Vole has no list of built native parts (the package on Hex has one)"
            :changed -> "The files of door/src are not those of the built native parts"
            :asked -> "VOLE_BUILD_DOOR is set"
          end
          Mix.shell().info(reason <> ", so it builds from source")
          done = build.(file)
          # After the build: when it fails, the next compile must build again and not keep the built door.
          File.rm(file <> ".md5")
          done
        else
          :noop
        end
    end
  end

  # tools/doors.exs builds with another compiler and with the headers of an older Erlang.
  @doc false
  def linux(file, cxx \\ ["c++"], include \\ "#{:code.root_dir()}/usr/include") do
    System.find_executable(hd(cxx)) || Mix.raise("Vole needs a C++ compiler to build its native part. Install g++ or clang, so that there is a \"c++\" on the PATH, and compile again.")
    Mix.shell().info("Compiling door/src with #{Enum.join(cxx, " ")}")
    File.mkdir_p!(Path.dirname(file))
    {said, code} = System.cmd(hd(cxx), tl(cxx) ++ @cxx ++ ["-I" <> include | Enum.map(@linux, &"door/src/#{&1}.cpp")] ++ ["-ldl", "-o", file <> ".new"], stderr_to_stdout: true)
    code == 0 || Mix.raise("#{hd(cxx)} could not build door/src:\n\n" <> said)
    if said != "", do: Mix.shell().info(said)
    Vole.Built.put(file <> ".new", file)
    {:ok, []}
  end

  @doc false
  def windows(dll, work \\ Path.join(Mix.Project.app_path(), "door"), include \\ "#{:code.root_dir()}/usr/include") do
    # First, or a PC without Visual C++ sees a line that is not true.
    vcvars = vcvars()
    Mix.shell().info("Compiling door/src with Visual C++")
    File.mkdir_p!(work)
    File.mkdir_p!(Path.dirname(dll))
    # The paths are variables, so a space or a letter such as é in them is safe.
    env = [{"VOLE_VCVARS", vcvars}, {"VOLE_SOURCE", native("door/src")}, {"VOLE_ERLANG", native(include)}]
    files = Enum.map_join(@sources, " ", &~s("%VOLE_SOURCE%\\#{&1}.cpp"))
    command = ~s(call "%VOLE_VCVARS%" >nul && #{@cl} /I"%VOLE_ERLANG%" /LD #{files} /Fe:door.dll #{@link})
    {said, code} = System.shell(command, cd: work, env: env, stderr_to_stdout: true)
    code == 0 || Mix.raise("Visual C++ could not build door/src:\n\n" <> String.replace_invalid(said))
    Vole.Built.put(Path.join(work, "door.dll"), dll)
    {:ok, []}
  end

  defp vcvars do
    vswhere = Path.join(System.get_env("ProgramFiles(x86)", ""), "Microsoft Visual Studio/Installer/vswhere.exe")
    args = ~w(-latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath -utf8)
    with true <- File.exists?(vswhere), {folder, 0} <- System.cmd(vswhere, args), file = Path.join(String.trim(folder), "VC/Auxiliary/Build/vcvars64.bat"), true <- File.exists?(file) do
      native(file)
    else
      _ -> Mix.raise("Vole needs Visual C++ to build its native part. Install \"Desktop development with C++\" of the Visual Studio Build Tools (https://visualstudio.microsoft.com/downloads/) and compile again.")
    end
  end

  defp native(path), do: path |> Path.expand() |> String.replace("/", "\\")
end
