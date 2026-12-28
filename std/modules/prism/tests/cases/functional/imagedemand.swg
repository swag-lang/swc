#global private

using Core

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
