#global #[Swag.StrictSafety]
#global public
using Core

// A tuple shows what its fields show, and nothing when they are numbers.

struct Point
{
    x, y: u32
}

func pair(first, second: *const Point)->struct {point: *const Point, count: u32}     // swc-expected-error {{strict_err_wrong_result}}
{
    return {first, second.x}
}

// Right: the result shows none of the two.
func numbers(first, second: *const Point)->struct {left: u32, right: u32} => {first.x, second.x}

// Right.
func numbersOf(first, second: *const Point)->struct {left: u32, inner: struct {right: u32, more: u64}} => {first.x, {second.x, 1}}
