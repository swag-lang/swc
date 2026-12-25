using Core, Gui.Pdf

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

private func measureSave(inputPath, outputPath: string, samples: u32, stage: *string) fail
{
    deref stage = "open"
    let begin = processTicks()
    let input = try File.readAllBytes(inputPath)

    deref stage = "decode"
    let document    = #move try Document.decode(input.toSlice())
    let prepareTime = processTicks() - begin
    var output: Array!{u8}
    var times:  Array!{u64}
    for iteration in samples + 1
    {
        deref stage = "encode"
        let started = processTicks()
        output = #move try document.encode()
        let finished = processTicks()
        if iteration
        {
            times.add(finished - started)
        }
    }

    deref stage = "validate"
    let reopened = #move try Document.decode(output.toSlice())
    Swag.require(reopened.pages.count == document.pages.count)
    discard try File.writeAllBytes(outputPath, output.toSlice())

    for time in times
    {
        Console.println("ok 1000000000 ", prepareTime, " ", time, " ", output.count, " ", document.pages.count)
    }
}

#main
{
    let args = Env.arguments()
    Swag.require(args.count == 4)
    let samples = expect StrConv.toU32(args[3])
    Swag.setWorkerCount(1)
    Swag.startWorkers()

    var stage = "open"
    var outcome: Swag.Error
    catch { try measureSave(args[1], args[2], samples, ref stage) } into outcome
    if not outcome.isEmpty()
    {
        Console.println("error ", stage, " ", Errors.message(outcome.value()))
    }
}
