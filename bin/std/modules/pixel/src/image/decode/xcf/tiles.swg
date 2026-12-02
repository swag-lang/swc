//! XCF pixel hierarchies and native raw, RLE, and zlib tiles.
#global namespace Xcf

using Swag, Core, Core.Errors

internal const TileSide   = 64_u64
internal const TilePixels = TileSide * TileSide

internal struct TileLevel
{
    table:         u64
    columns, rows: u64
    populated:     bool
}

internal struct Tile
{
    data:        [TilePixels * 16] u8
    pixelStride: u64
    planeStride: u64
}

internal impl TileLevel
{
    func read(bytes: const [..] u8, hierarchy, offsetBytes: u64, width, height: s32, pixelBytes: u64)->TileLevel fail
    {
        if not hierarchy
        {
            fail InvalidFormatError{"XCF layer does not have a pixel hierarchy"}
        }

        var input: Input = {bytes, hierarchy}
        let geometry     = try input.take(12)
        if read32(geometry) != cast(u32, width) or
           read32(geometry + 4) != cast(u32, height) or
           read32(geometry + 8) != pixelBytes
        {
            fail InvalidFormatError{"XCF pixel hierarchy does not match its layer"}
        }

        let level   = try input.offset(offsetBytes)
        let columns = (cast(u64, width) + TileSide - 1) / TileSide
        let rows    = (cast(u64, height) + TileSide - 1) / TileSide
        if not level
        {
            return {0, columns, rows, false}
        }

        input.at = level
        let size = try input.take(8)
        if read32(size) != cast(u32, width) or read32(size + 4) != cast(u32, height)
        {
            fail InvalidFormatError{"XCF first tile level does not match its layer"}
        }

        let table = input.at
        if not (try input.offset(offsetBytes))
        {
            return {table, columns, rows, false}
        }

        if columns * rows + 1 > (bytes.count - table) / offsetBytes
        {
            fail InvalidFormatError{"XCF tile directory is truncated"}
        }

        input.at = table + columns * rows * offsetBytes
        if try input.offset(offsetBytes)
        {
            fail InvalidFormatError{"XCF tile directory lacks its terminator"}
        }

        return {table, columns, rows, true}
    }

    mtd const payload(bytes: const [..] u8, index, stride, maxBytes: u64)->const [..] u8 fail
    {
        var input: Input = {bytes, .table + index * stride}
        let offset       = try input.offset(stride)
        let after        = try input.offset(stride)
        if not offset or (after and (after <= offset or after - offset > maxBytes))
        {
            fail InvalidFormatError{"XCF tile payload is outside its supported extent"}
        }

        let size = after ? after - offset : Math.min(bytes.count - offset, maxBytes)
        return Swag.makeSlice(bytes.buffer + offset, size)
    }
}

internal func maskHierarchy(bytes: const [..] u8, offset, offsetBytes: u64, width, height: s32)->u64 fail
{
    var input: Input = {bytes, offset}
    let size         = try input.take(8)
    if read32(size) != cast(u32, width) or read32(size + 4) != cast(u32, height)
    {
        fail UnsupportedFormatError{"XCF layer and layer mask dimensions differ"}
    }

    try input.skipName()
    while true
    {
        let property = try input.prop()
        if not property.kind
        {
            return try input.offset(offsetBytes)
        }
    }
}

private func decodeRle(source: const [..] u8, target: [*] u8, pixels, pixelBytes: u64) fail
{
    var input: Input = {bytes: source}

    // Each byte position in a pixel is a separate RLE plane.
    for component in pixelBytes
    {
        var output    = target + component * pixels
        var remaining = pixels
        while remaining
        {
            let control  = (try input.take(1))[0]
            let literal  = control >= 128
            let extended = control == 127 or control == 128
            let count    = extended ? cast(u64, read16(try input.take(2))) : (literal ? 256_u64 - control : cast(u64, control) + 1)
            if not count or count > remaining
            {
                fail InvalidFormatError{"XCF RLE packet exceeds its tile channel"}
            }

            if literal
            {
                Memory.copy(output, try input.take(count), count)
            }
            else
            {
                Memory.set(output, (try input.take(1))[0], count)
            }

            output    += count
            remaining -= count
        }
    }
}

internal impl Tile
{
    mtd load(bytes: const [..] u8, level: const *TileLevel, index, pixels, pixelBytes: u64, layout: const *Layout, zlib: *Compress.ZLib?) fail
    {
        let size = pixels * pixelBytes
        .pixelStride = layout.compression == .Rle ? 1 : pixelBytes
        .planeStride = layout.compression == .Rle ? pixels : 1
        if not level.populated
        {
            Memory.clear(.data.buffer, size)
            return
        }

        let source = try level.payload(bytes, index, layout.offsetBytes, TilePixels * pixelBytes * 3 / 2)
        switch layout.compression
        {
        case .Raw:
            if source.count < size
            {
                fail InvalidFormatError{"uncompressed XCF tile is truncated"}
            }

            Memory.copy(.data.buffer, source.buffer, size)

        case .Rle:
            try decodeRle(source, .data.buffer, pixels, pixelBytes)

        case .Zlib:
            let written = try (unwrap zlib).decompressInto(.data[until size], source)
            if written != size
            {
                fail InvalidFormatError{"invalid decompressed XCF tile size"}
            }
        }
    }
}
