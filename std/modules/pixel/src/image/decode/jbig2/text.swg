#global #[Swag.StrictSafety]
#global namespace Jbig2

using Core, Core.Errors

internal const OutOfBand    = Swag.S64.Min
internal const MaxSymbols   = 65_536_u32
internal const MaxInstances = 1_000_000_u32

// A decoded JBIG2 symbol. Scanlines are top-down, packed most significant bit first,
// and padded to whole bytes. A set sample denotes black.
public struct SymbolBitmap
{
    public
    {
        width, height: u32
        samples:       Array!{u8}
    }
}

private func readIntegerBits(coder: *Mq.Decoder, contexts: *[512] Mq.Context, context: *u32, count: u32)->u32
{
    var value: u32
    for count
    {
        let bit = coder.read(ref (deref contexts)[deref context])
        let old = deref context
        deref context = ((old << 1) | bit) & 511
        if old >= 256
        {
            deref context |= 256
        }

        value = (value << 1) | bit
    }

    return value
}

// T.88 Annex A uses a sign followed by one of six magnitude ranges. Negative zero
// signals the end of a height class or a strip, rather than representing an integer.
private func readInteger(coder: *Mq.Decoder, contexts: *[512] Mq.Context)->s64
{
    const Bits = [2_u32, 4, 6, 8, 12, 32]
    const Base = [0_s64, 4, 20, 84, 340, 4436]
    var context  = 1_u32
    let negative = readIntegerBits(coder, contexts, ref context, 1)
    var range: u32
    while range < 5 and readIntegerBits(coder, contexts, ref context, 1)
    {
        range += 1
    }

    let value = Base[range] + cast(s64, readIntegerBits(coder, contexts, ref context, Bits[range]))
    return negative ? (value ? -value : OutOfBand) : value
}

private func readRequiredInteger(coder: *Mq.Decoder, contexts: *[512] Mq.Context)->s64 fail
{
    let value = readInteger(coder, contexts)
    if value == OutOfBand
    {
        fail InvalidFormatError{"JBIG2 arithmetic integer unexpectedly ended a run"}
    }

    return value
}

private func symbolId(coder: *Mq.Decoder, contexts: [..] Mq.Context, bits: u32)->u32
{
    var context = 1_u32
    for bits
    {
        context = (context << 1) | coder.read(ref contexts[context])
    }

    return context - (1_u32 << bits)
}

private func startTextArithmetic(bytes: [..] const u8)->Mq.Decoder fail
{
    if bytes.count < 2 or bytes[bytes.count - 2] != 0xFF or bytes[bytes.count - 1] != 0xAC
    {
        fail InvalidFormatError{"JBIG2 arithmetic text data is missing its termination marker"}
    }

    var coder: #returntype
    coder.start(bytes[until bytes.count - 2])
    return coder
}

// Decodes a self-contained JBIG2 dictionary of directly coded symbols.
//
// The segment body includes the flags, counts and symbol data. Arithmetic dictionaries use
// standard template 0 or 2. Huffman dictionaries use the standard tables and either packed rows
// or an MMR collective bitmap. To accept MMR, supply a callback returning top-down packed
// one-bit rows with black samples set. The result owns the exported symbols in stream order.
// The caller supplies its remaining decoded pixel budget, which decreases only on success.
public func decodeSymbolDictionary(segment: [..] const u8, pixelBudget: *u64, decodeMmr: maybe func||([..] const u8, u32, u32)->Array!{u8} fail = null)->Array!{SymbolBitmap} fail
{
    if segment.count < 2
    {
        fail InvalidFormatError{"JBIG2 symbol dictionary header is truncated"}
    }

    const Template2 = 0x0800_u16
    var input = ByteStream.openRead(segment)
    let flags = try input.readBigEndian!{u16}()
    if flags & 1
    {
        return try decodeHuffmanDictionary(ref input, flags, pixelBudget, decodeMmr)
    }

    if flags != 0 and flags != Template2
    {
        fail UnsupportedFormatError{"JBIG2 symbol dictionary needs direct arithmetic coding with template 0 or 2"}
    }

    let template      = flags == Template2 ? 2 : 0
    let adaptiveCount = template == 0 ? 8_u64 : 2_u64
    if segment.count < 2 + adaptiveCount + 8
    {
        fail InvalidFormatError{"JBIG2 symbol dictionary header is truncated"}
    }

    if not Slice.equals(segment[2 until 2 + adaptiveCount], StandardAdaptive[template][until adaptiveCount])
    {
        fail UnsupportedFormatError{"JBIG2 symbol dictionary uses nonstandard adaptive pixels"}
    }

    input.advance(adaptiveCount)
    let exports = try input.readBigEndian!{u32}()
    let count   = try input.readBigEndian!{u32}()
    if exports > count or count > MaxSymbols
    {
        fail InvalidFormatError{"JBIG2 symbol dictionary has invalid counts"}
    }

    var coder = try startTextArithmetic(input.remainingBytes())
    var bitmaps: Array!{SymbolBitmap}
    bitmaps.reserve(count)
    var bitmapContexts: Array!{Mq.Context}
    bitmapContexts.resize(template == 0 ? 65_536 : 1_024)
    var heights, widths, exportRuns: [512] Mq.Context
    let available = Math.min(deref pixelBudget, DecodeOptions{}.maxPixels)
    var remaining = available
    var height: s64
    while bitmaps.count < count
    {
        height += try readRequiredInteger(ref coder, ref heights)
        if height <= 0 or height > Swag.S32.Max
        {
            fail InvalidFormatError{"JBIG2 dictionary symbol height is invalid"}
        }

        let first = bitmaps.count
        var width: s64
        while true
        {
            let delta = readInteger(ref coder, ref widths)
            if delta == OutOfBand
            {
                break
            }

            width += delta
            if bitmaps.count >= count or width <= 0 or width > Swag.S32.Max
            {
                fail InvalidFormatError{"JBIG2 dictionary symbol width or class count is invalid"}
            }

            let area = cast(u64, width) * cast(u64, height)
            if area > remaining
            {
                fail UnsupportedFormatError{"JBIG2 symbols exceed the decoded pixel limit"}
            }

            remaining -= area
            bitmaps.add({})
            let bitmap = ref bitmaps[bitmaps.count - 1]
            bitmap.width  = cast(u32, width)
            bitmap.height = cast(u32, height)
            if template == 0
            {
                bitmap.samples = #move decodeStandardBitmap!{0}(ref coder, bitmapContexts.toSlice(), bitmap.width, bitmap.height, false)
            }
            else
            {
                bitmap.samples = #move decodeStandardBitmap!{2}(ref coder, bitmapContexts.toSlice(), bitmap.width, bitmap.height, false)
            }
        }

        if first == bitmaps.count
        {
            fail InvalidFormatError{"JBIG2 symbol dictionary has an empty height class"}
        }
    }

    var result: #returntype
    result.reserve(exports)
    var index, runs:   u64
    var exportSymbols: bool
    while index < bitmaps.count
    {
        let length = try readRequiredInteger(ref coder, ref exportRuns)
        if length < 0 or cast(u64, length) > bitmaps.count - index or runs >= 2 * bitmaps.count + 1
        {
            fail InvalidFormatError{"JBIG2 symbol dictionary export runs are invalid"}
        }

        if exportSymbols
        {
            if result.count + cast(u64, length) > exports
            {
                fail InvalidFormatError{"JBIG2 symbol dictionary exports more than it declares"}
            }

            for offset in cast(u64, length)
            {
                result.add(#move bitmaps[index + offset])
            }
        }

        index         += cast(u64, length)
        runs          += 1
        exportSymbols = not exportSymbols
    }

    if result.count != exports or coder.hasUnexpectedMarker()
    {
        fail InvalidFormatError{"JBIG2 symbol dictionary ended without its declared symbols"}
    }

    deref pixelBudget -= available - remaining
    return #move result
}

// The signed placement can straddle an edge of the region. Operate only on overlapping samples.
internal func stampSymbol(target: [..] u8, stride: u64, width, height: u32, symbol: *const SymbolBitmap, x, y: s64, op: u8)
{
    let left   = Math.max(0_s64, x)
    let top    = Math.max(0_s64, y)
    let right  = Math.min(cast(s64, width), x + symbol.width)
    let bottom = Math.min(cast(s64, height), y + symbol.height)
    if left >= right or top >= bottom
    {
        return
    }

    let sourceStride = (cast(u64, symbol.width) + 7) / 8
    for row in top until bottom
    {
        let source = symbol.samples.toSlice()[cast(u64, row - y) * sourceStride to]
        let dest   = target[cast(u64, row) * stride to]
        for column in left until right
        {
            let at     = cast(u64, column - x)
            let ink    = (source[at / 8] & (0x80_u8 >> (at & 7))) != 0
            let cursor = cast(u64, column) / 8
            let mask   = 0x80_u8 >> (cast(u64, column) & 7)
            let old    = (dest[cursor] & mask) != 0
            var value: bool
            switch op
            {
            case 0:  value = old or ink
            case 1:  value = old and ink
            case 2:  value = old != ink
            default: value = old == ink
            }

            dest[cursor] = (dest[cursor] & ~mask) | (value ? mask : 0_u8)
        }
    }
}

internal func checkTextSymbol(symbol: *const SymbolBitmap) fail
{
    let stride = (cast(u64, symbol.width) + 7) / 8
    if not symbol.width or not symbol.height or stride * symbol.height != symbol.samples.count
    {
        fail InvalidFormatError{"JBIG2 text symbol geometry is invalid"}
    }
}

// Decodes an arithmetic JBIG2 text region with direct, horizontal symbols.
//
// The segment body begins with the text-region flags and the instance count.
// A symbol can use its top-left or bottom-left corner as its reference point.
// The result owns packed one-bit rows in top-down order, most significant bit first.
// The caller supplies a decoded pixel budget for symbol placements. Failures leave it intact.
public func decodeArithmeticTextRegion(segment: [..] const u8, width, height: u32, symbols: [..] const SymbolBitmap, pixelBudget: *u64)->Array!{u8} fail
{
    if segment.count < 8 or width > Swag.S32.Max or height > Swag.S32.Max
    {
        fail InvalidFormatError{"JBIG2 text region header or dimensions are invalid"}
    }

    let limits = DecodeOptions{}
    try limits.checkImage(cast(s32, width), cast(s32, height), .Gray8)
    var input = ByteStream.openRead(segment)
    let flags = try input.readBigEndian!{u16}()
    let count = try input.readBigEndian!{u32}()
    if flags & 0x0063
    {
        fail UnsupportedFormatError{"JBIG2 text region needs direct horizontal arithmetic symbols with a left reference corner"}
    }

    let bottomLeft = (flags & 0x0010) == 0

    if count > MaxInstances or symbols.count > MaxSymbols or (count and not symbols.count)
    {
        fail InvalidFormatError{"JBIG2 text region declares an unsupported number of symbols"}
    }

    for ref symbol in symbols
    {
        try checkTextSymbol(symbol)
    }

    var coder  = try startTextArithmetic(input.remainingBytes())
    let stride = (cast(u64, width) + 7) / 8
    var result: #returntype
    result.resize(stride * height)
    if flags & 0x0200
    {
        Slice.fill(result.toSlice(), 0xFF_u8)
    }

    if not count
    {
        return #move result
    }

    var idBits: u32
    while (1_u32 << idBits) < symbols.count
    {
        idBits += 1
    }

    var ids: Array!{Mq.Context}
    ids.resize(1_u32 << idBits)
    var strips, firstColumns, columns, rows: [512] Mq.Context
    let stripSize = 1_s64 << ((flags >> 2) & 3)
    let op        = cast(u8, (flags >> 7) & 3)
    var deltaS    = cast(s64, (flags >> 10) & 31)
    if deltaS >= 16
    {
        deltaS -= 32
    }

    let available = Math.min(deref pixelBudget, DecodeOptions{}.maxPixels)
    var remaining = available
    var strip     = -(try readRequiredInteger(ref coder, ref strips))
    var firstX:    s64
    var instances: u32
    while instances < count
    {
        strip  += try readRequiredInteger(ref coder, ref strips)
        firstX += try readRequiredInteger(ref coder, ref firstColumns)
        var x = firstX
        while true
        {
            let row = stripSize == 1 ? 0 : (try readRequiredInteger(ref coder, ref rows))
            let id  = symbolId(ref coder, ids.toSlice(), idBits)
            if row < 0 or row >= stripSize or id >= symbols.count
            {
                fail InvalidFormatError{"JBIG2 symbol strip offset or identifier is invalid"}
            }

            let symbol = ref symbols[id]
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
            let delta = readInteger(ref coder, ref columns)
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

    if coder.hasUnexpectedMarker()
    {
        fail InvalidFormatError{"JBIG2 text region contains an early marker"}
    }

    deref pixelBudget -= available - remaining
    return #move result
}
