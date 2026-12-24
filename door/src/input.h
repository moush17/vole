// The input block: memory of `hold` with the counts of the mouse. The window thread and Elixir write it, and the frame thread copies
// it into each frame. After these numbers comes the program's part, and the door does not know what it means.
#pragma once
#include <cstdint>

struct Input {
    /// Odd while Elixir changes something after `sum`, even when it is finished. It only goes up, or a mixed copy can look good.
    uint64_t writes;
    /// The sum of the counts in x and in y. The window thread writes it.
    int64_t sum[2];
    /// The lowest and the highest sum of x, then of y. A lowest one above the highest one is no limit.
    int64_t limit[2][2];
};
static_assert(sizeof(Input) == 56);
