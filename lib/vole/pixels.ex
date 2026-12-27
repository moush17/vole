defmodule Vole.Pixels do
  @moduledoc false
  # What more than one reader of picture files needs.
  import Bitwise

  # All four bytes of a pixel at once: their sum without what is over 255, and the half of their sum. The highest bit of each byte is added alone, so nothing goes over into the next byte.
  # They are macros, because a call of another module costs as much as the sum.
  defmacro add(a, b), do: quote(bind_quoted: [a: a, b: b], do: bxor((a &&& 0x7F7F7F7F) + (b &&& 0x7F7F7F7F), bxor(a, b) &&& 0x80808080))
  defmacro half(a, b), do: quote(bind_quoted: [a: a, b: b], do: (a &&& b) + ((bxor(a, b) &&& 0xFEFEFEFE) >>> 1))

  @doc "Ends the tasks, also those that wait for one that failed. A caller that traps exits gets no message of them."
  def stop(tasks) do
    for %{pid: pid} = task <- tasks do
      Task.shutdown(task, :brutal_kill)
      receive do {:EXIT, ^pid, _} -> :ok after 0 -> :ok end
    end
  end
end
