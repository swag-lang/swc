#global #[Swag.StrictSafety]
#global public
using Core

// A parallel loop lends to its partitions until its end, which no group names: 'lends values' alone says it.

func scale(values: [..] u32)
    where lends values
{
    parallel for |values| index in values.count
    {
        values[index] *= 2
    }
}

func scaleSilently(values: [..] u32)
{
    parallel for |values| index in values.count     // swc-expected-error {{strict_err_missing_clause}}
    {
        values[index] *= 2
    }
}

// Each partition reads what another one could write, if both were the same.
func shift(target: [..] u32, source: [..] const u32)
    where lends target
{
    parallel for |target, source| index in target.count - 1
    {
        target[index] = source[index + 1]
    }
}

func shiftInPlace()
{
    var values: Array!{u32}
    values.resize(8)
    shift(values.toSlice(), values.toSlice())     // swc-expected-error {{strict_err_shared_argument}}
}

// Right: the loop ended with the call.
func scales()
{
    var values: Array!{u32}
    values.resize(8)
    scale(values.toSlice())
    values.clear()
}

// Right: they are apart.
func shiftsApart()
{
    var values: Array!{u32}
    var source: Array!{u32}
    values.resize(8)
    source.resize(8)
    shift(values.toSlice(), source.toSlice())
}
