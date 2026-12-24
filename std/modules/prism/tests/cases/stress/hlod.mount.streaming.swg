#global private

using Core, Core.Math

// Mount a five-material region repeatedly without requesting geometry.
// Report growth separately so a cheap median does not hide relocation spikes.
#[Swag.TestTag("stress")]
#test
{
    var files = documentFiles()
    let path  = Path.combine(files.directory, "mount-stress.hlod")
    files.names.add("mount-stress.hlod")
    var catalog = texturedSquares(5, {})
    var leaves: [128] HlodCell
    for ref leaf, index in leaves
    {
        leaf.origin.x = cast(s32, index * 2)
        let transform = Matrix4x4.createTranslation({0, cast(f32, index), 0})
        for material in 5
        {
            leaf.placements.add(StreamCellPlacement{cast(u32, material), transform})
        }
    }

    discard expect catalog.buildHlodLevel(leaves, 128, ratio: 1, storagePath: path.toString(), cook: {enabled: false})
    var scene = texturedSquares(1, {})
    scene.materials.resize(5)
    let image = writeLevelsFile()
    defer catch File.delete(image.toString())
    addImageFile(ref scene, image)
    var world: RenderWorld
    world.extract(ref scene)
    let original        = world.instanceOf(0)
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}})
    expect renderer.upload(ref scene)
    var cells = expect WorldStreaming.create(ref renderer, ref world)
    expect cells.setGridOrigin({}, 128)

    var growths, growingPeak, steadyPeak: u64
    for batch in 94
    {
        var region   = expect HlodRegion.open(path.toString(), 128)
        let capacity = renderer.primitives.capacity
        var watch: Time.Stopwatch
        watch.start()
        let nodes = expect cells.mountHlod(ref region)
        watch.stop()
        let elapsed = cast(u64, watch.elapsedMicroseconds())
        if capacity != renderer.primitives.capacity
        {
            growths     += 1
            growingPeak = Math.max(growingPeak, elapsed)
        }
        else
        {
            steadyPeak = Math.max(steadyPeak, elapsed)
        }

        Swag.require(nodes.count == 128 and nodes[0].placements[0].mesh == batch * 128 + 1)
        Swag.require(nodes[127].placements[0].mesh == (batch + 1) * 128)
    }

    Swag.require(growths <= 8 and world.contains(original))
    Swag.require(world.meshBoxes.count == 12033 and renderer.primitives.count == 60161)
    Swag.require(not renderer.meshStreamingStats().active)
    Console.printf("94 HLOD mounts, % primitive table growths, peak % us with growth, % us without\n", growths, growingPeak, steadyPeak)

    // Reserve before entering a dense region. A tight timer may split the
    // calls further, but each must make progress and respect both quotas.
    expect cells.reserveHlod(128, 640)
    let reserved = renderer.primitives.capacity
    var next     = expect HlodRegion.open(path.toString(), 128)
    var steps, peak: u64
    while next.remainingNodes()
    {
        let parts      = next.remainingPrimitives()
        let unresolved = next.remainingNodes()
        var watch: Time.Stopwatch
        watch.start()
        let nodes = expect cells.mountHlodStep(ref next, {130, 23, 1})
        watch.stop()
        peak  = Math.max(peak, watch.elapsedMicroseconds())
        steps += 1
        let added    = parts - next.remainingPrimitives()
        let resolved = unresolved - next.remainingNodes()
        Swag.require(added <= 130 and resolved <= 23 and added + resolved > 0)
        Swag.require(renderer.primitives.capacity == reserved)
        if next.remainingNodes()
        {
            Swag.require(nodes.isEmpty())
        }
        else
        {
            Swag.require(nodes.count == 128 and nodes[127].placements[0].mesh == 12160)
        }
    }

    Swag.require(steps >= 10 and not renderer.meshStreamingStats().active)
    Console.printf("Progressive HLOD mount, % steps, peak % us\n", steps, peak)
}
