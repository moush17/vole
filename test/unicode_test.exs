defmodule Vole.UnicodeTest do
  use ExUnit.Case, async: true
  alias Vole.Text.Unicode, as: U

  test "the properties of a character" do
    assert U.of(?A) == {:L, :AL, :Latn, :U, 0, :aletter, 0}
    assert U.of(0x628) == {:AL, :AL, :Arab, :D, 0, :aletter, 0}
    assert U.of(0x301) == {:NSM, :CM, :Zinh, :T, 230, :extend, 1}
    # A smiling face: wide, a picture, and in color by itself.
    assert {:ON, :ID, :Zyyy, _, _, _, 28} = U.of(0x1F600)
    assert U.mirror(?() == ?) and U.mirror(?a) == ?a
    assert U.bracket(?]) == {:close, ?[} and U.bracket(?<) == nil
    assert :Deva in U.scripts(0x964) and U.scripts(?a) == [:Latn]
    assert_raise ArgumentError, ~r/0x10FFFF/, fn -> U.of(0x110000) end
  end

  test "the direction of a text" do
    assert U.levels(~c"abc", :auto) == {0, [0, 0, 0]}
    assert U.levels(~c"ab", :rtl) == {1, [2, 2]}
    assert U.levels([], :auto) == {0, []}
    # "a (BET 12)": the bracket at the end goes with the letter before the pair.
    {0, levels} = U.levels(~c"a (ב 12)", :auto)
    assert levels == [0, 0, 0, 1, 1, 2, 2, 0]
    assert U.order(levels) == [0, 1, 2, 5, 6, 4, 3, 7]
    # More than 125 levels, more than 63 brackets, and ends with no begin.
    assert {0, levels} = U.levels(List.duplicate(0x202B, 500) ++ ~c"a" ++ List.duplicate(0x202C, 900), :auto)
    assert Enum.max(levels) == 126
    assert {1, _} = U.levels(~c"א" ++ List.duplicate(?(, 500) ++ List.duplicate(?), 500) ++ [0x2069, 0x2067], :auto)
  end

  test "lines and words" do
    assert U.breaks("a b-c\nd") == [{2, :can}, {4, :can}, {6, :must}, {7, :must}]
    assert U.breaks("") == [] and U.words("") == []
    # No line begins with a mark that ends a sentence.
    assert U.breaks("日本。") == [{3, :can}, {9, :must}]
    assert U.words("it's 3.5 é") == [4, 5, 8, 9, 11]
    for f <- [&U.breaks/1, &U.words/1], do: assert_raise(ArgumentError, "the text is not UTF-8 at byte 3", fn -> f.("é " <> <<255>>) end)
  end
end
