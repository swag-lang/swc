using Core, Gui, Gui.Pdf, Pixel

#foreignlib("c")

private struct ProcessTimespec
{
    seconds, nanoseconds: s64
}

#[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
func clock_gettime(clock: s32, value: *ProcessTimespec)->s32

private func processTicks()->u64
{
    const ProcessCpuClock = 2
    var value: ProcessTimespec
    Swag.require(clock_gettime(ProcessCpuClock, ref value) == 0)
    return cast(u64, value.seconds * 1_000_000_000 + value.nanoseconds)
}

func measurePage(path: string, pageIndex: u32, side: s32, report: bool, stage: *string) fail
{
    deref stage = "open"
    let begin  = processTicks()
    var reader = try Reader.open(path)
    let opened = processTicks()

    deref stage = "load"
    var page   = try reader.loadPage(pageIndex)
    let loaded = processTicks()

    deref stage = "render"
    let scale    = cast(f32, side) / Math.max(page.width, page.height)
    let image    = try page.render({scale: scale, maxDimension: side + 1})
    let rendered = processTicks()
    if not report
    {
        return
    }

    Swag.require(image.pixelFormat == .BGRA8)
    var items: [3] u64
    for item in page.items
    {
        items[cast(u32, item.kind)] += 1
    }

    // A sampled ink count helps identify pages where one engine drew much less content.
    var ink = 0_u32
    for y in 32
    {
        for x in 32
        {
            let color = image.pixelColor(cast(s32, x) * image.width / 32, cast(s32, y) * image.height / 32)
            if (color.argb & 0x00FF_FFFF) != 0x00FF_FFFF
            {
                ink += 1
            }
        }
    }

    Console.println("ok ",
                    1_000_000_000,
                    " ",
                    opened - begin,
                    " ",
                    loaded - opened,
                    " ",
                    rendered - loaded,
                    " ",
                    image.width,
                    " ",
                    image.height,
                    " ",
                    Hash.Crc32.compute(image.pixels.toSlice()),
                    " ",
                    ink,
                    " ",
                    items[cast(u32, ItemKind.Text)],
                    " ",
                    items[cast(u32, ItemKind.Path)],
                    " ",
                    items[cast(u32, ItemKind.Image)])
}

#main
{
    let args = Env.arguments()
    Swag.require(args.count == 5)
    let pageIndex   = expect StrConv.toU32(args[2])
    let side        = expect StrConv.toS32(args[3])
    let repetitions = expect StrConv.toU32(args[4])
    Swag.setWorkerCount(1)
    Swag.startWorkers()

    for iteration in repetitions + 1
    {
        var stage = "open"
        var outcome: Swag.Error
        catch { try measurePage(args[1], pageIndex, side, iteration != 0, ref stage) } into outcome
        if not outcome.isEmpty()
        {
            Console.println("error ", stage, " ", Errors.message(outcome.value()))
            return
        }
    }
}
