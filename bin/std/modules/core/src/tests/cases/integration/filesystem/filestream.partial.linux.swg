#global if #command == Swag.CompilerCommand.Test and #os == Swag.TargetOs.Linux
#global private

struct PartialPipeWriter
{
    readDescriptor:  s32
    writeDescriptor: s32
    tail:            string
    sentSecond:      bool
}

func writeAfterShortRead(thread: *const Threading.Thread)
{
    let state = cast(*PartialPipeWriter, unwrap thread.userParam)
    var clock: Time.Stopwatch
    clock.start()
    while clock.elapsedMilliseconds() < 2000
    {
        var pending: s32
        if Linux.ioctl(state.readDescriptor, Linux.FIONREAD, ref pending) != 0
        {
            break
        }

        if pending == 0
        {
            state.sentSecond = Linux.write(state.writeDescriptor, state.tail.buffer, state.tail.count) == cast(s64, state.tail.count)
            break
        }

        Threading.Thread.sleep(1_ms)
    }

    discard Linux.close(state.writeDescriptor)
}

#[Swag.TestTag("integration.filesystem")]
#test
{
    var descriptors: [2] s32
    Swag.require(Linux.pipe2(descriptors.buffer, Linux.O_CLOEXEC) == 0)
    Swag.require(Linux.write(descriptors[1], "ab".buffer, 2) == 2)

    var reader: File.FileStream
    reader.open("chunked pipe", File.nativeFileHandle(descriptors[0]), true, false, true)
    var writerState = PartialPipeWriter{readDescriptor: descriptors[0], writeDescriptor: descriptors[1], tail: "cd"}
    var writer: Threading.Thread
    expect writer.init(ref writeAfterShortRead, ref writerState)
    expect writer.start()
    var bytes: [4] u8
    let complete = expect reader.readExact(bytes)
    writer.wait()
    reader.close()
    Swag.require(writerState.sentSecond and complete and cast(string, bytes) == "abcd")
}

// With the writer still open, another read after consuming the available bytes would fail.
#[Swag.TestTag("integration.filesystem")]
#test
{
    var descriptors: [2] s32
    Swag.require(Linux.pipe2(descriptors.buffer, Linux.O_CLOEXEC | Linux.O_NONBLOCK) == 0)
    defer discard Linux.close(descriptors[1])

    var reader: File.FileStream
    reader.open("nonblocking pipe", File.nativeFileHandle(descriptors[0]), true, false, false)
    defer reader.close()
    Swag.require(Linux.write(descriptors[1], "ab".buffer, 2) == 2)

    var bytes: [4] u8 = [0x11, 0x22, 0xA5, 0x5A]
    let count         = expect reader.read(bytes)
    Swag.require(count == 2)
    Swag.require(Slice.equals(bytes, [0x61_u8, 0x62, 0xA5, 0x5A]))
}

// The first pipe read contains either part of the BOM or just the full BOM.
#[Swag.TestTag("integration.filesystem")]
#test
{
    const Input = "\uFEFFok\n"
    for split in [1_u64, 3]
    {
        var descriptors: [2] s32
        Swag.require(Linux.pipe2(descriptors.buffer, Linux.O_CLOEXEC) == 0)

        var reader: File.TextReader
        reader.stream.open("UTF-8 BOM pipe", File.nativeFileHandle(descriptors[0]), true, false, false)
        defer reader.close()
        reader.buffer.reserve(16)
        reader.checkPreamble = true
        Swag.require(Linux.write(descriptors[1], Input.buffer, split) == cast(s64, split))

        var writerState = PartialPipeWriter{readDescriptor: descriptors[0], writeDescriptor: descriptors[1], tail: Input[split to]}
        var writer: Threading.Thread
        expect writer.init(ref writeAfterShortRead, ref writerState)
        expect writer.start()
        let text = expect reader.readToEnd()
        writer.wait()
        Swag.require(writerState.sentSecond)
        Swag.require(text == "ok\n")
    }
}

// Whole-file wide decoding accumulates an incomplete BOM or character across short pipe reads.
#[Swag.TestTag("integration.filesystem")]
#test
{
    const Input    = "A\U0001F600\uFEFF\x00z"
    const Expected = "A\U0001F600\uFEFF\x00z\uFFFD"
    const Partial  = [0xA5_u8, 0xBB, 0xCC]
    for encoding in [Text.Encoding.Utf16Le, .Utf16Be, .Utf32Le, .Utf32Be]
    {
        let unit  = Text.unitSize(encoding)
        var bytes = expect Text.encode(Input, encoding, includeBom: true)
        bytes.add(Partial[until unit - 1])
        let input = cast(string, bytes.toSlice())

        // The second split follows the high surrogate in UTF-16 and bisects the unit in UTF-32.
        for split in [1_u64, 2 * unit + 2]
        {
            var descriptors: [2] s32
            Swag.require(Linux.pipe2(descriptors.buffer, Linux.O_CLOEXEC) == 0)
            defer discard Linux.close(descriptors[0])
            var info: Linux.stat
            Swag.require(Linux.fstat(descriptors[0], ref info) == 0 and info.st_size == 0)
            let path = Format.toString("/proc/self/fd/%", descriptors[0])
            Swag.require(Linux.write(descriptors[1], input.buffer, split) == cast(s64, split))

            var writerState = PartialPipeWriter{readDescriptor: descriptors[0], writeDescriptor: descriptors[1], tail: input[split to]}
            var writer: Threading.Thread
            expect writer.init(ref writeAfterShortRead, ref writerState)
            expect writer.start()
            var failure: Swag.Error
            let text = catch File.readAllText(path.toString(), encoding: encoding) into failure orelse String{}
            writer.wait()
            Swag.require(failure.value() == null and writerState.sentSecond and text == Expected)
            var extra: u8
            Swag.require(Linux.read(descriptors[0], ref extra, 1) == 0)
        }
    }
}

struct InterruptedPipeWrite
{
    stream: File.FileStream
    total:  u64
}

var g_pipeSignals: Swag.AtomicValue!{u32}

#[Swag.CallingConvention(.C)]
func interruptPipeIo(_: s32)
{
    // Atomic bookkeeping only: the handler must not allocate or enter the runtime.
    g_pipeSignals.add(1)
}

func waitForBlockedPipeThread(id: u64, operation: string)->bool
{
    let path     = Format.toString("/proc/self/task/%/wchan", id)
    let deadline = Time.monotonicMilliseconds() + 3000
    while Time.monotonicMilliseconds() < deadline
    {
        let channel = catch File.readAllText(path.toString()) { return false; }
        if channel.contains(operation)
        {
            return true
        }

        Threading.Thread.sleep(1_ms)
    }

    return false
}

func writeLargePipe(thread: *const Threading.Thread)
{
    let state = cast(*InterruptedPipeWrite, unwrap thread.userParam)
    var bytes: [131072]u8
    for i in bytes.count
    {
        bytes[i] = 0x5A
    }

    state.total = expect state.stream.write(bytes)
    state.stream.close()
}

// An interrupted blocking write can return a positive short count. The public stream must
// continue from that offset and deliver every byte exactly once.
#[Swag.TestTag("integration.filesystem")]
#test
{
    var descriptors: [2]s32
    Swag.require(Linux.pipe2(descriptors.buffer, Linux.O_CLOEXEC) == 0)
    var state: InterruptedPipeWrite
    state.stream.open("interrupted pipe", File.nativeFileHandle(descriptors[1]), false, true, false)
    defer state.stream.close()
    defer discard Linux.close(descriptors[0])

    var previous, action: Linux.sigaction_t
    action.handler = cast(*void, ref interruptPipeIo)
    Swag.require(Linux.sigemptyset(ref action.mask) == 0)
    Swag.require(Linux.sigaction(Linux.SIGUSR1, ref action, ref previous) == 0)
    defer Swag.require(Linux.sigaction(Linux.SIGUSR1, ref previous, null) == 0)
    g_pipeSignals.store(0)

    var writer: Threading.Thread
    expect writer.init(ref writeLargePipe, ref state)
    expect writer.start()
    let deadline = Time.monotonicMilliseconds() + 3000
    var pending: s32
    while pending == 0 and Time.monotonicMilliseconds() < deadline
    {
        Swag.require(Linux.ioctl(descriptors[0], Linux.FIONREAD, ref pending) == 0)
        Threading.Thread.sleep(1_ms)
    }

    Swag.require(pending > 0 and pending < 131072)
    Swag.require(waitForBlockedPipeThread(writer.id, "pipe_write"))
    Swag.require(Linux.tgkill(Linux.getpid(), cast(s32, writer.id), Linux.SIGUSR1) == 0)
    var received = 0_u64
    var chunk: [4096]u8
    for
    {
        let count = Linux.read(descriptors[0], ref chunk[0], chunk.count)
        Swag.require(count >= 0)
        if count == 0
        {
            break
        }

        for i in cast(u64, count)
        {
            Swag.require(chunk[i] == 0x5A)
        }

        received += cast(u64, count)
    }

    writer.wait()
    Swag.require(g_pipeSignals.load() == 1 and state.total == 131072 and received == 131072)
}

struct InterruptedPipeBucketWrite
{
    stream:   File.FileStream
    buffer:   ConcatBuffer
    complete: bool
}

func writeBucketsToPipe(thread: *const Threading.Thread)
{
    let state = cast(*InterruptedPipeBucketWrite, unwrap thread.userParam)
    defer state.stream.close()
    expect state.stream.writeBuckets(ref state.buffer)
    state.complete = true
}

// A signal interrupts a vectored write inside the first bucket. The rest of the
// buffer exceeds Linux's single-call vector limit and must arrive in order.
#[Swag.TestTag("integration.filesystem")]
#test
{
    const BucketSize  = 8_u64
    const TailBuckets = 1025_u64
    var descriptors: [2] s32
    Swag.require(Linux.pipe2(descriptors.buffer, Linux.O_CLOEXEC) == 0)
    defer discard Linux.close(descriptors[0])
    var state: InterruptedPipeBucketWrite
    state.stream.open("interrupted vectored pipe", File.nativeFileHandle(descriptors[1]), false, true, false)
    defer state.stream.close()

    let pipeSize = Linux.fcntl(descriptors[1], Linux.F_GETPIPE_SZ)
    Swag.require(pipeSize > 0)
    let firstSize = cast(u64, pipeSize) + 1
    var expected: Array!{u8}
    expected.resize(firstSize + BucketSize * TailBuckets)
    for ref value, index in expected
    {
        deref value = Math.byteAt(index / BucketSize, index % 3) ^ cast(u8, index % BucketSize)
    }

    // The byte left in the first bucket must differ from its first byte.
    expected[0] = 0x19
    expected[firstSize - 1] = 0xE7

    let bytes  = expected.toSlice()
    let buffer = ref state.buffer
    buffer.setBucketSize(BucketSize)
    buffer.addBytes(bytes[until firstSize])
    buffer.addBytes(bytes[firstSize until bytes.count], contiguous: false)
    var bucketCount = 0_u64
    for bucket in buffer
    {
        Swag.require(bucket.count == (bucketCount == 0 ? firstSize : BucketSize))
        bucketCount += 1
    }

    Swag.require(bucketCount == TailBuckets + 1)

    var previous, action: Linux.sigaction_t
    action.handler = cast(*void, ref interruptPipeIo)
    Swag.require(Linux.sigemptyset(ref action.mask) == 0)
    Swag.require(Linux.sigaction(Linux.SIGUSR1, ref action, ref previous) == 0)
    defer Swag.require(Linux.sigaction(Linux.SIGUSR1, ref previous, null) == 0)
    g_pipeSignals.store(0)

    var writer: Threading.Thread
    expect writer.init(ref writeBucketsToPipe, ref state)
    expect writer.start()
    Swag.require(waitForBlockedPipeThread(writer.id, "pipe_write"))
    var pending: s32
    Swag.require(Linux.ioctl(descriptors[0], Linux.FIONREAD, ref pending) == 0)
    Swag.require(pending == pipeSize)
    Swag.require(Linux.tgkill(Linux.getpid(), cast(s32, writer.id), Linux.SIGUSR1) == 0)

    // Keep the pipe full until the writer has returned from the interrupted call.
    let deadline = Time.monotonicMilliseconds() + 3000
    while g_pipeSignals.load() == 0 and Time.monotonicMilliseconds() < deadline
    {
        Threading.Thread.sleep(1_ms)
    }

    Swag.require(g_pipeSignals.load() == 1)
    var received = 0_u64
    var matches  = true
    var chunk: [4096] u8
    for
    {
        let count = Linux.read(descriptors[0], chunk.buffer, chunk.count)
        Swag.require(count >= 0)
        if not count
        {
            break
        }

        let size = cast(u64, count)
        let end  = received + size
        matches  = matches and end <= bytes.count and Slice.equals(chunk[until size], bytes[received until end])
        received = end
    }

    writer.wait()
    Swag.require(state.complete and matches and received == bytes.count)
}

struct InterruptedPipeRead
{
    stream:   File.FileStream
    started:  Swag.AtomicFlag
    complete: bool
    bytes:    [4]u8
}

func readInterruptedPipe(thread: *const Threading.Thread)
{
    let state = cast(*InterruptedPipeRead, unwrap thread.userParam)
    state.started.raise()
    state.complete = expect state.stream.readExact(state.bytes)
    state.stream.close()
}

// EINTR on a blocked read is retried before a later fragment reaches the reader.
#[Swag.TestTag("integration.filesystem")]
#test
{
    var descriptors: [2]s32
    Swag.require(Linux.pipe2(descriptors.buffer, Linux.O_CLOEXEC) == 0)
    var state: InterruptedPipeRead
    state.stream.open("interrupted read pipe", File.nativeFileHandle(descriptors[0]), true, false, false)
    defer state.stream.close()
    defer discard Linux.close(descriptors[1])

    var previous, action: Linux.sigaction_t
    action.handler = cast(*void, ref interruptPipeIo)
    Swag.require(Linux.sigemptyset(ref action.mask) == 0)
    Swag.require(Linux.sigaction(Linux.SIGUSR1, ref action, ref previous) == 0)
    defer Swag.require(Linux.sigaction(Linux.SIGUSR1, ref previous, null) == 0)
    g_pipeSignals.store(0)

    var reader: Threading.Thread
    expect reader.init(ref readInterruptedPipe, ref state)
    expect reader.start()
    let deadline = Time.monotonicMilliseconds() + 3000
    while not state.started.isRaised() and Time.monotonicMilliseconds() < deadline
    {
        Threading.Thread.sleep(1_ms)
    }

    Swag.require(state.started.isRaised())
    Swag.require(waitForBlockedPipeThread(reader.id, "pipe_read"))
    Swag.require(Linux.tgkill(Linux.getpid(), cast(s32, reader.id), Linux.SIGUSR1) == 0)
    Swag.require(Linux.write(descriptors[1], "abcd".buffer, 4) == 4)
    reader.wait()
    Swag.require(g_pipeSignals.load() == 1 and state.complete and cast(string, state.bytes) == "abcd")
}
