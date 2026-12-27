defmodule Vole.Window.Portal do
  @moduledoc false
  # The theme of a Linux desktop: the setting `color-scheme` of `org.freedesktop.portal.Settings` on the session bus. It runs in `Vole.Screens`, which gives it the messages of `Vole.Dbus`.
  # A signal only says that something changed, and then the value is asked for, because any program of the person can send such a signal.
  alias Vole.Dbus

  @name "org.freedesktop.portal.Desktop"
  @path "/org/freedesktop/portal/desktop"
  @settings "org.freedesktop.portal.Settings"
  @key ["org.freedesktop.appearance", "color-scheme"]
  # Milliseconds. The bus starts the portal when it does not run yet.
  @wait 30_000

  @doc "The state: `asked` is true while a question is out, and `again` when the setting changed since then."
  def new do
    Dbus.watch(Dbus, [
      [sender: @name, path: @path, interface: @settings, member: "SettingChanged", arg0: hd(@key)],
      [sender: "org.freedesktop.DBus", interface: "org.freedesktop.DBus", member: "NameOwnerChanged", arg0: @name]
    ])
    %{asked: false, again: false}
  end

  @doc "`{theme, state}` after a message of `Vole.Dbus`. The theme is nil when nothing is known yet, and `:none` when the desktop does not say it."
  def event(st, message) do
    case message do
      :new -> {nil, new()}
      {:up, _} -> {nil, ask(st)}
      :down -> {:none, st}
      {:signal, %{member: "SettingChanged", args: [space, key | _]}} when [space, key] == @key -> {nil, ask(st)}
      # A portal that is new can have another value.
      {:signal, %{member: "NameOwnerChanged", args: [_, _, owner]}} when owner != "" -> {nil, ask(st)}
      # Only version 2 of the portal has `ReadOne`.
      {:answer, "ReadOne", {:error, {"org.freedesktop.DBus.Error.UnknownMethod", _}}} -> {nil, ask(%{st | asked: false}, "Read")}
      {:answer, _, answer} -> st = %{st | asked: false}; {theme(answer), if(st.again, do: ask(st), else: st)}
      _ -> {nil, st}
    end
  end

  defp ask(st, method \\ "ReadOne")
  defp ask(%{asked: true} = st, _), do: %{st | again: true}
  defp ask(st, method) do
    Dbus.ask(Dbus, method, {@name, @path, @settings, method}, "ss", @key, @wait)
    %{asked: true, again: st.again and method == "Read"}
  end

  # `Read` has the value in two variants.
  defp theme({:ok, [{"v", value}]}), do: theme({:ok, [value]})
  defp theme({:ok, [{"u", 1}]}), do: :dark
  defp theme({:ok, [{"u", 2}]}), do: :light
  # 0 is no wish, and so is each number that is not known.
  defp theme({:ok, [{"u", _}]}), do: :unknown
  defp theme(_), do: :none
end
