#global #[Swag.StrictSafety]
#global internal
#global namespace Metafile

using Core

// Reads the little-endian values of one record. A read past the end gives zero and marks the record as short, so a
// damaged record can never reach the bytes of its neighbours.
struct RecordReader
{
    bytes: [..] const u8
    at:    u64
    short: bool
}

impl RecordReader
{
    mtd const remaining()->u64 => .at < .bytes.count ? .bytes.count - .at : 0_u64

    mtd skip(count: u64)
    {
        if count > .remaining()
        {
            .short = true
            .at    = .bytes.count
            return
        }

        .at += count
    }

    mtd readU8()->u8
    {
        if not .remaining()
        {
            .short = true
            return 0
        }

        .at += 1
        return .bytes[.at - 1]
    }

    mtd readU16()->u16
    {
        if .remaining() < 2
        {
            .skip(2)
            return 0
        }

        .at += 2
        return Math.make16(.bytes[.at - 1], .bytes[.at - 2])
    }

    mtd readU32()->u32
    {
        if .remaining() < 4
        {
            .skip(4)
            return 0
        }

        .at += 4
        return Math.make32(.bytes[.at - 1], .bytes[.at - 2], .bytes[.at - 3], .bytes[.at - 4])
    }

    mtd readS16()->s16  => cast #bit(s16, .readU16())
    mtd readS32()->s32  => cast #bit(s32, .readU32())
    mtd readReal()->f64 => cast(f64, cast #bit(f32, .readU32()))

    // Two coordinates, saved as 16-bit or 32-bit integers.
    mtd readPoint(wide: bool)->Spot
    {
        let x = wide ? cast(f64, .readS32()) : cast(f64, .readS16())
        let y = wide ? cast(f64, .readS32()) : cast(f64, .readS16())
        return {x, y}
    }

    // Left, top, right and bottom, as 32-bit integers.
    mtd readBox()->Box
    {
        let from = .readPoint(true)
        let last = .readPoint(true)
        return {from.x, from.y, last.x, last.y}
    }

    // The `count` bytes at `offset` of the record, or nothing when they do not fit.
    mtd const slice(offset, count: u64)->[..] const u8
    {
        if offset > .bytes.count or count > .bytes.count - offset
        {
            return []
        }

        return .bytes[offset until offset + count]
    }
}
