#global private
#global #[Swag.Safety(.Overflow, false)]
using Swag

// `colors[i] = Table[offset + coded[i]]` reads a table at an index that is the sum of a loop
// invariant and a loaded value. That is a gather, not an elementwise loop: the sum stops being an
// invariant once it adds the loaded value, so the lookup must read the table at every element
// instead of at the invariant offset. The neighbors, which add the same lane but store the sum
// itself, may still run in vector groups. Short rows, remainders and nested loops must agree with
// a loop that calls a function per element, which stays scalar.

const N = 100
const Table: [48] u32 = [
    7, 11, 13, 17, 19, 23, 29, 31, 37, 41, 43, 47, 53, 59, 61, 67,
    71, 73, 79, 83, 89, 97, 101, 103, 107, 109, 113, 127, 131, 137, 139, 149,
    151, 157, 163, 167, 173, 179, 181, 191, 193, 197, 199, 211, 223, 227, 229, 233
    ]
const Levels: [5] u32 = [0, 3, 5, 7, 9]

#[Swag.NoInline]
func lookup(offset: u32, coded: u32)->u32 => Table[offset + coded]

#[Swag.NoInline]
func gather(offset: u32, coded, colors: [*] u32, count: u32)
{
    for index in count
    {
        colors[index] = Table[offset + coded[index]]
    }
}

#[Swag.NoInline]
func gatherUntil(level, count: u32, coded, colors: [*] u32)
{
    var offset = 0_u32
    for earlier in 1 until level
    {
        offset += Levels[earlier]
    }

    for index in count
    {
        colors[index] = Table[offset + coded[index]]
    }
}

#[Swag.NoInline]
func gatherRows(offset: u32, rows, columns: u32, coded, colors: [*] u32)
{
    for row in rows
    {
        for column in columns
        {
            let at = row * columns + column
            colors[at] = Table[offset + coded[at]]
        }
    }
}

#[Swag.NoInline]
func gatherWhile(offset: u32, coded, colors: [*] u32, count: u32)
{
    var index = 0_u32
    while index < count
    {
        colors[index] = Table[offset + coded[index]]
        index         += 1
    }
}

#[Swag.NoInline]
func shifted(offset: u32, coded, colors: [*] u32, count: u32)
{
    for index in count
    {
        colors[index] = offset + coded[index]
    }
}

func fill(values: [*] u32, count: u32)
{
    var seed = 12345_u32
    for index in count
    {
        seed = seed * 1103515245 + 12345
        values[index] = (seed >> 16) % 24
    }
}

// Every length around the group sizes, for several offsets that keep the lookups inside the table.
#test
{
    var coded, colors, expected: [N] u32
    fill(coded.buffer, N)
    for step in 4_u32
    {
        let offset = step * 8
        for count in N + 1
        {
            for index in N
            {
                colors[index]   = 0xFFFF_FFFF
                expected[index] = 0xFFFF_FFFF
            }

            for index in count
            {
                expected[index] = lookup(offset, coded[index])
            }

            gather(offset, coded.buffer, colors.buffer, count)
            for index in N
            {
                Swag.require(colors[index] == expected[index])
            }

            for index in N
            {
                colors[index] = 0xFFFF_FFFF
            }

            gatherWhile(offset, coded.buffer, colors.buffer, count)
            for index in N
            {
                Swag.require(colors[index] == expected[index])
            }
        }
    }
}

// The offset comes from a loop that runs just before: `for earlier in 1 until level`.
#test
{
    var coded, colors: [N] u32
    fill(coded.buffer, N)
    for level in 5_u32
    {
        var offset = 0_u32
        for earlier in 1 until level
        {
            offset += Levels[earlier]
        }

        for index in N
        {
            colors[index] = 0xFFFF_FFFF
        }

        gatherUntil(level, N, coded.buffer, colors.buffer)
        for index in N
        {
            Swag.require(colors[index] == lookup(offset, coded[index]))
        }
    }
}

// A nest whose inner trip count is short.
#test
{
    var coded, colors: [N] u32
    fill(coded.buffer, N)
    for index in N
    {
        colors[index] = 0xFFFF_FFFF
    }

    gatherRows(9, 3, 29, coded.buffer, colors.buffer)
    for index in 3 * 29
    {
        Swag.require(colors[index] == lookup(9, coded[index]))
    }

    Swag.require(colors[3 * 29] == 0xFFFF_FFFF)
}

// The same added lane stored as it is: the loop may run in vector groups and must still be exact.
#test
{
    var coded, colors: [N] u32
    fill(coded.buffer, N)
    for count in N + 1
    {
        shifted(9, coded.buffer, colors.buffer, count)
        for index in count
        {
            Swag.require(colors[index] == 9 + coded[index])
        }
    }
}
