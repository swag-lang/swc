#global private

// Compile-time execution runs every partition on the calling thread, which is the one-worker
// case the statement must already answer. The results are therefore the sequential ones.
#test
{
    var seen: [16] u32

    parallel for |ref seen| index in 16
    {
        seen[index] += 1
    }

    for index in 16
    {
        Swag.require(seen[index] == 1)
    }
}

#test
{
    var total = 0_u64

    parallel for |ref total| index in 10 until 20
    {
        total += index
    }

    Swag.require(total == 145)
}

// An inclusive range covers its upper bound.
#test
{
    var total = 0_u64

    parallel for |ref total| index in 1 to 4
    {
        total += index
    }

    Swag.require(total == 10)
}

// An empty range runs no iteration.
#test
{
    var ran = false

    parallel for |ref ran| 0
    {
        ran = true
    }

    Swag.require(not ran)

    parallel for |ref ran| 5 until 5
    {
        ran = true
    }

    Swag.require(not ran)
}

// The bounds take any integer expression, and the index is an index.
#test
{
    let count = 6_s32
    var total = 0_u64

    parallel for |ref total, count| index in count
    {
        total += index * cast(u64, count)
    }

    Swag.require(total == 90)
}

// 'continue' skips one index of the partition.
#test
{
    var total = 0_u64

    parallel for |ref total| index in 10
    {
        if index & 1
        {
            continue
        }
        total += index
    }

    Swag.require(total == 20)
}

// A loop with no capture list captures nothing.
#test
{
    var visited = 0_u32
    let counter = ref visited

    parallel for |counter| 4
    {
        deref counter += 1
    }

    Swag.require(visited == 4)
}

// Nested statements keep their own index.
#test
{
    var grid: [4] u32

    parallel for |ref grid| row in 4
    {
        parallel for |ref grid, row| 3
        {
            grid[row] += 1
        }
    }

    for row in 4
    {
        Swag.require(grid[row] == 3)
    }
}
