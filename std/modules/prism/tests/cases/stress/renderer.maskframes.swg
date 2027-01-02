#global private

using Core

// CPU-side render-call timings while cold decoded masks arrive. RecordingDevice
// records commands but does not measure a GPU, presentation, or real FPS.
#[Swag.TestTag("stress")]
#test
{
    if Swag.jit()
    {
        return
    }

    var device: RecordingDevice
    let gpu: IDevice = ref device
    var scene = texturedSquares(4, {})
    for index in 4
    {
        var image = Pixel.Image.create(1024, 1024, .RGBA8)
        for ref byte, offset in image.pixels
        {
            deref byte = cast(u8, (offset * 37 + (offset >> 8) + cast(u64, index)) & 255)
        }

        scene.images.add(#move image)
        scene.materials[index].alphaMode = .Mask
        scene.materials[index].alphaCutoff = 0.75
    }

    var renderer = expect Renderer.create(gpu)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)

    var total: Time.Stopwatch
    total.start()
    expect renderer.upload(ref scene)
    let upload = total.elapsedMicroseconds()
    var settled = renderer.isStreamingSettled() ? upload : 0_u64
    var first, peak, sum: u64
    var samples: [30] u64
    for frame in 30
    {
        var watch: Time.Stopwatch
        watch.start()
        expect renderer.render(ref world, camera, target, {})
        let elapsed = watch.elapsedMicroseconds()
        first = frame == 0 ? elapsed : first
        peak = Math.max(peak, elapsed)
        sum += elapsed
        samples[frame] = elapsed
        if not settled and renderer.isStreamingSettled()
        {
            settled = total.elapsedMicroseconds()
        }
    }

    while not renderer.isStreamingSettled()
    {
        expect renderer.render(ref world, camera, target, {})
    }
    if not settled
    {
        settled = total.elapsedMicroseconds()
    }

    Slice.sort(samples)
    Console.printf("mask frames upload_us=% first_us=% p95_us=% peak_us=% mean_us=% settled_us=%\n",
                   upload, first, samples[28], peak, sum / 30, settled)
}
