#global namespace Pdf

using Core, Core.Errors, Pixel

// ITU-T T.88 segments in the sequential, single-page form embedded in PDF streams.
private struct Jbig2Segment
{
    number, page: u32
    kind:         u8
    bytes:        const [..] u8
}

private func readJbig2Segment(input: *ByteStream)->Jbig2Segment fail
{
    if input.remainingBytes().count < 11
    {
        fail InvalidFormatError{"JBIG2 segment header is truncated"}
    }

    let number = try input.readBigEndian!{u32}()
    let flags  = input.readU8()
    if input.readU8() >> 5
    {
        fail UnsupportedFormatError{"JBIG2 segment references are unsupported"}
    }

    let longPage = (flags & 0x40) != 0
    if longPage and input.remainingBytes().count < 8
    {
        fail InvalidFormatError{"JBIG2 segment page or length is truncated"}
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
    return {number, page, flags & 0x3F, remaining[until length]}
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

internal func decodeJbig2Bitmap(data: const [..] u8, width, height: s64)->Array!{u8} fail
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

    var input = ByteStream.openRead(data)
    var bitmap:    #returntype
    var page, previousNumber: u32
    var pageFlags: u8
    var ended:     bool
    while input.remainingBytes().count
    {
        let segment = try readJbig2Segment(&input)
        if page and segment.number <= previousNumber
        {
            fail InvalidFormatError{"JBIG2 segment numbers are out of order"}
        }

        previousNumber = segment.number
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
            if declaredWidth != pageWidth or declaredHeight != pageHeight
            {
                fail InvalidFormatError{"PDF and JBIG2 image dimensions disagree"}
            }

            body.advance(8)     // Resolution does not change the stored bitmap.
            pageFlags = body.readU8()
            if (try body.readBigEndian!{u16}()) & 0x8000
            {
                fail UnsupportedFormatError{"JBIG2 striped pages are unsupported"}
            }

            page = segment.page
            bitmap.resize(stride * pageHeight)
            if pageFlags & 4
            {
                Memory.set(bitmap.storage(), 0xFF, bitmap.count)
            }

        case 38, 39:     // Immediate generic region, with either lossless flag.
            if not page or ended or segment.page != page or segment.bytes.count < 18
            {
                fail InvalidFormatError{"JBIG2 generic region has no valid page or header"}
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
                fail InvalidFormatError{"JBIG2 generic region lies outside its page or has an invalid operator"}
            }

            let pixels = cast(u64, regionWidth) * regionHeight
            if pixels > remainingPixels
            {
                fail UnsupportedFormatError{"JBIG2 generic regions exceed the decoded pixel limit"}
            }

            remainingPixels -= pixels
            let coding = body.readU8()
            var region: Array!{u8}
            if coding & 1
            {
                region = #move try decodeMmrRows(body.remainingBytes(), regionWidth, regionHeight)
            }
            else
            {
                if coding & 0xF6
                {
                    fail UnsupportedFormatError{"JBIG2 arithmetic generic regions need template zero"}
                }

                region = #move try Jbig2.decodeTemplate0(body.remainingBytes(), regionWidth, regionHeight, prediction: (coding & 8) != 0)
            }

            let op = pageFlags & 64 ? regionOp : (pageFlags >> 3) & 3
            placeJbig2Region(bitmap.storage(), stride, region.toSlice(), x, y, regionWidth, regionHeight, op)

        case 49:     // End of page, omitted by conforming PDF writers.
            if not page or ended or segment.page != page or segment.bytes.count
            {
                fail InvalidFormatError{"JBIG2 end-of-page segment is invalid"}
            }

            ended = true

        default:
            fail UnsupportedFormatError{"JBIG2 segment type is unsupported"}
        }
    }

    if not page
    {
        fail InvalidFormatError{"JBIG2 page information is missing"}
    }

    // JBIG2 uses one for black, while the PDF sample domain uses zero for black.
    for &byte in bitmap
    {
        byte[] = ~byte[]
    }

    return #move bitmap
}
