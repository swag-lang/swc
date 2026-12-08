#global private

// Counting an unsigned comparison of computed values, up or down, adds or
// subtracts its carry. `a > b` and `a <= b` compare with the operands swapped; the counts
// must match at the equal value and at both ends of the range.

#[Swag.Optimize(true), Swag.NoInline]
func countAbove(steps: u64, stride: u64, limit: u64)->u32
{
    var count = 0_u32
    for i in steps
    {
        let value = i * stride
        if value > limit
        {
            count += 1
        }
    }
    return count
}

#[Swag.Optimize(true), Swag.NoInline]
func countBelowOrEqual(steps: u64, stride: u64, limit: u64)->u32
{
    var count = 0_u32
    for i in steps
    {
        let value = i * stride
        if value <= limit
        {
            count += 1
        }
    }
    return count
}

#[Swag.Optimize(true), Swag.NoInline]
func countBelow(steps: u64, stride: u64, limit: u64)->u32
{
    var count = 0_u32
    for i in steps
    {
        let value = i * stride
        if value < limit
        {
            count += 1
        }
    }
    return count
}

#[Swag.Optimize(true), Swag.NoInline]
func countAboveOrEqual(steps: u64, stride: u64, limit: u64)->u32
{
    var count = 0_u32
    for i in steps
    {
        let value = i * stride
        if value >= limit
        {
            count += 1
        }
    }
    return count
}

#[Swag.Optimize(true), Swag.NoInline]
func removeAbove(steps: u64, stride: u64, limit: u64, start: u32)->u32
{
    var count = start
    for i in steps
    {
        let value = i * stride
        if value > limit
        {
            count -= 1
        }
    }
    return count
}

#[Swag.Optimize(true), Swag.NoInline]
func removeBelowOrEqual(steps: u64, stride: u64, limit: u64, start: u32)->u32
{
    var count = start
    for i in steps
    {
        let value = i * stride
        if value <= limit
        {
            count -= 1
        }
    }
    return count
}

#[Swag.Optimize(true), Swag.NoInline]
func removeBelow(steps: u64, stride: u64, limit: u64, start: u32)->u32
{
    var count = start
    for i in steps
    {
        let value = i * stride
        if value < limit
        {
            count -= 1
        }
    }
    return count
}

#[Swag.Optimize(true), Swag.NoInline]
func removeAboveOrEqual(steps: u64, stride: u64, limit: u64, start: u32)->u32
{
    var count = start
    for i in steps
    {
        let value = i * stride
        if value >= limit
        {
            count -= 1
        }
    }
    return count
}

#test
{
    // Values 0, 3, ..., 27.
    Swag.require(countAbove(10, 3, 12) == 5)
    Swag.require(countBelowOrEqual(10, 3, 12) == 5)
    Swag.require(countBelow(10, 3, 12) == 4)
    Swag.require(countAboveOrEqual(10, 3, 12) == 6)
    Swag.require(countAbove(10, 3, 0xFFFFFFFF_FFFFFFFF) == 0)
    Swag.require(countBelowOrEqual(10, 3, 0xFFFFFFFF_FFFFFFFF) == 10)
    Swag.require(countBelow(10, 3, 0) == 0)
    Swag.require(countAboveOrEqual(10, 3, 0) == 10)
    Swag.require(removeAbove(10, 3, 12, 10) == 5)
    Swag.require(removeBelowOrEqual(10, 3, 12, 10) == 5)
    Swag.require(removeBelow(10, 3, 12, 10) == 6)
    Swag.require(removeAboveOrEqual(10, 3, 12, 10) == 4)
    Swag.require(removeAbove(10, 3, 0xFFFFFFFF_FFFFFFFF, 10) == 10)
    Swag.require(removeBelowOrEqual(10, 3, 0xFFFFFFFF_FFFFFFFF, 10) == 0)
}
