#global #[Swag.StrictSafety]
#global private

using Core, Swag

const ProcessCooker = Cook.Cooker{name: "adaptive-process", version: 1}
const ProcessArgument = "--prism-test-adaptive-cache"
const ReadyFile = "child-ready"
const QuotaPackBytes = 16 * 1024_u64

#init
{
    let args = Env.arguments()
    if args.count == 6 and args[1] == ProcessArgument
    {
        Env.exit(catch adaptiveChild(args[2], args[3], args[4], args[5]) orelse 1)
    }
}

func adaptiveChild(mode, directory, path, sandbox: string)->s32 fail
{
    if sandbox.count
    {
        try Env.enterSandbox(sandbox)
    }

    if mode == "supervisor"
    {
        return try Cook.superviseSharedProcess(directory, [ProcessArgument, "conversion", directory, path, sandbox])
    }

    let ready = Path.combine(directory, ReadyFile)
    if mode == "quota"
    {
        var cache: Cook.Cache
        cache.open({tiers: [{path: directory}], localBudget: QuotaPackBytes, localFreeSpaceReserve: 0})
        discard try File.writeAllBytes(Path.combine(directory, String.join(path, ".ready")), "")
        let go = Path.combine(directory, "go")
        let started = Time.monotonicMilliseconds()
        while not File.exists(go)
        {
            if Time.monotonicMilliseconds() - started >= 15_000
            {
                return 3
            }
            Threading.Thread.sleep(5_ms)
        }

        var bytes: Array!{u8}
        bytes.resize(QuotaPackBytes)
        bytes[0] = path[0]
        return cache.putLocal(path, bytes.toSlice()) == .Committed ? 0 : 4
    }

    if mode == "reader"
    {
        var files = Streaming.FileSource.create({threads: 1})
        var source: Streaming.Pack.Source
        let index = try Streaming.Pack.Index.load(path)
        source.open(index, path, ref files, localCook: true)
        discard try source.readResource("data")
        discard try File.writeAllBytes(ready, "")
        Threading.Thread.sleep(30_s)
        return 2
    }

    // Pause on the second chunk. The parent can kill this process after a real
    // output chunk reached the stage and before the pack has a publishable index.
    var stage = File.stage(Path.combine(directory, Cook.compactPackName(Path.fileName(path) orelse "")))
    var chunks = 0_u32
    let readyPath = ready.toString()
    let interrupted = func|ref chunks, readyPath|()->bool
    {
        chunks += 1
        if chunks == 2
        {
            discard expect File.writeAllBytes(readyPath, "")
            Threading.Thread.sleep(30_s)
        }
        return false
    }
    discard try Streaming.Pack.rewriteLocalPack(path, stage.path, true, Swag.U64.Max, Streaming.Pack.compactIndexLimit(), interrupted)
    return 2
}

func startAdaptiveChild(mode, directory, path: string)->Env.Process fail
{
    let image = try Env.Process.currentExecutablePath()
    return try Env.startProcess({fileName: image, arguments: [ProcessArgument, mode, directory, path, Env.sandboxRoot()],
                                 consoleWindow: false, standardOutput: .Discard, standardError: .Discard})
}

func waitForAdaptiveChild(ready: string, process: *Env.Process)
{
    let started = Time.monotonicMilliseconds()
    while not File.exists(ready)
    {
        let exited = expect process.tryWaitForExit(5_ms)
        Swag.require(not exited and Time.monotonicMilliseconds() - started < 15_000)
    }
}

// A process may hold a pack open while another runs maintenance. If the
// converting process stops later, a fresh cache can recover the staged copy.
#test
{
    if Swag.jit()
    {
        return
    }

    let directory = CookDirectory.create("adaptive-process")
    let path = directory.path.toString()
    var keyBuilder = Cook.KeyBuilder.create(ProcessCooker)
    let key = keyBuilder.finish()
    let name = Cook.Cache.fileName(ProcessCooker, key)
    let standard = directory.file(name)
    let compact = directory.file(Cook.compactPackName(name))
    var input: Array!{u8}
    input.resize(8 * Streaming.Pack.ChunkSize)
    let parts: [1] [..] const u8 = [input.toSlice()]
    var writer = Streaming.Pack.Writer.create(ProcessCooker.producer(), key.value64())
    writer.addRaw(1, "data", parts, [], prefixParts: 1)
    let pack = writer.finish()
    let future = Time.Timestamp.fromTicks(Time.Timestamp.utcNow().ticks + 2 * Time.TicksPerHour)

    var cache: Cook.Cache
    cache.open({tiers: [{path: path}], adaptiveLocal: true, localFreeSpaceReserve: 0})
    let publication = cache.putLocal(name, pack.toSlice())
    Swag.require(publication == .Committed)
    cache.options.localBudget = pack.count / 2

    for mode in ["reader", "supervisor"]
    {
        var child = expect startAdaptiveChild(mode, path, standard)
        defer if child.isRunning()
        {
            catch child.kill()
            discard catch child.tryWaitForExit(2_s)
        }
        waitForAdaptiveChild(directory.file(ReadyFile), ref child)
        if mode == "reader"
        {
            cache.evictAt(future)
            Swag.check(File.exists(standard) and not File.exists(compact))
            expect child.kill()
        }
        else
        {
            discard expect File.writeAllBytes(directory.file(Cook.SharedCancel), "")
        }
        let stopped = expect child.tryWaitForExit(2_s)
        Swag.require(stopped)
        if mode == "supervisor"
        {
            Swag.check(child.exitCode() == 1)
        }
        expect File.delete(directory.file(ReadyFile))
    }

    let original = expect File.readAllBytes(standard)
    Swag.check(original.toSlice() == pack.toSlice())
    Swag.require(countCookFiles(path, ".tmp") == 1 and not File.exists(compact))
    let unrelated = directory.file("other.tmp")
    discard expect File.writeAllBytes(unrelated, "outside the cache staging namespace")

    cache.evictAt(future)
    Swag.check(countCookFiles(path, ".tmp") == 1 and File.exists(unrelated))
    let reopened = cache.lookup(ProcessCooker, key)
    Swag.require(reopened.path == compact)
}

// Each renderer opens the same cache before either writes. The second commit
// must see the first writer's bytes rather than admitting both under the same quota.
#test
{
    if Swag.jit()
    {
        return
    }

    const First = "first.swagpack"
    const Second = "second.swagpack"
    let directory = CookDirectory.create("adaptive-process-quota")
    let path = directory.path.toString()
    var first = expect startAdaptiveChild("quota", path, First)
    defer if first.isRunning() { catch first.kill() }
    var second = expect startAdaptiveChild("quota", path, Second)
    defer if second.isRunning() { catch second.kill() }
    waitForAdaptiveChild(directory.file(String.join(First, ".ready")), ref first)
    waitForAdaptiveChild(directory.file(String.join(Second, ".ready")), ref second)
    discard expect File.writeAllBytes(directory.file("go"), "")
    let firstFinished = expect first.tryWaitForExit(5_s)
    let secondFinished = expect second.tryWaitForExit(5_s)
    Swag.require(firstFinished and secondFinished and first.exitCode() == 0 and second.exitCode() == 0)

    let remaining = expect Directory.enumerateFiles(path, Cook.Cache.PackExtension)
    Swag.require(remaining.count == 1 and remaining[0].size == QuotaPackBytes)
    let bytes = expect File.readAllBytes(remaining[0].fullName)
    let name = Path.fileName(remaining[0].fullName) orelse ""
    Swag.check(bytes[0] == name[0])
    Swag.check(countCookFiles(path, ".tmp") == 0)
}
