using Swag, Core, Core.Errors

// Odd dimensions and a three-MCU interval put some restart markers inside rows.
// Alternating the luma predictor at interval boundaries detects shifted output.
private func largeRestartJpeg(corrupt: bool)->Array!{u8}
{
    const Width  = 2801_u32
    const Height = 2003_u32
    const Mcus   = ((Width + 15) / 16) * ((Height + 7) / 8)

    var jpeg: ConcatBuffer
    jpeg.addBytes([0xFF_u8, 0xD8, 0xFF, 0xDB, 0, 67, 0])
    var quantization: [64] u8
    Memory.set(quantization, 32, quantization.count)
    jpeg.addBytes(quantization)

    // The DC table has codes 0 and 10 for widths 0 and 2. AC code 0 is EOB.
    var tables: [41] u8
    tables[0]  = 0xFF
    tables[1]  = 0xC4
    tables[3]  = 39
    tables[5]  = 1
    tables[6]  = 1
    tables[22] = 2
    tables[23] = 0x10
    tables[24] = 1
    jpeg.addBytes(tables)

    jpeg.addBytes([0xFF_u8, 0xC0, 0, 17, 8,
                   cast(u8, Height >> 8), cast(u8, Height & 255),
                   cast(u8, Width >> 8), cast(u8, Width & 255),
                   3, 1, 0x21, 0, 2, 0x11, 0, 3, 0x11, 0])
    jpeg.addBytes([0xFF_u8, 0xDD, 0, 4, 0, 3])
    jpeg.addBytes([0xFF_u8, 0xDA, 0, 12, 3, 1, 0, 2, 0, 3, 0, 0, 63, 0])

    for interval in (Mcus + 2) / 3
    {
        if interval
        {
            jpeg.addBytes([0xFF_u8, 0xD0 + cast(u8, (interval - 1) & 7)])
        }

        if corrupt and interval == 4000
        {
            // Leave all marker offsets discoverable, but exceed the entropy
            // decoder's marker search in a noninitial partition.
            var padding: [1600] u8
            jpeg.addBytes(padding)
        }

        let first = interval & 1 ? 0xA0_u8 : 0x80_u8
        let count = Math.min(3_u32, Mcus - interval * 3)
        jpeg.addBytes([first])
        for _ in count - 1
        {
            jpeg.addBytes([0_u8])
        }

        jpeg.addBytes([0x1F_u8])
    }

    jpeg.addBytes([0xFF_u8, 0xD9])
    return jpeg.toArray()
}

#[Swag.TestTag("stress")]
#test
{
    let workers = Swag.workerCount()
    defer Swag.setWorkerCount(workers)

    let bytes = largeRestartJpeg(false)
    Swag.setWorkerCount(1)
    let serial = expect Image.decode("restart.jpg", bytes.toSlice())
    Swag.setWorkerCount(4)
    let partitioned = expect Image.decode("restart.jpg", bytes.toSlice())
    Swag.require(partitioned.width == 2801 and partitioned.height == 2003)
    Swag.require(serial.byteCount == partitioned.byteCount)
    Swag.require(Memory.compare(serial.pixels.storage(), partitioned.pixels.storage(), serial.byteCount) == 0)

    let corrupt = largeRestartJpeg(true)
    for count in [1_u32, 4]
    {
        Swag.setWorkerCount(count)
        requireError(try Image.decode("corrupt-restart.jpg", corrupt.toSlice()), InvalidFormatError)
    }
}

// An abandoned raster cannot publish rows from an interrupted restart group or progressive scan.
#[Swag.TestTag("stress")]
#test
{
    if Swag.jit()
    {
        return
    }

    let workers = Swag.workerCount()
    Swag.setWorkerCount(4)
    defer Swag.setWorkerCount(workers)
    let baseline    = largeRestartJpeg(false)
    let progressive = expect File.readAllBytes(getTestFixturePath("restart-progressive.jpg"))
    for bytes in [baseline.toSlice(), progressive.toSlice()]
    {
        var start: Sync.Event
        start.init()

        // A thread of its own, so that no worker count can make the submission run here and wait for itself. The
        // task comes first, to outlive the thread that runs it.
        var task:   Swag.Task!{Image}
        var worker: Swag.Executor
        worker.start()
        task.submit(func|bytes, ref start|()->Image fail
        {
            start.wait()
            return try Image.decode("restart.jpg", bytes)
        },
                    executor: ref worker)

        task.cancel()
        start.signal()
        requireError(try task.take(), Jpg.DecodeCancelledError)
    }
}
