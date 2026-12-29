#global private

using Core, Core.Errors

struct MountedFile
{
    name:  String
    bytes: [..] const u8 = []
}

struct MemoryMount
{
    files:            Array!{MountedFile}
    currentRevision:  u64 = 7
    reads:            u32
    advanceAfterRead: bool
    enteredSize:      maybe *Swag.AtomicFlag
}

impl MemoryMount
{
    mtd add(name: string, bytes: [..] const u8)
        where .files keeps bytes
    {
        .files.add({name: String.from(name), bytes: bytes})
    }

    mtd const resource(name: string, revision: u64)->[..] const u8 fail
        where result from me
    {
        if revision != .currentRevision
        {
            fail ImportSourceChangedError{}
        }

        for ref file in .files where file.name == name
        {
            return file.bytes
        }

        fail FileNotFoundError{"the mounted resource does not exist"}
    }
}

impl ISceneImportSource for MemoryMount
{
    mtd impl revision()->u64 => .currentRevision

    mtd impl size(name: string, revision: u64)->u64 fail
    {
        if let entered = .enteredSize
        {
            discard entered.raise()
            while not Swag.isCancelled()
            {
                Threading.Thread.sleep(1_ms)
            }
        }

        return (try .resource(name, revision)).count
    }

    mtd impl read(name: string, revision, offset: u64, destination: [..] u8)->bool fail
    {
        let bytes = try .resource(name, revision)
        if offset > bytes.count or destination.count > bytes.count - offset
        {
            return false
        }

        Slice.copy(destination, bytes[offset until offset + destination.count])
        .reads += 1
        if .advanceAfterRead
        {
            .currentRevision += 1
        }

        return true
    }
}

// A host can adapt a read-only archive by reporting its resource sizes and
// forwarding logical ranges to its existing streaming source.
struct ArchiveMount
{
    index:  *const Streaming.Pack.Index
    source: Streaming.ISource
}

impl ISceneImportSource for ArchiveMount
{
    mtd impl revision()->u64 => 1

    mtd impl size(name: string, revision: u64)->u64 fail
    {
        if revision != 1
        {
            fail ImportSourceChangedError{}
        }

        let id = .index.find(name)
        if id == Streaming.Pack.NoResource
        {
            fail FileNotFoundError{"the archive resource does not exist"}
        }

        return .index.resourceSize(id)
    }

    mtd impl read(name: string, revision, offset: u64, destination: [..] u8)->bool fail
    {
        if revision != 1
        {
            fail ImportSourceChangedError{}
        }

        try Cook.readPackRange(.source, name, offset, destination)
        return true
    }
}

func mountedDocument(buffer, image: string)->String
{
    return Format.toString(#raw """
        {"asset":{"version":"2.0"},"buffers":[{"uri":"%","byteLength":36}],
         "bufferViews":[{"buffer":0,"byteLength":36}],
         "accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"}],
         "images":[{"uri":"%"}],"textures":[{"source":0}],
         "materials":[{"pbrMetallicRoughness":{"baseColorTexture":{"index":0}}}],
         "meshes":[{"primitives":[{"attributes":{"POSITION":0},"material":0}]}],
         "nodes":[{"mesh":0}],"scenes":[{"nodes":[0]}]}
        """, buffer, image)
}

#test
{
    let westPositions: [9] f32 = [0, 0, 0, 1, 0, 0, 0, 1, 0]
    let eastPositions: [9] f32 = [0, 0, 0, 2, 0, 0, 0, 1, 0]
    var westColor = Pixel.Image.create(4, 4, .RGBA8)
    var eastColor = Pixel.Image.create(4, 4, .RGBA8)
    westColor.fill(Pixel.Color.fromRgb(255, 0, 0))
    eastColor.fill(Pixel.Color.fromRgb(0, 0, 255))
    let westPng = expect westColor.encode("west.png")
    let eastPng = expect eastColor.encode("east.png")
    let westBytes = unwrap westPng.toSlice()
    let eastBytes = unwrap eastPng.toSlice()

    var memory: MemoryMount
    memory.add("zones/west/geometry.bin", bytesOf(westPositions))
    memory.add("zones/east/geometry.bin", bytesOf(eastPositions))
    memory.add("zones/west/albedo page.png", westBytes)
    memory.add("zones/east/albedo page.png", eastBytes)
    let source: ISceneImportSource = ref memory
    let revision = source.revision()

    let document = mountedDocument("../geometry.bin", "../albedo%20page.png")
    const West = "zones/west/models/scene.gltf"
    const East = "zones/east/models/scene.gltf"
    let west = expect Scene.decodeMounted(document.toSlice(), West, source, revision)
    let east = expect Scene.decodeMounted(document.toSlice(), East, source, revision,
                                          {deferImageFiles: true, deferMeshBuffers: true, deferExternalAboveBytes: 1})
    Swag.require(memory.reads == 4)
    Swag.require(east.meshes[0].primitives[0].deferred.isEmpty() and east.imageFiles.isEmpty())
    Swag.require(east.meshes[0].primitives[0].positions[1].x == 2 and east.images[0].pixelColor(0, 0).b == 255)

    var files = documentFiles()
    discard files.write("geometry.bin", bytesOf(westPositions))
    discard files.write("albedo page.png", westBytes)
    let diskDocument = mountedDocument("geometry.bin", "albedo%20page.png")
    let diskPath     = files.write("disk.gltf", diskDocument.toSlice())
    let disk         = expect Scene.load(diskPath)
    Swag.require(west.meshes[0].primitives[0].positions.toSlice() == disk.meshes[0].primitives[0].positions.toSlice())
    Swag.require(west.images[0].pixels.toSlice() == disk.images[0].pixels.toSlice())

    var writer = Streaming.Pack.Writer.create(1, 1)
    writer.add(0, "zones/west/geometry.bin", [bytesOf(westPositions)])
    writer.add(0, "zones/west/albedo page.png", [westBytes])
    let packed = writer.finish()
    let index  = expect Streaming.Pack.Index.parse(packed.toSlice())
    var archiveBytes: Streaming.MemorySource
    archiveBytes.add("assets.swagpack", packed.toSlice())
    var reader: Streaming.Pack.Source
    reader.openBorrowed(ref index, "assets.swagpack", ref archiveBytes)
    var archive = ArchiveMount{index: ref index, source: ref reader}
    let packaged = expect Scene.decodeMounted(document.toSlice(), West, ref archive, 1)
    Swag.require(packaged.meshes[0].primitives[0].positions.toSlice() == disk.meshes[0].primitives[0].positions.toSlice())
    Swag.require(packaged.images[0].pixels.toSlice() == disk.images[0].pixels.toSlice())

    let budget = document.count + #sizeof(westPositions) + westBytes.count - 1
    requireError(try Scene.decodeMounted(document.toSlice(), West, source, revision, {maxInputBytes: budget}), OverflowError)
    Swag.require(memory.reads == 5, "an over-budget image must not be read")

    let escape = mountedDocument("../../../../geometry.bin", "../albedo%20page.png")
    requireError(try Scene.decodeMounted(escape.toSlice(), West, source, revision), UnsupportedFormatError)
    requireError(try Scene.decodeMounted(document.toSlice(), West, source, revision - 1), ImportSourceChangedError)
    Swag.require(memory.reads == 5)

    let missing = mountedDocument("../geometry.bin", "../missing.png")
    requireError(try Scene.decodeMounted(missing.toSlice(), West, source, revision), InvalidFormatError,
                 "glTF image 0 cannot read \"../missing.png\": the mounted resource does not exist")
    Swag.require(memory.reads == 6)

    memory.advanceAfterRead = true
    requireError(try Scene.decodeMounted(document.toSlice(), West, source, revision), ImportSourceChangedError)
    Swag.require(memory.reads == 7, "an obsolete revision must stop before reading the image")
}

// A cancelled import stops after the metadata call, before allocating and
// reading the sidecar whose size the host just supplied.
#test
{
    if not Swag.workerCount()
    {
        reportSkippedCase()
        return
    }

    var entered: Swag.AtomicFlag
    var memory = MemoryMount{enteredSize: ref entered}
    let points: [9] f32 = [0, 0, 0, 1, 0, 0, 0, 1, 0]
    memory.add("geometry.bin", bytesOf(points))
    let document = mountedDocument("geometry.bin", "albedo.png")
    let bytes = document.toSlice()
    let source: ISceneImportSource = ref memory
    let revision = source.revision()
    var task: Swag.Task!{bool}
    task.submit(func|bytes, source, revision|()->bool
    {
        var failure: Swag.Error
        discard catch Scene.decodeMounted(bytes, "scene.gltf", source, revision) into failure
        return failure.value() is ImportCancelledError
    })

    Threading.waitUntil("the mounted import asks for a resource's size", func|ref entered|()->bool => entered.isRaised())
    task.cancel()
    Swag.require((expect task.take()))
    Swag.require(memory.reads == 0)
}
