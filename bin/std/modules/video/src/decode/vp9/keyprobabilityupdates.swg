//! Format: VP9 compressed key picture header.
//! Role: Reads transform selection and entropy probability changes before tile decoding.
//
#global namespace Vp9
#global internal

using Core.Math

struct KeyProbabilityUpdates
{
    transformMode: u32     // 0 through 3 bound transform size, 4 selects a size in each block.
    transform:     [3, 2, 3] u8     // Transform size minus one, context, tree node.
    coefficient:   [4, 2, 2, 6, 6, 3] u8     // Size, plane, reference, band, context, tree node.
    skip:          [3] u8
}

func readProbabilityUpdate(reader: *RangeReader)->u8 fail
{
    // Zero retains the current probability. A present update stores the coded delta plus one.
    if not (try reader.read(252))
    {
        return 0
    }

    if not (try reader.read(128))
    {
        return cast(u8, (try reader.literal(4)) + 1)
    }

    if not (try reader.read(128))
    {
        return cast(u8, (try reader.literal(4)) + 17)
    }

    if not (try reader.read(128))
    {
        return cast(u8, (try reader.literal(5)) + 33)
    }

    let literal = try reader.literal(7)
    let delta   = literal < 65 ? literal : (literal * 2 - 65 + cast(u32, try reader.read(128)))
    return cast(u8, delta + 65)
}

private func recenter(value, center: u32)->u32
{
    if value > 2 * center
    {
        return value
    }

    return value & 1 ? center - (value + 1) / 2 : center + value / 2
}

func applyProbabilityUpdate(probability, update: u8)->u8
{
    Swag.assert(probability != 0)
    if not update
    {
        return probability
    }

    // VP9 codes distances with every thirteenth value first, starting at seven.
    let index    = cast(u32, update) - 1
    let ordinary = index < 20 ? 0_u32 : index - 19
    let distance = index < 20 ? 7 + 13 * index : min(253_u32, ordinary + (ordinary + 5) / 12)
    let center   = cast(u32, probability) - 1
    return cast(u8, center <= 127 ? 1 + recenter(distance, center) : 255 - recenter(distance, 254 - center))
}

func readKeyProbabilityUpdates(compressedHeader: [..] const u8, lossless: bool)->KeyProbabilityUpdates fail
{
    var reader = try startRangeReader(compressedHeader)
    return try readInitialProbabilityUpdates(ref reader, lossless)
}

func readInitialProbabilityUpdates(reader: *RangeReader, lossless: bool)->KeyProbabilityUpdates fail
{
    var updates: KeyProbabilityUpdates
    if not lossless
    {
        updates.transformMode = try reader.literal(2)
        if updates.transformMode == 3 and try reader.read(128)
        {
            updates.transformMode = 4
        }
    }

    if updates.transformMode == 4
    {
        for size in 3_u64
        {
            for context in 2_u64
            {
                for node in size + 1
                {
                    updates.transform[size, context, node] = try readProbabilityUpdate(reader)
                }
            }
        }
    }

    for size in min(3_u32, updates.transformMode) + 1
    {
        if not (try reader.read(128))
        {
            continue
        }

        for plane in 2_u64
        {
            for reference in 2_u64
            {
                for band in 6_u64
                {
                    for context in band ? 6_u64 : 3_u64
                    {
                        for node in 3_u64
                        {
                            updates.coefficient[size, plane, reference, band, context, node] = try readProbabilityUpdate(reader)
                        }
                    }
                }
            }
        }
    }

    for context in updates.skip.count
    {
        updates.skip[context] = try readProbabilityUpdate(reader)
    }

    return updates
}
