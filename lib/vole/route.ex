defmodule Vole.Route do
  @moduledoc false
  # The messages of the window thread (`{:window, ...}` and `{:wayland, ...}`) go through these modules before `Vole` takes them.
  # A module has `event(message, st)` with the whole state of `Vole`. Its own state is `st.route[module]`, nil at the start. It returns
  # `:pass` (the message is not for it), `{:done, events}`, or `{:done, events, state}` with its new state. `events` is a list of `{window, event}` for `Vole` to send.
  # `Vole.Typing` comes last, because the others only look at messages that it takes.
  @modules [Vole.Screens, Vole.Clipboard, Vole.Access, Vole.Typing]

  # Closes a window for real. Its old messages can still wait, and the next window can have the same name. So `event/3` drops all that come before the last one, 0x0002.
  # `st.route[:closing]` has these windows. The system can give the handle of one to the next window, and then it is in the list one time for each.
  def close(window, st) do
    closing = st.route[:closing] || []
    if Vole.TitleBar.close(window) == :ok, do: put_in(st.route[:closing], [window | closing]), else: st
  end

  # The answer of the first module that takes the message. The third item is then all of `st.route`.
  def event(message, st, modules \\ @modules) do
    closing = st.route[:closing] || []
    cond do
      elem(message, 0) != :window or elem(message, 1) not in closing -> first(message, st, modules)
      elem(message, 2) == 0x0002 -> {:done, [], %{st.route | closing: List.delete(closing, elem(message, 1))}}
      true -> {:done, []}
    end
  end

  defp first(message, st, modules) do
    Enum.find_value(modules, :pass, fn module ->
      case module.event(message, st) do
        :pass -> nil
        {:done, events} -> {:done, events}
        {:done, events, state} -> {:done, events, Map.put(st.route, module, state)}
      end
    end)
  end
end
