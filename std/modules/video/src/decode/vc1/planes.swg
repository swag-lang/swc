#global #[Swag.StrictSafety]
//! Format: VC-1 (SMPTE ST 421) decoder component.
//! Supported: The seven codings of a bit plane, section 8.7.
//! Not supported: This file does not know what a plane stands for.
//! Role: This file owns the flags that a picture header states for every macroblock.
//
#global namespace Vc1
#global internal

using Core, Core.Errors

using Mpeg2

private enum PlaneMode
{
    Raw
    Pairs               // Norm-2.
    PairDifferences     // Diff-2.
    Tiles               // Norm-6.
    TileDifferences     // Diff-6.
    Rows                // Rowskip.
    Columns             // Colskip.
}

// One flag for every macroblock of a picture.
struct BitPlane
{
    flags: Array!{u8}
    isRaw: bool     // Each macroblock carries its flag itself.
}

impl BitPlane
{
    // Makes a plane whose flags are all clear.
    mtd clear(count: u64)
        where ends .flags
    {
        .isRaw = false
        .flags.resize(count)
        Slice.clear(.flags.toSlice())
    }

    // Returns the flag of the macroblock `index`, which `bits` reads the header of.
    #[Swag.Inline]
    mtd const flag(bits: *Mpeg2.BitReader, index: u64)->bool => .isRaw ? bits.flag() : .flags[index] != 0

    mtd read(bits: *Mpeg2.BitReader, tiles: *const CodeTable, width, height: u64) fail
        where ends .flags
    {
        .clear(width * height)
        let isInverted = bits.flag()
        let mode       = readMode(bits)
        .isRaw = mode == .Raw
        switch mode
        {
        case .Raw:
            return

        case .Pairs, .PairDifferences:
            .readPairs(bits)

        case .Tiles, .TileDifferences:
            try .readTiles(bits, tiles, width, height)

        case .Rows:
            for row in height
            {
                .readLine(bits, row * width, 1, width)
            }

        case .Columns:
            for column in width
            {
                .readLine(bits, column, width, height)
            }
        }

        if bits.overran()
        {
            fail InvalidFormatError{"VC-1 picture header ends inside a bit plane"}
        }

        let invert = isInverted ? 1_u8 : 0_u8
        if mode == .PairDifferences or mode == .TileDifferences
        {
            .integrate(width, height, invert)
        }
        else if invert
        {
            for ref flag in .flags
            {
                deref flag ^= 1
            }
        }
    }

    // Table 69.
    private func readMode(bits: *Mpeg2.BitReader)->PlaneMode
    {
        if bits.flag()
        {
            return bits.flag() ? .Tiles : .Pairs
        }

        switch bits.read(2)
        {
        case 1:  return .PairDifferences
        case 2:  return .Rows
        case 3:  return .Columns
        default: return bits.flag() ? .TileDifferences : .Raw
        }
    }

    // Table 80.
    private mtd readPairs(bits: *Mpeg2.BitReader)
    {
        var at = .flags.count & 1
        if at
        {
            .flags[0] = cast(u8, bits.read(1))
        }

        while at < .flags.count and not bits.overran()
        {
            if bits.flag()
            {
                let isBoth = bits.flag()
                let isLast = not isBoth and bits.flag()
                .flags[at]     = isLast ? 0 : 1
                .flags[at + 1] = isBoth or isLast ? 1 : 0
            }

            at += 2
        }
    }

    // Reads the flags of a row or a column, which one bit skips when they are all clear.
    private mtd readLine(bits: *Mpeg2.BitReader, start, step, count: u64)
    {
        if bits.overran() or not bits.flag()
        {
            return
        }

        for index in count
        {
            .flags[start + index * step] = cast(u8, bits.read(1))
        }
    }

    // Figures 89 and 90.
    private mtd readTiles(bits: *Mpeg2.BitReader, tiles: *const CodeTable, width, height: u64) fail
    {
        let isTall     = height % 3 == 0 and width % 3 != 0
        let tileWidth  = isTall ? 2_u64 : 3_u64
        let tileHeight = isTall ? 3_u64 : 2_u64
        let left       = width % tileWidth
        let top        = height % tileHeight
        var row        = top
        while row < height and not bits.overran()
        {
            var column = left
            while column < width
            {
                let tile = tiles.read(bits)
                if tile < 0
                {
                    fail InvalidFormatError{"VC-1 bit plane has an invalid code"}
                }

                for index in 6_u64
                {
                    let at = (row + index / tileWidth) * width + column + index % tileWidth
                    .flags[at] = cast(u8, (tile >> cast(u32, index)) & 1)
                }

                column += tileWidth
            }

            row += tileHeight
        }

        for column in left
        {
            .readLine(bits, column, width, height)
        }

        for line in top
        {
            .readLine(bits, line * width + left, 1, width - left)
        }
    }

    // Undoes the prediction of every flag from its neighbours, section 8.7.3.8.
    private mtd integrate(width, height: u64, first: u8)
    {
        for row in height
        {
            for column in width
            {
                let at        = row * width + column
                var predicted = first
                if column
                {
                    predicted = .flags[at - 1]
                    if row and .flags[at - width] != predicted
                    {
                        predicted = first
                    }
                }
                else if row
                {
                    predicted = .flags[at - width]
                }

                .flags[at] ^= predicted
            }
        }
    }
}
