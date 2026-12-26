//! Format: Windows Bitmap (BMP/DIB) decoder component.
//! Supported: Windows and OS/2 headers; 1-, 4-, 8-, 16-, 24-, and 32-bit pixels; palettes, RGB, bitfields, RLE4, RLE8, and either row direction.
//! Not supported: JPEG/PNG-compressed BMP payloads and other compression modes.
//! Role: This file owns RLE4 and RLE8 command decoding.
//
#global #[Swag.StrictSafety]
#global namespace Bmp

using Core, Core.Errors

func decodeRle8(result: *Image, source, palette: [..] const u8, paletteEntrySize, paletteCount: u32) fail
{
    try checkBytes(source, 2)
    let commandEnd = source.count - 1
    let entries    = makePackedPalette(palette, paletteEntrySize, paletteCount)
    let pixels     = result.pixels.toSlice()
    let height     = result.height
    let stride     = cast(u64, result.rowStride)
    var rowEnd     = stride
    var offset: u64
    var y:      s32
    var p:      u64

    while p < commandEnd and y < height
    {
        let count = source[p]
        let value = source[p + 1]
        p += 2

        if count
        {
            // Some encoders pad the last run of a row, which must not reach the next row.
            let visible = Math.min(cast(u64, count), (rowEnd - offset) / 3)

            if value >= paletteCount
            {
                fail InvalidFormatError{"BMP RLE8 index exceeds its palette"}
            }

            let dst = pixels[offset until offset + visible * 3]
            if visible < 4
            {
                let color = entries[value]
                for i in visible
                {
                    writePackedBgr(dst[i * 3 to], color)
                }
            }
            else
            {
                let entry = palette[cast(u64, value) * paletteEntrySize to]
                PackedPixel.fillBgr24Row(entry[until 3], dst)
            }

            offset += visible * 3
            continue
        }

        switch value
        {
        case FILL_RLE_ENDOFLINE:
            offset = rowEnd
            y      += 1
            rowEnd += stride

        case FILL_RLE_ENDOFBITMAP:
            return

        case FILL_RLE_DELTA:
            try checkBytes(source[p to], 2)
            let horizontal = cast(u64, source[p]) * 3
            let dy         = source[p + 1]
            if horizontal > rowEnd - offset or dy > height - y
            {
                fail InvalidFormatError{"BMP run-length offset leaves the image"}
            }

            let vertical = cast(u64, dy) * stride
            offset += horizontal + vertical
            y      += dy
            rowEnd += vertical
            p      += 2

        default:
            let absoluteCount = cast(u32, value)
            let padding       = absoluteCount & 1
            try checkBytes(source[p to], absoluteCount + padding)
            if paletteCount < 256 and not palette8RowFits(source[p to], absoluteCount, paletteCount)
            {
                fail InvalidFormatError{"BMP RLE8 index exceeds its palette"}
            }

            let visible = Math.min(cast(u64, absoluteCount), (rowEnd - offset) / 3)
            if visible
            {
                decodePalette8Row(source[p to], pixels[offset until offset + visible * 3], visible, ref entries)
            }

            p      += absoluteCount + padding
            offset += visible * 3
        }
    }

    // The compressed bitmap is not complete until its explicit end marker is present.
    if p >= commandEnd or source[p] != 0 or source[p + 1] != FILL_RLE_ENDOFBITMAP
    {
        fail InvalidFormatError{"BMP run-length data ends before its end marker"}
    }
}

func rle4Index(value: u8, index: u32)->u32 => cast(u32, ((index & 1) ? (value & 0x0F) : (value >> 4)))

private func fillPalettePair(destination: [..] u8, count: u64, pair: u64)
{
    const RepeatPair = cast(Math.Simd.U8x16, [0_u8, 1, 2, 3, 4, 5, 0, 1, 2, 3, 4, 5, 128, 128, 128, 128])
    let block = Math.Simd.shuffle(cast #bit(Math.Simd.U8x16, Math.Simd.splat(pair)), RepeatPair)
    let whole = count / 4
    for i in whole
    {
        Image.storeLow12(destination[i * 12 until i * 12 + 12], block)
    }

    for i in count & 3
    {
        let color = i & 1 ? pair >> 24 : pair & 0xFF_FFFF
        writePackedBgr(destination[(whole * 4 + i) * 3 to], cast(u32, color))
    }
}

func decodeRle4(result: *Image, source, palette: [..] const u8, paletteEntrySize, paletteCount: u32) fail
{
    try checkBytes(source, 2)
    let commandEnd = source.count - 1
    let entries    = makePackedPalette(palette, paletteEntrySize, paletteCount)
    let pairs      = makePalettePairs(ref entries)
    let pixels     = result.pixels.toSlice()
    let height     = result.height
    let stride     = cast(u64, result.rowStride)
    var rowEnd     = stride
    var offset: u64
    var y:      s32
    var p:      u64

    while p < commandEnd and y < height
    {
        let count = source[p]
        let value = source[p + 1]
        p += 2

        if count
        {
            // Some encoders pad the last run of a row, which must not reach the next row.
            let visible = Math.min(cast(u64, count), (rowEnd - offset) / 3)

            if rle4Index(value, 0) >= paletteCount or
               (count > 1 and rle4Index(value, 1) >= paletteCount)
            {
                fail InvalidFormatError{"BMP RLE4 index exceeds its palette"}
            }

            let dst = pixels[offset until offset + visible * 3]
            fillPalettePair(dst, visible, pairs[value])
            offset += visible * 3
            continue
        }

        switch value
        {
        case FILL_RLE_ENDOFLINE:
            offset = rowEnd
            y      += 1
            rowEnd += stride

        case FILL_RLE_ENDOFBITMAP:
            return

        case FILL_RLE_DELTA:
            try checkBytes(source[p to], 2)
            let horizontal = cast(u64, source[p]) * 3
            let dy         = source[p + 1]
            if horizontal > rowEnd - offset or dy > height - y
            {
                fail InvalidFormatError{"BMP run-length offset leaves the image"}
            }

            let vertical = cast(u64, dy) * stride
            offset += horizontal + vertical
            y      += dy
            rowEnd += vertical
            p      += 2

        default:
            let pixelCount = cast(u32, value)
            let byteCount  = (pixelCount + 1) / 2
            let padding    = byteCount & 1
            try checkBytes(source[p to], byteCount + padding)
            if paletteCount < 16 and not palette4RowFits(source[p to], pixelCount, paletteCount)
            {
                fail InvalidFormatError{"BMP RLE4 index exceeds its palette"}
            }

            let visible = Math.min(cast(u64, pixelCount), (rowEnd - offset) / 3)
            decodePalette4Row(source[p to], pixels[offset until offset + visible * 3], visible, ref entries, ref pairs)

            p      += byteCount + padding
            offset += visible * 3
        }
    }

    // The compressed bitmap is not complete until its explicit end marker is present.
    if p >= commandEnd or source[p] != 0 or source[p + 1] != FILL_RLE_ENDOFBITMAP
    {
        fail InvalidFormatError{"BMP run-length data ends before its end marker"}
    }
}
