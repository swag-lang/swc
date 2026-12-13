//! Format: JPEG XL embedded ICC profile compression.
//! Role: Expands a profile from its byte contexts, command stream, and predicted data.

#global namespace Jxl
#global private

using Swag, Core, Core.Errors

internal const MaxProfileBytes = 64_u32 * 1024 * 1024
const IccTagNames:         [17] u32 = [0x63707274, 0x77747074, 0x626B7074, 0x7258595A, 0x6758595A, 0x6258595A, 0x6B58595A, 0x72545243, 0x67545243, 0x62545243, 0x6B545243, 0x63686164, 0x64657363, 0x6368726D, 0x646D6E64, 0x646D6464, 0x6C756D69]
const IccTypeNames:        [8] u32  = [0x58595A20, 0x64657363, 0x74657874, 0x6D6C7563, 0x70617261, 0x63757276, 0x73663332, 0x67626420]
internal const IccHeaderPrediction: [128] u8 = [
    0, 0, 0, 0, 0, 0, 0, 0, 4, 0, 0, 0, 109, 110, 116, 114,
    82, 71, 66, 32, 88, 89, 90, 32, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 97, 99, 115, 112, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 246, 214, 0, 1, 0, 0, 0, 0, 211, 45,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]

struct ProfileCursor
{
    bytes:  [..] const u8
    offset: u64
}

impl ProfileCursor
{
    mtd read(count: u64)->[..] const u8 fail
    {
        if count > .bytes.count - .offset
        {
            fail InvalidFormatError{"JPEG XL ICC data is truncated"}
        }

        let start = .offset
        .offset += count
        return .bytes[start until .offset]
    }

    mtd byte()->u8 fail
    {
        let data = try .read(1)
        return data[0]
    }

    mtd variable()->u32 fail
    {
        var result: u32
        for i in 5_u32
        {
            let byte = cast(u32, try .byte())
            if i == 4 and byte > 15
            {
                fail InvalidFormatError{"JPEG XL ICC command integer is too large"}
            }

            result |= (byte & 127) << (7 * i)
            if not (byte & 128)
            {
                return result
            }
        }

        fail InvalidFormatError{"JPEG XL ICC command integer is truncated"}
    }
}

func appendIccWord(output: *Array!{u8}, value: u32)
{
    let word = Math.nativeToBigEndian(value)
    output.add(Swag.makeSlice(cast([*] const u8, ref word), 4))
}

func appendIccTag(output: *Array!{u8}, tag: u32, position, size: u64) fail
{
    if position > Swag.U32.Max or size > Swag.U32.Max
    {
        fail InvalidFormatError{"JPEG XL ICC tag extent exceeds thirty-two bits"}
    }

    appendIccWord(output, tag)
    appendIccWord(output, cast(u32, position))
    appendIccWord(output, cast(u32, size))
}

func expandIccDirectory(output: *Array!{u8}, commands, data: *ProfileCursor, expected: u64) fail
{
    let encoded = try commands.variable()
    if not encoded
    {
        return
    }

    let names = encoded - 1
    let size  = cast(u64, names) * 12
    if output.count + 4 + size > expected
    {
        fail InvalidFormatError{"JPEG XL ICC tag directory exceeds the profile"}
    }

    appendIccWord(output, names)
    var lastOffset = 128 + size
    var lastSize: u64
    var written:  u32
    while commands.offset < commands.bytes.count
    {
        let option = try commands.byte()
        let code   = cast(u32, option & 63)
        if not code
        {
            break
        }

        let add = code == 2 or code == 3 ? 3_u32 : 1_u32
        if add > names - written or code > 3 + IccTagNames.count
        {
            fail InvalidFormatError{"JPEG XL ICC tag command exceeds the directory"}
        }

        var tag: u32
        switch code
        {
        case 1:
            let name = try data.read(4)
            tag = boxWord(name.buffer)

        case 2:
            tag = 0x72545243     // rTRC

        case 3:
            tag = 0x7258595A     // rXYZ

        default:
            tag = IccTagNames[code - 4]
        }

        let offset = option & 64 ? cast(u64, try commands.variable()) : lastOffset + lastSize
        var length = lastSize
        switch tag
        {
        case 0x7258595A, 0x6758595A, 0x6258595A, 0x6B58595A, 0x77747074, 0x626B7074, 0x6C756D69: length = 20
        }

        if option & 128
        {
            length = try commands.variable()
        }

        try appendIccTag(output, tag, offset, length)
        if code == 2
        {
            try appendIccTag(output, 0x67545243, offset, length)
            try appendIccTag(output, 0x62545243, offset, length)
        }
        else if code == 3
        {
            try appendIccTag(output, 0x6758595A, offset + length, length)
            try appendIccTag(output, 0x6258595A, offset + 2 * length, length)
        }

        lastOffset = offset
        lastSize   = length
        written    += add
    }

    if written != names
    {
        fail InvalidFormatError{"JPEG XL ICC tag directory is incomplete"}
    }
}

func previousIccWord(output: *const Array!{u8}, pos: u64, width: u32)->s64
{
    var value: u32
    for i in width
    {
        value = (value << 8) | output[pos + i]
    }

    return cast(s64, value)
}

func appendIccData(output: *Array!{u8}, source: [..] const u8, width, order: u32, stride: u64)
{
    let start = output.count
    let rows  = (source.count + width - 1) / width
    var input, column: u64
    for i in source.count
    {
        var predicted: s64
        if stride
        {
            let p = start + i - i % width
            let a = previousIccWord(output, p - stride, width)
            let b = previousIccWord(output, p - 2 * stride, width)
            let c = previousIccWord(output, p - 3 * stride, width)
            predicted = order == 0 ? a : (order == 1 ? 2 * a - b : 3 * (a - b) + c)
            predicted >>= 8 * (width - 1 - i % width)
        }

        output.add(cast(u8, predicted + source[input]))
        input += rows
        if input >= source.count
        {
            column += 1
            input  = column
        }
    }
}

internal func prepareIccHeader(size: u32)->[128] u8
{
    var prediction = IccHeaderPrediction
    cast([*] u32, prediction.buffer)[0] = Math.nativeToBigEndian(size)
    return prediction
}

internal func updateIccHeader(prediction: *[128] u8, header: [*] const u8, i: u64)
{
    switch i
    {
    case 8:
        Memory.copy((deref prediction).buffer + 80, header + 4, 4)

    case 41:
        if header[40] == 'A'
        {
            Memory.copy((deref prediction).buffer + 41, "PPL".buffer, 3)
        }
        else if header[40] == 'M'
        {
            Memory.copy((deref prediction).buffer + 41, "SFT".buffer, 3)
        }

    case 42:
        if header[40] == 'S' and header[41] == 'G'
        {
            Memory.copy((deref prediction).buffer + 42, "I ".buffer, 2)
        }
        else if header[40] == 'S' and header[41] == 'U'
        {
            Memory.copy((deref prediction).buffer + 42, "NW".buffer, 2)
        }
    }
}

func expandIcc(source: [..] const u8)->Array!{u8} fail
{
    var data         = ProfileCursor{bytes: source}
    let expected     = cast(u64, try data.variable())
    let commandBytes = try data.variable()
    var commands     = ProfileCursor{bytes: try data.read(commandBytes)}
    if expected < IccHeaderPrediction.count or
       expected > MaxProfileBytes or
       expected + 65536 < source.count
    {
        fail InvalidFormatError{"JPEG XL ICC profile size is invalid"}
    }

    let encoded = try data.read(IccHeaderPrediction.count)
    var result: Array!{u8}
    result.reserve(expected)
    var prediction = prepareIccHeader(cast(u32, expected))
    for i in IccHeaderPrediction.count
    {
        updateIccHeader(ref prediction, result.storage(), i)
        result.add(cast(u8, cast(u32, prediction[i]) + encoded[i]))
    }

    if result.count < expected
    {
        try expandIccDirectory(ref result, ref commands, ref data, expected)
    }

    while commands.offset < commands.bytes.count
    {
        let code  = try commands.byte()
        var width = 1_u32
        var order:  u32
        var stride: u64
        var count:  u64
        switch code
        {
        case 1:
            count = try commands.variable()

        case 2, 3:
            width = 1_u32 << (code - 1)
            count = try commands.variable()

        case 4:
            let flags = try commands.byte()
            width  = 1 + (flags & 3)
            order  = (flags >> 2) & 3
            stride = flags & 16 ? cast(u64, try commands.variable()) : width
            if width == 3 or order == 3 or stride < width or stride > (result.count - 1) / 4
            {
                fail InvalidFormatError{"JPEG XL ICC predictor parameters are invalid"}
            }

            count = try commands.variable()

        default:
            if (code != 10 and (code < 16 or code >= 16 + IccTypeNames.count)) or expected - result.count < 8
            {
                fail InvalidFormatError{"JPEG XL ICC tag content command is invalid"}
            }

            appendIccWord(ref result, code == 10 ? IccTypeNames[0] : IccTypeNames[code - 16])
            appendIccWord(ref result, 0)
            count = code == 10 ? 12 : 0
        }

        if count > expected - result.count
        {
            fail InvalidFormatError{"JPEG XL ICC command exceeds the output size"}
        }

        let bytes = try data.read(count)
        if width == 1 and not stride
        {
            result.add(bytes)
        }
        else
        {
            appendIccData(ref result, bytes, width, order, stride)
        }
    }

    if result.count != expected or data.offset != data.bytes.count
    {
        fail InvalidFormatError{"JPEG XL ICC command and data sizes do not match the profile"}
    }

    return #move result
}

func readProfileLength(input: *BitInput)->u64 fail
{
    switch try input.read(2)
    {
    case 0: return 0
    case 1: return 1 + try input.read(4)
    case 2: return 17 + try input.read(8)
    }

    var size  = cast(u64, try input.read(12))
    var shift = 12_u32
    while try input.read(1)
    {
        size |= cast(u64, try input.read(shift == 60 ? 4 : 8)) << shift
        if shift == 60
        {
            break
        }

        shift += 8
    }

    return size
}

#[Swag.Inline]
func iccByteClass(byte: u8, primary: bool)->u32
{
    if (byte >= 'a' and byte <= 'z') or (byte >= 'A' and byte <= 'Z')
    {
        return 0
    }

    if (byte >= '0' and byte <= '9') or byte == '.' or byte == ','
    {
        return 1
    }

    if not primary
    {
        return byte < 16 ? 2 : (byte > 240 ? 3 : 4)
    }

    if byte < 2
    {
        return 2 + cast(u32, byte)
    }

    if byte < 16
    {
        return 4
    }

    return byte == 255 ? 6 : (byte > 240 ? 5 : 7)
}

internal func readIcc(input: *BitInput, decodeMetadata: bool)->Array!{u8} fail
{
    let size = try readProfileLength(input)
    if not size or size > MaxProfileBytes
    {
        fail UnsupportedFormatError{"JPEG XL encoded ICC profile exceeds its byte limit"}
    }

    let coding  = try readEntropy(input, 41, true)
    var decoder = ResidualRun{state: try beginEntropy(input, ref coding)}
    decoder.init(ref coding, cast(u32, size), 0)
    var encoded: Array!{u8}
    if decodeMetadata
    {
        encoded.reserve(Math.min(size, 4096_u64))
    }

    var last, earlier: u8
    for i in size
    {
        let context = i <= 128 ? 0_u32 : 1 + iccByteClass(last, true) + 8 * iccByteClass(earlier, false)
        let byte    = try decoder.readUnsigned(input, ref coding, context, cast(u32, size))
        if byte > 255
        {
            fail InvalidFormatError{"JPEG XL ICC entropy symbol exceeds one byte"}
        }

        earlier = last
        last    = cast(u8, byte)
        if decodeMetadata
        {
            encoded.add(last)
        }
    }

    try finishEntropy(decoder.state, ref coding)
    return decodeMetadata ? try expandIcc(encoded.toSlice()) : {}
}
