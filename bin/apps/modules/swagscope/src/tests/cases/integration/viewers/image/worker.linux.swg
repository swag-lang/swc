#global if #command == Swag.CompilerCommand.Test and #os == Swag.TargetOs.Linux
#global private

using Core

private const ProbeArgument = "--scope-test-qoi-kernel"
private const ProbePassed   = 37

#premain
{
    Viewers.Picture.Worker.dispatchLinuxWorkerArgument()
    if Env.hasArgument(ProbeArgument)
    {
        verifyKernelDenials()
    }
}

private func verifyKernelDenials()
{
    let args = Env.arguments()
    Swag.require(args.count == 4)
    let sentinel = String.from(args[2])
    let absent   = String.from(args[3])
    Swag.require(Viewers.Picture.Worker.enterLinuxSandbox())

    let reader       = Linux.openat(Linux.AT_FDCWD, sentinel.storage(), Linux.O_RDONLY, 0)
    let readDenied   = reader < 0 and Linux.errno() == Linux.EPERM
    let writer       = Linux.openat(Linux.AT_FDCWD, absent.storage(), Linux.O_WRONLY | Linux.O_CREAT | Linux.O_EXCL, 0x180_u32)
    let writeDenied  = writer < 0 and Linux.errno() == Linux.EPERM
    let socket       = Linux.socket(Linux.AF_INET, Linux.SOCK_STREAM, 0)
    let socketDenied = socket < 0 and Linux.errno() == Linux.EPERM

    // If the policy ever opens fork, the test child exits immediately and the parent reaps it.
    let child = Linux.syscall(Linux.SYS_fork)
    if child == 0
    {
        Env.exit(78)
    }

    let forkDenied = child < 0 and Linux.errno() == Linux.EPERM
    if child > 0
    {
        var result: s32
        discard Linux.waitpid(cast(s32, child), ref result, 0)
    }

    let command                             = "/usr/bin/true"
    let arguments:   [2] maybe [*] const u8 = [command.buffer, null]
    let environment: [1] maybe [*] const u8 = [null]
    let launched                            = Linux.syscall(Linux.SYS_execve, command.buffer, arguments.buffer, environment.buffer)
    let execDenied                          = launched < 0 and Linux.errno() == Linux.EPERM

    let addressDenied = mappingDenied(1024 * 1024 * 1024_u64, Linux.PROT_NONE)
    let dataDenied    = mappingDenied(400 * 1024 * 1024_u64, Linux.PROT_READ | Linux.PROT_WRITE)
    Env.exit(readDenied and
             writeDenied and
             socketDenied and
             forkDenied and
             execDenied and
             addressDenied and
             dataDenied ? ProbePassed : 78)
}

// Probe both hard limits without committing or touching any pages.
private func mappingDenied(bytes: u64, protection: s32)->bool
{
    let result = Linux.syscall(Linux.SYS_mmap,
                               cast(maybe *void, null),
                               bytes,
                               protection,
                               Linux.MAP_PRIVATE | Linux.MAP_ANONYMOUS,
                               -1_s32,
                               0_u64)
    return result < 0 and Linux.errno() == Linux.ENOMEM
}

private func startWorker(arguments: [..] const string)->Env.Process
{
    var environment: Env.ProcessEnvironment
    return expect Env.startProcess(Env.StartInfo{fileName: Env.executablePath(), arguments: arguments, environment: ref environment,
                                                 standardInput: .Pipe, standardOutput: .Pipe, standardError: .Discard,
                                                 consoleWindow: false})
}

private func retireWorker(child: *Env.Process)
{
    discard catch child.kill()
    discard catch child.waitForExit()
}

private func awaitWorkerBytes(child: *Env.Process, size: u64)
{
    var clock: Time.Stopwatch
    clock.start()
    while child.standardOutput().count < size
    {
        let exited = expect child.tryWaitForExit(1_ms)
        if child.standardOutput().count >= size
        {
            break
        }

        Swag.require(not exited and clock.elapsedMilliseconds() < 5_000, "worker frame did not arrive")
    }
}

private func readTestValue!{T}(child: *Env.Process, offset: *u64)->T
{
    let end = deref offset + #sizeof(T)
    awaitWorkerBytes(child, end)
    var value: T
    Memory.copy(ref value, child.standardOutput().buffer + deref offset, #sizeof(T))
    deref offset = end
    return value
}

private func sendTestValue!{T}(child: *Env.Process, value: *const T)
{
    expect child.writeStandardInput(Swag.makeString(cast([*] const u8, value), #sizeof(T)))
}

private func requireReady(child: *Env.Process, offset: *u64)
{
    let header = readTestValue!{Viewers.Picture.Worker.Header}(child, offset)
    Swag.require(header.matches(.Ready, 0, 0))
}

private func requestDecode(child: *Env.Process, jobId: u32, size: u64)
{
    let header = Viewers.Picture.Worker.Header{kind: cast(u16, Viewers.Picture.Worker.MessageKind.Decode), jobId: jobId,
                                               size: cast(u32, #sizeof(Viewers.Picture.Worker.Request))}
    let request = Viewers.Picture.Worker.Request{sourceSize: size, maxWidth: 16, maxHeight: 16}
    sendTestValue(child, ref header)
    sendTestValue(child, ref request)
}

#[Swag.TestTag("integration.decoderworker")]
#test
{
    let sentinel = Testing.tempFilePath("scope-qoi-worker-read-", ".txt")
    let absent   = Testing.tempFilePath("scope-qoi-worker-write-", ".txt")
    discard expect File.writeAllText(sentinel, "owned fixture\n")
    defer discard catch File.delete(sentinel)
    defer discard catch File.delete(absent)
    var child = startWorker([ProbeArgument, sentinel.toString(), absent.toString()])
    defer retireWorker(ref child)
    Swag.require(expect child.tryWaitForExit(5_000_ms))
    Swag.require(child.exitCode() == ProbePassed)
    Swag.require(expect File.readAllText(sentinel) == "owned fixture\n" and not File.exists(absent))
}

#[Swag.TestTag("integration.decoderworker")]
#test
{
    using Viewers.Picture.Worker

    var waiting = startWorker([Argument])
    defer retireWorker(ref waiting)
    var healthy = startWorker([Argument])
    defer retireWorker(ref healthy)
    var waitingOffset, offset: u64
    requireReady(ref waiting, ref waitingOffset)
    requireReady(ref healthy, ref offset)
    Swag.require(not expect waiting.tryWaitForExit(25_ms))
    expect waiting.kill()
    Swag.require(expect waiting.tryWaitForExit(2_000_ms))
    Swag.require(waiting.exitCode() == 137 and healthy.isRunning())
    Swag.require(waiting.standardOutput().count == waitingOffset)

    const JobId = 41_u32
    var source = expect File.openReadLive(scopeTestFixturePath("qoi/sample.qoi"))
    let size   = expect source.size()
    requestDecode(ref healthy, JobId, size)
    let read = readTestValue!{Header}(ref healthy, ref offset)
    Swag.require(read.matches(.ReadRange, JobId, cast(u32, #sizeof(SourceRange))))
    let range = readTestValue!{SourceRange}(ref healthy, ref offset)
    Swag.require(range.offset == 0 and range.size == size and range.size <= MaxRangeBytes and range.reserved == 0)
    var bytes: [MaxRangeBytes] u8
    Swag.require(expect source.readExactAt(range.offset, bytes[until range.size]))
    let response = Header{kind: cast(u16, MessageKind.SourceBytes), jobId: JobId, size: range.size}
    sendTestValue(ref healthy, ref response)
    expect healthy.writeStandardInput(Swag.makeString(bytes.buffer, range.size))

    let result = readTestValue!{Header}(ref healthy, ref offset)
    Swag.require(result.matches(.Raster, JobId, cast(u32, #sizeof(Raster) + 16)))
    let raster = readTestValue!{Raster}(ref healthy, ref offset)
    Swag.require(raster.width == 2 and raster.height == 2 and raster.stride == 8)
    let color    = readTestValue!{[16] u8}(ref healthy, ref offset)
    let expected = [0x1E_u8, 0x5C_u8, 0x96_u8, 0xFF_u8, 0xE8_u8, 0xAE_u8, 0x39_u8, 0xFF_u8,
                    0x3A_u8, 0x91_u8, 0x60_u8, 0xFF_u8, 0xB0_u8, 0x4C_u8, 0x55_u8, 0xC0_u8]
    Swag.require(Memory.compare(color.buffer, expected.buffer, expected.count) == 0)
    Swag.require(expect healthy.tryWaitForExit(2_000_ms))
    Swag.require(healthy.exitCode() == cast(s32, ExitStatus.Completed) and healthy.standardOutput().count == offset)
}

#[Swag.TestTag("integration.decoderworker")]
#test
{
    using Viewers.Picture.Worker

    var oversized = startWorker([Argument])
    defer retireWorker(ref oversized)
    var offset = 0_u64
    requireReady(ref oversized, ref offset)
    requestDecode(ref oversized, 3, MaxInputBytes + 1)
    let failure = readTestValue!{Header}(ref oversized, ref offset)
    Swag.require(failure.matches(.Failure, 3, cast(u32, #sizeof(u32))))
    Swag.require(readTestValue!{u32}(ref oversized, ref offset) == cast(u32, Failure.Limit))
    Swag.require(expect oversized.tryWaitForExit(2_000_ms))
    Swag.require(oversized.exitCode() == cast(s32, ExitStatus.Completed) and oversized.standardOutput().count == offset)

    var invalid = startWorker([Argument])
    defer retireWorker(ref invalid)
    offset = 0
    requireReady(ref invalid, ref offset)
    const JobId = 4_u32

    // A request larger than one range must allocate its bounded input before asking for bytes.
    requestDecode(ref invalid, JobId, cast(u64, MaxRangeBytes) * 2)
    let read = readTestValue!{Header}(ref invalid, ref offset)
    Swag.require(read.matches(.ReadRange, JobId, cast(u32, #sizeof(SourceRange))))
    let range = readTestValue!{SourceRange}(ref invalid, ref offset)
    Swag.require(range.offset == 0 and range.size == MaxRangeBytes and range.reserved == 0)
    let stale = Header{kind: cast(u16, MessageKind.SourceBytes), jobId: JobId + 1, size: range.size}
    sendTestValue(ref invalid, ref stale)
    Swag.require(expect invalid.tryWaitForExit(2_000_ms))
    Swag.require(invalid.exitCode() == cast(s32, ExitStatus.Protocol) and invalid.standardOutput().count == offset)
}
