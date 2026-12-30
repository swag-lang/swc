#global #[Swag.StrictSafety]
#global private

// A strict table forgets its keys at once, and keeps the last number of each one.
#test
{
    var table: Semantic.MarkTable
    const Count = 1000_u64
    for turn in 3_u64
    {
        table.clear()
        Swag.require(not table.contains(0))
        for i in Count
        {
            table.set(i << 32 | turn, i)
            table.set(i << 32 | turn, i + turn)
        }

        Swag.require(table.count == Count)
        for i in Count
        {
            Swag.require(table.find(i << 32 | turn) == i + turn)
            Swag.require(turn == 0 or not table.contains(i << 32 | (turn - 1)))
        }
    }
}
