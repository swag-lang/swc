#global namespace Jbig2

using Core, Core.Errors

// Decodes a JBIG2 arithmetic generic region using template zero and its standard adaptive pixels.
// `region` starts with the eight adaptive pixel coordinates and ends with the MQ termination marker.
// The result owns packed one-bit rows in top-down order, most significant bit first, with one for black.
public func decodeTemplate0(region: const [..] u8, width, height: u32, prediction = false)->Array!{u8} fail
{
    if width > Swag.S32.Max or height > Swag.S32.Max
    {
        fail UnsupportedFormatError{"JBIG2 generic region dimensions exceed the supported range"}
    }

    let limits = DecodeOptions{}
    try limits.checkImage(cast(s32, width), cast(s32, height), .Gray8)
    const Adaptive: [8] u8   = [3, 255, 253, 255, 2, 254, 254, 254]
    const TypicalLineContext = 0x9B25
    if region.count < 11 or region[region.count - 2] != 0xFF or region[region.count - 1] != 0xAC
    {
        fail InvalidFormatError{"JBIG2 arithmetic region is missing its termination marker"}
    }

    if not Slice.equals(region[until Adaptive.count], Adaptive)
    {
        fail UnsupportedFormatError{"JBIG2 generic region uses nonstandard adaptive pixels"}
    }

    var coder: Mq.Decoder
    coder.start(region[Adaptive.count until region.count - 2])
    var contexts: Array!{Mq.Context}
    contexts.resize(65_536)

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
        let row      = result.storage() + cast(u64, y) * stride
        let previous = y ? row - stride : blank.storage()
        let older    = y > 1 ? row - 2 * stride : blank.storage()
        if prediction
        {
            typical ^= coder.read(&contexts[TypicalLineContext])
            if typical
            {
                Memory.copy(row, previous, stride)
                continue
            }
        }

        // Position the next context pixels ahead of each group of eight decisions.
        // The two preceding rows contribute five and seven pixels, and this row adds four.
        const ReusedContext = 0x7BF7_u32
        var context = (cast(u32, older[0] >> 5) << 11) | (cast(u32, previous[0]) & 0xF0)
        for column in stride
        {
            let last         = column + 1 == stride
            let nextOlder    = last ? 0_u16 : cast(u16, older[column + 1])
            let nextPrevious = last ? 0_u16 : cast(u16, previous[column + 1])
            var upper        = ((cast(u16, older[column]) << 8) | nextOlder) << 3
            var middle       = ((cast(u16, previous[column]) << 8) | nextPrevious) << 4
            let bits         = last and tail ? tail : 8_u32
            if bits == 8 and
               context == 0 and
               not ((upper | middle) & 0xFF00) and
               coder.readEightZeros(&contexts[0])
            {
                row[column] = 0
                continue
            }

            var packed: u8
            for bits
            {
                let bit = coder.read(&contexts.storage()[context])
                packed = (packed << 1) | cast(u8, bit)
                let upperBit  = (cast(u32, upper) >> 4) & 0x0800
                let middleBit = (cast(u32, middle) >> 11) & 0x0010
                context = ((context & ReusedContext) << 1) | upperBit | middleBit | bit
                upper   <<= 1
                middle  <<= 1
            }

            row[column] = packed << (8 - bits)
        }
    }

    if coder.hasUnexpectedMarker()
    {
        fail InvalidFormatError{"JBIG2 arithmetic region contains an early marker"}
    }

    return #move result
}
