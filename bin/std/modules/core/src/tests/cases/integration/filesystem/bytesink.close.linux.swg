#global if #command == Swag.CompilerCommand.Test and #os == Swag.TargetOs.Linux
#global private

const ByteSinkFileLimitPeer = "--swag-bytesink-file-limit-peer"

struct ByteSinkFileLimit
{
    soft: u64
    hard: u64
}

#[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
func setrlimit(resource: s32, limit: const *ByteSinkFileLimit)->s32

#[Swag.CallingConvention(.C)]
func ignoreFileSizeSignal(_: s32) {}

// Set a process-local size limit so a real file write stops after a short transfer.
func checkFileCloseError()
{
    const FileSizeResource = 1_s32      // RLIMIT_FSIZE
    const FileSizeSignal   = 25_s32     // SIGXFSZ
    const FileTooLarge     = 27_u64     // EFBIG
    const Bytes: [3] u8    = [0xA3, 0, 0x5C]
    let path = CoreTests.makeFilesystemTestPath("bytesink-close-error.bin")
    defer discard catch File.delete(path)

    var action: Linux.sigaction_t
    action.handler = cast(*void, &ignoreFileSizeSignal)
    Swag.require(Linux.sigemptyset(&action.mask) == 0)
    Swag.require(Linux.sigaction(FileSizeSignal, &action, null) == 0)
    const Limit = 2_u64
    let limit = ByteSinkFileLimit{soft: Limit, hard: Limit}
    Swag.require(setrlimit(FileSizeResource, &limit) == 0)

    var sink = expect ByteSink.createFile(path)
    expect sink.write(Bytes)
    Swag.require(sink.position() == Bytes.count)

    var failure: Swag.Error
    catch sink.close() as failure
    Swag.require(failure.value() is Swag.SystemError)
    let systemError = assume cast(const *Swag.SystemError, failure.value())
    Swag.require(systemError.errorID == FileTooLarge)
    Swag.require(sink.position() == Bytes.count)

    var rejected: Swag.Error
    catch sink.writeByte(0x33) as rejected
    Swag.require(rejected.value() is Errors.BadParameterError)
    expect sink.close()
    Swag.require(sink.position() == Bytes.count)
    let stored = expect File.readAllBytes(path)
    Swag.require(Slice.equals(stored.toSlice(), Bytes[until Limit]))
}

#premain
{
    if Env.hasArgument(ByteSinkFileLimitPeer)
    {
        checkFileCloseError()
        Env.exit(0)
    }
}

#[Swag.TestTag("integration.filesystem")]
#test
{
    Swag.require(not Swag.jit(), "run the isolated file size limit test with --no-test-jit")
    let sandboxArg = Format.toString("swag.sandbox=%", Env.sandboxRoot())
    let arguments  = [ByteSinkFileLimitPeer, sandboxArg.toString()]
    let process    = expect Env.runProcess(Env.StartInfo{fileName: Env.executablePath(), arguments: arguments,
                                                         standardOutput: .Pipe, standardError: .Pipe})
    Swag.require(process.exitCode() == 0, String.from(process.standardError()).toString())
}

// A native close error is reported once, and the sink then behaves as closed.
#[Swag.TestTag("integration.filesystem")]
#test
{
    const Name = "invalid close descriptor"
    var sink: ByteSink
    sink.stream.open(Name, File.nativeFileHandle(Swag.S32.Max), false, true, false)
    sink.fileName = Name
    sink.isFile   = true

    var failure: Swag.Error
    catch sink.close() as failure
    Swag.require(failure.value() is Swag.SystemError)
    let systemError = assume cast(const *Swag.SystemError, failure.value())
    Swag.require(systemError.errorID == cast(u64, Linux.EBADF))

    expect sink.close()
    var rejected: Swag.Error
    catch sink.writeByte(0x33) as rejected
    Swag.require(rejected.value() is Errors.BadParameterError)
    Swag.require(sink.position() == 0)
}
