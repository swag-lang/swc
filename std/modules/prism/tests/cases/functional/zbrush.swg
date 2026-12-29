#global private

using Core, Core.Math

const Signature        = "GoZb 1.0 ZBrush GoZ Binary......"
const ChunkHeaderBytes = 16_u32

struct Writer
{
    bytes: Array!{u8}
}

impl Writer
{
    mtd word(value: u32)
    {
        let little = Math.nativeToLittleEndian(value)
        .bytes.add(Swag.makeSlice(cast(*const u8, ref little), #sizeof(u32)))
    }

    mtd chunk(tag: u32, count: u64, size: u32)
    {
        .word(tag)
        .word(size + ChunkHeaderBytes)
        .word(cast(u32, count & Swag.U32.Max))
        .word(cast(u32, count >> 32))
    }

    mtd text(tag: u32, value: string)
    {
        .chunk(tag, 1, cast(u32, value.count))
        .bytes.add(value)
    }

    mtd end()
    {
        for _ in 4
        {
            .word(0)
        }
    }

    mtd floats(values: [..] const f32)
    {
        for value in values
        {
            .word(cast #bit(u32, value))
        }
    }

    func sculpt(lastVertex = 4_u32, cornerV = 0.875_f32, paintCount = 5_u32, hasUvs = true)->Writer
    {
        var result: #returntype
        result.bytes.add(Signature)
        result.text(1, "GoZMesh_Sculpt\0\0")

        // Optional blocks can precede the face and vertex blocks.
        if hasUvs
        {
            result.chunk(25001, 2, 64)
            result.floats([0.25, 0.125, 1, 0, 0.5, 0.5, 0, 1])
            result.floats([0.75, cornerV, 0.5, 0.5, 0, 1, 0, 0])
        }

        result.chunk(35001, paintCount, 20)
        result.bytes.add([64_u8, 128, 255, 0])
        for _ in 4
        {
            result.word(0)
        }

        // A sculpt mask is a length-delimited block and has no Prism representation.
        result.chunk(30002, 5, 10)
        result.bytes.add([255_u8, 255, 255, 255, 255, 255, 255, 255, 255, 255])

        result.chunk(10001, 5, 60)
        result.floats([0, 0, 0, 1, 0, 0, 1, 1, 0, 0, 1, 0, -1, 1, 0])

        result.chunk(20001, 2, 32)
        for index in [0_u32, 1, 2, 3, 0, 2, lastVertex, Swag.U32.Max]
        {
            result.word(index)
        }

        result.end()

        return result
    }

    func mappedSculpt(diffuse, normal: string, displacement: string = "", hasUvs = true)->Writer
    {
        var result = sculpt(hasUvs: hasUvs)
        result.bytes.resize(result.bytes.count - ChunkHeaderBytes)
        if diffuse.count
        {
            result.text(45001, diffuse)
        }

        if normal.count
        {
            result.text(50001, normal)
        }

        if displacement.count
        {
            result.text(55001, displacement)
        }

        result.end()
        return result
    }
}

#test
{
    let writer = Writer.sculpt()
    let scene  = expect Scene.decode(writer.bytes.toSlice(), "")
    Swag.require(Scene.canLoad("model.GoZ"))
    Swag.require(scene.nodes.count == 1 and scene.meshes.count == 1 and scene.roots.toSlice() == [0_u32])
    Swag.require(scene.nodes[0].name == "Sculpt" and scene.meshes[0].name == "Sculpt")
    let mesh = ref scene.meshes[0].primitives[0]
    Swag.require(mesh.indices.toSlice() == [0_u32, 1, 2, 0, 2, 3, 5, 2, 4])
    Swag.require(mesh.positions.count == 6 and mesh.positions[0] == mesh.positions[5])
    Swag.require(mesh.texCoords()[0] == Vector2{0.25, 0.125})
    Swag.require(mesh.texCoords()[5] == Vector2{0.75, 0.875})
    Swag.require(mesh.normals[0] == Vector3.UnitZ and mesh.normals[5] == Vector3.UnitZ)
    let paint = mesh.colors[0]
    Swag.require(paint.x == 1 and Math.abs(paint.y - 0.216) < 0.001 and paint.w == 1)
    Swag.require(mesh.colors[5] == paint)
}

// A zero fourth index names a quad corner. Empty optional chunks supply no UVs or colors.
#test
{
    var writer: Writer
    writer.bytes.add(Signature)
    writer.chunk(20001, 1, 16)
    for index in [1_u32, 2, 3, 0]
    {
        writer.word(index)
    }

    writer.chunk(25001, 0, 0)
    writer.chunk(35001, 0, 0)
    writer.chunk(40001, 0, 0)
    writer.text(1, "GoZMesh_Panel")
    writer.chunk(10001, 4, 48)
    writer.floats([0, 1, 0, 0, 0, 0, 1, 0, 0, 1, 1, 0])
    writer.end()

    let scene = expect Scene.decode(writer.bytes.toSlice(), "panel.goz")
    let part  = ref scene.meshes[0].primitives[0]
    Swag.require(scene.meshes[0].name == "Panel")
    Swag.require(part.indices.toSlice() == [1_u32, 2, 3, 1, 3, 0])
    Swag.require(part.positions.count == 4 and part.normals[0] == Vector3.UnitZ)
    Swag.require(part.colors.isEmpty() and part.texCoords().count == 0)
}

// A quad that crosses itself is listed, and rejected by a strict import.
#[Swag.TestTag("polygonfallback")]
#test
{
    var writer: Writer
    writer.bytes.add(Signature)
    writer.chunk(20001, 1, 16)
    for index in [1_u32, 2, 3, 0]
    {
        writer.word(index)
    }

    writer.chunk(25001, 0, 0)
    writer.chunk(35001, 0, 0)
    writer.chunk(40001, 0, 0)
    writer.text(1, "GoZMesh_Bow")
    writer.chunk(10001, 4, 48)
    writer.floats([0, 1, 0, 0, 0, 0, 2, 2, 0, 2, 0, 0])
    writer.end()

    let scene = expect Scene.decode(writer.bytes.toSlice(), "bow.goz")
    Swag.require(scene.ignoredExtensions.contains(String.from("approximate triangulation of GoZ mesh 'Bow'")))
    requireError(try Scene.decode(writer.bytes.toSlice(), "bow.goz", options: {rejectPolygonFallback: true}),
                 Errors.InvalidFormatError, "GoZ mesh 'Bow' face 0 cannot be triangulated exactly: the contour crosses itself")
}

// Named material primitives preserve the polygroup IDs and the smooth normal of their shared edge.
#test
{
    var writer: Writer
    writer.bytes.add(Signature)
    writer.text(1, "GoZMesh_Fold")
    writer.text(2, "GoZMat_Clay")
    writer.chunk(10001, 4, 48)
    writer.floats([0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1])
    writer.chunk(20001, 2, 32)
    for index in [0_u32, 1, 2, Swag.U32.Max, 0, 3, 1, Swag.U32.Max]
    {
        writer.word(index)
    }

    writer.chunk(40001, 2, 4)
    writer.bytes.add([11_u8, 0, 0x34, 0x12])
    writer.chunk(30002, 4, 8)
    writer.word(Swag.U32.Max)
    writer.word(0)
    writer.chunk(40002, 2, 2)
    writer.bytes.add([1_u8, 0])
    writer.chunk(5002, 1, 16)
    for value in [2_u32, 0, 0, 0]
    {
        writer.word(value)
    }

    writer.end()
    let scene = expect Scene.decode(writer.bytes.toSlice(), "fold.goz")
    Swag.require(scene.nodes.count == 1 and scene.meshes.count == 1)
    let parts = ref scene.meshes[0].primitives
    Swag.require(parts.count == 2 and scene.materials.count == 2)
    Swag.require(scene.materials[parts[0].material].name == "Clay Polygroup 11")
    Swag.require(scene.materials[parts[1].material].name == "Clay Polygroup 4660")
    Swag.require(parts[0].positions.count == 3 and parts[1].positions.count == 3)
    Swag.require(parts[0].positions[0] == parts[1].positions[0])
    let normal = parts[0].normals[0]
    Swag.require(normal == parts[1].normals[0])
    Swag.require(Math.abs(normal.y - 0.707107) < 0.00001 and Math.abs(normal.z - 0.707107) < 0.00001)
    Swag.require(scene.ignoredExtensions.count == 3)
    Swag.require(scene.ignoredExtensions[0] == "GoZ sculpt mask" and
                 scene.ignoredExtensions[1] == "GoZ edge creases" and
                 scene.ignoredExtensions[2] == "GoZ subdivision levels")

    var error: Swag.Error
    discard catch Scene.decode(writer.bytes.toSlice(), "fold.goz", options: {maxVertices: 5}) into error
    Swag.require(error.value() is Errors.OverflowError)
}

// Relative paths name assets within the model directory. An old absolute path supplies a basename.
#test
{
    let folder = CookDirectory.create("prism-goz-maps")
    expect Directory.create(folder.file("maps"))
    let colorTexels = Pixel.Image.create(2, 1, .RGB8, [180_u8, 24, 40, 35, 175, 60])
    let normalTexel = Pixel.Image.create(1, 1, .RGB8, [128_u8, 128, 255])
    let colorBytes  = expect colorTexels.encodeToBytes(".png")
    let normalBytes = expect normalTexel.encodeToBytes(".png")
    expect File.writeAllBytes(folder.file("maps/paint.png"), colorBytes.toSlice())
    expect File.writeAllBytes(folder.file("normal.png"), normalBytes.toSlice())

    let writer = Writer.mappedSculpt("maps/paint.png", "C:\\GoZProjects\\Project\\normal.png")
    let bytes  = writer.bytes.toSlice()
    let path   = folder.file("sculpt.goz")
    expect File.writeAllBytes(path, bytes)

    let scene  = expect Scene.load(path)
    let color  = scene.materials[0].texture(.BaseColor)
    let normal = scene.materials[0].texture(.Normal)
    Swag.require(color.isPresent() and normal.isPresent() and scene.images.count == 2)
    Swag.require(scene.ignoredExtensions.count == 1 and scene.ignoredExtensions[0] == "GoZ sculpt mask")
    let mapped = ref scene.meshes[0].primitives[0]
    Swag.require(mapped.tangents.count == mapped.positions.count)
    Swag.require(scene.images[scene.imageOf(color)].pixelColor(1, 0) == Pixel.Color.fromArgb(255, 35, 175, 60))
    Swag.require(scene.images[scene.imageOf(normal)].pixelColor(0, 0) == Pixel.Color.fromArgb(255, 128, 128, 255))

    let bounded = expect Scene.load(path, ImportOptions{maxInputBytes: bytes.count + colorBytes.count})
    Swag.require(bounded.images.count == 1 and bounded.materials[0].texture(.BaseColor).isPresent())
    Swag.require(not bounded.materials[0].texture(.Normal).isPresent())
    Swag.require(bounded.ignoredExtensions.count == 2 and
                 bounded.ignoredExtensions[1] == "GoZ normal map 'C:\\GoZProjects\\Project\\normal.png' could not be loaded")

    for limits in [ImportOptions{maxImagePixels: 1}, ImportOptions{maxImageBytes: 4}]
    {
        let limited = expect Scene.load(path, limits)
        Swag.require(limited.images.count == 1 and limited.materials[0].texture(.Normal).isPresent())
        Swag.require(not limited.materials[0].texture(.BaseColor).isPresent())
        Swag.require(limited.ignoredExtensions.count == 2 and
                     limited.ignoredExtensions[1] == "GoZ diffuse map 'maps/paint.png' could not be loaded")
    }

    let deferred = expect Scene.load(path, ImportOptions{maxInputBytes: bytes.count, deferImageFiles: true})
    Swag.require(deferred.images.count == 2 and
                 deferred.images[0].byteCount == 0 and
                 deferred.images[1].byteCount == 0)
    Swag.require(deferred.imageFiles.count == 2)
    Swag.require(deferred.imageFiles[0].size == colorBytes.count and deferred.imageFiles[1].size == normalBytes.count)
    Swag.require(deferred.ignoredExtensions.count == 1 and deferred.ignoredExtensions[0] == "GoZ sculpt mask")
}

// Deferred maps keep their import limits, including when a larger copy is already cooked.
#test
{
    let folder = CookDirectory.create("prism-goz-map-budget")
    let pixels = Pixel.Image.create(2, 1, .RGB8, [180_u8, 24, 40, 35, 175, 60])
    let png    = expect pixels.encodeToBytes(".png")
    expect File.writeAllBytes(folder.file("paint.png"), png.toSlice())
    let writer = Writer.mappedSculpt("paint.png", "")
    let path   = folder.file("sculpt.goz")
    expect File.writeAllBytes(path, writer.bytes.toSlice())

    var cache: Cook.Cache
    cache.open({tiers: [{path: folder.file("cache")}]})
    let unbounded = expect Scene.load(path, {deferImageFiles: true})
    let cold      = ImageStreaming.create({}, ref cache, true)
    defer ImageStreaming.close(cold)
    cold.loader = Streaming.Loader.create({manual: true})
    cold.add(0, unbounded.imageFiles[0], {color: true})
    let original = ref cold.images[0]
    cold.loader.waitFor(original.head)
    cold.readLookup(original)
    cold.loader.waitFor(original.whole)
    Swag.require(cold.loader.state(original.whole) == .Ready)
    cache.waitPublications()
    Swag.require(cache.lookup(TextureCook.cooker(), original.cook.key).isHit())

    for limits in [ImportOptions{deferImageFiles: true, maxImagePixels: 1}, ImportOptions{deferImageFiles: true, maxImageBytes: 4}]
    {
        let scene = expect Scene.load(path, limits)
        for warm in [false, true]
        {
            let stream = ImageStreaming.create({}, warm ? ref cache : null, true)
            defer ImageStreaming.close(stream)
            stream.loader = Streaming.Loader.create({manual: true})
            stream.add(0, scene.imageFiles[0], {color: true})
            let mapped = ref stream.images[0]
            if warm
            {
                stream.loader.waitFor(mapped.head)
                stream.readLookup(mapped)
                Swag.require(mapped.cook.key != original.cook.key and mapped.whole.isValid())
            }

            stream.loader.waitFor(mapped.whole)
            Swag.require(stream.loader.state(mapped.whole) == .Failed)
            Swag.require(not stream.loader.data(mapped.whole).count)
        }
    }
}

// Scalar displacement gives UV relief with a tangent frame, even when the diffuse map is deferred.
#test
{
    let folder = CookDirectory.create("prism-goz-relief")
    let gray   = Pixel.Image.create(1, 2, .Gray8, [64_u8, 192])
    let png    = expect gray.encodeToBytes(".png")
    expect File.writeAllBytes(folder.file("height.png"), png.toSlice())
    let writer = Writer.mappedSculpt("height.png", "", "height.png")
    let path   = folder.file("relief.goz")
    expect File.writeAllBytes(path, writer.bytes.toSlice())

    let scene    = expect Scene.load(path, ImportOptions{deferImageFiles: true})
    let material = ref scene.materials[0]
    let height   = material.texture(.MetallicRoughness)
    Swag.require(height.isPresent() and material.parallaxDepthUv == 0.01)
    let part = ref scene.meshes[0].primitives[0]
    Swag.require(part.tangents.count == part.positions.count)
    let generated = ref scene.images[scene.imageOf(height)]
    Swag.require(generated.pixelColor(0, 0) == Pixel.Color.fromArgb(255, gray.pixelColor(0, 0).r, 255, 0))
    Swag.require(generated.pixelColor(0, 1) == Pixel.Color.fromArgb(255, gray.pixelColor(0, 1).r, 255, 0))
    Swag.require(scene.imageFiles.count == 2 and
                 scene.imageFiles[0].size == png.count and
                 scene.imageFiles[1].size == 0)
    Swag.require(scene.ignoredExtensions.count == 1 and scene.ignoredExtensions[0] == "GoZ sculpt mask")

    // The RGB height target has its own decoded-byte cost.
    let bounded = expect Scene.load(path, ImportOptions{maxImageBytes: 2})
    Swag.require(not bounded.materials[0].texture(.MetallicRoughness).isPresent())
    Swag.require(bounded.materials[0].parallaxDepthUv == 0 and bounded.images.count == 1)
    Swag.require(bounded.ignoredExtensions.count == 2 and
                 bounded.ignoredExtensions[1] == "GoZ displacement map 'height.png' could not be converted to scalar relief")

    let vectors    = Pixel.Image.create(1, 1, .RGB8, [32_u8, 64, 128])
    let vectorPng  = expect vectors.encodeToBytes(".png")
    let vectorFile = Writer.mappedSculpt("", "", "vector.png")
    expect File.writeAllBytes(folder.file("vector.png"), vectorPng.toSlice())
    let skipped = expect Scene.decode(vectorFile.bytes.toSlice(), "relief.goz", folder.path)
    Swag.require(skipped.textures.isEmpty() and skipped.images.isEmpty())
    Swag.require(skipped.ignoredExtensions.count == 2 and
                 skipped.ignoredExtensions[1] == "GoZ displacement map 'vector.png' could not be converted to scalar relief")
}

// Referenced sidecars outside the directory or missing leave the sculpt usable and name each slot.
#test
{
    let folder = CookDirectory.create("prism-goz-map-containment")
    expect Directory.create(folder.file("models"))
    let image = Pixel.Image.create(1, 1, .RGB8, [10_u8, 20, 30])
    let png   = expect image.encodeToBytes(".png")
    expect File.writeAllBytes(folder.file("outside.png"), png.toSlice())
    let writer = Writer.mappedSculpt("../outside.png", "missing.png", "missing-height.png")
    let path   = folder.file("models/sculpt.goz")
    expect File.writeAllBytes(path, writer.bytes.toSlice())

    for deferred in [false, true]
    {
        let scene = expect Scene.load(path, {deferImageFiles: deferred})
        Swag.require(scene.images.isEmpty() and scene.materials[0].textureMask() == 0)
        Swag.require(scene.triangleCount() == 3 and scene.meshes[0].primitives[0].colors.count == 6)
        Swag.require(scene.ignoredExtensions.count == 4 and
                     scene.ignoredExtensions[0] == "GoZ sculpt mask" and
                     scene.ignoredExtensions[1] == "GoZ diffuse map '../outside.png' could not be loaded" and
                     scene.ignoredExtensions[2] == "GoZ normal map 'missing.png' could not be loaded" and
                     scene.ignoredExtensions[3] == "GoZ displacement map 'missing-height.png' could not be loaded")
    }
}

#test
{
    let folder = CookDirectory.create("prism-goz-map-prerequisites")
    expect File.writeAllBytes(folder.file("broken.png"), "not a PNG")

    let writer = Writer.mappedSculpt("broken.png", "", "")
    let bytes  = writer.bytes.toSlice()
    let broken = expect Scene.decode(bytes, "sculpt.goz", folder.path)
    Swag.require(broken.images.isEmpty() and broken.ignoredExtensions.count == 2 and
                 broken.ignoredExtensions[1] == "GoZ diffuse map 'broken.png' could not be loaded")

    let unlocated = expect Scene.decode(bytes, "sculpt.goz")
    Swag.require(unlocated.images.isEmpty() and unlocated.ignoredExtensions.count == 2 and
                 unlocated.ignoredExtensions[1] == "GoZ diffuse map 'broken.png' needs a model directory")

    let unmapped = Writer.mappedSculpt("", "normal.png", hasUvs: false)
    let scene    = expect Scene.decode(unmapped.bytes.toSlice(), "sculpt.goz", folder.path)
    Swag.require(scene.images.isEmpty() and scene.triangleCount() == 3 and scene.ignoredExtensions.count == 2 and
                 scene.ignoredExtensions[1] == "GoZ normal map 'normal.png' needs UV coordinates")
}

func requireInvalid(bytes: [..] const u8, location = #callerlocation)
{
    var error: Swag.Error
    discard catch Scene.decode(bytes, "mesh.goz") into error
    Swag.require(error.value() is Errors.InvalidFormatError, "malformed GoZ", location)
}

#test
{
    let good  = Writer.sculpt()
    let bytes = good.bytes.toSlice()
    requireInvalid(bytes[until Signature.count - 1])
    requireInvalid(bytes[until bytes.count - 1])
    requireInvalid(Writer.sculpt(lastVertex: 5).bytes.toSlice())
    requireInvalid(Writer.sculpt(cornerV: Swag.F32.Inf).bytes.toSlice())
    requireInvalid(Writer.sculpt(paintCount: 6).bytes.toSlice())

    let limits = [ImportOptions{maxInputBytes: bytes.count - 1},
                  ImportOptions{maxNodes: 0},
                  ImportOptions{maxIndices: 8},
                  ImportOptions{maxVertices: 5}]
    for options in limits
    {
        var error: Swag.Error
        discard catch Scene.decode(bytes, "mesh.goz", options: options) into error
        Swag.require(error.value() is Errors.OverflowError)
    }
}

// A skipped block still needs to fit the document, and populated geometry arrays are unique.
#test
{
    var oversized = Writer.sculpt()
    oversized.bytes.resize(oversized.bytes.count - ChunkHeaderBytes)
    oversized.chunk(65001, 0, Swag.U32.Max - ChunkHeaderBytes)
    requireInvalid(oversized.bytes.toSlice())

    var duplicate = Writer.sculpt()
    duplicate.bytes.resize(duplicate.bytes.count - ChunkHeaderBytes)
    duplicate.chunk(25001, 1, 32)
    duplicate.floats([0, 0, 1, 0, 0, 1, 0, 0])
    duplicate.end()
    requireInvalid(duplicate.bytes.toSlice())

    var count = Writer.sculpt()
    count.bytes.resize(count.bytes.count - ChunkHeaderBytes)
    count.chunk(35001, 1_u64 << 32, 0)
    count.end()
    requireInvalid(count.bytes.toSlice())

    var groups = Writer.sculpt()
    groups.bytes.resize(groups.bytes.count - ChunkHeaderBytes)
    groups.chunk(40001, 1, 2)
    groups.bytes.add([1_u8, 0])
    groups.end()
    requireInvalid(groups.bytes.toSlice())
}

// An absolute exporter path finds the longest tail that the model directory holds, whatever the case
// of its folders, so two images of the same name stay apart.
#test
{
    let folder = CookDirectory.create("prism-goz-map-recovery")
    expect Directory.create(folder.file("maps"))
    let red      = Pixel.Image.create(1, 1, .RGB8, [255_u8, 0, 0])
    let green    = Pixel.Image.create(1, 1, .RGB8, [0_u8, 255, 0])
    let redPng   = expect red.encodeToBytes(".png")
    let greenPng = expect green.encodeToBytes(".png")
    expect File.writeAllBytes(folder.file("maps/paint.png"), redPng.toSlice())
    expect File.writeAllBytes(folder.file("paint.png"), greenPng.toSlice())
    expect File.writeAllBytes(folder.file("maps/bumps.png"), redPng.toSlice())

    for authored in ["C:\\GoZProjects\\Default\\Maps\\Paint.png", "/Users/Shared/GoZProjects/Default/maps/paint.png"]
    {
        let writer = Writer.mappedSculpt(authored, "D:\\Work\\maps\\bumps.png")
        let scene  = expect Scene.decode(writer.bytes.toSlice(), "sculpt.goz", folder.path)
        let color  = scene.materials[0].texture(.BaseColor)
        Swag.require(color.isPresent() and scene.materials[0].texture(.Normal).isPresent())
        Swag.require(scene.images[scene.imageOf(color)].pixelColor(0, 0) == Pixel.Color.fromArgb(255, 255, 0, 0))
    }
}

// Names that differ in case only are told apart by their exact spelling, and none is chosen otherwise.
#test
{
    #static if #os != Swag.TargetOs.Windows
    {
        let folder = CookDirectory.create("prism-goz-map-ambiguity")
        let image  = Pixel.Image.create(1, 1, .RGB8, [10_u8, 20, 30])
        let png    = expect image.encodeToBytes(".png")
        expect File.writeAllBytes(folder.file("paint.png"), png.toSlice())
        expect File.writeAllBytes(folder.file("PAINT.png"), png.toSlice())
        let writer = Writer.mappedSculpt("C:\\GoZProjects\\Paint.png", "")
        let scene  = expect Scene.decode(writer.bytes.toSlice(), "sculpt.goz", folder.path)
        Swag.require(scene.images.isEmpty())
        Swag.require(scene.ignoredExtensions.contains(String.from("GoZ diffuse map 'C:\\GoZProjects\\Paint.png' matches several files that differ in case only")))
    }
}

// The height image keeps the samples of a 16-bit or a floating-point displacement map.
#test
{
    let folder = CookDirectory.create("prism-goz-relief-precision")
    let heights: [2] u16 = [0x1234, 0xABCD]
    let gray    = Pixel.Image.create(2, 1, .Gray16, Swag.makeSlice(cast(*const u8, heights.buffer), 4))
    let png     = expect gray.encodeToBytes(".png")
    expect File.writeAllBytes(folder.file("height.png"), png.toSlice())

    let writer   = Writer.mappedSculpt("", "", "height.png")
    let scene    = expect Scene.decode(writer.bytes.toSlice(), "relief.goz", folder.path)
    let material = ref scene.materials[0]
    let packed   = ref scene.images[scene.imageOf(material.texture(.MetallicRoughness))]
    Swag.require(packed.pixelFormat == .RGB16)
    let samples = cast([*] const u16, packed.pixels.storage())
    Swag.require(samples[0] == 0x1234 and samples[1] == 0xFFFF and samples[2] == 0)
    Swag.require(samples[3] == 0xABCD and samples[4] == 0xFFFF and samples[5] == 0)

    // Vector displacement that differs below the eighth bit is still not scalar.
    let vectors: [3] u16 = [0x1200, 0x1201, 0x1200]
    let vector    = Pixel.Image.create(1, 1, .RGB16, Swag.makeSlice(cast(*const u8, vectors.buffer), 6))
    let vectorPng = expect vector.encodeToBytes(".png")
    expect File.writeAllBytes(folder.file("height.png"), vectorPng.toSlice())
    let skipped = expect Scene.decode(writer.bytes.toSlice(), "relief.goz", folder.path)
    Swag.require(skipped.images.isEmpty() and skipped.materials[0].parallaxDepthUv == 0)

    let floats: [2] f32 = [-0.25, 1.5]
    let real = Pixel.Image.create(2, 1, .GrayF32, Swag.makeSlice(cast(*const u8, floats.buffer), 8))
    let exr  = expect real.encodeToBytes(".exr")
    expect File.writeAllBytes(folder.file("height.exr"), exr.toSlice())
    let floating = Writer.mappedSculpt("", "", "height.exr")
    let decoded  = expect Scene.decode(floating.bytes.toSlice(), "relief.goz", folder.path)
    let values   = ref decoded.images[decoded.imageOf(decoded.materials[0].texture(.MetallicRoughness))]
    Swag.require(values.pixelFormat == .RGBF32)
    let kept = cast([*] const f32, values.pixels.storage())
    Swag.require(kept[0] == -0.25 and kept[3] == 1.5)
}

func expectOverflow(path: string, options: ImportOptions, location = #callerlocation)
{
    var error: Swag.Error
    discard catch Scene.load(path, options) into error
    Swag.require(error.value() is Errors.OverflowError, "GoZ transfer budget", location)
}

// An object list opens its parts as one scene, each with its own maps and polygroups.
#test
{
    let folder = CookDirectory.create("prism-goz-transfer")
    expect Directory.create(folder.file("Default"))
    expect Directory.create(folder.file("Default/maps"))
    let red      = Pixel.Image.create(1, 1, .RGB8, [255_u8, 0, 0])
    let green    = Pixel.Image.create(1, 1, .RGB8, [0_u8, 255, 0])
    let redPng   = expect red.encodeToBytes(".png")
    let greenPng = expect green.encodeToBytes(".png")
    expect File.writeAllBytes(folder.file("Default/maps/red.png"), redPng.toSlice())
    expect File.writeAllBytes(folder.file("Default/maps/green.png"), greenPng.toSlice())

    // The relief of the first part adds an image with no file to defer.
    let first  = Writer.mappedSculpt("", "", "maps/red.png")
    let second = Writer.mappedSculpt("maps/green.png", "")
    let third  = Writer.sculpt(hasUvs: false)
    expect File.writeAllBytes(folder.file("Default/First.GoZ"), first.bytes.toSlice())
    expect File.writeAllBytes(folder.file("Default/Second.GOZ"), second.bytes.toSlice())
    expect File.writeAllBytes(folder.file("Default/Third.goz"), third.bytes.toSlice())
    let list = "C:/Users/Public/Pixologic/GoZProjects/Default/First\r\nDefault\\Second\r\nDefault/Third\r\nDefault/Third\r\n../Outside\r\n\r\nDefault/Absent\r\n"
    let path = folder.file("GoZ_ObjectList.txt")
    expect File.writeAllBytes(path, list)
    Swag.require(Scene.canLoad(path) and not Scene.canLoad("notes.txt"))

    let scene = expect Scene.load(path)
    Swag.require(scene.nodes.count == 3 and scene.meshes.count == 3 and scene.roots.toSlice() == [0_u32, 1, 2])
    Swag.require(scene.materials.count == 3 and scene.triangleCount() == 9)
    for index in 3_u32
    {
        Swag.require(scene.nodes[index].mesh == index and scene.meshes[index].primitives[0].material == index)
    }

    let color = scene.materials[1].texture(.BaseColor)
    Swag.require(color.isPresent() and scene.images[scene.imageOf(color)].pixelColor(0, 0) == Pixel.Color.fromArgb(255, 0, 255, 0))
    Swag.require(scene.materials[2].textureMask() == 0)
    Swag.require(scene.ignoredExtensions.contains(String.from("GoZ object 'Default/Third.GoZ' listed more than once")))
    Swag.require(scene.ignoredExtensions.contains(String.from("GoZ object '../Outside.GoZ' that cannot be found")))
    Swag.require(scene.ignoredExtensions.contains(String.from("GoZ object 'Default/Absent.GoZ' that cannot be found")))

    let deferred = expect Scene.load(path, {deferImageFiles: true})
    let image    = deferred.imageOf(deferred.materials[1].texture(.BaseColor))
    Swag.require(deferred.imageFiles.count == deferred.images.count)
    Swag.require(deferred.imageFiles[image].size == greenPng.count)

    expectOverflow(path, {maxVertices: 16})
    expectOverflow(path, {maxIndices: 26})
    expectOverflow(path, {maxNodes: 2})
    expectOverflow(path, {maxInputBytes: list.count + first.bytes.count})

    let empty = folder.file("Default/GoZ_ObjectList.txt")
    expect File.writeAllBytes(empty, "Absent\n")
    var error: Swag.Error
    discard catch Scene.load(empty) into error
    Swag.require(error.value() is Errors.InvalidFormatError)
}

// A record that holds data the importer does not know is named by its tag, the object record aside.
#test
{
    var writer = Writer.sculpt(hasUvs: false)
    writer.bytes.resize(writer.bytes.count - ChunkHeaderBytes)
    for tag in [5001_u32, 61000, 61000, 61001]
    {
        writer.chunk(tag, 1, 4)
        writer.word(0)
    }

    writer.chunk(61002, 0, 0)
    writer.end()
    let scene = expect Scene.decode(writer.bytes.toSlice(), "sculpt.goz")
    Swag.require(scene.ignoredExtensions.count == 3 and
                 scene.ignoredExtensions[1] == "GoZ record 61000" and
                 scene.ignoredExtensions[2] == "GoZ record 61001")
}
