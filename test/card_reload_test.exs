# `Vole.Shader.reload/1` while a scene of `Vole.Card` shows. `VOLE_SCREEN` and `VOLE_LAYER` work as in card_test.exs.
Code.require_file("support/setup.ex", __DIR__)
Code.require_file("../demo/demo.ex", __DIR__)
Process.whereis(ExUnit.Server) || ExUnit.start()

defmodule Vole.CardReloadTest do
  use ExUnit.Case
  alias Vole.{Card, Shader}
  @moduletag skip: Vole.TestSetup.skip()

  @source """
  defmodule CardReload do
    use Vole.Shader
    @corners [{-1.0, -1.0}, {-1.0, 3.0}, {3.0, -1.0}]
    defgpustruct Push, color: address(vec4), more: address(vec4)
    defshader :vertex, corner(), do: vec4(@corners[vertex_index()], 0.0, 1.0)
    defshader :fragment, paint(p :: push(Push)), do: p.color[0]
  end
  """

  test "a scene takes the new shader without a stop, and keeps the old one after a mistake" do
    Vole.TestSetup.no_demo()
    dir = Vole.TestSetup.out("card_reload")
    File.rm_rf!(dir)
    File.mkdir_p!(dir)
    file = Path.join(dir, "shader.ex")
    change = &File.write!(file, String.replace(@source, "do: p.color[0]", "do: " <> &1))
    change.("p.color[0]")
    {:ok, _, _} = Kernel.ParallelCompiler.compile_to_path([file], dir, return_diagnostics: true)
    Code.prepend_path(dir)
    # The compiler of this file does not know the module.
    m = Module.concat(["CardReload"])

    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Demo)
    window = System.get_env("VOLE_SCREEN") != nil
    {:ok, vole} = Vole.open(if(window, do: Demo.options(), else: [supervisor: Demo, window: false, size: {64, 48}, layer: System.get_env("VOLE_LAYER") == "1"]))
    color = Card.buffer(for(x <- [1.0, 0.0, 0.2, 1.0], into: <<>>, do: <<x::float-little-32>>))
    push = struct!(Module.concat(m, "Push"), color: color, more: color)
    :ok = Vole.scene([{:render, [{:draw, m.corner(), m.paint(), count: 3, push: push}]}])
    pixel = fn -> with({_, _, <<pixel::binary-4, _::binary>>} <- Vole.read(), do: :binary.bin_to_list(pixel)) end
    assert pixel.() == [255, 0, 51, 255]
    chain = :sys.get_state(Vole).windows.main.chain.images

    # From another process than the one of the scene. The new shader reads a field that the old one left alone.
    change.("p.more[0].zyxw")
    {us, answer} = Task.await(Task.async(fn -> :timer.tc(fn -> Shader.reload(m) end) end), 60_000)
    assert answer == {:ok, [{m, :paint}]}
    assert pixel.() == [51, 0, 255, 255]
    # The scene did not stop: the images of the window are the same ones.
    assert window or :sys.get_state(Vole).windows.main.chain.images == chain

    # A mistake in the code, and then values that the scene does not have.
    change.("p.color[0] + nothing")
    assert {:error, text} = Shader.reload(m)
    assert text =~ ~r/shader\.ex:6/
    assert pixel.() == [51, 0, 255, 255]
    File.write!(file, String.replace(@source, "more: address(vec4)", "more: vec2"))
    for _ <- 1..2 do
      assert {:error, text} = Shader.reload(m)
      assert text =~ "CardReload.paint() has another stage now, or other types in push(...)"
      assert pixel.() == [51, 0, 255, 255]
    end
    change.("vec4(0.0, 1.0, 0.0, 1.0)")
    {again, answer} = :timer.tc(fn -> Shader.reload(m) end)
    assert {:ok, _} = answer
    IO.puts("reload/1 with the compiler: #{div(us, 1000)} ms the first time, #{div(again, 1000)} ms later")
    assert pixel.() == [0, 255, 0, 255]
    assert Shader.reload(m) == :unchanged
    # The last one used no value, and this one does again.
    change.("p.more[0]")
    assert Shader.reload(m) == {:ok, [{m, :paint}]}
    assert pixel.() == [255, 0, 51, 255]

    # The scene comes back on a new card with the new shader, and the process of Vole is the same one.
    Vole.subscribe()
    :sys.replace_state(Vole, fn st -> put_in(st.screen.card, :A_LOST) end)
    :sys.get_state(Vole)
    assert pixel.() == [255, 0, 51, 255]
    assert Process.whereis(Vole) == vole
    assert Card.stats().buffers == 1
    # Without Vole, only the module is new.
    Supervisor.stop(Demo)
    change.("p.color[0]")
    assert Shader.reload(m) == {:ok, [{m, :paint}]}
  end
end
