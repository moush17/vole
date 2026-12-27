defmodule Vole.Field.Undo do
  @moduledoc false
  # The steps of a field. A step is %{at:, out:, in:, before:, kind:, time:}: at a byte, the text out went and the text in came. before is the selection of before, {anchor, caret}.
  # Letters that come one after the other are one step, and so are those that go. A step ends with a pause, and when the field calls close/1, such as for a move of the caret.
  @steps 1000
  @bytes 64_000_000
  @pause 1000
  # A small part of a large text has its own memory, or it keeps all of that text.
  @copy 65_536

  def new, do: %{done: :queue.new(), again: [], n: 0, bytes: 0, open: false}

  def close(u), do: %{u | open: false}

  def push(u, step) do
    step = %{step | out: own(step.out), in: own(step.in)}
    {done, n, bytes, step} = with true <- u.open, {{:value, last}, rest} <- :queue.out_r(u.done), true <- one?(last, step) do
      {rest, u.n - 1, u.bytes - size(last), merge(last, step)}
    else
      _ -> {u.done, u.n, u.bytes, step}
    end
    limit(%{done: :queue.in(step, done), again: [], n: n + 1, bytes: bytes + size(step), open: true})
  end
  defp own(text), do: if(byte_size(text) < @copy, do: :binary.copy(text), else: text)
  defp size(step), do: byte_size(step.out) + byte_size(step.in)

  # The last step always stays, also one with more bytes than the limit.
  defp limit(%{n: n, bytes: bytes} = u) when n > 1 and (n > @steps or bytes > @bytes) do
    {{:value, step}, done} = :queue.out(u.done)
    limit(%{u | done: done, n: n - 1, bytes: bytes - size(step)})
  end
  defp limit(u), do: u

  # An input method decides itself when its text is over.
  defp one?(%{kind: :draft} = a, %{kind: :draft} = b), do: b.at <= a.at + byte_size(a.in) and b.at + byte_size(b.out) >= a.at
  defp one?(%{kind: kind} = a, %{kind: kind} = b) when b.time - a.time <= @pause do
    case kind do
      :letters -> b.out == "" and b.at == a.at + byte_size(a.in)
      :back -> b.at + byte_size(b.out) == a.at
      :delete -> b.at == a.at
      _ -> false
    end
  end
  defp one?(_, _), do: false

  # The second step changes the text that the first one made, and the two touch each other.
  defp merge(a, b) do
    {stop, over} = {a.at + byte_size(a.in), b.at + byte_size(b.out)}
    before = binary_part(b.out, 0, max(a.at - b.at, 0))
    later = binary_part(b.out, byte_size(b.out), -max(over - stop, 0))
    kept = binary_part(a.in, 0, max(b.at - a.at, 0))
    rest = binary_part(a.in, byte_size(a.in), -max(stop - over, 0))
    # Or each letter over a large selection would copy it.
    out = if before == "" and later == "", do: a.out, else: before <> a.out <> later
    %{a | at: min(a.at, b.at), out: out, in: kept <> b.in <> rest, time: b.time}
  end

  # {step, u} or nil. The field takes the step back, or makes it again.
  def undo(u) do
    with {{:value, step}, done} <- :queue.out_r(u.done), do: {step, %{u | done: done, again: [step | u.again], n: u.n - 1, bytes: u.bytes - size(step), open: false}}, else: (_ -> nil)
  end
  def redo(%{again: []}), do: nil
  def redo(%{again: [step | again]} = u), do: {step, %{u | done: :queue.in(step, u.done), again: again, n: u.n + 1, bytes: u.bytes + size(step), open: false}}
end
