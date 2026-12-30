#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Linux and #hastag("Swag.AllocatorDiagnostics")
#global private

using Swag

// Writes one byte that the system must refuse.
func writeRefusedByte(address: u64)
{
    #[Swag.Trusted("The page is inaccessible: this write ends the peer process, which exists for that alone")]
    {
        Swag.memset(cast(*void, address), 0x5A, 1)
    }
}

func electricFaultPeer(stale: bool)
{
    var allocator: Allocator
    allocator.setup()
    allocator.configure(true, false, false, false, false)
    var request = AllocatorRequest{size: 4096}
    allocator.allocate(ref request)
    Swag.require(request.address != null)

    let address = cast(u64, request.address)
    let header  = allocator.headerOf(address)
    Swag.require(header.isElectric and header.userAddr == address)

    if stale
    {
        allocator.freeBlock(ref request)

        // The reservation remains, but its payload pages are inaccessible after free.
        writeRefusedByte(address)
    }
    else
    {
        // The first byte after the committed region belongs to the guard page.
        let guard = cast(u64, header.allocAddr) + header.commitSize
        writeRefusedByte(guard)
    }

    Env.exit(37)
}

#premain
{
    if Env.hasArgument("--swag-electric-guard-peer")
    {
        electricFaultPeer(false)
    }

    if Env.hasArgument("--swag-electric-stale-peer")
    {
        electricFaultPeer(true)
    }
}

#[Swag.TestTag("integration.allocator")]
#test
{
    Swag.require(not Swag.jit(), "run electric faults with --no-test-jit")
    for argument in ["--swag-electric-guard-peer", "--swag-electric-stale-peer"]
    {
        let process = expect Env.runProcess(Env.StartInfo{fileName: Env.executablePath(), arguments: [argument],
                                                          standardOutput: .Pipe, standardError: .Pipe})
        Swag.require(process.exitCode() == 139,     // Linux SIGSEGV uses signal number 11.
                     String.from(process.standardError()).toString())
    }
}
