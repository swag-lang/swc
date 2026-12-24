#global namespace InlineLargeTreeCrossFile

// Expanded from 'cross_file_large_tree_use.swg'. Every expansion clones a body of this file into
// the caller's syntax tree, so the two trees soon hold enough nodes that a node reference of one
// is also a valid index in the other. Each reference must then be read through the tree that
// owns it: the bodies through this one, the arguments and '#code' blocks through the caller's.

// 6 * a - 4 * b, through a loop and both branches of a condition.
#[Swag.Inline]
func weigh(a: s32, b: s32)->s32
{
    var total = 0
    for i in 4
    {
        let step = cast(s32, i) + 1
        if step % 2 == 0
        {
            total += a * step
        }
        else
        {
            total -= b * step
        }
    }

    return total
}

#[Swag.Inline]
func clampTo!{T}(value: T, low: T, high: T)->T
{
    if value < low
    {
        return low
    }
    if value > high
    {
        return high
    }

    return value
}

// The caller's block runs inside this body, with bindings computed by another expansion.
#[Swag.Macro]
func repeatWeighed(count: s32, stmt: #code(index: s32, weight: s32))
{
    for i in count
    {
        let index = cast(s32, i)
        #inject(stmt, index = index, weight = weigh(index, 1))
    }
}

struct Tally
{
    sum:   s32
    count: s32
}

impl Tally
{
    #[Swag.Inline]
    mtd add(value: s32)
    {
        sum   += value
        count += 1
    }

    #[Swag.Inline]
    mtd average()->s32
    {
        if count == 0
        {
            return 0
        }

        return sum / count
    }
}
