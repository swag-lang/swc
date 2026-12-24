#global private

// A constant subtracted from a subscript moves into the displacement of the
// indexed access: `flags[count - 1]` reads `[flags + count*8 - 8]`, whose
// displacement names the object before `flags`, or none. The access still
// stays inside `flags`, and the stores that initialize it are kept.

struct Table
{
    prefix: [3] u64
    wide:   [4] u64
}

#[Swag.NoInline]
func zeroedLast(count: u64)->u64
{
    var flags: [4] u64
    if count
    {
        return flags[count - 1]
    }

    return 0
}

#[Swag.NoInline]
func initializedPrevious(index: u64)->u64
{
    var flags: [4] u64 = [5, 6, 7, 8]
    return flags[index - 1]
}

#[Swag.NoInline]
func narrowPrevious(index: u64)->u32
{
    var flags: [4] u32 = [5, 6, 7, 8]
    return flags[index - 1]
}

// The read sees the zeroed slot, and the increment reaches the next read.
#[Swag.NoInline]
func countOnce(slot: u64)->u64
{
    var flags: [4] u64
    let before = flags[slot - 1]
    flags[slot - 1] += 1
    return before * 10 + flags[slot - 1]
}

// The array follows another local, or the array field of a structure: the
// displaced access lands in that neighbour.
#[Swag.NoInline]
func behindArray(index: u64)->u64
{
    var lead:  [2] u64 = [1, 2]
    var flags: [4] u64 = [5, 6, 7, 8]
    return flags[index - 1] + lead[index & 1]
}

#[Swag.NoInline]
func behindStructure(index: u64)->u64
{
    var table: Table
    var flags: [4] u64
    let wide = table.wide[index & 3]
    return flags[index - 1] + wide
}

#test
{
    Swag.require(zeroedLast(0) == 0)
    for i in 1_u64 to 4
    {
        Swag.require(zeroedLast(i) == 0)
        Swag.require(initializedPrevious(i) == i + 4)
        Swag.require(narrowPrevious(i) == cast(u32, i) + 4)
        Swag.require(countOnce(i) == 1)
        Swag.require(behindArray(i) == i + 4 + (i & 1) + 1)
        Swag.require(behindStructure(i) == 0)
    }
}
