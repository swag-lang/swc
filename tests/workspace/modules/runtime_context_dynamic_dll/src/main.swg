#global public

using Core

private var g_InitCount:     u32
private var g_PreMainCount:  u32
private var g_DropCounter:   maybe *u32
private var g_ArgumentCount: u64
private var g_ArgumentHash:  u64
private var g_CheckLibraryPath = true

#static if #os == Swag.TargetOs.Linux and #hastag("Swag.AllocatorDiagnostics")
{
    private var g_ElectricAllocator: Swag.Allocator
}

private func argumentFingerprint(arguments: [..] const string)->u64
{
    var hash = 0xCBF29CE484222325_u64
    for argument in arguments
    {
        for byte in cast([..] const u8, argument)
        {
            hash ^= cast(u64, byte)
            hash *= #wrap 0x100000001B3_u64
        }

        hash ^= 0xFF_u64
        hash *= #wrap 0x100000001B3_u64
    }

    return hash
}

#init
{
    g_InitCount += 1
    Swag.assert(RuntimeCtxDynamicDep.dependencyIsLive())
    #static if #os == Swag.TargetOs.Linux
    {
        let arguments = Swag.args()
        g_ArgumentCount = arguments.count
        g_ArgumentHash  = argumentFingerprint(arguments)
    }
}

#premain
{
    g_PreMainCount += 1
}

#drop
{
    Swag.assert(RuntimeCtxDynamicDep.dependencyIsLive())
    #static if #os == Swag.TargetOs.Linux
    {
        // Unloading the provider still sees the executable's original argument storage.
        let arguments = Swag.args()
        Swag.assert(arguments.count == g_ArgumentCount)
        Swag.assert(argumentFingerprint(arguments) == g_ArgumentHash)
        if g_CheckLibraryPath
        {
            var foundLibraryPath = false
            const Prefix = "--dynamic-runtime-library="
            // With the JIT, the process is the compiler, which receives the argument behind its own option.
            const RunPrefix = "--run-arg=--dynamic-runtime-library="
            for argument in arguments
            {
                if argument.count > Prefix.count and argument[0 until Prefix.count] == Prefix or
                   argument.count > RunPrefix.count and argument[0 until RunPrefix.count] == RunPrefix
                {
                    foundLibraryPath = true
                }
            }
            Swag.assert(foundLibraryPath)
        }
    }

    if g_DropCounter
    {
        let counter = unwrap g_DropCounter
        deref counter += 1
    }
}

// Calls into an imported module that raises, then catches that failure back in this DLL.
func ctxDynamicCatchesCoreFailure()->bool
{
    var raisedOutcome: Swag.Error
    discard catch File.info("C:/swag-dynamic-runtime-context-missing-file") into raisedOutcome
    let raised = raisedOutcome.value()
    return raised != null
}

// Raises an error of a module that the program imports too.
func ctxDynamicRaises() fail
{
    fail Errors.BadParameterError{"raised by the library"}
}

func ctxDynamicLifecycleCounts()->u64 => cast(u64, g_InitCount) | cast(u64, g_PreMainCount) << 32

func ctxDynamicSetDropCounter(counter: *u32)
{
    g_DropCounter = counter
}

func ctxDynamicReadContext()->*Swag.Context => Swag.getContext()

#static if #os == Swag.TargetOs.Linux
{
    // Closes a live child so Core must retain its reaper across this module's unload.
    func ctxDynamicCloseLiveChild()->u64
    {
        var process = expect Env.startProcess("/bin/sleep", ["2"])
        let pid     = process.processId
        process.close()
        return pid
    }

    // JIT passes the fixture path as a test argument, not as a process argv entry.
    func ctxDynamicDisableLibraryArgCheck() { g_CheckLibraryPath = false }
}

#static if #os == Swag.TargetOs.Linux and #hastag("Swag.AllocatorDiagnostics")
{
    // The library inspects and frees its own block: the program that loads it knows nothing of it.
    func ctxDynamicReleasesElectricBlock()->bool
    {
        g_ElectricAllocator.setup()
        g_ElectricAllocator.configure(true, false, false, false, false)
        var request = Swag.AllocatorRequest{size: 4096}
        g_ElectricAllocator.allocate(ref request)
        Swag.assert(request.address != null)

        let address = cast(u64, request.address)
        let header  = g_ElectricAllocator.headerOf(address)
        Swag.assert(header.isElectric and header.userAddr == address)

        request = {address: cast(*void, address), size: 4096}
        g_ElectricAllocator.freeBlock(ref request)
        Swag.assert(request.address == null)
        let stats = g_ElectricAllocator.stats()
        Swag.assert(stats.countAlloc == 0)
        g_ElectricAllocator.releaseAll()
        return true
    }

    // The consumer uses its own runtime code to inspect and free this DLL-owned block.
    func ctxDynamicCreateElectricBlock(address: *u64)->*Swag.Allocator
    {
        g_ElectricAllocator.setup()
        g_ElectricAllocator.configure(true, false, false, false, false)
        var request = Swag.AllocatorRequest{size: 4096}
        g_ElectricAllocator.allocate(ref request)
        Swag.assert(request.address != null)
        deref address = cast(u64, request.address)
        return ref g_ElectricAllocator
    }

    func ctxDynamicReleaseElectricAllocator()
    {
        let stats = g_ElectricAllocator.stats()
        Swag.assert(stats.countAlloc == 0)
        g_ElectricAllocator.releaseAll()
    }
}
