#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Linux
#global private

const ByteSinkFileLimitPeer = "--swag-bytesink-file-limit-peer"

struct ByteSinkFileLimit
{
    soft: u64
    hard: u64
}

#[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
func setrlimit(resource: s32, limit: *const ByteSinkFileLimit)->s32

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
    #[Swag.Trusted("The handler has the signature that the signal asks, and is a function of this file")]
    {
        action.handler = cast(*void, ref ignoreFileSizeSignal)
    }

    #[Swag.Trusted("The call fills the mask of a local action")]
    {
        Swag.require(Linux.sigemptyset(ref action.mask) == 0)
    }

    #[Swag.Trusted("The action is a local of the type that the call reads, and its handler is a function of this file")]
    {
        Swag.require(Linux.sigaction(FileSizeSignal, ref action, null) == 0)
    }

    const Limit = 2_u64
    let limit = ByteSinkFileLimit{soft: Limit, hard: Limit}
    #[Swag.Trusted("The limit is a local of the type that the call reads")]
    {
        Swag.require(setrlimit(FileSizeResource, ref limit) == 0)
    }

    var sink = expect ByteSink.createFile(path)
    expect sink.write(Bytes)
    Swag.require(sink.position() == Bytes.count)

    var failure: Swag.Error
    catch sink.close() into failure
    Swag.require(failure.value() is Swag.SystemError)
    let systemError = assume cast(*const Swag.SystemError, failure.value())
    Swag.require(systemError.errorID == FileTooLarge)
    Swag.require(sink.position() == Bytes.count)

    requireError(try sink.writeByte(0x33), Errors.BadParameterError)
    expect sink.close()
    Swag.require(sink.position() == Bytes.count)
    let stored = expect File.readAllBytes(path)
    Swag.require(Slice.equals(stored.toSlice(), Bytes[until Limit]))

    // The limit allows the pending prefix and the first body byte to reach the file.
    const Prefix    = 0x9B_u8
    const FirstBody = 0xE2_u8
    var body: [ByteSink.WindowSize] u8
    body[0] = FirstBody
    var prefixed = expect ByteSink.createFile(path)
    expect prefixed.writeByte(Prefix)
    Swag.require(prefixed.position() == 1 and expect prefixed.stream.size() == 0)

    var directFailure: Swag.Error
    catch prefixed.write(body) into directFailure
    Swag.require(directFailure.value() is Swag.SystemError)
    let directError = assume cast(*const Swag.SystemError, directFailure.value())
    Swag.require(directError.errorID == FileTooLarge)
    Swag.require(prefixed.position() == 1 and not prefixed.stream.isOpen())

    requireError(try prefixed.writeByte(0x33), Errors.BadParameterError)
    expect prefixed.close()
    expect prefixed.close()
    Swag.require(prefixed.position() == 1)
    let partial = expect File.readAllBytes(path)
    Swag.require(Slice.equals(partial.toSlice(), [Prefix, FirstBody]))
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
    catch sink.close() into failure
    Swag.require(failure.value() is Swag.SystemError)
    let systemError = assume cast(*const Swag.SystemError, failure.value())
    Swag.require(systemError.errorID == cast(u64, Linux.EBADF))

    expect sink.close()
    requireError(try sink.writeByte(0x33), Errors.BadParameterError)
    Swag.require(sink.position() == 0)
}
