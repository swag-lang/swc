#global if #command == Swag.CompilerCommand.Test

using Swag, Core

// Odd dimensions exercise clipped MCUs at the right and bottom of the scan.
#[Swag.TestTag("stress")]
#test
{
    const Width  = 4097
    const Height = 2051
    let workers = Swag.workerCount()
    defer Swag.setWorkerCount(workers)

    var image  = Image.create(Width, Height, .RGBA8)
    let pixels = cast([*] u32, image.pixels.storage())
    for y in Height
    {
        for x in Width
        {
            let red   = cast(u32, ((x + 3 * y) & 255))
            let green = cast(u32, ((7 * x + 5 * y) & 255))
            let blue  = cast(u32, ((x * y + 11 * y) & 255))
            pixels[y * Width + x] = red | (green << 8) | (blue << 16) | 0xFF00_0000
        }
    }

    Swag.setWorkerCount(4)
    var serialAllocator: Swag.ScratchAllocator
    serialAllocator.setCapacity(0, unwrap Swag.getContext().allocator)
    defer serialAllocator.release()
    for chroma in [Jpg.EncodeChromaMode.Yuv420, .Yuv422]
    {
        let options = Jpg.EncodeOptions{quality: 97, chroma: chroma}
        var serial: Array!{u8}
        Memory.withAllocator(ref serialAllocator)
        {
            serial = expect image.encodeToBytes("fragments.jpg", options)
        }

        let joined = expect image.encodeToBytes("fragments.jpg", options)
        Swag.require(Slice.equals(serial.toSlice(), joined.toSlice()))
    }
}
