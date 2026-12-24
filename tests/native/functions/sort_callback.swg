#global private

struct SortNamedItem
{
    rank:  u64
    total: s64
}

func pickCompare!{T}(values: [..] T, bigFirst = false)->s32
{
    if bigFirst
    {
        return pickCompare(values, func(x, y: T)->s32 => y <=> x)
    }
    return pickCompare(values, func(x, y: T)->s32 => x <=> y)
}

func pickCompare!{T}(values: [..] T, cb: func||(T, T)->s32)->s32
{
    return cb(values[0], values[1])
}

#test
{
    var values: [2] SortNamedItem = [SortNamedItem{rank: 1, total: 20}, SortNamedItem{rank: 0, total: 10}]
    Swag.require(pickCompare(values[to], func(x, y) => x.total <=> y.total) > 0)
}

#test
{
    var values: [2] SortNamedItem = [SortNamedItem{rank: 1, total: 20}, SortNamedItem{rank: 0, total: 10}]
    Swag.require(values[to].pickCompare(func(x, y) => x.total <=> y.total) > 0)
}

#test
{
    var values = [{rank: 1_u64, total: 20_s64}, {rank: 0_u64, total: 10_s64}]
    Swag.require(pickCompare(values[to], func(x, y) => x.total <=> y.total) > 0)
}

#test
{
    var values = [{rank: 1_u64, total: 20_s64}, {rank: 0_u64, total: 10_s64}]
    Swag.require(values[to].pickCompare(func(x, y) => x.total <=> y.total) > 0)
}
