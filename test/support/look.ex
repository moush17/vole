# What the window tests share. Each file that needs it loads it by itself.
Code.require_file("../../demo/demo.ex", __DIR__)

defmodule VoleTest.Look do
  @moduledoc "Looks at the window of the demo."
  # One pixel more on the left, because a letter can begin a little before its place, as the T of DejaVu Sans does.
  @text {71, 72, 401, 106}
  # Windows changes the size of a window that opens on a screen with another scale, so the width comes from the picture.
  defp wave(w), do: {60, 215, w - 120, 30}

  @doc "Waits until `check` gives something."
  def wait(check, tries \\ 200) do
    cond do
      v = check.() -> v
      tries == 0 -> raise "nothing in 10 s"
      true -> Process.sleep(50); wait(check, tries - 1)
    end
  end

  @doc "The picture of the window with all three parts, after the motion."
  def full do
    wait(fn -> Enum.all?([:paper, :text, :wave], &match?(%{pics: %{^&1 => _}}, names())) and not names().pics.text.moves end)
    Vole.read()
  end
  # The state of the window in the graphics process, with the names of the demo in place of its processes.
  defp names do
    w = :sys.get_state(Vole).windows.main
    %{w | pics: for({pid, p} <- w.pics, {_, name} <- [Process.info(pid, :registered_name) || {nil, nil}], into: %{}, do: {name, p})}
  end

  @doc "How many dark pixels the text has, and how many teal ones the wave."
  def ink({w, _, _} = picture), do: %{text: count(picture, @text, fn r, _, _ -> r < 90 end), wave: count(picture, wave(w), fn r, g, _ -> r < 60 and g in 70..130 end)}
  defp count({w, _, pixels}, {x, y, cw, ch}, dark) do
    Enum.sum_by(y..(y + ch - 1), fn row -> length(for(<<r, g, b, _ <- binary_part(pixels, (row * w + x) * 4, cw * 4)>>, dark.(r, g, b), do: 1)) end)
  end

  @doc "The picture with the wave taken out (it moves), and the text too if asked."
  def still({w, h, pixels}, more \\ nil) do
    without = [wave(w) | if(more == :no_text, do: [@text], else: [])]
    for y <- 0..(h - 1) do
      Enum.reduce(without, binary_part(pixels, y * w * 4, w * 4), fn {x, top, cw, ch}, row ->
        if y in top..(top + ch - 1), do: binary_part(row, 0, x * 4) <> <<0::size(cw * 32)>> <> binary_part(row, (x + cw) * 4, (w - x - cw) * 4), else: row
      end)
    end
  end
end
