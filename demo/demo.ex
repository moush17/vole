defmodule Demo do
  @moduledoc """
  A program with one window and three processes: one shows the sheet, one the text, one the wave.
  Run it with `mix run demo/run.exs`. The tests give it a place on a screen (`VOLE_SCREEN`: x, y, width and height with commas).
  `VOLE_WITHOUT` is the option `without:` of `Vole.open/1`, with commas.
  """

  @doc "Runs until the window closes."
  def main do
    {:ok, _} = start()
    {:ok, _} = Vole.open(options())
    close = fn close -> receive do {:vole, e} when e in [:close, :lost] -> :ok; {:vole, _} -> close.(close) end end
    close.(close)
    Supervisor.stop(Demo)
  end

  def start do
    parts = for name <- [:sheet, :text, :wave], do: Supervisor.child_spec({Task, fn -> part(name) end}, id: name, restart: :permanent)
    # When Vole crashes, all three can wait in a call to it. They and Vole are four restarts.
    Supervisor.start_link(parts, strategy: :one_for_one, max_restarts: 12, name: Demo)
  end

  # Each process asks for the window. The first one starts it.
  defp part(name) do
    Process.register(self(), name)
    {:ok, _} = Vole.open(options())
    part(name, Vole.now())
  end
  defp part(name, start) do
    receive do
      # 0 x 0 is a minimized window.
      {:vole, {:size, w, h}} when w > 0 -> Vole.show(picture(name, w, h, start), layer: if(name == :sheet, do: 0, else: 1))
      _ -> :ok
    end
    part(name, start)
  end

  defp picture(:sheet, w, h, _), do: [{:sheet, 0, 0, w, h, "e8dbc1", [shadow: false]}, {:sheet, 40, 40, max(w - 80, 1), max(h - 80, 1), "f1ece0", [radius: 4]}]
  defp picture(:text, _, _, start), do: [{:move, {-60, 0}, start, 300, [
    {:text, 72, 104, 32, "2b2118", "Hello from Vole", [font: :bold]},
    {:text, 72, 144, 18, "2b2118", "Each part comes from a process of its own.", []},
    {:text, 72, 172, 14, "594e40", "Three processes, one window", []}]}]
  defp picture(:wave, w, _, _), do: [{:line, {72, 200}, {max(w - 72, 73), 200}, 1, "cbbfa8"}, {:wave, 72, 230, max(w - 144, 1), "0a5a61", []}]

  def options do
    [supervisor: Demo, title: System.get_env("VOLE_TITLE", "Vole"), size: {900, 420}, layer: System.get_env("VOLE_LAYER") == "1", without: without()] ++
      case System.get_env("VOLE_SCREEN") do
        nil -> []
        screen ->
          [x, y | _] = screen |> String.split(",") |> Enum.map(&String.to_integer/1)
          [at: {x + 80, y + 80}, focus: false]
      end
  end

  defp without, do: for(name <- String.split(System.get_env("VOLE_WITHOUT", ""), ",", trim: true), do: if(name == "second_queue", do: :second_queue, else: name))
end
