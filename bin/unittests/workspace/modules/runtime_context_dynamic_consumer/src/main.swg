using Core

// Native exports include the artifact name to keep independent modules distinct.
const ExportPrefix = "__swc_api_72756e74696d655f636f6e746578745f64796e616d69635f646c6c__"

#static if #os == Swag.TargetOs.Windows
{
    func verifyExpandedContextSlot(library: *NativeLibrary)
    {
        let hookSymbol    = library.symbol("__swc_rt_stage")
        let contextSymbol = library.symbol(#stringof(ExportPrefix, "ctx_dynamic_read_context"))
        let failureSymbol = library.symbol(#stringof(ExportPrefix, "ctx_dynamic_catches_core_failure"))
        Swag.assert(hookSymbol != null and contextSymbol != null and failureSymbol != null)
        let hook           = cast(func(u64, u64, u64, *const maybe string), hookSymbol)
        let readContext    = cast(func()->*Swag.Context, contextSymbol)
        let catchesFailure = cast(func()->bool, failureSymbol)
        let previous       = Swag.getContext()
        let previousSlot   = previous.runtimeTlsIdPlusOne
        let flags          = cast(u64, previous.runtimeFlags)
        let arguments      = ref Swag.processInfo().args

        var slots: [65] u32
        var count = 0_u64
        defer
        {
            for i in count
            {
                discard Win32.TlsFree(slots[i])
            }
        }

        var expandedSlot = Win32.TLS_OUT_OF_INDEXES
        while count < slots.count
        {
            let slot = Win32.TlsAlloc()
            Swag.assert(slot != Win32.TLS_OUT_OF_INDEXES)
            slots[count] = slot
            count        += 1
            if slot >= 64
            {
                expandedSlot = slot
                break
            }
        }
        Swag.assert(expandedSlot != Win32.TLS_OUT_OF_INDEXES)

        var alternate = deref previous
        Swag.assert(Win32.TlsSetValue(expandedSlot, ref alternate) != 0)
        defer discard Win32.TlsSetValue(expandedSlot, null)
        hook(0, expandedSlot + 1, flags, arguments)
        defer
        {
            hook(0, previousSlot, flags, arguments)
            discard Swag.getContext()
        }

        // The direct TEB array ends at slot 63. Modules adopted into a larger slot
        // must still see context replacement and propagate fallible calls correctly.
        Swag.assert(readContext() == ref alternate)
        Swag.assert(Win32.TlsSetValue(expandedSlot, previous) != 0)
        Swag.assert(readContext() == previous)
        Swag.assert(catchesFailure())
    }
}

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

    let contextSymbol = library.symbol(#stringof(ExportPrefix, "ctx_dynamic_read_context"))
    Swag.assert(contextSymbol != null)
    let readContext = cast(func()->*Swag.Context, contextSymbol)
    Swag.assert(readContext() == Swag.getContext())

    let symbol = library.symbol(#stringof(ExportPrefix, "ctx_dynamic_catches_core_failure"))
    Swag.assert(symbol != null)
    let catchesCoreFailure = cast(func()->bool, symbol)
    Swag.assert(catchesCoreFailure())

    #static if #os == Swag.TargetOs.Windows
    {
        verifyExpandedContextSlot(ref library)
    }

    let countsSymbol = library.symbol(#stringof(ExportPrefix, "ctx_dynamic_lifecycle_counts"))
    Swag.assert(countsSymbol != null)
    let lifecycleCounts = cast(func()->u64, countsSymbol)
    Swag.assert(lifecycleCounts() == 0x0000000100000001)

    var second = expect NativeLibrary.load(path)
    Swag.assert(lifecycleCounts() == 0x0000000100000001)

    var dropCount = 0_u32
    let setDropCounterSymbol = library.symbol(#stringof(ExportPrefix, "ctx_dynamic_set_drop_counter"))
    Swag.assert(setDropCounterSymbol != null)
    let setDropCounter = cast(func(*u32), setDropCounterSymbol)
    setDropCounter(ref dropCount)

    #static if #os == Swag.TargetOs.Linux
    {
        var closedChildId = 0_u64
    }
    #static if #os == Swag.TargetOs.Linux
    {
        let closeChildSymbol = library.symbol(#stringof(ExportPrefix, "ctx_dynamic_close_live_child"))
        Swag.assert(closeChildSymbol != null)
        let closeChild = cast(func()->u64, closeChildSymbol)
        closedChildId = closeChild()
        Swag.assert(closedChildId != 0)
    }

    #static if #os == Swag.TargetOs.Linux and #hastag("Swag.AllocatorDiagnostics")
    {
        let createSymbol  = library.symbol(#stringof(ExportPrefix, "ctx_dynamic_create_electric_block"))
        let releaseSymbol = library.symbol(#stringof(ExportPrefix, "ctx_dynamic_release_electric_allocator"))
        Swag.assert(createSymbol != null and releaseSymbol != null)
        let createBlock      = cast(func(*u64)->*Swag.Allocator, createSymbol)
        let releaseAllocator = cast(func(), releaseSymbol)
        var address          = 0_u64
        let allocator        = createBlock(ref address)
        Swag.assert(address != 0)
        let header = allocator.headerOf(address)
        Swag.assert(header.isElectric and header.userAddr == address)
        var request = Swag.AllocatorRequest{address: cast(*void, address), size: 4096}
        allocator.freeBlock(ref request)
        Swag.assert(request.address == null)
        releaseAllocator()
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
    let reloadedCountsSymbol = reloaded.symbol(#stringof(ExportPrefix, "ctx_dynamic_lifecycle_counts"))
    Swag.assert(reloadedCountsSymbol != null)
    let reloadedLifecycleCounts = cast(func()->u64, reloadedCountsSymbol)
    Swag.assert(reloadedLifecycleCounts() == 0x0000000100000001)

    let reloadedSetDropCounterSymbol = reloaded.symbol(#stringof(ExportPrefix, "ctx_dynamic_set_drop_counter"))
    Swag.assert(reloadedSetDropCounterSymbol != null)
    let reloadedSetDropCounter = cast(func(*u32), reloadedSetDropCounterSymbol)
    reloadedSetDropCounter(ref dropCount)
    reloaded.close()
    Swag.assert(dropCount == 2)
}

#main {}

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
        let disableSymbol    = library.symbol(#stringof(ExportPrefix, "ctx_dynamic_disable_library_arg_check"))
        let closeChildSymbol = library.symbol(#stringof(ExportPrefix, "ctx_dynamic_close_live_child"))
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
