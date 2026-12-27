# The errors that a new user can meet at the first `Vole.open/1` say the next step. Each one runs in a program of its own, because the loader of Vulkan reads the variables at its start.
defmodule Vole.ErrorsTest do
  use ExUnit.Case

  defp open(options, env) do
    code = "{:ok, s} = Supervisor.start_link([], strategy: :one_for_one); IO.puts(try do Vole.open([supervisor: s] ++ #{options}); ~s(it opened) rescue e -> Exception.message(e) end)"
    paths = for m <- [Vole, Enum, Logger], do: ["-pa", Path.dirname(to_string(:code.which(m)))]
    {said, 0} = System.cmd(System.find_executable("erl"), ["-noshell" | Enum.concat(paths)] ++ ["-kernel", "logger_level", "none", "-eval", ~s|{ok, _} = application:ensure_all_started(elixir), 'Elixir.Code':eval_string(<<"#{code}">>), halt().|],
      env: env, stderr_to_stdout: true)
    said
  end

  test "with no driver, the error says what to install" do
    said = open("[window: false, size: {10, 10}]", [{"VK_DRIVER_FILES", "/nowhere/no.json"}, {"VK_ICD_FILENAMES", "/nowhere/no.json"}])
    # For a program with the rights of an administrator, the loader of Windows ignores these variables, so it opens.
    unless match?({:win32, _}, :os.type()) and said =~ "it opened" do
      assert said =~ "this PC has no driver for Vulkan" or said =~ "this PC has no Vulkan: " or said =~ "this PC has no card for Vulkan"
      assert said =~ ~r/Install the newest .*driver/
    end
  end

  @tag skip: match?({:win32, _}, :os.type())
  test "with no font, the error of a text says what to install" do
    file = Path.join(System.tmp_dir!(), "vole-no-fonts-#{System.pid()}.conf")
    File.write!(file, "<fontconfig><dir>/nowhere</dir></fontconfig>")
    on_exit(fn -> File.rm(file) end)
    said = open("[window: false, size: {10, 10}]); Vole.show([{:text, 1, 9, 9, ~s(000000), ~s(a), []}]", [{"FONTCONFIG_FILE", file}])
    assert said =~ "Install one, such as the package fonts-dejavu-core" or said =~ ~r/Install the newest .*driver/
  end

  @tag skip: match?({:win32, _}, :os.type())
  test "with no display, the error names window: false" do
    said = open("[]", [{"WAYLAND_DISPLAY", nil}, {"XDG_RUNTIME_DIR", "/nowhere"}])
    assert said =~ "With window: false" or said =~ ~r/Install the newest .*driver/
  end
end
