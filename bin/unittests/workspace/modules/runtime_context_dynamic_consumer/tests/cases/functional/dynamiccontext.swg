using Core

func verifyDynamicallyLoadedRuntimeContext()
{
    const Prefix = "--dynamic-runtime-library="
    var path = ""
    for argument in Env.arguments() where argument.count > Prefix.count and argument[0 until Prefix.count] == Prefix
    {
        path = argument[Prefix.count until argument.count]
    }

    Swag.assert(path.count != 0)
    var library = expect NativeLibrary.load(path)

    let contextSymbol = library.symbol("ctxDynamicReadContext")
    Swag.assert(contextSymbol != null)
    let readContext = cast(func()->*Swag.Context, contextSymbol)
    // The library has a runtime of its own: it shares no context with the program.
    Swag.assert(readContext() != Swag.getContext())
    Swag.assert(readContext() == readContext())

    let symbol = library.symbol("ctxDynamicCatchesCoreFailure")
    Swag.assert(symbol != null)
    let catchesCoreFailure = cast(func()->bool, symbol)
    Swag.assert(catchesCoreFailure())

    let countsSymbol = library.symbol("ctxDynamicLifecycleCounts")
    Swag.assert(countsSymbol != null)
    let lifecycleCounts = cast(func()->u64, countsSymbol)
    Swag.assert(lifecycleCounts() == 0x0000000100000001)

    var second = expect NativeLibrary.load(path)
    Swag.assert(lifecycleCounts() == 0x0000000100000001)

    var dropCount = 0_u32
    let setDropCounterSymbol = library.symbol("ctxDynamicSetDropCounter")
    Swag.assert(setDropCounterSymbol != null)
    let setDropCounter = cast(func(*u32), setDropCounterSymbol)
    setDropCounter(ref dropCount)

    #static if #os == Swag.TargetOs.Linux
    {
        var closedChildId = 0_u64
    }
    #static if #os == Swag.TargetOs.Linux
    {
        let closeChildSymbol = library.symbol("ctxDynamicCloseLiveChild")
        Swag.assert(closeChildSymbol != null)
        let closeChild = cast(func()->u64, closeChildSymbol)
        closedChildId = closeChild()
        Swag.assert(closedChildId != 0)
    }

    #static if #os == Swag.TargetOs.Linux and #hastag("Swag.AllocatorDiagnostics")
    {
        let blockSymbol = library.symbol("ctxDynamicReleasesElectricBlock")
        Swag.assert(blockSymbol != null)
        let releasesBlock = cast(func()->bool, blockSymbol)
        Swag.assert(releasesBlock())
    }

    library.close()
    Swag.assert(dropCount == 0)
    second.close()
    Swag.assert(dropCount == 1)

    #static if #os == Swag.TargetOs.Linux
    {
        let childPath = Format.toString("/proc/%", closedChildId)
        var clock: Time.Stopwatch
        clock.start()
        while Directory.exists(childPath.toString()) and clock.elapsedMilliseconds() < 5000
        {
            Threading.Thread.sleep(10_ms)
        }
        Swag.assert(not Directory.exists(childPath.toString()))
    }

    var reloaded = expect NativeLibrary.load(path)
    let reloadedCountsSymbol = reloaded.symbol("ctxDynamicLifecycleCounts")
    Swag.assert(reloadedCountsSymbol != null)
    let reloadedLifecycleCounts = cast(func()->u64, reloadedCountsSymbol)
    Swag.assert(reloadedLifecycleCounts() == 0x0000000100000001)

    let reloadedSetDropCounterSymbol = reloaded.symbol("ctxDynamicSetDropCounter")
    Swag.assert(reloadedSetDropCounterSymbol != null)
    let reloadedSetDropCounter = cast(func(*u32), reloadedSetDropCounterSymbol)
    reloadedSetDropCounter(ref dropCount)
    reloaded.close()
    Swag.assert(dropCount == 2)
}

#test
{
    if Swag.jit()
    {
        return
    }
    verifyDynamicallyLoadedRuntimeContext()
}

#static if #os == Swag.TargetOs.Linux
{
    // The JIT runtime has its own context, but the loaded DLL still leaves a live child
    // with Core's shared reaper when it unloads.
    #test
    {
        if not Swag.jit()
        {
            return
        }
        const Prefix = "--dynamic-runtime-library="
        var path = ""
        for argument in Env.arguments() where argument.count > Prefix.count and argument[0 until Prefix.count] == Prefix
        {
            path = argument[Prefix.count until argument.count]
        }
        Swag.require(path.count != 0)

        var library          = expect NativeLibrary.load(path)
        let disableSymbol    = library.symbol("ctxDynamicDisableLibraryArgCheck")
        let closeChildSymbol = library.symbol("ctxDynamicCloseLiveChild")
        Swag.require(disableSymbol != null and closeChildSymbol != null)
        cast(func(), disableSymbol)()
        let closeChild = cast(func()->u64, closeChildSymbol)
        let childId    = closeChild()
        Swag.require(childId != 0)
        library.close()

        let childPath = Format.toString("/proc/%", childId)
        var clock: Time.Stopwatch
        clock.start()
        while Directory.exists(childPath.toString()) and clock.elapsedMilliseconds() < 5000
        {
            Threading.Thread.sleep(10_ms)
        }
        Swag.require(not Directory.exists(childPath.toString()))
    }
}
