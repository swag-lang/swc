#global private

// A loop that reads the element its previous trip wrote carries that element in a
// register, whatever its width. A row that another pointer also writes is read again.

#[Swag.NoInline]
func editDistance(a, b: [..] const u8, row: [*] u32)->u32
{
    for j in b.count + 1
    {
        row[j] = cast(u32, j)
    }

    for i in a.count
    {
        var diag = row[0]
        row[0]   = cast(u32, i + 1)
        for j in b.count
        {
            let cost   = a[i] == b[j] ? 0_u32 : 1_u32
            let up     = row[j + 1]
            row[j + 1] = Swag.min(Swag.min(up + 1, row[j] + 1), diag + cost)
            diag       = up
        }
    }

    return row[b.count]
}

// The carried element of each narrow width, folded back to that width before it is stored.
#[Swag.NoInline]
func mixBytes(values: [*] u8, count: u64)
{
    for i in count
    {
        values[i + 1] ^= cast(u8, (cast(u32, values[i]) * 3) & 0xFF)
    }
}

#[Swag.NoInline]
func mixWords(values: [*] u16, count: u64)
{
    for i in count
    {
        values[i + 1] ^= cast(u16, (cast(u32, values[i]) * 3) & 0xFFFF)
    }
}

#[Swag.NoInline]
func smooth(values: [*] f32, count: u64)
{
    for i in count
    {
        values[i + 1] = values[i] * 0.5 + values[i + 1]
    }
}

#[Swag.NoInline]
func addShared(row, other: [*] u32, count: u64)->u32
{
    var sum = 0_u32
    for i in count
    {
        let next   = row[i] + 1
        row[i + 1] = next
        other[i]   = 100
        sum        += next
    }

    return sum
}

#test
{
    let a = cast([..] const u8, "kitten sat on the mat")
    let b = cast([..] const u8, "sitting on a new mat")
    var row: [32] u32
    Swag.require(editDistance(a[0 until 6], b[0 until 7], row.buffer) == 3)
    Swag.require(editDistance(a, a, row.buffer) == 0)
    Swag.require(editDistance(a, b[0 until 0], row.buffer) == a.count)
    Swag.require(editDistance(a[0 until 0], b, row.buffer) == b.count)
}

#test
{
    var bytes: [21] u8
    var words: [21] u16
    var narrow = 0_u64
    var wide   = 0_u64
    for i in 21
    {
        bytes[i] = cast(u8, i * 11 + 1)
        words[i] = cast(u16, i * 2500 + 1)
    }

    mixBytes(bytes.buffer, 20)
    mixWords(words.buffer, 20)
    for i in 21_u64
    {
        narrow = i == 0 ? 1 : ((narrow * 3) & 0xFF) ^ (i * 11 + 1)
        wide   = i == 0 ? 1 : ((wide * 3) & 0xFFFF) ^ (i * 2500 + 1)
        Swag.require(bytes[i] == narrow)
        Swag.require(words[i] == wide)
    }
}

#test
{
    var values: [9] f32 = [8, 0, 0, 0, 1, 0, 0, 0, 2]
    smooth(values.buffer, 8)
    Swag.require(values == [8.0_f32, 4, 2, 1, 1.5, 0.75, 0.375, 0.1875, 2.09375])

    // The other pointer writes the element the next trip reads.
    var shared: [10] u32
    Swag.require(addShared(shared.buffer, shared.buffer + 1, 8) == 1 + 7 * 101)

    var apart: [10] u32
    var other: [10] u32
    Swag.require(addShared(apart.buffer, other.buffer, 8) == 36)
    Swag.require(apart[8] == 8 and other[7] == 100)
}
