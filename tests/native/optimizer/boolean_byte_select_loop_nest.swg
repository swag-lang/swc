#global private
using Swag

// A Game of Life step stores `alive ? 1 : 0` as a byte inside guarded loops
// nested three deep. The byte the short-circuit test merges is both widened
// for a select and tested again for the stored value; the inverted map stores
// its complement. A blinker flips between a column and a row.

#[Swag.NoInline]
func stepLife(grid, next: [..] u8, w, h: u64, steps: u32, inverted: bool)
{
    for _ in steps
    {
        for y in 1 until h - 1
        {
            for x in 1 until w - 1
            {
                let p = y * w + x
                let n = grid[p - w - 1] + grid[p - w] + grid[p - w + 1] + grid[p - 1] + grid[p + 1] + grid[p + w - 1] + grid[p + w] + grid[p + w + 1]
                if inverted
                {
                    next[p] = (n == 3 or (n == 2 and grid[p] != 0)) ? 0 : 1
                }
                else
                {
                    next[p] = (n == 3 or (n == 2 and grid[p] != 0)) ? 1 : 0
                }
            }
        }

        for i in w * h
        {
            grid[i] = next[i]
        }
    }
}

#test
{
    var grid: [25] u8
    var next: [25] u8
    grid[7]  = 1
    grid[12] = 1
    grid[17] = 1

    stepLife(grid, next, 5, 5, 1, false)
    Swag.require(grid[11] == 1 and grid[12] == 1 and grid[13] == 1)
    Swag.require(grid[7] == 0 and grid[17] == 0)

    stepLife(grid, next, 5, 5, 1, false)
    Swag.require(grid[7] == 1 and grid[12] == 1 and grid[17] == 1)
    Swag.require(grid[11] == 0 and grid[13] == 0)

    var count = 0
    for i in 25
    {
        count += grid[i]
    }
    Swag.require(count == 3)

    stepLife(grid, next, 5, 5, 1, true)
    Swag.require(grid[11] == 0 and grid[12] == 0 and grid[13] == 0)
    Swag.require(grid[7] == 1 and grid[6] == 1 and grid[0] == 0)
}
