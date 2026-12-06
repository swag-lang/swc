#global private

// An `or` whose right side opens on a test of the same value that the left
// test excludes keeps one branch, on that second test. The right side still
// runs only where that test holds, so the cell pointer below is read only when
// the count is 2, and the null passed for every other count is never loaded.

#[Swag.Optimize(true), Swag.NoInline]
func lives(neighbours: u8, cell: maybe [*] const u8)->u8 => (neighbours == 3 or (neighbours == 2 and cell![0] != 0)) ? 1 : 0

#[Swag.Optimize(true), Swag.NoInline]
func flagged(width: u64, text: maybe [*] const u8)->bool => width == 4 or (width == 1 and text![0] == '1')

#[Swag.Optimize(true), Swag.NoInline]
func outerOrMarked(value: s32, marks: maybe [*] const u8)->bool => value < -10 or (value > 20 and marks![value - 21] != 0)

// The tests meet at 5: the left one decides alone there.
#[Swag.Optimize(true), Swag.NoInline]
func lowOrMarked(value: u32, mark: maybe [*] const u8)->bool => value <= 5 or (value >= 5 and value < 8 and mark![0] != 0)

#test
{
    let alive = 1_u8
    let dead  = 0_u8
    for n in 0 to 8
    {
        let count = cast(u8, n)
        if count == 2
        {
            Swag.require(lives(count, ref alive) == 1)
            Swag.require(lives(count, ref dead) == 0)
        }
        else
        {
            Swag.require(lives(count, null) == (count == 3 ? 1 : 0))
        }
    }

    let one  = cast(u8, '1')
    let zero = cast(u8, '0')
    Swag.require(flagged(4, null))
    Swag.require(flagged(1, ref one))
    Swag.require(not flagged(1, ref zero))
    Swag.require(not flagged(0, null))
    Swag.require(not flagged(2, null))

    let marks = [1_u8, 0, 1]
    for v in -12 to 25
    {
        let value    = cast(s32, v)
        let expected = value < -10 or (value > 20 and value < 24 and marks[value - 21] != 0)
        let table    = value > 20 and value < 24 ? ref marks[0] : null
        if value <= 20 or table
        {
            Swag.require(outerOrMarked(value, table) == expected)
        }
    }

    for v in 0 to 10
    {
        let value = cast(u32, v)
        if value < 5 or value >= 8
        {
            Swag.require(lowOrMarked(value, null) == (value <= 5))
        }
        else
        {
            Swag.require(lowOrMarked(value, ref alive) == true)
            Swag.require(lowOrMarked(value, ref dead) == (value == 5))
        }
    }
}
