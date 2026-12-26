#global namespace Jbig2

using Core, Core.Errors

// Splits a dictionary height class into packed rows, including symbols which start mid-byte.
private func splitHeightClass(bitmap: [..] const u8, width, height: u32, symbols: [..] SymbolBitmap)
{
    let stride = (cast(u64, width) + 7) / 8
    var x: u64
    for ref symbol in symbols
    {
        let bytes = (cast(u64, symbol.width) + 7) / 8
        let shift = cast(u32, x & 7)
        symbol.samples.resize(bytes * height)
        for row in height
        {
            let from = (cast(u64, row) * stride) + x / 8
            let dest = symbol.samples.toSlice()[row * bytes until (row + 1) * bytes]
            for column in bytes
            {
                let left  = bitmap[from + column]
                let right = (x / 8 + column + 1 < stride) ? bitmap[from + column + 1] : 0_u8
                dest[column] = (left << shift) | (shift ? right >> (8 - shift) : 0_u8)
            }

            let tail = symbol.width & 7
            if tail
            {
                dest[bytes - 1] &= 0xFF_u8 << (8 - tail)
            }
        }

        x += symbol.width
    }
}

internal func decodeHuffmanDictionary(input: *ByteStream, flags: u16, pixelBudget: *u64, decodeMmr: maybe func||([..] const u8, u32, u32)->Array!{u8} fail)->Array!{SymbolBitmap} fail
{
    let heightTable = (flags >> 2) & 3
    let widthTable  = (flags >> 4) & 3
    if flags & 0xE342 or heightTable > 1 or widthTable > 1
    {
        fail UnsupportedFormatError{"JBIG2 Huffman dictionary needs direct symbols and standard tables"}
    }

    let exported = try input.readBigEndian!{u32}()
    let count    = try input.readBigEndian!{u32}()
    if exported > count or count > MaxSymbols
    {
        fail InvalidFormatError{"JBIG2 symbol dictionary has invalid counts"}
    }

    let heightRanges = heightTable ? cast([..] const HuffmanRange, HuffmanB5) : cast([..] const HuffmanRange, HuffmanB4)
    let widthRanges  = widthTable ? cast([..] const HuffmanRange, HuffmanB3) : cast([..] const HuffmanRange, HuffmanB2)
    let heights      = #move try HuffmanTable.compile(heightRanges)
    let widths       = #move try HuffmanTable.compile(widthRanges)
    let sizes        = #move try HuffmanTable.compile(HuffmanB1)
    var bits         = HuffmanBits{input.remainingBytes()}
    let limit        = Math.min(deref pixelBudget, DecodeOptions{}.maxPixels)
    var remaining    = limit
    var bitmaps: Array!{SymbolBitmap}
    bitmaps.reserve(count)
    var height: s64
    while bitmaps.count < count
    {
        height += try requiredHuffman(ref heights, ref bits)
        if height <= 0 or height > Swag.S32.Max
        {
            fail InvalidFormatError{"JBIG2 dictionary symbol height is invalid"}
        }

        let first = bitmaps.count
        var width, totalWidth: s64
        while true
        {
            let delta = try widths.read(ref bits)
            if delta == OutOfBand
            {
                break
            }

            width += delta
            if bitmaps.count >= count or
               width <= 0 or
               width > Swag.S32.Max or
               totalWidth + width > Swag.S32.Max
            {
                fail InvalidFormatError{"JBIG2 dictionary symbol width or class count is invalid"}
            }

            let area = cast(u64, width) * cast(u64, height)
            if area > remaining
            {
                fail UnsupportedFormatError{"JBIG2 symbols exceed the decoded pixel limit"}
            }

            remaining  -= area
            totalWidth += width
            bitmaps.add({width: cast(u32, width), height: cast(u32, height)})
        }

        if first == bitmaps.count
        {
            fail InvalidFormatError{"JBIG2 symbol dictionary has an empty height class"}
        }

        let compressedSize = cast(u64, try requiredHuffman(ref sizes, ref bits))
        let packedSize     = ((cast(u64, totalWidth) + 7) / 8) * cast(u64, height)
        bits.align()
        let bytes  = try bits.takeBytes(compressedSize ? compressedSize : packedSize)
        var decoded: Array!{u8}
        var packed = bytes
        if compressedSize
        {
            if not decodeMmr
            {
                fail UnsupportedFormatError{"JBIG2 collective bitmap needs an MMR decoder"}
            }

            decoded = #move try decodeMmr(bytes, cast(u32, totalWidth), cast(u32, height))
            packed  = decoded.toSlice()
        }

        if packed.count != packedSize
        {
            fail InvalidFormatError{"JBIG2 collective bitmap has an invalid size"}
        }

        splitHeightClass(packed, cast(u32, totalWidth), cast(u32, height), bitmaps.toSlice()[first until bitmaps.count])
    }

    var result: #returntype
    result.reserve(exported)
    var index, runs: u64
    var exporting:   bool
    while index < bitmaps.count
    {
        let length = cast(u64, try requiredHuffman(ref sizes, ref bits))
        if length > bitmaps.count - index or runs >= 2 * bitmaps.count + 1
        {
            fail InvalidFormatError{"JBIG2 symbol dictionary export runs are invalid"}
        }

        if exporting
        {
            if result.count + length > exported
            {
                fail InvalidFormatError{"JBIG2 symbol dictionary exports more than it declares"}
            }

            for offset in length
            {
                result.add(#move bitmaps[index + offset])
            }
        }

        index     += length
        runs      += 1
        exporting = not exporting
    }

    if result.count != exported
    {
        fail InvalidFormatError{"JBIG2 symbol dictionary ended without its declared symbols"}
    }

    deref pixelBudget -= limit - remaining
    return #move result
}

// The region codes symbol-ID prefix lengths with a preliminary table of 35 run codes.
private func readSymbolIdTable(bits: *HuffmanBits, count: u64)->HuffmanTable fail
{
    var lengths: [35] HuffmanRange
    for ref length, index in lengths
    {
        length.prefix = cast(u8, try bits.read(4))
        length.base   = cast(s64, index)
    }

    let runs = #move try HuffmanTable.compile(lengths)
    var ids: Array!{HuffmanRange}
    ids.reserve(count)
    while ids.count < count
    {
        let code   = try requiredHuffman(ref runs, bits)
        var length = cast(u8, code)
        var repeat = 1_u32
        if code >= 32
        {
            const Extra = [2_u32, 3, 7]
            if code == 32 and not ids.count
            {
                fail InvalidFormatError{"JBIG2 symbol ID length repeats without a previous code"}
            }

            length = code == 32 ? ids.backPtr().prefix : 0
            repeat = (try bits.read(Extra[code - 32])) + (code == 34 ? 11 : 3)
        }

        if repeat > count - ids.count
        {
            fail InvalidFormatError{"JBIG2 symbol ID length run exceeds the dictionary"}
        }

        for repeat
        {
            ids.add({prefix: length, base: cast(s64, ids.count)})
        }
    }

    bits.align()
    return try HuffmanTable.compile(ids.toSlice())
}

// Decodes a Huffman JBIG2 text region with direct, horizontal symbols.
//
// The segment begins with its text-region flags. Pass the exported symbols in the order
// of their referenced dictionaries. A symbol can use its top-left or bottom-left corner.
// The result owns packed one-bit rows in top-down order, most significant bit first.
// A successful read deducts the placed symbols from the caller's pixel budget.
public func decodeHuffmanTextRegion(segment: [..] const u8, width, height: u32, symbols: [..] *const SymbolBitmap, pixelBudget: *u64)->Array!{u8} fail
{
    if segment.count < 8 or width > Swag.S32.Max or height > Swag.S32.Max
    {
        fail InvalidFormatError{"JBIG2 text region header or dimensions are invalid"}
    }

    let limits = DecodeOptions{}
    try limits.checkImage(cast(s32, width), cast(s32, height), .Gray8)
    var input     = ByteStream.openRead(segment)
    let flags     = try input.readBigEndian!{u16}()
    let codeFlags = try input.readBigEndian!{u16}()
    let count     = try input.readBigEndian!{u32}()
    if not (flags & 1) or flags & 0x0062
    {
        fail UnsupportedFormatError{"JBIG2 Huffman text needs direct horizontal symbols with a left reference corner"}
    }

    let firstCode  = codeFlags & 3
    let columnCode = (codeFlags >> 2) & 3
    let stripCode  = (codeFlags >> 4) & 3
    if firstCode > 1 or columnCode > 2 or stripCode > 2 or codeFlags & 0x8000
    {
        fail UnsupportedFormatError{"JBIG2 Huffman text needs standard coordinate tables"}
    }

    if count > MaxInstances or symbols.count > MaxSymbols or (count and not symbols.count)
    {
        fail InvalidFormatError{"JBIG2 text region declares an unsupported number of symbols"}
    }

    for symbol in symbols
    {
        try checkTextSymbol(symbol)
    }

    let stride = (cast(u64, width) + 7) / 8
    var result: #returntype
    result.resize(stride * height)
    if flags & 0x0200
    {
        Slice.fill(result.toSlice(), 0xFF)
    }

    if not count
    {
        return #move result
    }

    let firstRanges                               = firstCode ? cast([..] const HuffmanRange, HuffmanB7) : cast([..] const HuffmanRange, HuffmanB6)
    let columnRanges: [3] [..] const HuffmanRange = [HuffmanB8, HuffmanB9, HuffmanB10]
    let stripRanges:  [3] [..] const HuffmanRange = [HuffmanB11, HuffmanB12, HuffmanB13]
    let firstColumns                              = #move try HuffmanTable.compile(firstRanges)
    let columns                                   = #move try HuffmanTable.compile(columnRanges[columnCode])
    let strips                                    = #move try HuffmanTable.compile(stripRanges[stripCode])
    var bits                                      = HuffmanBits{input.remainingBytes()}
    let ids                                       = #move try readSymbolIdTable(ref bits, symbols.count)
    let rowBits                                   = cast(u32, (flags >> 2) & 3)
    let stripSize                                 = 1_s64 << rowBits
    let bottomLeft                                = (flags & 0x0010) == 0
    let op                                        = cast(u8, (flags >> 7) & 3)
    var deltaS                                    = cast(s64, (flags >> 10) & 31)
    if deltaS >= 16
    {
        deltaS -= 32
    }

    let limit     = Math.min(deref pixelBudget, limits.maxPixels)
    var remaining = limit
    var strip     = -(try requiredHuffman(ref strips, ref bits))
    var firstX:    s64
    var instances: u32
    while instances < count
    {
        strip  += try requiredHuffman(ref strips, ref bits)
        firstX += try requiredHuffman(ref firstColumns, ref bits)
        var x = firstX
        while true
        {
            let row = cast(s64, try bits.read(rowBits))
            let id  = cast(u64, try requiredHuffman(ref ids, ref bits))
            if id >= symbols.count
            {
                fail InvalidFormatError{"JBIG2 Huffman symbol identifier is out of range"}
            }

            let symbol = symbols[id]
            let area   = cast(u64, symbol.width) * symbol.height
            if area > remaining
            {
                fail UnsupportedFormatError{"JBIG2 text placements exceed the decoded pixel limit"}
            }

            remaining -= area
            let anchorY = strip * stripSize + row
            let top     = bottomLeft ? anchorY - cast(s64, symbol.height) + 1 : anchorY
            stampSymbol(result.toSlice(), stride, width, height, symbol, x, top, op)
            instances += 1
            let delta = try columns.read(ref bits)
            if delta == OutOfBand
            {
                break
            }

            if instances == count
            {
                fail InvalidFormatError{"JBIG2 text region contains excess symbol instances"}
            }

            x += cast(s64, symbol.width) - 1 + delta + deltaS
        }
    }

    deref pixelBudget -= limit - remaining
    return #move result
}
