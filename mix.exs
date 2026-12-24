defmodule Vole.MixProject do
  use Mix.Project

  def project do
    [app: :vole, version: "0.1.0", elixir: "~> 1.20", deps: [], compilers: [:vole_door | Mix.compilers()], test_ignore_filters: [~r"^test/support/"],
     description: "A Vulkan 1.4 window for Elixir programs on Windows",
     package: [licenses: ["MIT"], links: %{"GitHub" => "https://github.com/moush17/vole"}]]
  end
  def application, do: [extra_applications: []]
end

# Builds the native part (door/src) with Visual C++ into priv/door.dll of the build folder. On other systems than Windows it does nothing.
# It is in this file so that it is also there when Vole is a dependency.
defmodule Mix.Tasks.Compile.VoleDoor do
  use Mix.Task.Compiler

  @sources ~w(door call say window blank frame)
  # /MT: the C++ runtime is in the DLL. No warnings of headers in <>.
  @cl "cl /nologo /MP /std:c++20 /O2 /MT /EHsc /utf-8 /Z7 /W4 /external:anglebrackets /external:W0"
  @link "/link user32.lib gdi32.lib avrt.lib /DEBUG /OPT:REF /OPT:ICF /INCREMENTAL:NO"

  @impl true
  def run(args) do
    dll = Path.join(Mix.Project.app_path(), "priv/door.dll")
    if match?({:win32, _}, :os.type()) and ("--force" in args or Mix.Utils.stale?(Path.wildcard("door/src/*"), [dll])), do: build(dll), else: :noop
  end

  defp build(dll) do
    # First, or a PC without Visual C++ sees a line that is not true.
    vcvars = vcvars()
    Mix.shell().info("Compiling door/src with Visual C++")
    work = Path.join(Mix.Project.app_path(), "door")
    File.mkdir_p!(work)
    File.mkdir_p!(Path.dirname(dll))
    # The paths are variables, so a space or a letter such as é in them is safe.
    env = [{"VOLE_VCVARS", vcvars}, {"VOLE_SOURCE", native("door/src")}, {"VOLE_ERLANG", native("#{:code.root_dir()}/usr/include")}]
    files = Enum.map_join(@sources, " ", &~s("%VOLE_SOURCE%\\#{&1}.cpp"))
    command = ~s(call "%VOLE_VCVARS%" >nul && #{@cl} /I"%VOLE_ERLANG%" /LD #{files} /Fe:door.dll #{@link})
    {said, code} = System.shell(command, cd: work, env: env, stderr_to_stdout: true)
    code == 0 || Mix.raise("Visual C++ could not build door/src:\n\n" <> String.replace_invalid(said))
    with {:error, reason} <- File.cp(Path.join(work, "door.dll"), dll) do
      Mix.raise("could not write #{dll} (#{:file.format_error(reason)}). A program that runs with Vole holds this file. Close the program and compile again.")
    end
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
