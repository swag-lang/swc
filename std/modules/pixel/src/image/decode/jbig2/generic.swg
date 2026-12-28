#global #[Swag.StrictSafety]
#global namespace Jbig2

using Core, Core.Errors

private struct TemplateLayout
{
    olderWidth, olderRight, previousWidth, previousRight, leftWidth: u32
    typicalLine: u32
}

// A preceding row contributes a contiguous window extending `right` pixels past the current column.
private const Templates: [4] TemplateLayout =
    [{5, 2, 7, 3, 4, 0x9B25},
     {4, 2, 6, 3, 3, 0x0795},
     {3, 1, 5, 2, 2, 0x00E5},
     {0, 0, 6, 2, 4, 0x0195}]

internal const StandardAdaptive: [4][8] u8 =
    [[3, 255, 253, 255, 2, 254, 254, 254], [3, 255, 0, 0, 0, 0, 0, 0],
     [2, 255, 0, 0, 0, 0, 0, 0],
     [2, 255, 0, 0, 0, 0, 0, 0]]

private func decodeStandardTemplate!{Template: u32}(region: [..] const u8, width, height: u32, prediction: bool)->Array!{u8} fail
{
    const Layout        = Templates[Template]
    const AdaptiveCount = Template == 0 ? 8 : 2
    if region.count < AdaptiveCount + 3 or
       region[region.count - 2] != 0xFF or
       region[region.count - 1] != 0xAC
    {
        fail InvalidFormatError{"JBIG2 arithmetic region is missing its termination marker"}
    }

    if not Slice.equals(region[until AdaptiveCount], StandardAdaptive[Template][until AdaptiveCount])
    {
        fail UnsupportedFormatError{"JBIG2 generic region uses nonstandard adaptive pixels"}
    }

    var coder: Mq.Decoder
    coder.start(region[AdaptiveCount until region.count - 2])
    var contexts: Array!{Mq.Context}
    contexts.resize(1_u32 << (Layout.olderWidth + Layout.previousWidth + Layout.leftWidth))

    var result = #move decodeStandardBitmap!{Template}(ref coder, contexts.toSlice(), width, height, prediction)
    if coder.hasUnexpectedMarker()
    {
        fail InvalidFormatError{"JBIG2 arithmetic region contains an early marker"}
    }

    return #move result
}

// A symbol dictionary decodes multiple bitmaps with the same entropy state and contexts.
internal func decodeStandardBitmap!{Template: u32}(coder: *Mq.Decoder, contexts: [..] Mq.Context, width, height: u32, prediction: bool)->Array!{u8}
{
    const Layout = Templates[Template]
    let columns = cast(u64, width)
    let stride  = (columns + 7) / 8
    let tail    = cast(u32, columns & 7)
    var result: #returntype
    var blank:  Array!{u8}
    blank.resize(stride)
    result.resize(stride * height)

    var typical: u32
    for y in height
    {
        let at       = cast(u64, y) * stride
        let row      = result.toSlice()[at until at + stride]
        let previous = y ? result.toSlice()[at - stride until at] : blank.toSlice()
        let older    = y > 1 ? result.toSlice()[at - 2 * stride until at - stride] : blank.toSlice()
        if prediction
        {
            typical ^= coder.read(ref contexts[Layout.typicalLine])
            if typical
            {
                Slice.copy(row, previous)
                continue
            }
        }

        // A left shift advances each window. Clear its exiting bit and insert the next pixel.
        const OlderShift    = Layout.previousWidth + Layout.leftWidth
        const OlderBit      = Layout.olderWidth ? 1_u32 << OlderShift : 0_u32
        const PreviousBit   = 1_u32 << Layout.leftWidth
        const OlderReuse    = (((1_u32 << Layout.olderWidth) - 1) >> 1) << OlderShift
        const PreviousReuse = (((1_u32 << Layout.previousWidth) - 1) >> 1) << Layout.leftWidth
        const LeftReuse     = ((1_u32 << Layout.leftWidth) - 1) >> 1
        const ReusedContext = OlderReuse | PreviousReuse | LeftReuse
        let olderStart = Layout.olderWidth ? (cast(u32, older[0] >> (7 - Layout.olderRight)) << OlderShift) : 0_u32
        var context    = olderStart | (cast(u32, previous[0] >> (7 - Layout.previousRight)) << Layout.leftWidth)
        for column in stride
        {
            let last         = column + 1 == stride
            let nextOlder    = last ? 0_u16 : cast(u16, older[column + 1])
            let nextPrevious = last ? 0_u16 : cast(u16, previous[column + 1])
            var upper        = Layout.olderWidth ? (((cast(u16, older[column]) << 8) | nextOlder) << (Layout.olderRight + 1)) : 0_u16
            var middle       = ((cast(u16, previous[column]) << 8) | nextPrevious) << (Layout.previousRight + 1)
            let bits         = last and tail ? tail : 8_u32
            if bits == 8 and
               context == 0 and
               not ((upper | middle) & 0xFF00) and
               coder.readEightZeros(ref contexts[0])
            {
                row[column] = 0
                continue
            }

            var packed: u8
            for _ in bits
            {
                let bit = coder.read(ref contexts[context])
                packed = (packed << 1) | cast(u8, bit)
                let upperBit  = (cast(u32, upper) >> (15 - OlderShift)) & OlderBit
                let middleBit = (cast(u32, middle) >> (15 - Layout.leftWidth)) & PreviousBit
                context = ((context & ReusedContext) << 1) | upperBit | middleBit | bit
                upper   <<= 1
                middle  <<= 1
            }

            row[column] = packed << (8 - bits)
        }
    }

    return #move result
}

// Decodes an arithmetic JBIG2 generic region with the standard adaptive pixels.
// `template` selects a layout from zero through three. Set `prediction` for typical line prediction.
// `region` begins with the adaptive pixel coordinates and includes the MQ termination marker.
// The result owns packed one-bit rows in top-down order, most significant bit first, with one for black.
public func decodeArithmeticRegion(region: [..] const u8, width, height: u32, template: u8, prediction = false)->Array!{u8} fail
{
    if width > Swag.S32.Max or height > Swag.S32.Max
    {
        fail UnsupportedFormatError{"JBIG2 generic region dimensions exceed the supported range"}
    }

    let limits = DecodeOptions{}
    try limits.checkImage(cast(s32, width), cast(s32, height), .Gray8)
    switch template
    {
    case 0:  return try decodeStandardTemplate!{0}(region, width, height, prediction)
    case 1:  return try decodeStandardTemplate!{1}(region, width, height, prediction)
    case 2:  return try decodeStandardTemplate!{2}(region, width, height, prediction)
    case 3:  return try decodeStandardTemplate!{3}(region, width, height, prediction)
    default: fail UnsupportedFormatError{"JBIG2 generic region template is unsupported"}
    }
}

// Decodes an arithmetic JBIG2 generic region using template zero.
// Argument and result conventions follow [[Pixel.Jbig2.decodeArithmeticRegion]].
public func decodeTemplate0(region: [..] const u8, width, height: u32, prediction = false)->Array!{u8} fail
    => try decodeArithmeticRegion(region, width, height, 0, prediction)
