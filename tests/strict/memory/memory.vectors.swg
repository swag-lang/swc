#global #[Swag.StrictSafety]
#global private
using Core

// Right: the numbers of a vector are no address.

#[Swag.Trusted("The caller gives blocks that are large enough")]
public func shuffles(destination: [*] #simd [8] u32, one, two: #simd [8] u32)
{
    const Low: #simd [8] u32 = [0, 1, 2, 3, 4, 5, 6, 7]
    let first  = Swag.vecShuffle2(one, two, Low)
    let second = first + two
    destination[0] = Swag.vecShuffle2(first, second, Low)
    destination[1] = first
}

#[Swag.Trusted("The caller gives blocks that are large enough")]
public func shufflesRows(rows: [..] const u8, destination: [*] u32)
{
    var loaded: [2] #simd [8] u32
    let bytes = rows.buffer
    loaded[0] = deref cast(*const #simd [8] u32, bytes)
    loaded[1] = loaded[0] + loaded[0]
    let into = cast([*] #simd [8] u32, destination)
    into[0] = Swag.vecShuffle2(loaded[0], loaded[1], loaded[0])
}

alias Wide = #simd [8] u32

struct Scratch
{
    rows:   [8] Wide
    leaves: [4][8] u32
}

#[Swag.Trusted("The caller gives blocks that are large enough")]
public func fillsRows(bytes: [*] const u8, scratch: *Scratch)
{
    let base = cast([*] const Wide, bytes)
    for half in 2
    {
        let row = base + half
        spreads(row[0], row[1], ref scratch.rows[half])
    }

    let output = cast([*] Wide, ref scratch.leaves[0][0])
    spreads(scratch.rows[0], scratch.rows[1], output)
}

#[Swag.Mixin]
#[Swag.Trusted("The caller gives blocks that are large enough")]
func spreads(one, two: Wide, destination: [*] Wide)
{
    scope
    {
        const Low = cast(Wide, [0_u32, 8, 1, 9, 4, 12, 5, 13])
        let first  = Swag.vecShuffle2(one, two, Low)
        let second = Swag.vecShuffle2(two, one, Low)
        destination[0] = Swag.vecShuffle2(first, second, Low)
        destination[1] = Swag.vecShuffle2(second, first, Low)
    }
}

#[Swag.Trusted("The caller gives blocks that are large enough")]
public func fillsBytes(bytes: *const void, output: *void)
{
    let base = cast([*] const Wide, bytes)
    let rows = cast([*] Wide, output)
    for i in 4
    {
        spreads(base[2 * i], base[2 * i + 1], rows + 2 * i)
    }
}

#[Swag.Trusted("The caller gives blocks that are large enough")]
public func adds(output: *void)
{
    let rows = cast([*] Wide, output)
    rows[1] = rows[0] + rows[2]
}
