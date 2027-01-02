#global if #os == Swag.TargetOs.Linux

namespace __LinuxRT
{
    #[Swag.CallingConvention(.C)]
    alias ThreadEntry  = func(maybe *void)->u32
    #[Swag.CallingConvention(.C)]
    alias PthreadEntry = func(maybe *void)->maybe *void

    struct ScheduleParameter { priority: s32 }
    struct ThreadAttributes { opaque: [7] u64 }

    #[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
    {
        func pthread_create(thread: *u64, attributes: maybe *const void, entry: PthreadEntry, parameter: maybe *void)->s32
        func pthread_attr_init(attributes: *ThreadAttributes)->s32
        func pthread_attr_destroy(attributes: *ThreadAttributes)->s32
        func pthread_attr_getstacksize(attributes: *const ThreadAttributes, size: *u64)->s32
        func pthread_attr_setstacksize(attributes: *ThreadAttributes, size: u64)->s32
        func pthread_join(thread: u64, result: maybe *maybe *void)->s32
        func pthread_self()->u64
        func pthread_setname_np(thread: u64, name: [*] const u8)->s32
        func pthread_getschedparam(thread: u64, policy: *s32, parameter: *ScheduleParameter)->s32
        func pthread_setschedparam(thread: u64, policy: s32, parameter: *const ScheduleParameter)->s32
        func sched_getaffinity(process: s32, size: u64, mask: *void)->s32
        func getenv(name: [*] const u8)->maybe [*] const u8
        func write(descriptor: s32, buffer: *const void, count: u64)->s64
        func read(descriptor: s32, buffer: *void, count: u64)->s64
        func dlopen(path: [*] const u8, flags: s32)->maybe *void
        func backtrace(buffer: *maybe *void, count: s32)->s32
        #[Swag.NoReturn]
        func exit(status: s32)
        #[Swag.NoReturn]
        func _exit(status: s32)
    }
}

private struct LinuxThreadStart
{
    entry:     __LinuxRT.ThreadEntry
    parameter: maybe *void
}

#[Swag.CallingConvention(.C)]
private func __linuxThreadStart(parameter: maybe *void)->maybe *void
{
    let start    = cast(*LinuxThreadStart, unwrap parameter)
    let entry    = start.entry
    let argument = start.parameter
    __bootstrapFree(cast([*] void, start))
    discard entry(argument)
    return null
}

// The least stack of a thread that the runtime starts, as much as the first thread of a program has by default.
private const LeastThreadStack = 8_u64 * 1024 * 1024

// The system gives a thread the limit of the process, which can be small, and only 2 MB when there is no limit.
func __hostThreadCreate(entry: __LinuxRT.ThreadEntry, param: maybe *void)->maybe *void
{
    let memory = __bootstrapAlloc(#sizeof(LinuxThreadStart))
    if not memory
    {
        return null
    }

    let start = cast(*LinuxThreadStart, memory)
    start.entry     = entry
    start.parameter = param
    var attributes: __LinuxRT.ThreadAttributes
    var size:       u64
    if __LinuxRT.pthread_attr_init(ref attributes) != 0
    {
        __bootstrapFree(cast([*] void, start))
        return null
    }

    if __LinuxRT.pthread_attr_getstacksize(ref attributes, ref size) == 0 and size < LeastThreadStack
    {
        discard __LinuxRT.pthread_attr_setstacksize(ref attributes, LeastThreadStack)
    }

    var thread: u64
    let error = __LinuxRT.pthread_create(ref thread, ref attributes, ref __linuxThreadStart, start)
    discard __LinuxRT.pthread_attr_destroy(ref attributes)
    if error != 0
    {
        __bootstrapFree(cast([*] void, start))
        return null
    }

    return cast(*void, thread)
}

// Linux has no call that abandons the file operation of another thread.
func __hostThreadCancelIo(_: maybe *void)->bool => false

func __hostThreadJoin(handle: maybe *void)
{
    if handle
    {
        discard __LinuxRT.pthread_join(cast(u64, handle), null)
    }
}

func __hostSetThreadName(handle: maybe *void, name: string)->bool
{
    var text: [16] u8
    if not name.count or name.count >= #sizeof(text)
    {
        return false
    }

    for byte, index in cast([..] const u8, name)
    {
        if byte == 0
        {
            return false
        }

        text[index] = byte
    }

    let thread = handle ? cast(u64, handle) : __LinuxRT.pthread_self()
    return __LinuxRT.pthread_setname_np(thread, ref text[0]) == 0
}

// BATCH is reversible without privilege; nice increments cannot safely implement restoration.
func __hostThreadEnterBackground()->s32
{
    var policy:    s32
    var parameter: __LinuxRT.ScheduleParameter
    let thread = __LinuxRT.pthread_self()
    if __LinuxRT.pthread_getschedparam(thread, ref policy, ref parameter) != 0 or (policy != 0 and policy != 3)
    {
        return -1
    }

    if __LinuxRT.pthread_setschedparam(thread, 3, ref parameter) != 0
    {
        return -1
    }

    return policy
}

func __hostThreadLeaveBackground(previous: s32)
{
    if previous < 0
    {
        return
    }

    let parameter = __LinuxRT.ScheduleParameter{}
    discard __LinuxRT.pthread_setschedparam(__LinuxRT.pthread_self(), previous, ref parameter)
}

func __hostProcessorCount()->u32
{
    var mask: [1024] u8
    if __LinuxRT.sched_getaffinity(0, #sizeof(mask), ref mask[0]) != 0
    {
        return 1
    }

    var count = 0_u32
    for byte in mask
    {
        var remaining = byte
        while remaining
        {
            count     += 1
            remaining &= remaining - 1
        }
    }

    return count == 0 ? 1 : count
}

func __hostRuntimeThreadLimit()->u32
{
    let text  = __LinuxRT.getenv("SWAG_RUNTIME_THREADS".buffer)
    let value = text ? Swag.makeString(text, cast(const cstring, text).count) : ""
    let (limit, valid) = Swag.parseRuntimeThreadLimit(value)
    if valid
    {
        return limit
    }

    Swag.panic("SWAG_RUNTIME_THREADS accepts 1 to 10 decimal digits with a value from 0 through 4294967295", #curlocation)
}

func __printString(message: maybe string)
{
    if not message
    {
        return
    }

    var offset = 0_u64
    while offset < message.count
    {
        let written = __LinuxRT.write(1, ref message.buffer[offset], message.count - offset)
        if written > 0
        {
            offset += cast(u64, written)
        }
        else if written == 0 or deref __LinuxRT.__errno_location() != __LinuxRT.Interrupted
        {
            return
        }
    }
}

func __loaddll(name: string) => __LinuxRT.dlopen(name.buffer, 2)

#[Swag.NoReturn]
func __exit() { __LinuxRT.exit(0) }
#[Swag.NoReturn]
func __exitError() { __LinuxRT.exit(-666) }
#[Swag.NoReturn]
func __hostTestAbort() { __LinuxRT._exit(-666) }

func __captureStack(skip: u32, wh: [..] maybe *void)->u32
{
    var frames: [128] maybe *void
    let captured = __LinuxRT.backtrace(ref frames[0], cast(s32, frames.count))
    if captured <= 0 or cast(u64, skip) + 1_u64 >= cast(u64, captured)
    {
        return 0
    }

    let count = Swag.min(wh.count, cast(u64, captured) - cast(u64, skip) - 1)
    Swag.memcpy(wh.buffer, ref frames[skip + 1], count * #sizeof(maybe *void))
    return cast(u32, count)
}

#[Swag.Safety(.ValueBorrow, false)]
func __raiseException666(message: maybe string, loc: Swag.SourceCodeLocation, kind: Swag.ExceptionKind)
{
    let context = Swag.getContext()
    if kind == .Assert and context.panicCatch
    {
        Swag.panic(message, loc)
    }

    // A check records failure without unwinding the native test's active frame.
    if kind == .Check and not Swag.jit() and Swag.__testCheckFailed(message, loc)
    {
        return
    }

    let hostedPanic = context.compilerRaise and (kind == .Panic or kind == .Safety)
    if not Swag.jit() and not hostedPanic
    {
        Swag.panic(message ? message : __defaultPanicText(kind), loc)
    }

    context.exceptionLoc       = loc
    context.exceptionParams[0] = cast(*const void, ref context.exceptionLoc)
    context.exceptionParams[1] = cast(maybe *const void, message.buffer)
    context.exceptionParams[2] = cast(*const void, message.count)
    context.exceptionParams[3] = cast(*const void, cast(u64, kind))

    // Resumable checks keep every borrow alive for the following statements.
    if kind != .Check
    {
        Swag.__valueBorrowReset()
    }

    if context.compilerRaise
    {
        context.compilerRaise(context)
        return
    }

    __printString(message)
    __exitError()
}

// Unix startup supplies argv before module initialization. Keep a process-lifetime
// table of views; the kernel-provided argument bytes remain owned by the process.
#[Swag.Safety(.ValueBorrow, false)]
func __setUnixArguments(count: u32, values: [*] const ([*] const u8))->bool
{
    if count == 0
    {
        return true
    }

    let memory = __bootstrapAlloc(cast(u64, count) * #sizeof(string))
    if not memory
    {
        return false
    }

    let arguments = cast([*] string, memory)
    for index in count
    {
        let value = values[index]
        arguments[index] = cast(string, Swag.makeSlice(value, cast(const cstring, value).count))
    }

    Swag.processInfo().arguments = Swag.makeSlice(arguments, cast(u64, count))
    return true
}

// The Unix entry installs its argv with __setUnixArguments before entering runtime
// setup. Unlike Windows, there is no process command-line string to fetch here.
func __hostSetupProcessArguments()->bool => true

// Called by the Unix main entry before runtime and module initialization.
func __setupUnixArguments(count: u32, values: [*] const ([*] const u8))
{
    if not __setUnixArguments(count, values)
    {
        __printString("cannot allocate process argument storage\n")
        __exitError()
    }
}
