defmodule Vole.RouteTest do
  use ExUnit.Case
  alias Vole.Route

  defmodule Counter do
    def event({:window, _, 0x8007, _, _}, st), do: (n = (st.route[__MODULE__] || 0) + 1; {:done, [main: {:count, n}], n})
    def event({:wayland, _, _, _, _}, _), do: {:done, [main: :seen]}
    def event(_, _), do: :pass
  end
  defmodule Second do
    def event({:window, _, message, _, _}, _) when message in [0x8007, 0x8008], do: {:done, [main: :second]}
    def event(_, _), do: :pass
  end

  test "the first module that takes a message answers, and each one keeps its own state" do
    st = %{route: %{Second => :old}}
    event = &Route.event(&1, &2, [Counter, Second])
    assert {:done, [main: {:count, 1}], %{Counter => 1, Second => :old} = route} = event.({:window, 1, 0x8007, 0, 0}, st)
    assert {:done, [main: {:count, 2}], %{Counter => 2}} = event.({:window, 1, 0x8007, 0, 0}, %{route: route})
    assert event.({:wayland, 1, "wl_seat", "name", ["a"]}, st) == {:done, [main: :seen]}
    assert event.({:window, 1, 0x8008, 0, 0}, st) == {:done, [main: :second]}
    assert event.({:window, 1, 0x0005, 0, 0}, st) == :pass
    # The modules of `Vole` itself.
    assert Route.event({:window, 1, 0x8007, 0, 0, "more"}, Map.put(st, :windows, %{main: %{hwnd: 1}})) == :pass
  end

  test "the messages of a window that closed are dropped until its last one" do
    st = %{route: %{Second => :old, closing: [1, 2]}}
    # A window that is not there gives no last message.
    if :os.type() == {:unix, :linux}, do: assert Route.close(3, st) == st
    assert Route.event({:window, 1, 0x8008, 0, 0}, st, [Second]) == {:done, []}
    assert Route.event({:window, 3, 0x8008, 0, 0}, st, [Second]) == {:done, [main: :second]}
    assert {:done, [], %{Second => :old, closing: [2]} = route} = Route.event({:window, 1, 0x0002, 0, 0}, st, [Second])
    assert Route.event({:window, 1, 0x8008, 0, 0}, %{route: route}, [Second]) == {:done, [main: :second]}
  end
end
