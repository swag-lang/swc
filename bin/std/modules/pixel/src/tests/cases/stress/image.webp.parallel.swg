#global if #command == Swag.CompilerCommand.Test

#global private

using Swag, Core

struct WebpSerialTestAllocator
{
    upstream: IAllocator
    owner:    u64
}

impl IAllocator for WebpSerialTestAllocator
{
    mtd impl alloc(request: *AllocatorRequest)
    {
        Swag.require(Env.Process.currentThreadId() == .owner)
        .upstream.alloc(request)
    }

    mtd impl realloc(request: *AllocatorRequest)
    {
        Swag.require(Env.Process.currentThreadId() == .owner)
        .upstream.realloc(request)
    }

    mtd impl free(request: *AllocatorRequest)
    {
        Swag.require(Env.Process.currentThreadId() == .owner)
        .upstream.free(request)
    }
}

// The nominal cuts fall inside long runs. Other rows vary enough to use
// several independently encoded segments.
#[Swag.TestTag("stress")]
#test
{
    let workers = Swag.workerCount()
    defer Swag.setWorkerCount(workers)

    const Width         = 2049
    const Height        = 4097
    const QuarterHeight = Height / 4

    var image  = Image.create(Width, Height, .RGBA8)
    let pixels = cast([*] u32, image.pixels.storage())
    for y in Height
    {
        let localY = y % QuarterHeight
        let dense  = localY >= QuarterHeight / 4 and localY < QuarterHeight / 2
        for x in Width
        {
            let extra = dense ? (x & 7) * (y % 5) : 0
            let red   = cast(u32, ((x + y + extra) & 255))
            let green = cast(u32, ((3 * x + 2 * y + 2 * extra) & 255))
            let blue  = cast(u32, (((x >> 2) + 5 * y + 3 * extra) & 255))
            let alpha = cast(u32, ((37 * x + 23) & 255))
            pixels[y * Width + x] = red | (green << 8) | (blue << 16) | (alpha << 24)
        }
    }

    Swag.setWorkerCount(4)
    var allocator = WebpSerialTestAllocator{unwrap Swag.getContext().allocator, Env.Process.currentThreadId()}
    var serial: Array!{u8}
    Memory.withAllocator(ref allocator)
    {
        serial = expect image.encodeToBytes("parallel.webp")
    }

    let encoded = expect image.encodeToBytes("parallel.webp")
    Swag.require(encoded.count == serial.count)
    Swag.require(Memory.compare(encoded.storage(), serial.storage(), encoded.count) == 0)
    Swag.require(encoded.count > 25 and (encoded[25] & 7) == 1)

    let decoded = expect Image.decode("parallel.webp", encoded.toSlice())
    Swag.require(decoded.width == Width and decoded.height == Height)
    Swag.require(decoded.pixelFormat == .RGBA8)
    Swag.require(decoded.byteCount == image.byteCount)
    Swag.require(Memory.compare(decoded.pixels.storage(), image.pixels.storage(), image.byteCount) == 0)
}
