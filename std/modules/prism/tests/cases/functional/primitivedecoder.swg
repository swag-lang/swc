#global private

using Core, Core.Math

const Width  = 64_u32
const Height = 40_u32
const Camera = OrbitCamera{distance: 3, sceneRadius: 2, halfHeight: 1.15}

// Reads a count, then positions, coordinates, colors and three indices per triangle. The
// parameter tells whether to deliver the colors.
struct BarePrimitiveDecoder {}

impl IPrimitiveDecoder for BarePrimitiveDecoder
{
    mtd impl decodePrimitive(ranges: [..] const ([..] const u8), parameters: [..] const u8)->Primitive fail
    {
        func take!{T}(target: *Array!{T}, bytes: *[..] const u8, count: u64) fail
        {
            let size = count * #sizeof(T)
            if size > (deref bytes).count
            {
                fail Errors.InvalidFormatError{"truncated bare primitive"}
            }

            target.resize(count)
            Memory.copy(target.storage(), (deref bytes).buffer, size)
            deref bytes = (deref bytes)[size to]
        }

        var bytes = ranges[0]
        var head: Array!{u32}
        try take(ref head, ref bytes, 2)
        var result: #returntype
        result.texCoordSets.resize(1)
        try take(ref result.positions, ref bytes, head[0])
        try take(ref result.texCoordSets[0], ref bytes, head[0])
        try take(ref result.colors, ref bytes, head[0])
        try take(ref result.indices, ref bytes, head[1])
        if parameters[0] == 0
        {
            result.colors.clear()
        }

        return #move result
    }
}

func addBytes!{T}(bytes: *Array!{u8}, values: [..] const T)
{
    bytes.add(Swag.makeSlice(cast([*] const u8, values.buffer), values.count * #sizeof(T)))
}

func paintedQuad()->Primitive
{
    var result = primitiveOf(0)
    addQuad(ref result, {-0.8, -0.8, 0}, {1.6, 0, 0}, {0, 1.6, 0})
    result.normals.clear()
    result.texCoordSets.resize(1)
    result.texCoordSets[0].add([Vector2{0, 0}, {1, 0}, {1, 1}, {0, 1}])
    result.colors.add([Vector4{1, 0, 0, 1}, {0, 1, 0, 1}, {0, 0, 1, 1}, {1, 1, 0, 1}])
    return result
}

func sceneOf(part: #move Primitive)->Scene
{
    var result: #returntype
    result.materials.add({unlit: true})
    part.material = 0
    var parts: Array!{Primitive}
    parts.add(#move part)
    placeMesh(ref result, #move parts)
    return result
}

func storedQuad(prefix: u64)->Array!{u8}
{
    let quad = paintedQuad()
    var result: #returntype
    result.resize(prefix)
    result.addLittleEndian(cast(u32, quad.positions.count))
    result.addLittleEndian(cast(u32, quad.indices.count))
    addBytes(ref result, quad.positions.toSlice())
    addBytes(ref result, quad.texCoords())
    addBytes(ref result, quad.colors.toSlice())
    addBytes(ref result, quad.indices.toSlice())
    return result
}

func describe(path: string, offset, size: u64, version: u64 = 1, colors = true, delivered = true)->PrimitiveFile
{
    var ranges: Array!{GeometryRange}
    ranges.add({path: String.from(path), offset: offset, size: size})
    return expect PrimitiveFile.external(PrimitiveDecoder.create!{BarePrimitiveDecoder}(version, [cast(u8, delivered ? 1 : 0)]),
                                         #move ranges, {texCoordSets: 1, hasColors: colors}, paintedQuad().bounds(), 4, 6)
}

impl IPrimitivePreviewDecoder for BarePrimitiveDecoder
{
    mtd impl decodePrimitivePreview(_: [..] const u8, _: [..] const u8, _: Bounds, _: u32, _: maybe *const Swag.AtomicFlag)->Primitive fail
    {
        return paintedQuad()
    }
}

// Preview admission keeps the largest grid that fits and never discounts the source.
#test
{
    var file = describe("preview", 0, 4096)
    file.vertexCount = 1000000
    let budget = meshPreviewBytes(ref file, 12)
    Swag.require(budget > 4096 and budget < meshPreviewBytes(ref file))
    Swag.require(meshPreviewGrid(ref file, budget) == 12)
    Swag.require(meshPreviewGrid(ref file, budget - 1) == 11)
    Swag.require(meshPreviewBytes(ref file, meshPreviewGrid(ref file, 4096)) > 4096)
    file.decoder.workingBytes = 8192
    Swag.require(meshPreviewBytes(ref file, 12) == budget + 8192)
    file.decoder.previewWorkingBytes = 1024
    Swag.require(meshPreviewBytes(ref file, 12) == budget + 1024)
}

// Geometry in the middle of a file of another format draws what the same arrays draw in memory.
#test
{
    const Prefix = 24_u64
    let folder = CookDirectory.create("prism-primitive-decoder")
    let path   = folder.file("quad.asset")
    var bytes  = storedQuad(Prefix)
    let size   = bytes.count - Prefix
    bytes.add([1_u8, 2, 3])
    expect File.writeAllBytes(path, bytes.toSlice())

    let file = describe(path, Prefix, size)
    Swag.require(file.hasTexCoords(0) and not file.hasTexCoords(1))
    var frames: [2] Pixel.Image
    for index in frames.count
    {
        var rig = expect GoldenRig.open(checked: true)
        defer rig.close()
        var scene = sceneOf(index ? Primitive{deferred: file} : paintedQuad())
        rig.renderer.settings.environmentIntensity = 1
        expect rig.renderer.upload(ref scene)
        var world: RenderWorld
        world.extract(ref scene)
        let target = expect rig.gpu.createTarget({width: Width, height: Height})
        defer rig.gpu.destroyTarget(target)
        if index
        {
            drawViewUntil(rig.renderer, ref world, Camera, target, Swag.U64.Max,
                          func(renderer: *Renderer)->bool => renderer.meshStreamingStats().resident == 1)
        }

        frames[index] = expect rig.frame(ref world, Camera, Width, Height)
    }

    let shown = frames[0].pixelColor(Width / 2 - 6, Height / 2 - 6)
    Swag.require(shown.r > 60 or shown.g > 60)
    Swag.require(frames[0].pixels.toSlice() == frames[1].pixels.toSlice())
}

// The description decides the shaders, so a decoder that delivers other streams is refused.
#test
{
    let bytes = storedQuad(0)
    let good  = describe("quad.asset", 0, bytes.count)
    Swag.require((expect good.decode([bytes.toSlice()])).colors.count == 4)
    requireError(try describe("quad.asset", 0, bytes.count, colors: false).decode([bytes.toSlice()]))
    requireError(try describe("quad.asset", 0, bytes.count, delivered: false).decode([bytes.toSlice()]))

    var broken = storedQuad(0)
    broken[broken.count - 4] = 200
    requireError(try good.decode([broken.toSlice()]))
}

// The decoder, its version and its parameters each select another cooked copy; the place does not.
#test
{
    func keyOf(file: PrimitiveFile)->Cook.Key => MeshCook.recipe(ref file, false).sourceKey([Hash.Md5.compute("same bytes")], [])

    let base = keyOf(describe("a.asset", 0, 100))
    Swag.require(base == keyOf(describe("b.asset", 8, 100)))
    Swag.require(base != keyOf(describe("a.asset", 0, 100, version: 2)))
    Swag.require(base != keyOf(describe("a.asset", 0, 100, delivered: false)))
    Swag.require(base != keyOf(describe("a.asset", 0, 100, colors: false)))
}
