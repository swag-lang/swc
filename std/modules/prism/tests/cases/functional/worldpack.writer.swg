#global private

using Core, Core.Math, Core.Errors

#test
{
    const Left  = WorldCell{-91, 13}
    const Right = WorldCell{-90, 13}
    const Empty = WorldCell{-89, 13}
    var files   = documentFiles()
    let catalog = writeWavesDocument(ref files, 48, 0.1, embedded: true)
    let glb     = expect File.readAllBytes(catalog)
    let path    = Path.combine(files.directory, "sequential.swagpack")
    let legacy  = Path.combine(files.directory, "legacy.swagpack")

    var placements: Array!{StreamCellPlacement}
    for index in 1100
    {
        let matrix = Matrix4x4.createTranslation({cast(f32, index), 0, 0})
        placements.add({0, matrix})
    }

    let last = placements.toSlice()[1099 to]
    expect WorldPack.write(legacy, glb.toSlice(), [WorldPack.Cell{Left, placements.toSlice()}, {Right, last}, {Empty, []}])
    var writer = expect WorldPackWriter.create(path, glb.toSlice())
    expect writer.add(Left, placements.toSlice())
    expect writer.add(Empty, [])
    requireError(try writer.add(Empty, []), BadParameterError)
    requireError(try writer.add(Right, [StreamCellPlacement{1, Matrix4x4.createIdentity()}]), BadParameterError)
    expect writer.add(Right, last)
    Swag.require(not File.exists(path))
    expect writer.publish()
    requireError(try writer.publish(), BadParameterError)
    let expected = expect File.readAllBytes(legacy)
    let actual   = expect File.readAllBytes(path)
    Swag.require(Slice.equals(expected.toSlice(), actual.toSlice()))

    scope
    {
        var abandoned = expect WorldPackWriter.create(path, glb.toSlice())
        expect abandoned.add(Left, last)
    }

    let untouched = expect File.readAllBytes(path)
    Swag.require(Slice.equals(actual.toSlice(), untouched.toSlice()))
    let pack  = expect WorldPack.open(path)
    let right = expect pack.loadCell(Right, 11)
    let left  = expect pack.loadCell(Left, 11)
    Swag.require((expect pack.loadCell(Empty)).isEmpty())
    requireError(try pack.loadCell(Left, maxPlacements: 1099), InvalidFormatError)
    Swag.require(right.count == 1 and right[0].mesh == 11 and right[0].transform == last[0].transform)
    Swag.require(left.count == placements.count)
    for placement, index in left
    {
        Swag.require(placement.mesh == 11 and placement.transform == placements[index].transform)
    }
}

#test
{
    const Side   = 24_f32
    const Left   = WorldCell{-91, 13}
    const Right  = WorldCell{-90, 13}
    const Affine = WorldCell{-89, 13}
    var files   = documentFiles()
    let catalog = writeWavesDocument(ref files, 4, 0.1, embedded: true)
    let glb     = expect File.readAllBytes(catalog)
    let path    = Path.combine(files.directory, "compact.swagpack")
    var writer  = expect WorldPackWriter.create(path, glb.toSlice(), Side)
    var placements: Array!{StreamCellPlacement}
    let tilted  = Quaternion.fromToRotation(Vector3.UnitY, Vector3{0.43, 0.44, -0.78}.normalized())
    for i in 200
    {
        let fraction = cast(f32, i) / 199
        let rotate   = tilted.multiply(Quaternion.fromAxisAngle(Vector3.UnitY, fraction * ConstF32.TwoPi))
        let offset   = Vector3{Side * fraction, 2.657, Side * (1 - fraction)}
        placements.add({0, Matrix4x4.createTRS(offset, rotate, Vector3.One * 4)})
    }

    let seam:   [1] StreamCellPlacement = [{0, Matrix4x4.createTranslation({0, 2.657, 0})}]
    let affine: [1] StreamCellPlacement = [{0, Matrix4x4.createScale({2, 1, 0.5})}]
    expect writer.add(Left, placements.toSlice())
    expect writer.add(Right, seam)
    expect writer.add(Affine, affine)
    expect writer.publish()

    let pack     = expect WorldPack.open(path)
    let resource = pack.index.find(WorldPack.cellName(Left))
    Swag.require(pack.index.resourceSize(resource) == 24 * placements.count)
    let full = pack.index.find(WorldPack.cellName(Affine))
    Swag.require(pack.index.resourceSize(full) == #sizeof(StreamCellPlacement))
    let stored       = expect pack.loadCell(Left, 11)
    let storedSeam   = expect pack.loadCell(Right, 11)
    let storedAffine = expect pack.loadCell(Affine)
    Swag.require(stored.count == placements.count and storedAffine[0].transform == affine[0].transform)
    requireError(try pack.loadCell(Left, maxPlacements: 199), InvalidFormatError)
    for placement, index in stored
    {
        let source = ref placements[index].transform
        let anchor = placement.transform.transformPoint(Vector3.Zero)
        let goal   = source.transformPoint(Vector3.Zero)
        Swag.require(placement.mesh == 11 and anchor.isEqualEpsilon(goal, 0.0005))
        Swag.require(anchor.y == goal.y)
        let tip = Vector3{3, 15, -2}
        Swag.require((placement.transform.transformPoint(tip) - source.transformPoint(tip)).length() < 0.008)
    }

    let leftEdge  = stored.backPtr().transform.transformPoint(Vector3.Zero)
    let rightEdge = storedSeam[0].transform.transformPoint(Vector3.Zero) + Vector3{Side, 0, 0}
    Swag.require(leftEdge == rightEdge)

    var reader: WorldPackCellReader
    reader.open(ref pack, 11)
    let request = expect reader.request(Left, 1)
    var finished: Array!{Streaming.Request}
    for _ in 2000
    {
        reader.pump(ref finished)
        if finished.count
        {
            break
        }

        Threading.Thread.sleep(1_ms)
    }

    Swag.require(finished.count == 1 and finished[0] == request)
    let asynchronous = expect reader.take(request)
    Swag.require(Slice.equals(StreamCellPlacement.bytesOf(stored.toSlice()), StreamCellPlacement.bytesOf(asynchronous.toSlice())))

    var backend: RecordingDevice
    let device:  IDevice = ref backend
    var renderer         = expect Renderer.create(device, {quality: .Reference, streamOnUpload: false})
    var scene:   Scene
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var stream = expect WorldStreaming.create(ref renderer, ref world)
    let mount  = expect stream.mountPack(ref pack)
    expect stream.setGridOrigin(Left, cast(u32, Side))
    expect stream.prefetchCell(Left, expect pack.loadCell(Left, mount.firstMesh))
    expect stream.prefetchCell(Right, expect pack.loadCell(Right, mount.firstMesh))
    Swag.require(stream.setVisible(Left.id(), true) and stream.setVisible(Right.id(), true))
    Swag.require(world.transforms[199].transformPoint(Vector3.Zero) == leftEdge)
    Swag.require(world.transforms[200].transformPoint(Vector3.Zero) == rightEdge)
    expect stream.setGridOrigin(Right, cast(u32, Side))
    let anchored = storedSeam[0].transform.transformPoint(Vector3.Zero)
    Swag.require(world.transforms[199].transformPoint(Vector3.Zero) == anchored)
    Swag.require(world.transforms[200].transformPoint(Vector3.Zero) == anchored)
}

#test
{
    const Cell = WorldCell{2, -3}
    var files   = documentFiles()
    let catalog = writeWavesDocument(ref files, 4, 0.1, embedded: true)
    let glb     = expect File.readAllBytes(catalog)
    let path    = Path.combine(files.directory, "invalid-compact.swagpack")
    let catalogPart: [1] [..] const u8 = [glb.toSlice()]
    let name    = WorldPack.cellName(Cell)
    for malformed in [0_u32, 1, 2]
    {
        var writer = Streaming.Pack.Writer.create(WorldPack.Producer, 1)
        writer.add(0, WorldPack.Resource, catalogPart)
        let format     = CompactCell{version: malformed == 0 ? 99 : CompactCell.Version, side: 24}
        var placement  = CompactPlacement{scale: -1}
        let descriptor = Swag.makeSlice(cast([*] const u8, ref format), #sizeof(format))
        let bytes      = Swag.makeSlice(cast([*] const u8, ref placement), #sizeof(placement) - (malformed == 1 ? 1 : 0))
        let part: [1] [..] const u8 = [bytes]
        writer.add(WorldPack.CellKind, name, part, descriptor)
        expect writer.save(path)
        let pack = expect WorldPack.open(path)
        requireError(try pack.loadCell(Cell), InvalidFormatError)
    }
}

// Packaging must reject a catalog whose geometry or material still names an
// authoring file, before it can replace an installed pack.
#test
{
    const Cell = WorldCell{2, -3}
    var files  = documentFiles()
    let placements: [1] StreamCellPlacement = [{0, Matrix4x4.createIdentity()}]
    let cells: [1] WorldPack.Cell = [{Cell, placements}]
    let installed = writeWorldPack(ref files, "installed.swagpack", 4, 90, cells: cells)
    let before    = expect File.readAllBytes(installed)
    let newFolder = Path.combine(files.directory, "not-installed")
    let newPack   = Path.combine(newFolder, "world.swagpack")

    let points: [9] f32 = [0, 0, 0, 1, 0, 0, 0, 1, 0]
    let positions = files.write("positions.bin", bytesOf(points))
    let pixels = Pixel.Image.create(4, 4, .RGBA8)
    let encoded = expect pixels.encode("albedo.png")
    let image = files.write("albedo.png", unwrap encoded.toSlice())
    for externalBuffer in [true, false]
    {
        let buffer = externalBuffer ? #raw """{"byteLength":36,"uri":"positions.bin"}""" : #raw """{"byteLength":36}"""
        let imageTable = externalBuffer ? #raw """"materials":[{}],""" : #raw """
            "images":[{"uri":"albedo.png"}],"textures":[{"source":0}],
            "materials":[{"pbrMetallicRoughness":{"baseColorTexture":{"index":0}}}],
            """
        let json = Format.toString(#raw """
            {"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],
            "nodes":[{"mesh":0}],"buffers":[%],
            "bufferViews":[{"buffer":0,"byteOffset":0,"byteLength":36}],
            "accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3","min":[0,0,0],"max":[1,1,0]}],
            %
            "meshes":[{"primitives":[{"attributes":{"POSITION":0},"material":0}]}]}
            """, buffer, imageTable)
        let glb = binaryGlb(json, bytesOf(points))
        let authoring = files.write(externalBuffer ? "buffer-source.glb" : "image-source.glb", glb.toSlice())
        let authored = expect Scene.load(authoring)
        Swag.require(authored.meshes.count == 1)
        if not externalBuffer
        {
            Swag.require(authored.images.count == 1 and authored.images[0].width == 4)
        }

        let message = externalBuffer ?
                      "world pack catalog buffer 0 refers to the external file \"positions.bin\"" :
                      "world pack catalog image 0 refers to the external file \"albedo.png\""
        requireError(try WorldPack.write(installed, glb.toSlice()), UnsupportedFormatError, message: message)
        requireError(try WorldPack.write(installed, glb.toSlice(), cells), UnsupportedFormatError, message: message)
        requireError(try WorldPackWriter.create(installed, glb.toSlice()), UnsupportedFormatError, message: message)
        requireError(try WorldPackWriter.create(newPack, glb.toSlice()), UnsupportedFormatError, message: message)
        Swag.require(not Directory.exists(newFolder))
        let current = expect File.readAllBytes(installed)
        Swag.require(current.toSlice() == before.toSlice())
        expect File.delete(authoring)
    }

    expect File.delete(positions)
    expect File.delete(image)
    let pack = expect WorldPack.open(installed)
    let placed = expect pack.loadCell(Cell, 7)
    Swag.require(placed.count == 1 and placed[0].mesh == 7)
    Swag.require(not pack.scene.meshes[0].primitives[0].deferred.isEmpty())
    Swag.require(pack.scene.imageFiles.count == 1 and pack.scene.imageFiles[0].path == installed)
}

// An inline image used only by a variant still has to stream from the installed pack.
#test
{
    var files = documentFiles()
    let installed = writeWorldPack(ref files, "installed-inline.swagpack", 4, 90)
    let before = expect File.readAllBytes(installed)
    let rawPath = Path.combine(files.directory, "raw-inline.swagpack")
    defer catch File.delete(rawPath)
    let data: [9] f32 = [0, 0, 0, 1, 0, 0, 0, 1, 0]
    let pixels = Pixel.Image.create(4, 4, .RGBA8)
    let png = expect pixels.encode("variant.png")
    let uri = Base64.encode(unwrap png.toSlice())
    const Alternate = #raw """{"pbrMetallicRoughness":{"baseColorTexture":{"index":0}}}"""
    let json = Format.toString(#raw """
        {"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],
        "extensionsUsed":["KHR_materials_variants"],
        "extensions":{"KHR_materials_variants":{"variants":[{"name":"Alternate"}]}},
        "nodes":[{"mesh":0}],"buffers":[{"byteLength":36}],
        "bufferViews":[{"buffer":0,"byteLength":36}],
        "accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3","min":[0,0,0],"max":[1,1,0]}],
        "images":[{"uri":"data:image/png;base64,%"}],"textures":[{"source":0}],
        "materials":[{},%],
        "meshes":[{"primitives":[{"attributes":{"POSITION":0},"material":0,
        "extensions":{"KHR_materials_variants":{"mappings":[{"material":1,"variants":[0]}]}}}]}]}
        """, uri, Alternate)
    let glb = binaryGlb(json, bytesOf(data))
    let source = expect Scene.decode(glb.toSlice(), "source.glb")
    Swag.require(source.variants[0] == "Alternate" and source.images[0].width == 4)

    var raw = Streaming.Pack.Writer.create(WorldPack.Producer, 1)
    raw.add(0, WorldPack.Resource, [glb.toSlice()])
    expect raw.save(rawPath)
    const ImageError = "world pack catalog image 0 cannot be streamed by range"
    requireError(try WorldPack.open(rawPath), UnsupportedFormatError, message: ImageError)
    requireError(try WorldPack.write(installed, glb.toSlice()), UnsupportedFormatError, message: ImageError)
    requireError(try WorldPackWriter.create(installed, glb.toSlice()), UnsupportedFormatError, message: ImageError)

    // The same inline image can remain in the catalog when no material reads it.
    var unusedJson = json
    unusedJson.replace(Alternate, "{}")
    let unused = binaryGlb(unusedJson, bytesOf(data))
    var writer = expect WorldPackWriter.create(rawPath, unused.toSlice())
    expect writer.publish()
    let pack = expect WorldPack.open(rawPath)
    Swag.require(pack.scene.variants[0] == "Alternate" and not pack.scene.meshes[0].primitives[0].deferred.isEmpty())

    // The same preflight rejects a primitive that would need its vertices decoded at open.
    let inlineBuffer = Format.toString(#raw """{"byteLength":36,"uri":"data:application/octet-stream;base64,%"}""",
                                       Base64.encode(bytesOf(data)))
    unusedJson.replace(#raw """{"byteLength":36}""", inlineBuffer)
    let eager = binaryGlb(unusedJson, bytesOf(data))
    const GeometryError = "world pack catalog mesh 0 primitive 0 cannot be streamed by range"
    requireError(try WorldPack.write(installed, eager.toSlice()), UnsupportedFormatError, message: GeometryError)
    requireError(try WorldPackWriter.create(installed, eager.toSlice()), UnsupportedFormatError, message: GeometryError)
    Swag.require((expect File.readAllBytes(installed)).toSlice() == before.toSlice())
}
