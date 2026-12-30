// Decoder of the meshoptimizer buffer codecs that `KHR_meshopt_compression` and
// `EXT_meshopt_compression` store in glTF buffer views. The bitstream follows Appendix A and the
// filters Appendix B of the KHR specification; the EXT variant is its version 0 subset.
//
// The codecs live beside the importers rather than inside them: the glTF importer decodes the
// compressed views it reads, and resource streaming decodes the same bitstreams from mesh pages
// that do not come from a glTF file.
#global public
#global namespace Meshopt

using Core, Core.Errors

// Bitstream of a compressed buffer view, the `mode` of the extension object.
enum Mode
{
    Attributes     // Elements of any size, coded as byte deltas between consecutive elements.
    Triangles      // Triangle list indices, coded against a cache of recent edges and vertices.
    Indices        // Any index sequence, coded as deltas from two baselines.
}

// Transform applied to every element after the attribute codec, the `filter` of the extension object.
enum Filter
{
    None            // Elements are used as decoded.
    Octahedral      // Unit vectors stored as two octahedral coordinates in 8-bit or 16-bit components.
    Quaternion      // Unit quaternions stored as their three smallest 16-bit components.
    Exponential     // 32-bit floats stored as an 8-bit exponent and a 24-bit mantissa.
    Color           // RGBA colors stored as YCoCg and alpha in 8-bit or 16-bit components.
}

// Layout of one compressed buffer view, as its extension object declares it.
//
// The decoded view holds `count` elements of `byteStride` bytes each. For [[Prism.Meshopt.Mode.Triangles]] and
// [[Prism.Meshopt.Mode.Indices]], `count` counts indices and `byteStride` is the index size, 2 or 4.
struct Encoding
{
    public
    {
        mode:       Mode   = .Attributes     // What the encoded bytes describe.
        filter:     Filter = .None           // Component transform undone after decoding.
        count:      u64                      // Number of decoded elements.
        byteStride: u64                      // Size of one decoded element in bytes.
    }
}

impl Encoding
{
    // Number of bytes the decoded view occupies.
    mtd const decodedByteCount()->u64 => .count * .byteStride

    // Fails with [[Core.Errors.InvalidFormatError]] when the layout breaks a rule of the specification.
    //
    // Attributes need a stride that is a multiple of 4 between 4 and 256, triangles a count that
    // is a multiple of 3, and indices a stride of 2 or 4 without a filter. Each filter restricts
    // the stride to the component layouts it decodes.
    mtd const validate() fail
    {
        switch .mode
        {
        case .Attributes:
            if .byteStride < 4 or .byteStride > 256 or .byteStride % 4
            {
                fail InvalidFormatError{"meshopt attribute stride must be a multiple of 4 between 4 and 256"}
            }

        case .Triangles, .Indices:
            if .byteStride != 2 and .byteStride != 4
            {
                fail InvalidFormatError{"meshopt index stride must be 2 or 4"}
            }

            if .filter != .None
            {
                fail InvalidFormatError{"meshopt index data cannot use a filter"}
            }

            if .mode == .Triangles and .count % 3
            {
                fail InvalidFormatError{"meshopt triangle index count must be a multiple of 3"}
            }
        }

        switch .filter
        {
        case .None, .Exponential:
            break

        case .Octahedral, .Color:
            if .byteStride != 4 and .byteStride != 8
            {
                fail InvalidFormatError{"meshopt octahedral and color filters need a stride of 4 or 8"}
            }

        case .Quaternion:
            if .byteStride != 8
            {
                fail InvalidFormatError{"meshopt quaternion filter needs a stride of 8"}
            }
        }

        if .count and .byteStride > Swag.U64.Max / .count
        {
            fail InvalidFormatError{"meshopt decoded size overflows"}
        }
    }
}

// Returns the mode a `mode` string of the extension object names.
//
// Fails with [[Core.Errors.InvalidFormatError]] for a name other than `ATTRIBUTES`, `TRIANGLES`
// or `INDICES`.
func parseMode(name: string)->Mode fail
{
    switch name
    {
    case "ATTRIBUTES": return .Attributes
    case "TRIANGLES":  return .Triangles
    case "INDICES":    return .Indices
    }

    fail InvalidFormatError{"unknown meshopt compression mode"}
}

// Returns the filter a `filter` string of the extension object names; an empty name is [[Prism.Meshopt.Filter.None]].
//
// Fails with [[Core.Errors.InvalidFormatError]] for an unknown name.
func parseFilter(name: string)->Filter fail
{
    switch name
    {
    case "", "NONE":    return .None
    case "OCTAHEDRAL":  return .Octahedral
    case "QUATERNION":  return .Quaternion
    case "EXPONENTIAL": return .Exponential
    case "COLOR":       return .Color
    }

    fail InvalidFormatError{"unknown meshopt compression filter"}
}

// Decodes one compressed buffer view into an owned array of [[Prism.Meshopt.Encoding.decodedByteCount]] bytes.
//
// Validates `encoding` first. A malformed stream fails with [[Core.Errors.InvalidFormatError]];
// nothing is read outside `source`.
//
// ```swag
// let encoding: Prism.Meshopt.Encoding = {mode: .Attributes, filter: .Octahedral, count: 24, byteStride: 4}
// let normals  = try Prism.Meshopt.decode(compressed, encoding)
// ```
func decode(source: [..] const u8, encoding: Encoding)->Array!{u8} fail
{
    try encoding.validate()
    try checkElementCount(source, encoding)

    var result: Array!{u8}
    let size = encoding.decodedByteCount()
    if size
    {
        result.reserve(size)
        result.count = size
    }

    try decodeInto(result.toSlice(), source, encoding)
    return result
}

// Fails when `source` is too short to hold the elements `encoding` declares, so that nothing is
// allocated for a count the stream cannot back.
private func checkElementCount(source: [..] const u8, encoding: Encoding) fail
{
    var needed = encoding.count
    switch encoding.mode
    {
    case .Attributes:
        // A block of elements takes at least one mode byte for every four bytes of the stride.
        let blockElements = Math.min((BlockSizeBytes / encoding.byteStride) & ~(GroupSize - 1), BlockMaxElements)
        let blocks        = encoding.count / blockElements + (encoding.count % blockElements ? 1 : 0)
        needed = blocks * (encoding.byteStride / 4)

    case .Triangles:
        needed = encoding.count / 3

    case .Indices:
        break
    }

    if needed > source.count
    {
        fail InvalidFormatError{"meshopt stream is too short for its element count"}
    }
}

// Decodes one compressed buffer view into `destination`, then applies its filter.
//
// `destination` must hold exactly [[Prism.Meshopt.Encoding.decodedByteCount]] bytes and must not overlap
// `source`; otherwise the call fails with [[Core.Errors.BadParameterError]]. A malformed stream
// fails with [[Core.Errors.InvalidFormatError]] and can leave `destination` partly written.
func decodeInto(destination: [..] u8, source: [..] const u8, encoding: Encoding) fail
{
    try encoding.validate()
    if destination.count != encoding.decodedByteCount()
    {
        fail BadParameterError{"meshopt destination size differs from the decoded view size"}
    }

    switch encoding.mode
    {
    case .Attributes:
        try decodeVertexBuffer(destination, encoding.count, encoding.byteStride, source)
        try decodeFilter(destination, encoding.count, encoding.byteStride, encoding.filter)

    case .Triangles:
        try decodeIndexBuffer(destination, encoding.count, encoding.byteStride, source)

    case .Indices:
        try decodeIndexSequence(destination, encoding.count, encoding.byteStride, source)
    }
}

// Groups of elements share one header code per byte position.
const GroupSize = 16_u64

// The largest group is 8 header bytes for 16 four-bit codes plus 16 escaped bytes.
const GroupDecodeLimit = 24_u64

// An attribute block holds at most this many bytes of elements and this many elements.
const BlockSizeBytes   = 8192_u64
const BlockMaxElements = 256_u64

// Bits per delta for each header code: version 0, then version 1 under control modes 0 and 1.
const BitsV0: [4] u8 = [0, 2, 4, 8]
const BitsV1: [5] u8 = [0, 1, 2, 4, 8]

private func overlaps(destination: [..] u8, source: [..] const u8)->bool
{
    let destinationStart = cast(u64, destination.buffer)
    let sourceStart      = cast(u64, source.buffer)
    return destination.count and
           source.count and
           destinationStart < sourceStart + source.count and
           sourceStart < destinationStart + destination.count
}

// Decodes the attribute bitstream of mode 0, version 0 or 1, into `count` elements of `byteStride` bytes.
//
// `byteStride` must be a multiple of 4 between 4 and 256, and `destination` must hold exactly
// `count * byteStride` bytes without overlapping `source`; otherwise the call fails with
// [[Core.Errors.BadParameterError]]. No filter is applied: see [[Prism.Meshopt.decodeFilter]].
#[Swag.Safety(.Overflow, false)]
func decodeVertexBuffer(destination: [..] u8, count, byteStride: u64, source: [..] const u8) fail
{
    if byteStride < 4 or
       byteStride > 256 or
       byteStride % 4 or
       destination.count / byteStride != count or
       destination.count % byteStride
    {
        fail BadParameterError{"meshopt vertex destination does not match the element count and stride"}
    }

    if overlaps(destination, source)
    {
        fail BadParameterError{"meshopt vertex destination overlaps its source"}
    }

    if source.count < 1
    {
        fail InvalidFormatError{"meshopt vertex stream is empty"}
    }

    let header = source[0]
    if (header & 0xF0) != 0xA0 or (header & 0x0F) > 1
    {
        fail InvalidFormatError{"meshopt vertex stream has an unknown header or version"}
    }

    // The tail holds the baseline element, then one channel mode per 4 bytes in version 1. It is
    // padded so that a group can always be decoded without checking each byte it reads.
    let version  = cast(u32, header & 0x0F)
    let tailSize = byteStride + (version == 0 ? 0 : byteStride / 4)
    let tailPad  = Math.max(tailSize, version == 0 ? 32_u64 : 24_u64)
    if source.count - 1 < tailPad
    {
        fail InvalidFormatError{"meshopt vertex stream is shorter than its tail"}
    }

    let data     = source.buffer
    let dataEnd  = source.count
    let tail     = dataEnd - tailSize
    let channels = data + tail + byteStride
    var lastValue: [256] u8
    Memory.copy(lastValue, data + tail, byteStride)

    // Channel modes are fixed for the whole stream; reject an invalid one before decoding.
    if version
    {
        for channel in byteStride / 4
        {
            let modeByte = channels[channel]
            if (modeByte & 3) == 3 or ((modeByte & 3) != 2 and (modeByte >> 4))
            {
                fail InvalidFormatError{"meshopt vertex stream has an invalid channel mode"}
            }
        }
    }

    let blockElements = Math.min((BlockSizeBytes / byteStride) & ~(GroupSize - 1), BlockMaxElements)
    var offset        = 1_u64
    var element       = 0_u64
    var scratch: [BlockMaxElements * 4] u8
    while element < count
    {
        let blockCount = Math.min(blockElements, count - element)
        offset  = try decodeVertexBlock(data, dataEnd, offset, destination.buffer + element * byteStride, blockCount, byteStride, lastValue, version == 0 ? null : channels, version, scratch)
        element += blockCount
    }

    if dataEnd - offset != tailPad
    {
        fail InvalidFormatError{"meshopt vertex stream size disagrees with its content"}
    }
}

// Decodes one attribute block of `count` elements and returns the offset that follows it.
#[Swag.Safety(.Overflow | .BoundCheck, false)]
private func decodeVertexBlock(data: [*] const u8, dataEnd, start: u64, target: [*] u8, count, byteStride: u64, lastValue: [*] u8, channels: maybe [*] const u8, version: u32, scratch: [*] u8)->u64 fail
{
    let alignedCount = (count + GroupSize - 1) & ~(GroupSize - 1)
    let controlSize  = version == 0 ? 0 : byteStride / 4
    if dataEnd - start < controlSize
    {
        fail InvalidFormatError{"meshopt vertex block is truncated"}
    }

    let control = data + start
    var offset  = start + controlSize
    for channel in byteStride / 4
    {
        let channelStart = channel * 4

        // Decode the four byte planes of this channel, each one element per byte.
        let controlByte = version == 0 ? 0_u8 : control[channelStart / 4]
        for plane in 4_u32
        {
            let mode  = (controlByte >> (plane * 2)) & 3
            let bytes = scratch + plane * count
            switch mode
            {
            case 3:
                if dataEnd - offset < count
                {
                    fail InvalidFormatError{"meshopt vertex block is truncated"}
                }

                Memory.copy(bytes, data + offset, count)
                offset += count

            case 2:
                Memory.clear(bytes, count)

            default:
                offset = try decodeBytes(data, dataEnd, offset, bytes, alignedCount, version, mode)
            }
        }

        // Undo the deltas of the channel and write its four bytes of every element.
        let channelMode = channels ? channels[channelStart / 4] : 0_u8
        let output      = target + channelStart
        let last        = lastValue + channelStart
        switch channelMode & 3
        {
        case 0:
            for plane in 4_u32
            {
                let bytes = scratch + plane * count
                var value = last[plane]
                var write = output + plane
                for i in count
                {
                    let delta = bytes[i]
                    value    += (0 - (delta & 1)) ^ (delta >> 1)
                    write[0] = value
                    write    += byteStride
                }

                last[plane] = value
            }

        case 1:
            for half in 2_u32
            {
                let low   = scratch + half * 2 * count
                let high  = low + count
                var value = cast(u16, last[half * 2]) | (cast(u16, last[half * 2 + 1]) << 8)
                var write = output + half * 2
                for i in count
                {
                    let delta = cast(u16, low[i]) | (cast(u16, high[i]) << 8)
                    value    += (0 - (delta & 1)) ^ (delta >> 1)
                    write[0] = cast(u8, value)
                    write[1] = cast(u8, value >> 8)
                    write    += byteStride
                }

                last[half * 2]     = cast(u8, value)
                last[half * 2 + 1] = cast(u8, value >> 8)
            }

        default:
            let rotation = cast(u8, (32 - (channelMode >> 4)) & 31)
            var value    = deref cast(*u32, last)
            var write    = output
            for i in count
            {
                let delta = cast(u32, scratch[i]) |
                            (cast(u32, scratch[count + i]) << 8) |
                            (cast(u32, scratch[2 * count + i]) << 16) |
                            (cast(u32, scratch[3 * count + i]) << 24)
                value ^= Swag.rol(delta, rotation)
                deref cast(*u32, write) = value
                write += byteStride
            }

            deref cast(*u32, last) = value
        }
    }

    return offset
}

// Decodes `size` deltas of one byte plane, a multiple of [[GroupSize]], and returns the offset that follows them.
#[Swag.Safety(.Overflow | .BoundCheck, false)]
private func decodeBytes(data: [*] const u8, dataEnd, start: u64, target: [*] u8, size: u64, version: u32, control: u8)->u64 fail
{
    let groups     = size / GroupSize
    let headerSize = (groups + 3) / 4
    if dataEnd - start < headerSize
    {
        fail InvalidFormatError{"meshopt vertex block is truncated"}
    }

    let header = data + start
    var offset = start + headerSize
    for group in groups
    {
        if dataEnd - offset < GroupDecodeLimit
        {
            fail InvalidFormatError{"meshopt vertex block is truncated"}
        }

        let code   = (header[group / 4] >> ((group % 4) * 2)) & 3
        let source = data + offset
        let output = target + group * GroupSize
        switch version == 0 ? BitsV0[code] : BitsV1[code + control]
        {
        case 0:
            Math.Simd.store(output, Math.Simd.splat(0_u8))

        case 1:
            offset += decodeGroup!{1}(source, output)

        case 2:
            offset += decodeGroup!{2}(source, output)

        case 4:
            offset += decodeGroup!{4}(source, output)

        default:
            Math.Simd.store(output, Math.Simd.load(source))
            offset += GroupSize
        }
    }

    return offset
}

// Shuffles that gather the escaped bytes of eight lanes, one per byte of sentinel mask.
//
// Lane `i` of a mask with bit `i` set reads the escaped byte counted by the set bits below it;
// any other lane reads zero (0x80). The eight shuffle bytes are packed in one word, lane 0 lowest.
private const EscapeShuffles: [256] u64 = #run
{
    var shuffles: [256] u64
    for mask in 256
    {
        var shuffle = 0_u64
        var next    = 0_u64
        for lane in 8
        {
            var entry = 0x80_u64
            if mask & (1 << lane)
            {
                entry = next
                next  += 1
            }

            shuffle |= entry << (lane * 8)
        }

        shuffles[mask] = shuffle
    }

    return shuffles
}

// Decodes 16 deltas of `Bits` bits followed by the escaped bytes, and returns the bytes consumed.
//
// A code with every bit set is the sentinel of a delta stored as the next escaped byte. Codes of
// 2 and 4 bits are packed from the most significant bit, codes of 1 bit from the least.
// The caller guarantees [[GroupDecodeLimit]] readable bytes.
//
// The codes are spread one per lane, the sentinel lanes collected as a bit mask, and two
// [[EscapeShuffles]] halves move every escaped byte to its lane in one byte shuffle.
#[Swag.Inline, Swag.Safety(.Overflow | .BoundCheck, false)]
private func decodeGroup!{Bits: u64}(source: [*] const u8, output: [*] u8)->u64
{
    const Mask      = cast(u8, (1 << Bits) - 1)
    const CodeBytes = Bits * 2

    // A 1-bit group has no literal codes: its lanes are zero or sentinels, so its codes are the mask.
    var literals:  Math.Simd.U8x16     // The codes of the lanes that are not sentinels.
    var sentinels: u32
    #static if Bits == 1
    {
        sentinels = cast(u32, source[0]) | (cast(u32, source[1]) << 8)
    }
    else
    {
        // Each step splits every byte in two, high bits first, and a word shift is what the byte
        // lanes have: the bits it drags in from the next byte are masked away at the end.
        var codes: Math.Simd.U8x16
        #static if Bits == 2
        {
            let packed = cast #bit (Math.Simd.U8x16, Math.Simd.splat(cast([*] const u32, source)[0]))
            let pairs  = Math.Simd.interleaveLow(cast #bit (Math.Simd.U8x16, cast #bit (Math.Simd.U16x8, packed) >> 4), packed)
            codes = Math.Simd.interleaveLow(cast #bit (Math.Simd.U8x16, cast #bit (Math.Simd.U16x8, pairs) >> 2), pairs)
        }
        else
        {
            let packed = cast #bit (Math.Simd.U8x16, Math.Simd.splat(cast([*] const u64, source)[0]))
            codes = Math.Simd.interleaveLow(cast #bit (Math.Simd.U8x16, cast #bit (Math.Simd.U16x8, packed) >> 4), packed)
        }

        codes &= Math.Simd.splat(Mask)
        let isSentinel = codes == Math.Simd.splat(Mask)
        literals  = codes & ~isSentinel
        sentinels = Math.Simd.bitmask(isSentinel)
    }

    let low      = sentinels & 0xFF
    let high     = sentinels >> 8
    let lowCount = cast(u64, Math.countOnes(low))
    let shuffle  = Math.Simd.interleaveLow(Math.Simd.splat(EscapeShuffles[low]), Math.Simd.splat(EscapeShuffles[high] + lowCount * 0x0101_0101_0101_0101))
    let escaped  = Math.Simd.shuffle(Math.Simd.load(source + CodeBytes), cast #bit (Math.Simd.U8x16, shuffle))
    Math.Simd.store(output, escaped | literals)

    return CodeBytes + lowCount + Math.countOnes(high)
}

// Decodes the triangle bitstream of mode 1 into `count` indices of `indexSize` bytes.
//
// `count` must be a multiple of 3, `indexSize` 2 or 4, and `destination` must hold exactly
// `count * indexSize` bytes without overlapping `source`; otherwise the call fails with
// [[Core.Errors.BadParameterError]]. 16-bit indices wrap.
#[Swag.Safety(.Overflow | .BoundCheck, false)]
func decodeIndexBuffer(destination: [..] u8, count, indexSize: u64, source: [..] const u8) fail
{
    if (indexSize != 2 and indexSize != 4) or
       count % 3 or
       destination.count / indexSize != count or
       destination.count % indexSize
    {
        fail BadParameterError{"meshopt index destination does not match the index count and size"}
    }

    if overlaps(destination, source)
    {
        fail BadParameterError{"meshopt index destination overlaps its source"}
    }

    // The shortest stream is the header, one code per triangle and the 16-byte code table.
    let triangles = count / 3
    if source.count < 17 or source.count - 17 < triangles
    {
        fail InvalidFormatError{"meshopt triangle stream is truncated"}
    }

    let data = source.buffer
    if (data[0] & 0xF0) != 0xE0 or (data[0] & 0x0F) > 1
    {
        fail InvalidFormatError{"meshopt triangle stream has an unknown header or version"}
    }

    // Version 0 had no codes for the vertices adjacent to the last free index.
    let directLimit = (data[0] & 0x0F) >= 1 ? 13_u32 : 15_u32

    // A triangle reads at most 16 extra bytes: one table byte and three five-byte indices. The
    // last 16 bytes are the code table, so a triangle starting before it stays in bounds.
    let safeEnd  = source.count - 16
    let codeAux  = data + safeEnd
    var extra    = 1 + triangles
    var next     = 0_u32
    var last     = 0_u32
    var edgeHead = 0_u32
    var vertHead = 0_u32
    var edges:    [32] u32
    var vertices: [16] u32
    Memory.set(edges, 0xFF, #sizeof(edges))
    Memory.set(vertices, 0xFF, #sizeof(vertices))

    let output16 = cast([*] u16, destination.buffer)
    let output32 = cast([*] u32, destination.buffer)
    for triangle in triangles
    {
        let code = data[1 + triangle]
        var a, b, c: u32
        if code < 0xF0
        {
            // A recent edge and a third vertex: the next new one, a cached one, or a free one.
            let edge = ((edgeHead - 1 - cast(u32, code >> 4)) & 15) * 2
            a = edges[edge]
            b = edges[edge + 1]

            let vertexCode = cast(u32, code & 15)
            if vertexCode < directLimit
            {
                let isNew = vertexCode == 0
                c        = isNew ? next : vertices[(vertHead - 1 - vertexCode) & 15]
                next     += isNew ? 1 : 0
                vertices[vertHead] = c
                vertHead = (vertHead + (isNew ? 1 : 0)) & 15
            }
            else
            {
                if extra > safeEnd
                {
                    fail InvalidFormatError{"meshopt triangle stream is truncated"}
                }

                // Codes 13 and 14 step from the last free index; 15 reads a new one.
                c        = vertexCode != 15 ? last + (vertexCode * 2) - 27 : decodeIndex(data, ref extra, last)
                last     = c
                vertices[vertHead] = c
                vertHead = (vertHead + 1) & 15
            }

            edges[edgeHead * 2]     = c
            edges[edgeHead * 2 + 1] = b
            edgeHead                = (edgeHead + 1) & 15
            edges[edgeHead * 2]     = a
            edges[edgeHead * 2 + 1] = c
            edgeHead                = (edgeHead + 1) & 15
        }
        else
        {
            var codeB, codeC: u32
            var freeA:        bool
            if code < 0xFE
            {
                // Three vertices described by an entry of the code table.
                let entry = codeAux[code & 15]
                codeB = entry >> 4
                codeC = entry & 15
                if codeB == 15 or codeC == 15
                {
                    fail InvalidFormatError{"meshopt triangle code table is invalid"}
                }
            }
            else
            {
                if extra > safeEnd
                {
                    fail InvalidFormatError{"meshopt triangle stream is truncated"}
                }

                // Three vertices described by an explicit byte; zero restarts the new-vertex counter.
                let entry = data[extra]
                extra += 1
                if entry == 0
                {
                    next = 0
                }

                codeB = entry >> 4
                codeC = entry & 15
                freeA = code == 0xFF
            }

            a = 0
            if not freeA
            {
                a    = next
                next += 1
            }

            b    = codeB == 0 ? next : (codeB == 15 ? 0 : vertices[(vertHead - codeB) & 15])
            next += codeB == 0 ? 1 : 0
            c    = codeC == 0 ? next : (codeC == 15 ? 0 : vertices[(vertHead - codeC) & 15])
            next += codeC == 0 ? 1 : 0

            if freeA
            {
                a    = decodeIndex(data, ref extra, last)
                last = a
            }

            if codeB == 15
            {
                b    = decodeIndex(data, ref extra, last)
                last = b
            }

            if codeC == 15
            {
                c    = decodeIndex(data, ref extra, last)
                last = c
            }

            vertices[vertHead] = a
            vertHead           = (vertHead + 1) & 15
            vertices[vertHead] = b
            vertHead           = (vertHead + (codeB == 0 or codeB == 15 ? 1 : 0)) & 15
            vertices[vertHead] = c
            vertHead           = (vertHead + (codeC == 0 or codeC == 15 ? 1 : 0)) & 15

            edges[edgeHead * 2]     = b
            edges[edgeHead * 2 + 1] = a
            edgeHead                = (edgeHead + 1) & 15
            edges[edgeHead * 2]     = c
            edges[edgeHead * 2 + 1] = b
            edgeHead                = (edgeHead + 1) & 15
            edges[edgeHead * 2]     = a
            edges[edgeHead * 2 + 1] = c
            edgeHead                = (edgeHead + 1) & 15
        }

        if indexSize == 2
        {
            output16[triangle * 3]     = cast(u16, a)
            output16[triangle * 3 + 1] = cast(u16, b)
            output16[triangle * 3 + 2] = cast(u16, c)
        }
        else
        {
            output32[triangle * 3]     = a
            output32[triangle * 3 + 1] = b
            output32[triangle * 3 + 2] = c
        }
    }

    // Every extra byte must be consumed, up to the code table.
    if extra != safeEnd
    {
        fail InvalidFormatError{"meshopt triangle stream size disagrees with its content"}
    }
}

// Decodes the index sequence bitstream of mode 2 into `count` indices of `indexSize` bytes.
//
// `indexSize` must be 2 or 4, and `destination` must hold exactly `count * indexSize` bytes
// without overlapping `source`; otherwise the call fails with [[Core.Errors.BadParameterError]].
// 16-bit indices wrap.
#[Swag.Safety(.Overflow | .BoundCheck, false)]
func decodeIndexSequence(destination: [..] u8, count, indexSize: u64, source: [..] const u8) fail
{
    if (indexSize != 2 and indexSize != 4) or
       destination.count / indexSize != count or
       destination.count % indexSize
    {
        fail BadParameterError{"meshopt index destination does not match the index count and size"}
    }

    if overlaps(destination, source)
    {
        fail BadParameterError{"meshopt index destination overlaps its source"}
    }

    // The shortest stream is the header, one byte per index and a 4-byte tail.
    if source.count < 5 or source.count - 5 < count
    {
        fail InvalidFormatError{"meshopt index sequence is truncated"}
    }

    let data = source.buffer
    if (data[0] & 0xF0) != 0xD0 or (data[0] & 0x0F) > 1
    {
        fail InvalidFormatError{"meshopt index sequence has an unknown header or version"}
    }

    // An index reads at most 5 bytes, and the 4-byte tail keeps a read that starts before it in bounds.
    let safeEnd  = source.count - 4
    var offset   = 1_u64
    var last: [2] u32
    let output16 = cast([*] u16, destination.buffer)
    let output32 = cast([*] u32, destination.buffer)
    for i in count
    {
        if offset >= safeEnd
        {
            fail InvalidFormatError{"meshopt index sequence is truncated"}
        }

        // The low bit selects the baseline; the rest is a zigzag delta from it.
        let code     = decodeVarint(data, ref offset)
        let baseline = code & 1
        let delta    = code >> 1
        let index    = last[baseline] + ((delta >> 1) ^ (0 - (delta & 1)))
        last[baseline] = index
        if indexSize == 2
        {
            output16[i] = cast(u16, index)
        }
        else
        {
            output32[i] = index
        }
    }

    if offset != safeEnd
    {
        fail InvalidFormatError{"meshopt index sequence size disagrees with its content"}
    }
}

// Reads one unsigned LEB128 value of at most 5 bytes; the caller guarantees 5 readable bytes.
#[Swag.Inline, Swag.Safety(.Overflow | .BoundCheck, false)]
private func decodeVarint(data: [*] const u8, offset: *u64)->u32
{
    var position = deref offset
    let lead     = data[position]
    position += 1
    if lead < 128
    {
        deref offset = position
        return lead
    }

    // The loop is bounded so that a malformed value still terminates after 5 bytes.
    var result = cast(u32, lead & 127)
    var shift  = 7_u32
    for _ in 4
    {
        let group = data[position]
        position += 1
        result   |= cast(u32, group & 127) << shift
        shift    += 7
        if group < 128
        {
            break
        }
    }

    deref offset = position
    return result
}

// Reads a zigzag delta and returns the index it reaches from `last`.
#[Swag.Inline, Swag.Safety(.Overflow, false)]
private func decodeIndex(data: [*] const u8, offset: *u64, last: u32)->u32
{
    let code = decodeVarint(data, offset)
    return last + ((code >> 1) ^ (0 - (code & 1)))
}

// Applies the decoding transform of `filter` in place to `count` elements of `byteStride` bytes.
//
// [[Prism.Meshopt.Filter.Octahedral]] and [[Prism.Meshopt.Filter.Color]] need a stride of 4 or 8, [[Prism.Meshopt.Filter.Quaternion]] a
// stride of 8 and [[Prism.Meshopt.Filter.Exponential]] a multiple of 4; `elements` must hold exactly
// `count * byteStride` bytes. Otherwise the call fails with [[Core.Errors.BadParameterError]].
// Element values outside the ranges of the specification produce unspecified results, never a
// failure or a read outside `elements`.
func decodeFilter(elements: [..] u8, count, byteStride: u64, filter: Filter) fail
{
    var validStride: bool
    switch filter
    {
    case .None:               validStride = byteStride != 0
    case .Octahedral, .Color: validStride = byteStride == 4 or byteStride == 8
    case .Quaternion:         validStride = byteStride == 8
    case .Exponential:        validStride = byteStride != 0 and byteStride % 4 == 0
    }

    if not validStride or elements.count / byteStride != count or elements.count % byteStride
    {
        fail BadParameterError{"meshopt filter elements do not match the element count and stride"}
    }

    switch filter
    {
    case .None:
        break

    case .Octahedral:
        if byteStride == 4
        {
            decodeOctahedral!{s8}(cast([*] s8, elements.buffer), count)
        }
        else
        {
            decodeOctahedral!{s16}(cast([*] s16, elements.buffer), count)
        }

    case .Quaternion:
        decodeQuaternion(cast([*] s16, elements.buffer), count)

    case .Exponential:
        decodeExponential(cast([*] u32, elements.buffer), count * (byteStride / 4))

    case .Color:
        if byteStride == 4
        {
            decodeColor!{u8, s8}(elements.buffer, count)
        }
        else
        {
            decodeColor!{u16, s16}(cast([*] u16, elements.buffer), count)
        }
    }
}

// Rounds half away from zero, as the reference decoder does, into a signed integer.
#[Swag.Inline, Swag.Safety(.Overflow | .NaN, false)]
private func roundSigned(value: f32)->s32 => cast(s32, value + (value >= 0 ? 0.5 : -0.5))

#[Swag.Safety(.Overflow | .NaN | .Math | .BoundCheck, false)]
private func decodeOctahedral!{T}(data: [*] T, count: u64)
{
    const Max = cast(f32, (1 << (#sizeof(T) * 8 - 1)) - 1)
    for i in count
    {
        let element = data + i * 4

        // The third component stores 1.0 at the precision of the other two.
        var x = cast(f32, element[0])
        var y = cast(f32, element[1])
        let z = cast(f32, element[2]) - Math.abs(x) - Math.abs(y)

        // Fold the lower hemisphere back over the diagonals.
        let t = Math.min(z, 0.0)
        x += x >= 0 ? t : -t
        y += y >= 0 ? t : -t

        let scale = Max / Math.sqrt(x * x + y * y + z * z)
        element[0] = cast(T, roundSigned(x * scale))
        element[1] = cast(T, roundSigned(y * scale))
        element[2] = cast(T, roundSigned(z * scale))
    }
}

#[Swag.Safety(.Overflow | .NaN | .Math | .BoundCheck, false)]
private func decodeQuaternion(data: [*] s16, count: u64)
{
    const Scale = 32767.0 / Math.ConstF32.Sqrt2
    for i in count
    {
        let element = data + i * 4

        // The fourth component stores 1.0 at the input precision, except its two low bits that
        // name the omitted largest component.
        let one = cast(f32, element[3] | 3)
        let x   = cast(f32, element[0])
        let y   = cast(f32, element[1])
        let z   = cast(f32, element[2])

        // The largest component is positive and completes a unit quaternion.
        let ww    = one * one * 2 - x * x - y * y - z * z
        let w     = Math.sqrt(Math.max(ww, 0.0))
        let scale = Scale / one

        let largest = cast(u64, element[3] & 3)
        let rx      = roundSigned(x * scale)
        let ry      = roundSigned(y * scale)
        let rz      = roundSigned(z * scale)
        let rw      = cast(s32, w * scale + 0.5)
        element[(largest + 1) & 3] = cast(s16, rx)
        element[(largest + 2) & 3] = cast(s16, ry)
        element[(largest + 3) & 3] = cast(s16, rz)
        element[largest] = cast(s16, rw)
    }
}

// Exact for exponents within [-100, 100], the range of the specification.
#[Swag.Safety(.Overflow | .NaN | .BoundCheck, false)]
private func decodeExponential(data: [*] u32, count: u64)
{
    for i in count
    {
        let bits     = data[i]
        let mantissa = cast(s32, bits << 8) >> 8
        let exponent = cast(s32, bits) >> 24
        let power    = cast #bit (f32, cast(u32, exponent + 127) << 23)
        data[i] = cast #bit (u32, power * cast(f32, mantissa))
    }
}

#[Swag.Safety(.Overflow | .NaN | .BoundCheck, false)]
private func decodeColor!{T, S}(data: [*] T, count: u64)
{
    const Max = cast(f32, (1 << (#sizeof(T) * 8)) - 1)
    for i in count
    {
        let element = data + i * 4

        // The alpha component carries the precision K as its highest set bit.
        var alphaScale = cast(s32, element[3])
        alphaScale |= alphaScale >> 1
        alphaScale |= alphaScale >> 2
        alphaScale |= alphaScale >> 4
        alphaScale |= alphaScale >> 8

        let luma = cast(s32, element[0])
        let co   = cast(s32, cast #bit (S, element[1]))
        let cg   = cast(s32, cast #bit (S, element[2]))
        let r    = luma + co - cg
        let g    = luma + cg
        let b    = luma - co - cg

        // Widen alpha by one bit, repeating its lowest bit.
        var alpha = cast(s32, element[3])
        alpha = ((alpha << 1) & alphaScale) | (alpha & 1)

        let scale = Max / cast(f32, alphaScale)
        element[0] = cast(T, cast(s32, cast(f32, r) * scale + 0.5))
        element[1] = cast(T, cast(s32, cast(f32, g) * scale + 0.5))
        element[2] = cast(T, cast(s32, cast(f32, b) * scale + 0.5))
        element[3] = cast(T, cast(s32, cast(f32, alpha) * scale + 0.5))
    }
}
