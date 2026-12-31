#global #[Swag.StrictSafety]
#global private

using Core

// Only reads on the way to the decoder still need a projected reservation.
#test
{
    for state in [Streaming.RequestState.Queued, .Reading, .Waiting]
    {
        Swag.require(ImageStreaming.plannedRetryBytes(state, 1024) == 1024)
    }
    for state in [Streaming.RequestState.Decoding, .Ready, .Released, .Failed]
    {
        Swag.require(ImageStreaming.plannedRetryBytes(state, 1024) == 0)
    }
}

// An unseen mask gets no special treatment. Its visible base must precede competing
// surface maps, and the advantage ends when its first level is available.
#test
{
    var scene = texturedSquares(2, {})
    scene.images.resize(2)
    scene.materials[0].alphaMode = .Blend
    scene.materials[0].setTexture(.Opacity, {texture: 0})
    var streaming: ImageStreaming
    streaming.images.add(StreamedImage{stage: .Header})
    streaming.images.add(StreamedImage{stage: .Header})
    streaming.describeScene(ref scene)
    let mask  = ref streaming.images[0]
    let color = ref streaming.images[1]
    Swag.require(streaming.headPriority(mask) == streaming.headPriority(color))
    mask.demand  = 3
    color.demand = 3
    Swag.require(streaming.headPriority(mask) > streaming.headPriority(color))
    Swag.require(streaming.baseUploadPriority(mask) > streaming.baseUploadPriority(color))
    mask.residentBytes = 16
    Swag.require(streaming.headPriority(mask) == streaming.headPriority(color))
    mask.retryBytes = 1024
    mask.stage = .WaitingCook
    Swag.require(streaming.imageStatus(mask).waitingCook)
    mask.stage = .Whole
    Swag.require(not streaming.imageStatus(mask).waitingCook)
    mask.demand = MaxDemand
    color.retryBytes = 512
    color.demand = MinDemand
    Swag.require(streaming.headPriority(color) > streaming.headPriority(mask))
    color.residentBytes = 16
    Swag.require(streaming.headPriority(color) < streaming.headPriority(mask))
}

// A draw counts once for a packed image, at the finest demand of the slots still sampling it.
#test
{
    var scene = texturedSquares(2, {})
    scene.images.resize(2)
    scene.materials[0].setTexture(.BaseColor, {})
    scene.materials[0].setTexture(.Occlusion, {texture: 0})
    scene.materials[1].setTexture(.BaseColor, {})
    scene.materials[1].setTexture(.MetallicRoughness, {texture: 0, transform: {scale: {2, 2}}})
    scene.materials[1].setTexture(.Normal, {texture: 1})
    scene.materials[1].setTexture(.Occlusion, {texture: 0})

    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference, cook: {enabled: false}})
    renderer.primitives.add({material: 0})
    renderer.primitives.add({material: 1})

    var streaming: ImageStreaming
    for image in 2_u32
    {
        streaming.images.add(StreamedImage{stage: .Header})
        streaming.active.add(image)
    }

    streaming.describeScene(ref scene)

    func measure(renderer: *Renderer, streaming: *ImageStreaming, primitive: u32, draws: u32 = 1)->ImageDemand
    {
        streaming.resetDemand()
        for _ in draws
        {
            renderer.addImageDemand(streaming, primitive, scale: 8, coverage: 0.25)
        }

        if let planner = streaming.planner
        {
            let sample = planner.demand[0]
            return sample.frame == planner.demandFrame ? sample : ImageDemand{scale: UnseenDemand}
        }

        return {scale: streaming.images[0].demand, coverage: streaming.images[0].coverage}
    }

    for scheduled in [false, true]
    {
        if scheduled
        {
            let planner = Memory.new!{ImagePlanner}()
            planner.demand.resize(2)
            streaming.planner = planner
        }

        renderer.viewSlots.clear()
        let single = measure(ref renderer, ref streaming, 0)
        let packed = measure(ref renderer, ref streaming, 1)
        Swag.require(single.scale == 4 and single.coverage == 0.25)
        Swag.require(packed.scale == single.scale and packed.coverage == single.coverage)
        let twice = measure(ref renderer, ref streaming, 1, draws: 2)
        Swag.require(twice.scale == single.scale and twice.coverage == 2 * single.coverage)

        discard renderer.viewSlots.add((1_u64 << 32) | cast(u32, TextureSlot.Occlusion))
        let overridden = measure(ref renderer, ref streaming, 1)
        Swag.require(overridden.scale == 3 and overridden.coverage == single.coverage)
        discard renderer.viewSlots.add((1_u64 << 32) | cast(u32, TextureSlot.MetallicRoughness))
        let unused = measure(ref renderer, ref streaming, 1)
        Swag.require(unused.scale == UnseenDemand and unused.coverage == 0)
    }
}

// A working set that exceeds the tail budget admits no finer levels and reports the
// minimum in delivery bytes. Removing active images gives the remainder detail again.
#test
{
    const Images = 10_000_u32
    const Bc7Tail = 21_872_u64
    const RgbaTail = 87_380_u64
    var streaming: ImageStreaming
    streaming.images.resize(Images)
    streaming.imageCount = Images
    for ref image, index in streaming.images
    {
        image.stage = .Levels
        image.levels = {1024, 1024, 11, .Bc7}
        image.colorUse = true
        image.priority = 1
        image.demand = 10
        image.resident = 11
        image.tailFirst = 3
        streaming.active.add(cast(u32, index))
    }

    streaming.plan(Images * Bc7Tail - 1)
    let compressed = streaming.readStats()
    Swag.require(compressed.tailBytes == Images * Bc7Tail and compressed.minimumResidentBytes == compressed.tailBytes)
    Swag.require(streaming.steps.capacity == 0)
    for image in streaming.images
    {
        Swag.require(image.target == 3)
    }

    for ref image in streaming.images
    {
        image.format = .Rgba8
        image.formatKnown = true
    }

    let budget = Images * RgbaTail - 1
    streaming.plan(budget)
    Swag.require(streaming.readStats().minimumResidentBytes == Images * RgbaTail)
    Swag.require(streaming.steps.capacity == 0)

    // One active texture is shared by color and data. A second has odd extents
    // and stores a BC4 plane beside its BC5 normal, including full 4x4 blocks.
    let shared = ref streaming.images[0]
    shared.dataUse = true
    let normal = ref streaming.images[1]
    normal.formatKnown = false
    normal.levels = {1023, 551, 10, .Bc5, true}
    normal.resident = 10
    normal.colorUse = false
    normal.dataUse = true
    for image in 2_u32 until Images
    {
        streaming.active.remove(image)
    }

    streaming.plan(budget)
    let recovered = streaming.readStats()
    Swag.require(recovered.active == 2 and recovered.tailBytes == 2 * RgbaTail + 17_760)
    Swag.require(shared.target == 0 and normal.target == 0)
}
