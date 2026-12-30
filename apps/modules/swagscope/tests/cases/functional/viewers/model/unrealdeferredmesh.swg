#global private

using Core, Core.Math, Viewers.Model.Unreal

const Side      = 96_u32
const Quads     = Side * Side
const BlockLog2 = 16_u32

func addValues!{T}(bytes: *Array!{u8}, values: [..] const T)
{
    bytes.add(Swag.makeSlice(cast([*] const u8, values.buffer), values.count * #sizeof(T)))
}

func addName(bytes: *Array!{u8}, name: string)
{
    bytes.addLittleEndian(cast(u32, name.count + 1))
    bytes.add(cast([..] const u8, name))
    bytes.add(0)
}

func beginElement(bytes: *Array!{u8}, name: string, count, attributes: u32)
{
    addName(bytes, name)
    bytes.addLittleEndian(1_u32)     // Channels.
    bytes.addLittleEndian(count)
    for _ in (count + 31) / 32
    {
        bytes.addLittleEndian(Swag.U32.Max)
    }

    bytes.addLittleEndian(0_u32)     // Holes.
    bytes.addLittleEndian(count)
    bytes.addLittleEndian(attributes)
}

func addAttribute!{T}(bytes: *Array!{u8}, name: string, kind, extent: u32, values: [..] const T)
{
    addName(bytes, name)
    let count = cast(u32, values.count)
    for field in [kind, extent, count / extent, 1, extent, cast(u32, #sizeof(T)), count]
    {
        bytes.addLittleEndian(field)
    }

    addValues(bytes, values)
    bytes.resize(bytes.count + #sizeof(T) + 4)     // Default value and flags.
}

// A grid of quads whose right half uses a second material, and whose corners are all separate.
func gridDescription(whiteColors: bool)->Array!{u8}
{
    var positions, normals: Array!{Vector3}
    var uv:                 Array!{Vector2}
    var colors:             Array!{Vector4}
    var vertices, corners, groups: Array!{u32}
    for y in Side + 1
    {
        for x in Side + 1
        {
            positions.add({cast(f32, x) * 100, cast(f32, y) * 100, cast(f32, (x * y) % 7)})
        }
    }

    for y in Side
    {
        for x in Side
        {
            let at = y * (Side + 1) + x
            for vertex in [at, at + 1, at + Side + 2, at, at + Side + 2, at + Side + 1]
            {
                corners.add(cast(u32, vertices.count))
                vertices.add(vertex)
                normals.add({0, 0, 1})
                uv.add({cast(f32, vertex % (Side + 1)) / Side, cast(f32, vertex / (Side + 1)) / Side})
                colors.add(whiteColors ? Vector4{1, 1, 1, 1} : {0.5, 1, 1, 1})
            }

            for _ in 2
            {
                groups.add(x < Side / 2 ? 0 : 1)
            }
        }
    }

    var result: #returntype
    result.addLittleEndian(4_u32)
    beginElement(ref result, "Vertices", cast(u32, positions.count), 1)
    addAttribute(ref result, "Position", 1, 1, positions.toSlice())
    beginElement(ref result, "VertexInstances", cast(u32, vertices.count), 4)
    addAttribute(ref result, "VertexIndex", 4, 1, vertices.toSlice())
    addAttribute(ref result, "Normal", 1, 1, normals.toSlice())
    addAttribute(ref result, "TextureCoordinate", 2, 1, uv.toSlice())
    addAttribute(ref result, "Color", 0, 1, colors.toSlice())
    beginElement(ref result, "Triangles", Quads * 2, 2)
    addAttribute(ref result, "VertexInstanceIndex", 4, 3, corners.toSlice())
    addAttribute(ref result, "PolygonGroupIndex", 4, 1, groups.toSlice())
    beginElement(ref result, "PolygonGroups", 2, 0)
    return result
}

// Compresses `raw` in independent blocks, as the editor stores a payload.
func compressedBuffer(raw: [..] const u8)->Array!{u8}
{
    let block = 1_u64 << BlockLog2
    let count = (raw.count - 1) / block + 1
    var sizes, blocks: Array!{u8}
    for index in count
    {
        let part   = raw[index * block until Math.min((index + 1) * block, raw.count)]
        let packed = expect Compress.Lz4.compress(part)
        let kept   = packed.count < part.count ? packed.toSlice() : part
        let at     = sizes.count
        sizes.resize(at + 4)
        Math.writeBigEndian(sizes.toSlice(), at, cast(u32, kept.count))
        blocks.add(kept)
    }

    var result: #returntype
    result.resize(64)
    let bytes = result.toSlice()
    Math.writeBigEndian(bytes, 0, 0xB7756362_u32)
    bytes[8]  = 4
    bytes[11] = cast(u8, BlockLog2)
    Math.writeBigEndian(bytes, 12, cast(u32, count))
    Math.writeBigEndian(bytes, 16, raw.count)
    Math.writeBigEndian(bytes, 24, 64 + sizes.count + blocks.count)
    result.add(sizes.toSlice())
    result.add(blocks.toSlice())
    return result
}

func meshPackage(raw: [..] const u8)->Package
{
    var result = Package{version: 1017}
    for name in ["None", "Grid", "StaticMeshDescriptionBulkData"]
    {
        result.names.add(String.from(name))
    }

    result.imports.add({nameIndex: 2})
    result.exports.add({nameIndex: 1, size: 9})
    result.exports.add({classIndex: -1, outer: 1, nameIndex: 2, offset: 9, size: 69})
    result.data.resize(9 + 13 + 40)
    result.data.addLittleEndian(raw.count)
    result.data.addLittleEndian(result.data.count + 8)
    result.data.add(compressedBuffer(raw).toSlice())
    return result
}

// A large mesh stays in its package. What Prism decodes later is what an import of the
// whole mesh builds, and the import states its streams, box and triangles exactly.
#test
{
    let root = Gui.Testing.tempFilePath("scope-ue-mesh-", "")
    expect Directory.create(root)
    defer catch Directory.delete(root, recurse: true)
    for white in [false, true]
    {
        var package = meshPackage(gridDescription(white).toSlice())
        let whole   = expect readMesh(ref package, 0)
        Swag.require(whole.mesh.primitives.count == 2 and whole.mesh.primitives[0].deferred.isEmpty())

        package.path = Path.combine(root, "Grid.uasset")
        expect File.writeAllBytes(package.path, package.data.toSlice())
        let left = expect readMesh(ref package, 0)
        Swag.require(left.slots.toSlice() == whole.slots.toSlice())
        for ref primitive, index in left.mesh.primitives
        {
            let file     = ref primitive.deferred
            let expected = ref whole.mesh.primitives[index]
            Swag.require(primitive.positions.isEmpty() and file.ranges.count == 1)
            Swag.require(file.indexCount == Quads * 3 and file.hasTexCoords(0) and not file.hasTexCoords(1))
            Swag.require(file.bounds.min == whole.mesh.bounds().min and file.bounds.max == whole.mesh.bounds().max)

            let range   = file.ranges[0]
            let bytes   = package.data.toSlice()[range.offset until range.offset + range.size]
            let decoded = expect file.decode([bytes])
            Swag.require(decoded.positions.toSlice() == expected.positions.toSlice())
            Swag.require(decoded.normals.toSlice() == expected.normals.toSlice())
            Swag.require(decoded.texCoords() == expected.texCoords())
            Swag.require(decoded.colors.count == (white ? 0 : decoded.positions.count))
            Swag.require(decoded.indices.toSlice() == expected.indices.toSlice())

            // Corners with equal attributes share a vertex.
            Swag.require(decoded.positions.count == cast(u64, Side / 2 + 1) * (Side + 1))
        }

        Swag.require((expect Directory.enumerate(root, {})).count == 1)
    }
}

// Reads that cross blocks, go back and skip deliver the bytes of a whole decompression.
#test
{
    let raw    = gridDescription(false)
    let packed = compressedBuffer(raw.toSlice())
    var reader = expect PayloadReader.open(packed.toSlice(), raw.count)
    Swag.require((expect reader.readAll()).toSlice() == raw.toSlice())
    for place in [0_u64, 65530, 131000, 40, raw.count - 100]
    {
        reader.offset = place
        for count in [10_u64, 90]
        {
            let at = reader.offset
            Swag.require((expect reader.read(count)) == raw.toSlice()[at until at + count])
        }
    }

    reader.offset = 10
    Swag.require((expect reader.read(200000)) == raw.toSlice()[10 until 200010])
    var failed = false
    catch { try reader.skip(raw.count) } { failed = true }
    Swag.require(failed)
}
