#global namespace Pdf

using Core, Core.Errors, Pixel

// ITU-T T.88 segments in the sequential, single-page form embedded in PDF streams.
private struct Jbig2Segment
{
    number, page: u32
    kind:         u8
    hasReference: bool
    reference:    u32
    bytes:        const [..] u8
}

private func readJbig2Segment(input: *ByteStream)->Jbig2Segment fail
{
    if input.remainingBytes().count < 11
    {
        fail InvalidFormatError{"JBIG2 segment header is truncated"}
    }

    let number         = try input.readBigEndian!{u32}()
    let flags          = input.readU8()
    let referenceCount = input.readU8() >> 5
    if referenceCount > 1
    {
        fail UnsupportedFormatError{"JBIG2 segments with multiple references are unsupported"}
    }

    let longPage       = (flags & 0x40) != 0
    let referenceBytes = number <= 256 ? 1_u64 : (number <= 65_536 ? 2_u64 : 4_u64)
    if input.remainingBytes().count < referenceCount * referenceBytes + (longPage ? 8 : 5)
    {
        fail InvalidFormatError{"JBIG2 segment references, page or length are truncated"}
    }

    var reference: u32
    if referenceCount
    {
        for referenceBytes
        {
            reference = (reference << 8) | input.readU8()
        }

        if reference >= number
        {
            fail InvalidFormatError{"JBIG2 segment reference does not point backward"}
        }
    }

    let page   = longPage ? (try input.readBigEndian!{u32}()) : cast(u32, input.readU8())
    let length = try input.readBigEndian!{u32}()
    if length == Swag.U32.Max
    {
        fail UnsupportedFormatError{"JBIG2 segments with an indefinite length are unsupported"}
    }

    let remaining = input.remainingBytes()
    if length > remaining.count
    {
        fail InvalidFormatError{"JBIG2 segment data is truncated"}
    }

    input.advance(length)
    return {number, page, flags & 0x3F, referenceCount != 0, reference, remaining[until length]}
}

private func combineJbig2Byte(target, source, op: u8)->u8
{
    switch op
    {
    case 0:
        return target | source

    case 1:
        return target & source

    case 2:
        return target ^ source

    case 3:
        return ~(target ^ source)

    default:
        return source     // Replace (4).
    }
}

// Keep the samples outside the region, including those sharing its first and last bytes.
private func placeJbig2Region(target: [*] u8, stride: u64, source: const [..] u8, x, y, width, height: u32, op: u8)
{
    let shift       = x & 7
    let sourceBytes = (cast(u64, width) + 7) / 8
    let targetBytes = (cast(u64, width) + shift + 7) / 8
    let lastBits    = (width + shift) & 7
    let firstMask   = 0xFF_u8 >> shift
    let lastMask    = lastBits ? 0xFF_u8 << (8 - lastBits) : 0xFF_u8
    for row in height
    {
        let line = target + (cast(u64, y) + row) * stride + x / 8
        let data = source.buffer + row * sourceBytes
        var previous: u8
        for column in targetBytes
        {
            let current  = column < sourceBytes ? data[column] : 0_u8
            let incoming = cast(u8, ((cast(u32, previous) << (8 - shift)) | (cast(u32, current) >> shift)))
            previous = current
            var mask = column == 0 ? firstMask : 0xFF_u8
            if column + 1 == targetBytes
            {
                mask &= lastMask
            }

            line[column] = (line[column] & ~mask) | (combineJbig2Byte(line[column], incoming, op) & mask)
        }
    }
}

private func initializeJbig2Bitmap(bitmap: *Array!{u8}, count: u64, black: bool)
{
    bitmap.resize(count)
    if black
    {
        Memory.set(bitmap.storage(), 0xFF, count)
    }
}

internal const Jbig2GlobalsByteLimit = 64_u64 * 1024 * 1024

private func decodeGlobalDictionaries(data: const [..] u8, pixelBudget: *u64)->HashTable!{u32, Array!{Jbig2.SymbolBitmap}} fail
{
    const MaxDictionaries = 65_536
    var result:   #returntype
    var input = ByteStream.openRead(data)
    var previous: u32
    while input.remainingBytes().count
    {
        if result.count >= MaxDictionaries
        {
            fail UnsupportedFormatError{"JBIG2 globals exceed the dictionary limit"}
        }

        let segment = try readJbig2Segment(&input)
        if segment.page or (result.count and segment.number <= previous)
        {
            fail InvalidFormatError{"JBIG2 globals must have ordered page-zero segment numbers"}
        }

        if segment.kind != 0 or segment.hasReference
        {
            fail UnsupportedFormatError{"JBIG2 globals support self-contained symbol dictionaries"}
        }

        var symbols = #move try Jbig2.decodeSymbolDictionary(segment.bytes, pixelBudget)
        result.add(segment.number, #move symbols)
        previous = segment.number
    }

    return #move result
}

internal func decodeJbig2Bitmap(data: const [..] u8, width, height: s64, globals: const [..] u8 = [])->Array!{u8} fail
{
    if width <= 0 or height <= 0 or width > Swag.S32.Max or height > Swag.S32.Max
    {
        fail InvalidFormatError{"PDF JBIG2 image dimensions are invalid"}
    }

    let limits = DecodeOptions{}
    try limits.checkImage(cast(s32, width), cast(s32, height), .Gray8)
    let pageWidth       = cast(u32, width)
    let pageHeight      = cast(u32, height)
    let stride          = (cast(u64, pageWidth) + 7) / 8
    var remainingPixels = limits.maxPixels

    var input        = ByteStream.openRead(data)
    var bitmap:                        #returntype
    var page, previousNumber:          u32
    var stripeStart, stripeContentEnd: u32
    var stripeRows:                    u32
    var pageFlags:                     u8
    var ended, striped, unknownHeight: bool
    var dictionaries = #move try decodeGlobalDictionaries(globals, &remainingPixels)
    while input.remainingBytes().count
    {
        let segment = try readJbig2Segment(&input)
        if page and segment.number <= previousNumber
        {
            fail InvalidFormatError{"JBIG2 segment numbers are out of order"}
        }

        if globals.count and dictionaries.tryFind(segment.number)
        {
            fail InvalidFormatError{"JBIG2 page segment repeats a shared dictionary number"}
        }

        previousNumber = segment.number
        let textRegion = segment.kind == 6 or segment.kind == 7
        if segment.hasReference and not textRegion
        {
            fail UnsupportedFormatError{"JBIG2 references are supported only in arithmetic text regions"}
        }

        var body = ByteStream.openRead(segment.bytes)
        switch segment.kind
        {
        case 48:     // Page information.
            if page or not segment.page or segment.bytes.count != 19
            {
                fail InvalidFormatError{"JBIG2 page information is duplicated or malformed"}
            }

            let declaredWidth  = try body.readBigEndian!{u32}()
            let declaredHeight = try body.readBigEndian!{u32}()
            body.advance(8)     // Resolution does not change the stored bitmap.
            pageFlags = body.readU8()
            let striping = try body.readBigEndian!{u16}()
            striped       = (striping & 0x8000) != 0
            stripeRows    = striping & 0x7FFF
            unknownHeight = declaredHeight == Swag.U32.Max
            if declaredWidth != pageWidth or (unknownHeight ? not striped : declaredHeight != pageHeight)
            {
                fail InvalidFormatError{"PDF and JBIG2 image dimensions disagree"}
            }

            page = segment.page

        case 0:
            if not page or ended or segment.page != page
            {
                fail InvalidFormatError{"JBIG2 symbol dictionary has no valid page"}
            }

            var symbols = #move try Jbig2.decodeSymbolDictionary(segment.bytes, &remainingPixels)
            dictionaries.add(segment.number, #move symbols)

        case 6, 7, 38, 39:     // Immediate text and generic regions, with either lossless flag.
            if not page or ended or segment.page != page or segment.bytes.count < 18
            {
                fail InvalidFormatError{"JBIG2 image region has no valid page or header"}
            }

            let regionWidth  = try body.readBigEndian!{u32}()
            let regionHeight = try body.readBigEndian!{u32}()
            let x            = try body.readBigEndian!{u32}()
            let y            = try body.readBigEndian!{u32}()
            let regionOp     = body.readU8() & 7
            if not regionWidth or
               not regionHeight or
               x >= pageWidth or
               y >= pageHeight or
               regionWidth > pageWidth - x or
               regionHeight > pageHeight - y or
               regionOp > 4
            {
                fail InvalidFormatError{"JBIG2 image region lies outside its page or has an invalid operator"}
            }

            if striped
            {
                if y < stripeStart
                {
                    fail InvalidFormatError{"JBIG2 image region overlaps a finished stripe"}
                }

                stripeContentEnd = Math.max(stripeContentEnd, y + regionHeight)
            }

            let pixels = cast(u64, regionWidth) * regionHeight
            if pixels > remainingPixels
            {
                fail UnsupportedFormatError{"JBIG2 image regions exceed the decoded pixel limit"}
            }

            remainingPixels -= pixels
            var region: Array!{u8}
            if textRegion
            {
                if not segment.hasReference
                {
                    fail UnsupportedFormatError{"JBIG2 arithmetic text regions need one symbol dictionary"}
                }

                let dictionary = dictionaries.tryFind(segment.reference)
                if not dictionary
                {
                    fail InvalidFormatError{"JBIG2 text region refers to a missing symbol dictionary"}
                }

                region = #move try Jbig2.decodeArithmeticTextRegion(body.remainingBytes(), regionWidth, regionHeight, dictionary.value.toSlice(), &remainingPixels)
            }
            else
            {
                let coding = body.readU8()
                if coding & 1
                {
                    region = #move try decodeMmrRows(body.remainingBytes(), regionWidth, regionHeight)
                }
                else
                {
                    if coding & 0xF0
                    {
                        fail UnsupportedFormatError{"JBIG2 arithmetic generic region has unsupported coding flags"}
                    }

                    region = #move try Jbig2.decodeArithmeticRegion(body.remainingBytes(), regionWidth, regionHeight, template: (coding >> 1) & 3, prediction: (coding & 8) != 0)
                }
            }

            let op = pageFlags & 64 ? regionOp : (pageFlags >> 3) & 3
            if not bitmap.count
            {
                let black   = (pageFlags & 4) != 0
                let neutral = black ? (op == 1 or op == 3) : (op == 0 or op == 2)
                if pageWidth == regionWidth and pageHeight == regionHeight and (neutral or op == 4)
                {
                    bitmap = #move region

                    // Both region decoders leave the last byte's unused bits zero.
                    if black and (pageWidth & 7)
                    {
                        let padding = 0xFF_u8 >> (pageWidth & 7)
                        for row in pageHeight
                        {
                            bitmap[(row + 1) * stride - 1] |= padding
                        }
                    }

                    continue
                }

                initializeJbig2Bitmap(&bitmap, stride * pageHeight, black)
            }

            placeJbig2Region(bitmap.storage(), stride, region.toSlice(), x, y, regionWidth, regionHeight, op)

        case 49:     // End of page, omitted by conforming PDF writers.
            if not page or ended or segment.page != page or segment.bytes.count
            {
                fail InvalidFormatError{"JBIG2 end-of-page segment is invalid"}
            }

            ended = true

        case 50:     // End of stripe, with an inclusive zero-based page row.
            if not striped or ended or segment.page != page or segment.bytes.count != 4
            {
                fail InvalidFormatError{"JBIG2 end-of-stripe segment is invalid"}
            }

            let endRow      = try body.readBigEndian!{u32}()
            let previousEnd = stripeStart ? stripeStart - 1 : 0
            if endRow >= pageHeight or
               endRow < stripeStart or
               endRow + 1 < stripeContentEnd or
               endRow - previousEnd > stripeRows
            {
                fail InvalidFormatError{"JBIG2 end-of-stripe row is outside its allowed range"}
            }

            stripeStart = endRow + 1

        default:
            fail UnsupportedFormatError{"JBIG2 segment type is unsupported"}
        }
    }

    if not page
    {
        fail InvalidFormatError{"JBIG2 page information is missing"}
    }

    // The PDF dimensions bound allocation even when the JBIG2 page height is unknown.
    if unknownHeight and stripeStart != pageHeight
    {
        fail InvalidFormatError{"JBIG2 final stripe does not reach the PDF image height"}
    }

    if not bitmap.count
    {
        initializeJbig2Bitmap(&bitmap, stride * pageHeight, (pageFlags & 4) != 0)
    }

    // JBIG2 uses one for black, while the PDF sample domain uses zero for black.
    for &byte in bitmap
    {
        byte[] = ~byte[]
    }

    return #move bitmap
}
