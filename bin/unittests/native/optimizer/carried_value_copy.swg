#global private

struct Node
{
    key:  u64
    val:  u64
    next: maybe *const Node
}

// The next node is loaded straight into the carried pointer.
#[Swag.NoInline]
func findValue(first: maybe *const Node, key: u64)->u64
{
    var node = first
    while node
    {
        if node.key == key
        {
            return node.val
        }

        node = node.next
    }

    return 0
}

// The sum is stored after it becomes the carried value.
#[Swag.NoInline]
func prefixSum(values: [..] u32)
{
    var sum = 0_u32
    for i in values.count
    {
        sum       += values[i]
        values[i] = sum
    }
}

// The previous sum is read again after the new one exists.
#[Swag.NoInline]
func storePairs(values: [..] u32)
{
    var sum = 1_u32
    for i in values.count
    {
        let next = sum + values[i]
        values[i] = next ^ sum
        sum       = next
    }
}

// The truncated value is the one carried.
#[Swag.NoInline]
func truncatedWalk(steps: [..] const u64)->u64
{
    var at = 0_u64
    for step in steps
    {
        let wide = at + step
        at = wide & 0xFFFFFFFF
    }

    return at
}

#test
{
    let last   = Node{3, 30, null}
    let middle = Node{2, 20, ref last}
    let first  = Node{1, 10, ref middle}
    Swag.require(findValue(ref first, 1) == 10)
    Swag.require(findValue(ref first, 2) == 20)
    Swag.require(findValue(ref first, 3) == 30)
    Swag.require(findValue(ref first, 4) == 0)
    Swag.require(findValue(null, 1) == 0)
}

#test
{
    for count in 0 to 9
    {
        var sums:  [9] u32
        var pairs: [9] u32
        for i in 9
        {
            sums[i]  = 0x0FFFFFF1_u32 + cast(u32, i * 3)
            pairs[i] = sums[i]
        }

        let source = sums
        prefixSum(sums[0 until count])
        storePairs(pairs[0 until count])

        var sum   = 0_u32
        var carry = 1_u32
        for i in 9
        {
            if i >= count
            {
                Swag.require(sums[i] == source[i])
                Swag.require(pairs[i] == source[i])
                continue
            }

            sum += source[i]
            Swag.require(sums[i] == sum)
            Swag.require(pairs[i] == ((carry + source[i]) ^ carry))
            carry += source[i]
        }
    }
}

#test
{
    let steps = [0xFFFFFFFF_u64, 1, 0x100000005, 7, 0xFFFFFFFF00000000]
    Swag.require(truncatedWalk(steps) == 12)
    Swag.require(truncatedWalk(steps[0 to 0]) == 0xFFFFFFFF)
}
