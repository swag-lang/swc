#global private

// An explicit count counts pointees: a pointee that is an array is initialized whole.
#test
{
    func clearRows(rows: [*] [3] u32, count: u64)
    {
        Swag.init(rows, count)
    }

    var rows: [4] [3] u32
    for ref row in rows
    {
        deref row = [7, 7, 7]
    }

    clearRows(ref rows[0], 2)
    for y in 4
    {
        for x in 3
        {
            Swag.require(rows[y][x] == (y < 2 ? 0_u32 : 7_u32))
        }
    }

    // A count known at compile time takes another path.
    let last: [*] [3] u32 = ref rows[3]
    Swag.init(last, 1)
    Swag.require(rows[2][0] == 7 and rows[2][2] == 7)
    Swag.require(rows[3][0] == 0 and rows[3][1] == 0 and rows[3][2] == 0)
}
