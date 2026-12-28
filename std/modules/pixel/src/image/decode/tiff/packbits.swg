//! Format: Tagged Image File Format (TIFF) decoder component.
//! Supported: PackBits literal and repeat packets, including direct bottom-up output.
//! Role: This file owns PackBits block expansion.
//
#global namespace Tiff
#global #[Swag.StrictSafety]

using Core, Core.Errors

// One PackBits packet: a literal range of the source, or one byte to repeat.
private struct Packet
{
    place:   u64     // Where its first byte is in the source.
    count:   u64     // Decoded bytes, or zero without a packet.
    literal: bool
}

// Reads the packet at `place`, which decodes to `remaining` bytes at most.
#[Swag.Inline]
private func readPacket(src: [..] const u8, place, remaining: u64)->Packet fail
{
    if place >= src.count
    {
        fail InvalidFormatError{"invalid source buffer"}
    }

    let header = cast(s32, cast #bit(s8, src[place]))
    if header == -128
    {
        return {place + 1, 0, false}
    }

    let literal = header >= 0
    let count   = cast(u64, (literal ? header + 1 : 1 - header))
    if count > remaining or (literal ? count : 1_u64) > src.count - place - 1
    {
        fail InvalidFormatError{"invalid source buffer"}
    }

    return {place + 1, count, literal}
}

private func unpackBitsRun!{SHORT_RUNS: bool}(dst: [..] u8, src: [..] const u8) fail
{
    var output, place: u64
    while output < dst.count
    {
        let packet = try readPacket(src, place, dst.count - output)
        place = packet.place
        if not packet.count
        {
            continue
        }

        if packet.literal
        {
            Slice.copy(dst[output until output + packet.count], src[place until place + packet.count])
            place += packet.count
        }
        else
        {
            if SHORT_RUNS and packet.count <= 8 and dst.count - output >= 8
            {
                // Later packets overwrite the extra bytes inside this strip.
                Slice.storeAt(dst, output, cast(u64, src[place]) * 0x0101_0101_0101_0101_u64)
            }
            else
            {
                Slice.fill(dst[output until output + packet.count], src[place])
            }

            place += 1
        }

        output += packet.count
    }
}

// Decodes literal and repeated PackBits packets, which fill `dst`.
func unpackBits(dst: [..] u8, src: [..] const u8) fail
{
    // Short repeats store two to eight output bytes in two source bytes.
    // Use the word fill when those packets could dominate the strip.
    if src.count < dst.count and src.count >= dst.count / 4
    {
        try unpackBitsRun!{true}(dst, src)
    }
    else
    {
        try unpackBitsRun!{false}(dst, src)
    }
}

// Decodes the packets of a strip, whose first row is the last one of `tile`. A packet that crosses a source row is split between the
// two rows of the tile.
func unpackBitsBottomUp(tile: Swag.Tile!{u8}, src: [..] const u8) fail
{
    var place:  u64
    var packet: Packet
    for y in reversed(tile.count())
    {
        let row = tile[y]
        var x: u64
        while x < row.count
        {
            if not packet.count
            {
                packet = try readPacket(src, place, y * row.count + row.count - x)
                place  = packet.place + (packet.literal ? packet.count : 1_u64)
                if not packet.count
                {
                    place = packet.place
                    continue
                }
            }

            let size = Math.min(packet.count, row.count - x)
            if packet.literal
            {
                Slice.copy(row[x until x + size], src[packet.place until packet.place + size])
                packet.place += size
            }
            else
            {
                Slice.fill(row[x until x + size], src[packet.place])
            }

            x += size
            packet.count -= size
        }
    }
}
