defmodule Vole.SystemTest do
  use ExUnit.Case
  @moduletag skip: match?({:win32, _}, :os.type())

  test "on another system than Windows, open says so" do
    assert_raise RuntimeError, "Vole opens its window on Windows only for now", fn -> Vole.open(supervisor: self()) end
  end
end
