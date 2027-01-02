#global private

using Core

// CPU-only cold decoded-mask upload. Service times measure individual calls,
// not actual presentation or GPU frame times.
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
    var total: Time.Stopwatch
    total.start()
    expect renderer.upload(ref scene)
    let upload = total.elapsedMicroseconds()
    var peak = 0_u64
    while not renderer.isStreamingSettled()
    {
        var service: Time.Stopwatch
        service.start()
        discard expect renderer.serviceStreaming()
        peak = Math.max(peak, service.elapsedMicroseconds())
    }

    Console.printf("mask stream upload_us=% settled_us=% service_peak_us=%\n", upload, total.elapsedMicroseconds(), peak)
}
