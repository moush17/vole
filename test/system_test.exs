defmodule Vole.SystemTest do
  use ExUnit.Case
  @moduletag skip: match?({:win32, _}, :os.type())

  test "on Linux without a compositor, open says what is missing" do
    {:ok, supervisor} = Supervisor.start_link([], strategy: :one_for_one)
    assert_raise RuntimeError, ~r/no window: |this PC has no |for Windows and Linux only/, fn -> Vole.open(supervisor: supervisor) end
    assert_raise RuntimeError, ~r/no window: |this PC has no |for Windows and Linux only/, fn -> Vole.Screen.window(Vole.Screen.open(), "Hello", {0, 0, 100, 100}) end
  end
end
