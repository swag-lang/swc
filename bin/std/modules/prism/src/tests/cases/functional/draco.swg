#global if #command == Swag.CompilerCommand.Test
#global private

using Core

// The uncompressed primitive a Draco fixture was encoded from, as the plain glTF of the same
// Khronos sample stores it: positions, then normals and texture coordinates when present.
struct DracoReference
{
    vertexCount: u64
    positions:   Array!{f32}
    normals:     Array!{f32}
    texCoords:   Array!{f32}
    indices:     Array!{u32}
}

func readDracoFixture(name: string, loc = #callerlocation)->Array!{u8}
{
    return expect File.readAllBytes(testFixturePath(Format.toString("%.drc", name), loc))
}

func readDracoReference(name: string, loc = #callerlocation)->DracoReference
{
    let bytes = expect File.readAllBytes(testFixturePath(Format.toString("%.bin", name), loc))
    let words = cast([*] const u32, unwrap bytes.buffer)
    var result: DracoReference
    result.vertexCount = cast(u64, words[0])
    let indexCount = cast(u64, words[1])
    let mask       = words[2]
    var at         = 3_u64

    func take(target: *Array!{f32}, count: u64, words: [*] const u32, at: *u64)
    {
        target.resize(count)
        for index in count
        {
            (deref target)[index] = cast #bit (f32, words[deref at + index])
        }

        deref at += count
    }

    take(ref result.positions, result.vertexCount * 3, words, ref at)
    if mask & 1
    {
        take(ref result.normals, result.vertexCount * 3, words, ref at)
    }

    if mask & 2
    {
        take(ref result.texCoords, result.vertexCount * 2, words, ref at)
    }

    result.indices.resize(indexCount)
    for index in indexCount
    {
        result.indices[index] = words[at + index]
    }

    Swag.require((at + indexCount) * 4 == bytes.count)
    return result
}

// Returns the first attribute of `type`, which must be stored as floats.
func dracoAttribute(mesh: Prism.Draco.Mesh, type: Prism.Draco.AttributeType)->maybe *const Prism.Draco.Attribute
{
    for attribute in mesh.attributes where attribute.type == type
    {
        Swag.require(attribute.dataType == .F32)
        return attribute
    }

    return null
}

// Largest extent of the reference positions, the scale of the position tolerance.
func extentOf(positions: Array!{f32})->f32
{
    var low:  [3] f32 = [Swag.F32.Max, Swag.F32.Max, Swag.F32.Max]
    var high: [3] f32 = [-Swag.F32.Max, -Swag.F32.Max, -Swag.F32.Max]
    for index in positions.count
    {
        let component = index % 3
        low[component]  = Math.min(low[component], positions[index])
        high[component] = Math.max(high[component], positions[index])
    }

    return Math.max(Math.max(high[0] - low[0], high[1] - low[1]), high[2] - low[2])
}

// Squared distance between element `a` of `left` and element `b` of `right`, `size` components each.
func distanceSquared(left: [..] const u8, a: u64, right: Array!{f32}, b: u64, size: u64)->f32
{
    let values = cast([*] const f32, left.buffer)
    var result: f32
    for component in size
    {
        let difference = values[a * size + component] - right[b * size + component]
        result += difference * difference
    }

    return result
}

// Decodes a fixture and requires the same triangles as its reference: every decoded point lies
// within quantization of a reference vertex with the same normal and texture coordinates, and the
// triangles over those vertices are the reference triangles, in any order and starting corner.
func requireDracoMatches(name: string, loc = #callerlocation)
{
    let source    = readDracoFixture(name, loc)
    let reference = readDracoReference(name, loc)
    let mesh      = expect Prism.Draco.decode(source.toSlice())
    Swag.require(cast(u64, mesh.pointCount) == reference.vertexCount)
    Swag.require(mesh.indices.count == reference.indices.count)

    let positions = dracoAttribute(mesh, .Position)
    let normals   = dracoAttribute(mesh, .Normal)
    let texCoords = dracoAttribute(mesh, .TexCoord)
    Swag.require(positions != null)
    Swag.require((normals != null) == not reference.normals.isEmpty())
    Swag.require((texCoords != null) == not reference.texCoords.isEmpty())

    // Draco quantizes positions to at least 11 bits and texture coordinates to at least 10 here.
    let positionTolerance = extentOf(reference.positions) / 1024
    let positionLimit     = positionTolerance * positionTolerance * 3
    var vertexOf: Array!{u32}
    vertexOf.resize(cast(u64, mesh.pointCount))
    for point in cast(u64, mesh.pointCount)
    {
        var best      = Swag.F32.Max
        var bestIndex = 0_u64
        for vertex in reference.vertexCount
        {
            var distance = distanceSquared(positions.data.toSlice(), point, reference.positions, vertex, 3) / positionLimit
            if normals
            {
                distance += distanceSquared(normals.data.toSlice(), point, reference.normals, vertex, 3) / 0.003
            }

            if texCoords
            {
                distance += distanceSquared(texCoords.data.toSlice(), point, reference.texCoords, vertex, 2) / 0.00001
            }

            if distance < best
            {
                best      = distance
                bestIndex = vertex
            }
        }

        Swag.require(best <= 3, "decoded point is far from every reference vertex")
        vertexOf[point] = cast(u32, bestIndex)
    }

    // A triangle is keyed by its vertices from the smallest one, which keeps the winding.
    func key(a, b, c: u32)->u64
    {
        if b < a and b < c
        {
            return (cast(u64, b) << 42) | (cast(u64, c) << 21) | cast(u64, a)
        }

        if c < a and c < b
        {
            return (cast(u64, c) << 42) | (cast(u64, a) << 21) | cast(u64, b)
        }

        return (cast(u64, a) << 42) | (cast(u64, b) << 21) | cast(u64, c)
    }

    var decodedKeys, referenceKeys: Array!{u64}
    for face in mesh.indices.count / 3
    {
        let at = face * 3
        decodedKeys.add(key(vertexOf[mesh.indices[at]], vertexOf[mesh.indices[at + 1]], vertexOf[mesh.indices[at + 2]]))
        referenceKeys.add(key(reference.indices[at], reference.indices[at + 1], reference.indices[at + 2]))
    }

    decodedKeys.sort()
    referenceKeys.sort()
    for index in decodedKeys.count
    {
        Swag.require(decodedKeys[index] == referenceKeys[index], "decoded triangles differ from the reference")
    }
}

// Box: edgebreaker, standard traversal, positions and normals.
#test
{
    requireDracoMatches("draco-box")
}

// Avocado: edgebreaker, standard traversal, with normals and texture coordinates and their seams.
#test
{
    requireDracoMatches("draco-avocado")
}

// MorphPrimitivesTest: sequential connectivity.
#test
{
    requireDracoMatches("draco-morph-primitives")
}

// RiggedSimple: edgebreaker with skinning attributes beside the positions.
#test
{
    requireDracoMatches("draco-rigged-simple")
}

// A SunglassesKhronos frame: edgebreaker, valence traversal.
#test
{
    requireDracoMatches("draco-sunglasses-khronos")
}

// Every Draco fixture, for the tests that do not need a reference.
const DracoFixtures: [5] string = ["draco-box", "draco-avocado", "draco-morph-primitives", "draco-rigged-simple", "draco-sunglasses-khronos"]

// A stream that is not version 2.2 Draco is rejected before any connectivity is read.
#test
{
    var bytes = readDracoFixture("draco-box")
    var error: Swag.Error
    discard catch Prism.Draco.decode(bytes.toSlice()[0 until 4]) into error
    Swag.require(error.value() is Errors.InvalidFormatError)

    bytes[0] = 'X'
    discard catch Prism.Draco.decode(bytes.toSlice()) into error
    Swag.require(error.value() is Errors.InvalidFormatError)

    bytes[0] = 'D'
    bytes[6] = 1
    discard catch Prism.Draco.decode(bytes.toSlice()) into error
    Swag.require(error.value() is Errors.UnsupportedFormatError)

    // A point cloud is a valid Draco stream that is not a mesh.
    bytes[6] = 2
    bytes[7] = 0
    discard catch Prism.Draco.decode(bytes.toSlice()) into error
    Swag.require(error.value() is Errors.UnsupportedFormatError)
}

// Limits are checked before the mesh is allocated.
#test
{
    let bytes = readDracoFixture("draco-avocado")
    var error: Swag.Error
    discard catch Prism.Draco.decode(bytes.toSlice(), {maxFaces: 100}) into error
    Swag.require(error.value() is Errors.OverflowError)
    discard catch Prism.Draco.decode(bytes.toSlice(), {maxBytes: 1000}) into error
    Swag.require(error.value() is Errors.OverflowError)
}

// The glTF decoder converts each attribute to the component type of its accessor.
#test
{
    let bytes     = readDracoFixture("draco-box")
    let mesh      = expect Prism.Draco.decode(bytes.toSlice())
    let positions = dracoAttribute(mesh, .Position)
    Swag.require(positions != null)

    let requests: [2] Gltf.AttributeRequest = [
        {positions.uniqueId, 3, 5126, cast(u64, mesh.pointCount)},
        {positions.uniqueId, 3, 5122, cast(u64, mesh.pointCount)}]
    var instance: Prism.Draco.GltfDecoder
    let decoder = cast(Gltf.IPrimitiveDecoder, ref instance)
    Swag.require(decoder.extension() == "KHR_draco_mesh_compression")
    let primitive = expect decoder.decodePrimitive(bytes.toSlice(), requests)
    Swag.require(primitive.indices.count == mesh.indices.count)
    Swag.require(primitive.attributes.count == 2)
    Swag.require(primitive.attributes[0].count == positions.data.count)
    Swag.require(primitive.attributes[1].count == cast(u64, mesh.pointCount) * 6)
    for index in positions.data.count
    {
        Swag.require(primitive.attributes[0][index] == positions.data[index])
    }

    // An identifier the mesh does not have fails.
    let missing: [1] Gltf.AttributeRequest = [{99, 3, 5126, cast(u64, mesh.pointCount)}]
    var error:   Swag.Error
    discard catch decoder.decodePrimitive(bytes.toSlice(), missing) into error
    Swag.require(error.value() is Errors.InvalidFormatError)
}

// Corrupted and truncated streams decode or fail with a format or limit error; they never crash.
#test
{
    var state = 0x2545F491_u32

    func next(state: *u32)->u32
    {
        deref state ^= deref state << 13
        deref state ^= deref state >> 17
        deref state ^= deref state << 5
        return deref state
    }

    // Small limits keep a corrupted count from allocating a large mesh.
    const Limits: Prism.Draco.Limits = {maxFaces: 1 << 16, maxPoints: 1 << 16, maxBytes: 1 << 24}
    var decoded, rejected: u32
    for name in DracoFixtures
    {
        let original = readDracoFixture(name)
        for trial in 400
        {
            var bytes = original
            var count = bytes.count
            if trial % 8 == 7
            {
                count = next(ref state) % cast(u32, bytes.count)
            }
            else
            {
                for 1 + next(ref state) % 4
                {
                    bytes[next(ref state) % cast(u32, bytes.count)] ^= cast(u8, 1 + next(ref state) % 255)
                }
            }

            var error: Swag.Error
            var mesh:  Prism.Draco.Mesh
            catch
            {
                mesh = try Prism.Draco.decode(bytes.toSlice()[0 until count], Limits)
            } into error

            if let failure = error.value()
            {
                Swag.require(failure is Errors.InvalidFormatError or
                             failure is Errors.UnsupportedFormatError or
                             failure is Errors.OverflowError)
                rejected += 1
                continue
            }

            decoded += 1
            for index in mesh.indices
            {
                Swag.require(index < mesh.pointCount)
            }

            for attribute in mesh.attributes
            {
                Swag.require(attribute.data.count == cast(u64, mesh.pointCount) * attribute.elementSize())
            }
        }
    }

    Swag.require(decoded > 0 and rejected > 0)
}
