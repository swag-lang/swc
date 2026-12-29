#global #[Swag.StrictSafety]
#global private
using Core

// A stride of a whole value of a block leads to another value of it, also when the value holds an array of which this stride is one of the
// elements. The values of a slice of arrays are then not told apart, as the values of any other slice, so that the read of one of them after
// the relocation of another one is no read of a relocated value.

struct Row
{
    cells: [5] u32
}

struct Named
{
    key:   u32
    names: [2] String
}

// Shifts the values before the one that is lifted out up into its hole, as an insertion sort does.
func insert!{T}(values: [..] T, at: u64, compare: func||(T, T)->s32)
    where values keeps values
{
    if at < values.count
    {
        var value = #relocate values[at]
        var j     = at
        while j > 0 and compare(value, values[j - 1]) < 0
        {
            values[j] = #relocate values[j - 1]
            j         -= 1
        }

        values[j] = #relocate value
    }
}

func arrays(values: [..] [5] u32, at: u64)
    where values keeps values
{
    insert(values, at, func(a, b) => a[3] <=> b[3])
}

func longArrays(values: [..] [32] u8, at: u64)
    where values keeps values
{
    insert(values, at, func(a, b) => a[31] <=> b[31])
}

func rows(values: [..] Row, at: u64)
    where values keeps values
{
    insert(values, at, func(a, b) => a.cells[3] <=> b.cells[3])
}

func owners(values: [..] [5] String, at: u64)
    where values keeps values
{
    insert(values, at, func(a, b) => a[0].length <=> b[0].length)
}
