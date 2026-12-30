// Returns the number of ways to finish a board, from the columns and the diagonals that are taken.
func place(all, columns, left, right: u32)->s64
{
    if columns == all
    {
        return 1
    }

    var count = 0_s64
    var free  = all & ~(columns | left | right)
    while free != 0
    {
        let bit = free & (0 - #wrap free)
        count += place(all, columns | bit, (left | bit) << 1, (right | bit) >> 1)
        free  &= free - 1
    }

    return count
}

#main
{
    // The size, 14, is only known when the program runs, so no compiler can compute the result: it is 365596.
    Swag.print(place((1_u32 << (13 + cast(u32, Swag.args().count))) - 1, 0, 0, 0), "\n")
}
