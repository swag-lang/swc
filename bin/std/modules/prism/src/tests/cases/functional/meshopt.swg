#global if #command == Swag.CompilerCommand.Test
#global private

using Core

// The extension object of a compressed buffer view, as the meshopt cube fixture writes it.
struct MeshoptView
{
    buffer:     u32
    byteOffset: u64
    byteLength: u64
    byteStride: u64
    count:      u64
    mode:       String
    filter:     String
}

struct MeshoptViewExtensions
{
    #[Serialization.Key("KHR_meshopt_compression")]
    compression: MeshoptView
}

struct MeshoptBufferView
{
    byteOffset: u64
    byteLength: u64
    extensions: MeshoptViewExtensions
}

struct MeshoptDocument
{
    bufferViews: Array!{MeshoptBufferView}
}

// Returns the bytes of a fixture file.
func readFixture(fileName: string, loc = #callerlocation)->Array!{u8}
{
    return expect File.readAllBytes(testFixturePath(fileName, loc))
}

// Returns the encoding a view's extension object declares.
func viewEncoding(view: MeshoptView)->Meshopt.Encoding
{
    var result: #returntype
    result.mode       = expect Meshopt.parseMode(view.mode)
    result.filter     = expect Meshopt.parseFilter(view.filter)
    result.count      = view.count
    result.byteStride = view.byteStride
    return result
}

// Returns the index at `position` of a decoded index view.
func indexAt(bytes: [..] const u8, indexSize, position: u64)->u32
{
    if indexSize == 2
    {
        return Math.make16(bytes[position * 2 + 1], bytes[position * 2])
    }

    let at = position * 4
    return Math.make32(bytes[at + 3], bytes[at + 2], bytes[at + 1], bytes[at])
}

// Returns whether the triangle at `triangle` of `decoded` is a rotation of the same triangle in `expected`.
//
// The triangle codec may start a triangle at another corner; the winding is preserved.
func isSameTriangle(decoded, expected: [..] const u8, indexSize, triangle: u64)->bool
{
    let first = triangle * 3
    for rotation in 3
    {
        var isSame = true
        for corner in 3
        {
            let decodedIndex  = indexAt(decoded, indexSize, first + (corner + rotation) % 3)
            let expectedIndex = indexAt(expected, indexSize, first + corner)
            if decodedIndex != expectedIndex
            {
                isSame = false
            }
        }

        if isSame
        {
            return true
        }
    }

    return false
}

// Every compressed view of the Khronos meshopt cube decodes to its uncompressed fallback. The
// fixture covers both attribute bitstream versions, the triangle and index codecs with 16-bit
// and 32-bit indices, and the four filters.
#test
{
    let json       = readFixture("khronos/meshopt-cube-test.gltf")
    let compressed = readFixture("khronos/meshopt-cube-test.bin")
    let fallback   = readFixture("khronos/meshopt-cube-test-fallback.bin")

    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    let document = expect decoder.readAll!{MeshoptDocument}(json.toSlice())
    defer Memory.delete(document)

    var views:    u32
    var versions: [2] u32
    var modes:    [3] u32
    var filters:  [5] u32
    for view in document.bufferViews where view.extensions.compression.byteLength
    {
        let extension = view.extensions.compression
        let encoding  = viewEncoding(extension)
        let source    = compressed[extension.byteOffset until extension.byteOffset + extension.byteLength]
        let expected  = fallback[view.byteOffset until view.byteOffset + view.byteLength]
        let decoded   = expect Meshopt.decode(source, encoding)
        Swag.require(decoded.count == expected.count)

        if encoding.mode == .Triangles
        {
            for triangle in encoding.count / 3
            {
                Swag.require(isSameTriangle(decoded.toSlice(), expected, encoding.byteStride, triangle))
            }
        }
        else
        {
            Swag.require(Memory.compare(decoded.toSlice().buffer, expected.buffer, expected.count) == 0)
        }

        if encoding.mode == .Attributes
        {
            versions[source[0] & 1] += 1
        }

        views += 1
        modes[cast(u32, encoding.mode)]     += 1
        filters[cast(u32, encoding.filter)] += 1
    }

    Swag.require(views == 60)
    Swag.require(versions[0] and versions[1])
    for count in modes
    {
        Swag.require(count != 0)
    }

    for count in filters
    {
        Swag.require(count != 0)
    }
}

// Imported without a registered decoder, the meshopt cube reads its compressed views and matches
// the same document read from its uncompressed fallback.
#test
{
    var json = expect File.readAllText(testFixturePath("khronos/meshopt-cube-test.gltf"))
    json.replace("\"MeshoptCubeTest.bin\"", Format.toString("\"data:application/octet-stream;base64,%\"", Base64.encode(readFixture("khronos/meshopt-cube-test.bin").toSlice())))
    json.replace("\"MeshoptCubeTestFallback.bin\"", Format.toString("\"data:application/octet-stream;base64,%\"", Base64.encode(readFixture("khronos/meshopt-cube-test-fallback.bin").toSlice())))
    let white: [4] u8 = [255, 255, 255, 255]
    let png           = expect Pixel.Image.create(1, 1, .RGBA8, white).encodeToBytes("white.png")
    let pngUri        = Format.toString("data:image/png;base64,%", Base64.encode(png.toSlice()))
    for name in ["row0", "row1", "row2", "row3", "row4", "col0", "col1", "col2", "col3", "col4"]
    {
        json.replace(Format.toString("%.png", name), pngUri)
    }

    let compressed = expect Scene.decode(json, "")
    Swag.require(compressed.ignoredExtensions.isEmpty())

    // Under another name the extension is ignored, and every view comes from the fallback buffer.
    json.replace("KHR_meshopt_compression", "EXT_unknown_compression")
    let plain = expect Scene.decode(json, "")
    Swag.require(compressed.meshes.count == plain.meshes.count)
    for mesh, index in compressed.meshes
    {
        Swag.require(mesh.primitives.count == plain.meshes[index].primitives.count)
        for primitive, at in mesh.primitives
        {
            let expected = plain.meshes[index].primitives[at]
            Swag.require(primitive.indices.count == expected.indices.count)
            Swag.require(primitive.positions.count == expected.positions.count)
            for position, vertex in primitive.positions
            {
                Swag.require(deref position == expected.positions[vertex])
            }
        }
    }
}

// Returns whether decoding `source` with `encoding` fails.
func decodeFails(source: [..] const u8, encoding: Meshopt.Encoding)->bool
{
    var error: Swag.Error
    discard catch Meshopt.decode(source, encoding) into error
    return error.value() != null
}

// Returns the compressed bytes and the encoding of the first view of the cube that uses `mode`.
func cubeView(mode: Meshopt.Mode, loc = #callerlocation)->{bytes: Array!{u8}, encoding: Meshopt.Encoding}
{
    let json       = readFixture("khronos/meshopt-cube-test.gltf", loc)
    let compressed = readFixture("khronos/meshopt-cube-test.bin", loc)

    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    let document = expect decoder.readAll!{MeshoptDocument}(json.toSlice())
    defer Memory.delete(document)

    for view in document.bufferViews where view.extensions.compression.byteLength
    {
        let extension = view.extensions.compression
        let encoding  = viewEncoding(extension)
        if encoding.mode == mode and encoding.count >= 24
        {
            var bytes: Array!{u8}
            bytes.add(compressed[extension.byteOffset until extension.byteOffset + extension.byteLength])
            return {#move bytes, encoding}
        }
    }

    Swag.require(false, "the cube has no view with this mode")
    return {{}, {}}
}

// A stream cut short, extended, or with a wrong header fails instead of reading past its end.
#test
{
    for mode in [Meshopt.Mode.Attributes, .Triangles, .Indices]
    {
        let view  = cubeView(mode)
        let bytes = view.bytes.toSlice()
        discard expect Meshopt.decode(bytes, view.encoding)

        for length in bytes.count
        {
            Swag.require(decodeFails(bytes[until length], view.encoding))
        }

        var extended = view.bytes
        extended.add(0)
        Swag.require(decodeFails(extended.toSlice(), view.encoding))

        var header = view.bytes
        header[0] ^= 0x40
        Swag.require(decodeFails(header.toSlice(), view.encoding))
    }
}

// Corrupted content decodes to some values or fails, but never reads or writes out of bounds.
#test
{
    var random: Random.Generator
    random.seedU32(24)
    for mode in [Meshopt.Mode.Attributes, .Triangles, .Indices]
    {
        let view = cubeView(mode)
        for 2000
        {
            var corrupted = view.bytes
            for 1 + random.nextU32() % 4
            {
                let at = 1 + cast(u64, random.nextU32()) % (corrupted.count - 1)
                corrupted[at] = cast(u8, random.nextU32() & 0xFF)
            }

            discard decodeFails(corrupted.toSlice(), view.encoding)
        }
    }
}

// Layouts that break the rules of the specification fail before decoding.
#test
{
    let empty: [..] const u8 = []
    Swag.require(decodeFails(empty, {mode: .Attributes, count: 1, byteStride: 6}))
    Swag.require(decodeFails(empty, {mode: .Attributes, count: 1, byteStride: 260}))
    Swag.require(decodeFails(empty, {mode: .Triangles, count: 4, byteStride: 2}))
    Swag.require(decodeFails(empty, {mode: .Indices, count: 3, byteStride: 8}))
    Swag.require(decodeFails(empty, {mode: .Indices, filter: .Color, count: 3, byteStride: 4}))
    Swag.require(decodeFails(empty, {mode: .Attributes, filter: .Quaternion, count: 1, byteStride: 4}))
    Swag.require(decodeFails(empty, {mode: .Attributes, filter: .Octahedral, count: 1, byteStride: 12}))
    scope
    {
        var error: Swag.Error
        discard catch Meshopt.parseMode("STRIPS") into error
        Swag.require(error.value() != null)
    }

    scope
    {
        var error: Swag.Error
        discard catch Meshopt.parseFilter("ZIGZAG") into error
        Swag.require(error.value() != null)
    }

    Swag.require(expect Meshopt.parseFilter("") == .None)

    // A destination of the wrong size, or one that overlaps the source, is refused.
    let view = cubeView(.Attributes)
    var small: [8] u8
    scope
    {
        var error: Swag.Error
        discard catch Meshopt.decodeInto(small, view.bytes.toSlice(), view.encoding) into error
        Swag.require(error.value() != null)
    }

    var buffer = view.bytes
    buffer.resize(Math.max(view.bytes.count, view.encoding.decodedByteCount()))
    scope
    {
        var error: Swag.Error
        discard catch Meshopt.decodeVertexBuffer(buffer[until view.encoding.decodedByteCount()], view.encoding.count, view.encoding.byteStride, buffer[until view.bytes.count]) into error
        Swag.require(error.value() != null)
    }
}

// Filters decode the values of the specification's formulas.
#test
{
    // Octahedral: (0, 0) with K = 8 is +Z; (127, 0) is +X.
    var octahedral: [8] s8 = [0, 0, 127, 9, 127, 0, 127, -3]
    expect Meshopt.decodeFilter(cast([*] u8, octahedral.buffer)[until 8], 2, 4, .Octahedral)
    Swag.require(octahedral[0] == 0 and octahedral[1] == 0 and octahedral[2] == 127 and octahedral[3] == 9)
    Swag.require(octahedral[4] == 127 and octahedral[5] == 0 and octahedral[6] == 0 and octahedral[7] == -3)

    // Quaternion: the identity with K = 16, the omitted component being w (index 3).
    var quaternion: [4] s16 = [0, 0, 0, 32767]
    expect Meshopt.decodeFilter(cast([*] u8, quaternion.buffer)[until 8], 1, 8, .Quaternion)
    Swag.require(quaternion[0] == 0 and quaternion[1] == 0 and quaternion[2] == 0 and quaternion[3] == 32767)

    // Exponential: 3 * 2^-1 and -5 * 2^2.
    var exponential: [2] u32 = [0xFF000003, 0x02FFFFFB]
    expect Meshopt.decodeFilter(cast([*] u8, exponential.buffer)[until 8], 2, 4, .Exponential)
    Swag.require(cast #bit (f32, exponential[0]) == 1.5)
    Swag.require(cast #bit (f32, exponential[1]) == -20.0)

    // Color: gray Y = 100 with K = 8 and opaque alpha.
    var color: [4] u8 = [100, 0, 0, 0xFF]
    expect Meshopt.decodeFilter(color[until 4], 1, 4, .Color)
    Swag.require(color[0] == 100 and color[1] == 100 and color[2] == 100 and color[3] == 255)
}

// Writes an attribute stream of `count` elements of `stride` bytes with every byte plane coded as
// byte deltas, and the elements it decodes to.
//
// Groups cycle through every header code under every control mode, and through escape rates
// from none to every lane, so each group width meets each sentinel pattern. The deltas are known
// before they are packed, which makes the expected elements independent of the decoder.
#[Swag.Safety(.Overflow, false)]
func encodeDeltas(count, stride: u64, version: u32, random: *Random.Generator)->{stream: Array!{u8}, expected: Array!{u8}}
{
    const BitsV0: [4] u8 = [0, 2, 4, 8]
    const BitsV1: [5] u8 = [0, 1, 2, 4, 8]
    var result: #returntype
    var last:   [256] u8
    for k in stride
    {
        last[k] = cast(u8, random.nextU32())
    }

    let baseline = last
    result.stream.add(cast(u8, 0xA0 | version))
    result.expected.resize(count * stride)

    let blockElements = Math.min((8192 / stride) & ~15_u64, 256_u64)
    var element       = 0_u64
    var groupIndex    = 0_u64
    var deltas: [256] u8
    while element < count
    {
        let blockCount = Math.min(blockElements, count - element)
        let groups     = (blockCount + 15) / 16
        var controls: [64] u8
        if version
        {
            // Control mode 0 or 1 for each byte plane of each channel.
            for channel in stride / 4
            {
                controls[channel] = cast(u8, random.nextU32() & 0x55)
                result.stream.add(controls[channel])
            }
        }

        for k in stride
        {
            let control = version ? (controls[k / 4] >> cast(u8, (k % 4) * 2)) & 3 : 0_u8
            let header  = result.stream.count
            for (groups + 3) / 4
            {
                result.stream.add(0)
            }

            for group in groups
            {
                let code = cast(u8, groupIndex % 4)
                let rate = (groupIndex / 4) % 5     // Escapes in 0, 1, 2, 3 or 4 quarters of the lanes.
                groupIndex += 1
                result.stream[header + group / 4] |= code << cast(u8, (group % 4) * 2)

                let bits  = version ? BitsV1[code + control] : BitsV0[code]
                let delta = deltas.buffer + group * 16
                switch bits
                {
                case 0:
                    Memory.clear(delta, 16)

                case 8:
                    for i in 16
                    {
                        delta[i] = cast(u8, random.nextU32())
                        result.stream.add(delta[i])
                    }

                default:
                    let sentinel = cast(u8, (1 << bits) - 1)
                    let codes    = result.stream.count
                    for bits * 2
                    {
                        result.stream.add(0)
                    }

                    var escaped: Array!{u8}
                    for i in 16
                    {
                        var value = sentinel
                        if random.nextU32() % 4 < rate
                        {
                            delta[i] = cast(u8, random.nextU32())
                            escaped.add(delta[i])
                        }
                        else
                        {
                            value    = cast(u8, random.nextU32() % sentinel)
                            delta[i] = value
                        }

                        if bits == 1
                        {
                            result.stream[codes + (i >> 3)] |= value << cast(u8, i & 7)
                        }
                        else
                        {
                            result.stream[codes + ((i * bits) >> 3)] |= value << cast(u8, 8 - bits - ((i * bits) & 7))
                        }
                    }

                    result.stream.add(escaped.toSlice())
                }
            }

            for i in blockCount
            {
                let delta = deltas[i]
                last[k] += (0 - (delta & 1)) ^ (delta >> 1)
                result.expected[(element + i) * stride + k] = last[k]
            }
        }

        element += blockCount
    }

    // The tail: padding, the baseline element, then channel mode 0 for every channel in version 1.
    let tailSize = stride + (version ? stride / 4 : 0)
    for Math.max(tailSize, version ? 24_u64 : 32_u64) - tailSize
    {
        result.stream.add(0)
    }

    result.stream.add(baseline[until stride])
    for version ? stride / 4 : 0
    {
        result.stream.add(0)
    }

    return result
}

// Groups of every width, with sentinels in no lane, some lanes or every lane, decode to the
// deltas they were packed from, in both versions and across block and group tails.
#test
{
    var random: Random.Generator
    random.seedU32(16)
    for version in 2
    {
        for layout in [{count: 1, stride: 4}, {count: 37, stride: 12}, {count: 600, stride: 4}, {count: 1000, stride: 36}]
        {
            let encoded = encodeDeltas(cast(u64, layout.count), cast(u64, layout.stride), cast(u32, version), ref random)
            var decoded: Array!{u8}
            decoded.resize(encoded.expected.count)
            expect Meshopt.decodeVertexBuffer(decoded.toSlice(), cast(u64, layout.count), cast(u64, layout.stride), encoded.stream.toSlice())
            Swag.require(Memory.compare(decoded.toSlice().buffer, encoded.expected.toSlice().buffer, encoded.expected.count) == 0)
        }
    }
}
