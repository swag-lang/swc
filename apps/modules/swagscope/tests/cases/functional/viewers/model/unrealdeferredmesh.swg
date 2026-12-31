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

// A grid of quads whose corners are all separate. The right half uses a second material, or the last
// rows with `byRows`, so that both materials cover long runs of triangles.
func gridDescription(whiteColors: bool, side: u32 = Side, byRows = false)->Array!{u8}
{
    var positions, normals:        Array!{Vector3}
    var uv:                        Array!{Vector2}
    var colors:                    Array!{Vector4}
    var vertices, corners, groups: Array!{u32}
    for y in side + 1
    {
        for x in side + 1
        {
            positions.add({cast(f32, x) * 100, cast(f32, y) * 100, cast(f32, (x * y) % 7)})
        }
    }

    for y in side
    {
        for x in side
        {
            let at = y * (side + 1) + x
            for vertex in [at, at + 1, at + side + 2, at, at + side + 2, at + side + 1]
            {
                corners.add(cast(u32, vertices.count))
                vertices.add(vertex)
                normals.add({0, 0, 1})
                uv.add({cast(f32, vertex % (side + 1)) / side, cast(f32, vertex / (side + 1)) / side})
                colors.add(whiteColors ? Vector4{1, 1, 1, 1} : {0.5, 1, 1, 1})
            }

            for _ in 2
            {
                groups.add((byRows ? y < side / 3 : x < side / 2) ? 0 : 1)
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
    beginElement(ref result, "Triangles", side * side * 2, 2)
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

// `properties` are those of the mesh, whose names follow the three of the package.
func meshPackage(raw: [..] const u8, properties: [..] const u8 = [])->Package
{
    var result = Package{version: 1017}
    for name in ["None", "Grid", "StaticMeshDescriptionBulkData", "ExtendedBounds", "Origin", "BoxExtent", "StructProperty",
                 "SourceModels", "ArrayProperty", "BuildSettings", "BuildScale3D"]
    {
        result.names.add(String.from(name))
    }

    let start = 9 + properties.count
    result.imports.add({nameIndex: 2})
    result.exports.add({nameIndex: 1, size: start})
    result.exports.add({classIndex: -1, outer: 1, nameIndex: 2, offset: start, size: 69})
    result.data.add(0)
    result.data.add(properties)
    result.data.resize(start + 13 + 40)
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
            var stop: Swag.AtomicFlag
            discard stop.raise()
            var failure: Swag.Error
            discard catch file.decodePreview(bytes, 8, ref stop) into failure
            Swag.require(not failure.isEmpty())

            let preview = expect file.decodePreview(bytes, 8)
            Swag.require(preview.positions.count <= 8 * 8 * 8 and preview.indices.count < file.indexCount)
            Swag.require(preview.normals.count == preview.positions.count and preview.texCoords().count == preview.positions.count)
            Swag.require(preview.colors.count == (white ? 0 : preview.positions.count))
            for position, at in preview.positions
            {
                let uv = preview.texCoords()[at]
                Swag.require(preview.normals[at] == expected.normals[0])
                if not white
                {
                    Swag.require(preview.colors[at] == expected.colors[0])
                }
                Swag.require(Math.abs(position.x - uv.x * Side) < 0.0001 and Math.abs(position.z - uv.y * Side) < 0.0001)
                Swag.require(index == 0 ? position.x <= Side / 2 : position.x >= Side / 2)
            }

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

func addProperty(bytes: *Array!{u8}, name, kind: u32, data: [..] const u8)
{
    for word in [name, 0, kind, 0, 0, cast(u32, data.count)]
    {
        bytes.addLittleEndian(word)
    }

    bytes.add(0)
    bytes.add(data)
}

func vectorBytes(x, y, z: f64)->Array!{u8}
{
    var result: #returntype
    for value in [x, y, z]
    {
        result.addLittleEndian(cast #bit(u64, value))
    }

    return result
}

// The properties of a mesh with a stored box, and the build scale of its first source when it is not one.
func boxProperties(scale: f64)->Array!{u8}
{
    var box, build, model, models, result: Array!{u8}
    addProperty(ref box, 4, 6, vectorBytes(4800, 4800, 0).toSlice())
    addProperty(ref box, 5, 6, vectorBytes(5000, 5000, 100).toSlice())
    box.addLittleEndian(0_u64)     // The end of the properties.
    addProperty(ref result, 3, 6, box.toSlice())
    if scale != 1
    {
        addProperty(ref build, 10, 6, vectorBytes(scale, scale, scale).toSlice())
        build.addLittleEndian(0_u64)     // The end of the properties.
        addProperty(ref model, 9, 6, build.toSlice())
        model.addLittleEndian(0_u64)     // The end of the properties.
        models.addLittleEndian(1_u32)
        models.add(model.toSlice())
        addProperty(ref result, 7, 8, models.toSlice())
    }

    return result
}

// The box that the editor stored replaces a scan of the positions, unless the build scaled them.
#test
{
    let root = Gui.Testing.tempFilePath("scope-ue-box-", "")
    expect Directory.create(root)
    defer catch Directory.delete(root, recurse: true)
    let raw = gridDescription(true)
    for scale in [1_f64, 2]
    {
        var package = meshPackage(raw.toSlice(), boxProperties(scale).toSlice())
        let whole   = expect readMesh(ref package, 0)
        package.path = Path.combine(root, "Box.uasset")
        expect File.writeAllBytes(package.path, package.data.toSlice())
        let left = expect readMesh(ref package, 0)
        let box  = left.mesh.primitives[0].deferred.bounds
        if scale == 1
        {
            Swag.require(box.min.isEqualEpsilon({-2, -1, -2}, 1e-4) and box.max.isEqualEpsilon({98, 1, 98}, 1e-4))
        }
        else
        {
            Swag.require(box.min == whole.mesh.bounds().min and box.max == whole.mesh.bounds().max)
        }

        Swag.require(left.mesh.primitives[0].deferred.indexCount == Quads * 3)
    }
}

// Blocks stored alike are known from the first of them, and long runs of one material are counted exactly.
#test
{
    const Wide = 256_u32
    let raw      = gridDescription(true, Wide, byRows: true)
    let packed   = compressedBuffer(raw.toSlice())
    var reader   = expect PayloadReader.open(packed.toSlice(), raw.count)
    let block    = 1_u64 << BlockLog2
    var repeated = 0_u64
    for index in 1 until raw.count / block
    {
        reader.offset = index * block
        let end = reader.repeatedUntil((index - 1) * block, raw.count)
        Swag.require(end >= reader.offset and end <= raw.count)
        for at in index until end / block
        {
            Swag.require(raw.toSlice()[at * block until (at + 1) * block] == raw.toSlice()[(index - 1) * block until index * block])
            repeated += 1
        }

        // A block read in part says nothing of the next one.
        Swag.require(reader.repeatedUntil((index - 1) * block + 1, raw.count) == reader.offset)
        Swag.require(reader.repeatedUntil((index - 1) * block, (index + 1) * block - 1) == reader.offset)
    }

    Swag.require(repeated > 8)

    let root = Gui.Testing.tempFilePath("scope-ue-runs-", "")
    expect Directory.create(root)
    defer catch Directory.delete(root, recurse: true)
    var package = meshPackage(raw.toSlice())
    package.path = Path.combine(root, "Runs.uasset")
    expect File.writeAllBytes(package.path, package.data.toSlice())
    let left = expect readMesh(ref package, 0)
    Swag.require(left.slots.toSlice() == [0_u32, 1])
    let first = cast(u64, Wide / 3) * Wide * 6
    Swag.require(left.mesh.primitives[0].deferred.indexCount == first)
    Swag.require(left.mesh.primitives[1].deferred.indexCount == cast(u64, Wide) * Wide * 6 - first)
    for ref primitive in left.mesh.primitives
    {
        let range   = primitive.deferred.ranges[0]
        let decoded = expect primitive.deferred.decode([package.data.toSlice()[range.offset until range.offset + range.size]])
        Swag.require(decoded.indices.count == primitive.deferred.indexCount and decoded.colors.isEmpty())
    }
}
