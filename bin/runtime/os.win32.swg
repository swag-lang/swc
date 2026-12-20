#global if #os == Swag.TargetOs.Windows

#foreignlib("kernel32")
#foreignlib("shell32")
#foreignlib("user32")
#foreignlib("ucrt")

namespace __Win32RT
{
    alias HANDLE                 = maybe *void
    alias DWORD                  = u32
    alias SRWLOCK                = maybe *void
    alias USHORT                 = u16
    alias ULONG                  = u32
    alias ULONG64                = u64
    alias CHAR                   = u8
    alias WCHAR                  = u16
    alias BOOL                   = s32
    #[Swag.CallingConvention(.C)]
    alias PFLS_CALLBACK_FUNCTION = func(maybe *void)
    alias CONDITION_VARIABLE     = maybe *void
    #[Swag.CallingConvention(.C)]
    alias THREAD_START_ROUTINE   = func(maybe *void)->DWORD
    #[Swag.CallingConvention(.C)]
    alias RtlDecompressBufferFn  = func(USHORT, [*] u8, ULONG, [*] const u8, ULONG, *ULONG)->s32
    #[Swag.CallingConvention(.C)]
    alias SetThreadDescriptionFn = func(HANDLE, [*] const u16)->s32

    const STD_OUTPUT_HANDLE    = 0xFFFF_FFF5_u32
    const MB_CANCELTRYCONTINUE = 0x00000006
    const MB_ICONERROR         = 0x00000010
    const IDCANCEL             = 2
    const IDTRYAGAIN           = 10
    const IDCONTINUE           = 11
    const FALSE: BOOL          = 0
    const TRUE:  BOOL          = 1
    #assert(#sizeof(BOOL) == 4)
    const SRWLOCK_INIT            = cast(SRWLOCK, null)
    const CONDITION_VARIABLE_INIT = cast(CONDITION_VARIABLE, null)
    const INFINITE                = 0xFFFF_FFFF_u32
    const WAIT_TIMEOUT            = 0x0000_0102_u32
    const ALL_PROCESSOR_GROUPS    = 0x0000_FFFF_u16
    const PAGE_READWRITE_MAP      = 0x0000_0004_u32
    const FILE_MAP_ALL_ACCESS     = 0x000F_001F_u32
    const INVALID_HANDLE          = cast(HANDLE, -1)
    const ERROR_ALREADY_EXISTS    = 183_u32
    const MEM_COMMIT              = 0x0000_1000_u32
    const MEM_RESERVE             = 0x0000_2000_u32
    const MEM_DECOMMIT            = 0x0000_4000_u32
    const MEM_RELEASE             = 0x0000_8000_u32
    const MEM_FREE                = 0x0001_0000_u32
    const PAGE_READWRITE          = 0x0000_0004_u32
    const PAGE_NOACCESS           = 0x0000_0001_u32
    const PAGE_GUARD              = 0x0000_0100_u32

    struct MEMORY_BASIC_INFORMATION
    {
        BaseAddress:       maybe *void
        AllocationBase:    maybe *void
        AllocationProtect: DWORD
        PartitionId:       USHORT
        RegionSize:        ULONG64
        State:             DWORD
        Protect:           DWORD
        Type:              DWORD
    }

    struct MEMORYSTATUSEX
    {
        dwLength:                u32
        dwMemoryLoad:            u32
        ullTotalPhys:            u64
        ullAvailPhys:            u64
        ullTotalPageFile:        u64
        ullAvailPageFile:        u64
        ullTotalVirtual:         u64
        ullAvailVirtual:         u64
        ullAvailExtendedVirtual: u64
    }

    const PF_AVX2_INSTRUCTIONS_AVAILABLE = 40_u32
    const CP_UTF8 = 65001_u32

    #[Swag.Foreign("shell32", callconv: Swag.CallConv.C)]
    func CommandLineToArgvW(commandLine: [*] const u16, count: *s32)->maybe [*] ([*] u16)

    #[Swag.Foreign("kernel32", callconv: Swag.CallConv.C)]
    {
        func RtlCaptureContext(contextRecord: *void)
        #[Swag.NoReturn]
        func RtlRestoreContext(contextRecord: *void, exceptionRecord: maybe *void)
        func RtlCaptureStackBackTrace(framesToSkip: ULONG, framesToCapture: ULONG, backTrace: **void, backTraceHash: maybe *ULONG)->USHORT
        func GetModuleHandleA(lpModuleName: maybe *const u8)->maybe *void
        func GetModuleHandleExA(dwFlags: DWORD, lpModuleName: maybe *const u8, phModule: *maybe *void)->BOOL
        func GetProcAddress(hModule: HANDLE, lpProcName: [*] const u8)->maybe *const void
        func GetCommandLineA()->maybe [*] const u8
        func GetCommandLineW()->maybe [*] const u16
        func LocalFree(memory: maybe *void)->maybe *void
        func GetEnvironmentVariableA(lpName: [*] const u8, lpBuffer: [*] u8, nSize: DWORD)->DWORD
        func MultiByteToWideChar(codePage, flags: DWORD, source: [*] const u8, sourceSize: s32, target: maybe [*] u16, targetSize: s32)->s32
        func WideCharToMultiByte(codePage, dwFlags: DWORD, lpWideCharStr: [*] const u16, cchWideChar: s32, lpMultiByteStr: maybe [*] u8, cbMultiByte: s32, lpDefaultChar: maybe *const u8, lpUsedDefaultChar: maybe *s32)->s32
        func GetStdHandle(nStdHandle: u32)->HANDLE
        func WriteFile(hFile: HANDLE, lpBuffer: maybe *const void, nNumberOfBytesToWrite: u32, lpNumberOfBytesWritten: maybe *u32, lpOverlapped: maybe *void)->u32
        func GetCurrentProcess()->HANDLE
        func GetCurrentThreadId()->DWORD
        func SetUnhandledExceptionFilter(lpTopLevelExceptionFilter: maybe *void)->maybe *void
        #[Swag.NoReturn]
        func ExitProcess(uExitCode: u32)
        func TerminateProcess(hProcess: HANDLE, uExitCode: u32)->BOOL
        func RaiseException(dwExceptionCode: u32, dwExceptionFlags: u32, nNumberOfArguments: u32, lpArguments: **const void)
        func DebugBreak()
        func LoadLibraryA(name: *const u8)->maybe *void
        func TlsAlloc()->u32
        func TlsFree(dwTlsIndex: u32)->BOOL
        func TlsSetValue(dwTlsIndex: u32, lpTlsValue: maybe *void)->BOOL
        func TlsGetValue(dwTlsIndex: u32)->maybe *void
        func FlsAlloc(lpCallback: maybe PFLS_CALLBACK_FUNCTION)->u32
        func FlsFree(dwFlsIndex: u32)->BOOL
        func FlsSetValue(dwFlsIndex: u32, lpFlsData: maybe *void)->BOOL
        func FlsGetValue(dwFlsIndex: u32)->maybe *void
        func AcquireSRWLockExclusive(SRWLock: *SRWLOCK)
        func ReleaseSRWLockExclusive(SRWLock: *SRWLOCK)
        func VirtualAlloc(lpAddress: maybe *void, dwSize: ULONG64, flAllocationType: DWORD, flProtect: DWORD)->maybe *void
        func VirtualFree(lpAddress: maybe *void, dwSize: ULONG64, dwFreeType: DWORD)->BOOL
        func VirtualQuery(lpAddress: maybe *const void, lpBuffer: *MEMORY_BASIC_INFORMATION, dwLength: ULONG64)->ULONG64
        func IsProcessorFeaturePresent(processorFeature: DWORD)->BOOL
        func CreateThread(lpThreadAttributes: maybe *void, dwStackSize: ULONG64, lpStartAddress: THREAD_START_ROUTINE, lpParameter: maybe *void, dwCreationFlags: DWORD, lpThreadId: maybe *DWORD)->maybe HANDLE
        func WaitForSingleObject(hHandle: HANDLE, dwMilliseconds: DWORD)->DWORD
        func CloseHandle(hObject: HANDLE)->BOOL
        func SwitchToThread()->BOOL
        func GetCurrentThread()->HANDLE
        func GetThreadPriority(hThread: HANDLE)->s32
        func SetThreadPriority(hThread: HANDLE, nPriority: s32)->BOOL
        func Sleep(dwMilliseconds: DWORD)
        func GetActiveProcessorCount(groupNumber: USHORT)->DWORD
        func GetSystemTimes(idle, kernel, user: *u64)->s32
        func GetProcessTimes(process: HANDLE, creation, exit, kernel, user: *u64)->s32
        func GlobalMemoryStatusEx(status: *MEMORYSTATUSEX)->s32
        func QueryPerformanceCounter(counter: *s64)->s32
        func QueryPerformanceFrequency(frequency: *s64)->s32
        func GetCurrentProcessId()->DWORD
        func GetLastError()->DWORD
        func TryAcquireSRWLockExclusive(SRWLock: *SRWLOCK)->u8
        func AcquireSRWLockShared(SRWLock: *SRWLOCK)
        func ReleaseSRWLockShared(SRWLock: *SRWLOCK)
        func TryAcquireSRWLockShared(SRWLock: *SRWLOCK)->u8
        func InitializeConditionVariable(conditionVariable: *CONDITION_VARIABLE)
        func SleepConditionVariableSRW(conditionVariable: *CONDITION_VARIABLE, SRWLock: *SRWLOCK, dwMilliseconds: DWORD, flags: ULONG)->BOOL
        func WakeConditionVariable(conditionVariable: *CONDITION_VARIABLE)
        func WakeAllConditionVariable(conditionVariable: *CONDITION_VARIABLE)
        func CreateFileMappingW(hFile: HANDLE, lpAttributes: maybe *void, flProtect: DWORD, dwMaximumSizeHigh: DWORD, dwMaximumSizeLow: DWORD, lpName: maybe [*] const WCHAR)->maybe HANDLE
        func MapViewOfFile(hFileMappingObject: HANDLE, dwDesiredAccess: DWORD, dwFileOffsetHigh: DWORD, dwFileOffsetLow: DWORD, dwNumberOfBytesToMap: ULONG64)->maybe *void
    }

    #[Swag.Foreign("user32", callconv: Swag.CallConv.C)]
    {
        func MessageBoxA(hWnd: maybe *const void, lpText: *const void, lpCaption: *const void, uType: u32)->s32
    }
}

// Windows implementation of the host primitives used by common allocator and TLS policy.
const AllocatorHostCommitGranularity = 4096_u64

// Returns 'Swag.U64.Max' when the process has no thread-local slot left.
func __hostTlsAlloc()->u64
{
    let slot = __Win32RT.TlsAlloc()
    return slot == 0xFFFF_FFFF ? Swag.U64.Max : cast(u64, slot)
}

func __hostTlsFree(id: u64)
{
    discard __Win32RT.TlsFree(cast(u32, id))
}

#[Swag.Inline]
func __hostTlsGet(id: u64)->maybe *void => __Win32RT.TlsGetValue(cast(u32, id))
func __hostTlsSet(id: u64, value: maybe *void)->bool => __Win32RT.TlsSetValue(cast(u32, id), value) != 0

// Generated code reads a Windows slot from the thread environment block by its number, so no
// distance is learned: 1 says so.
func __hostTlsThreadOffset(id: u64)->u64 => 1

func __hostThreadStorageAlloc(cleanup: maybe __Win32RT.PFLS_CALLBACK_FUNCTION)->u64
{
    let slot = __Win32RT.FlsAlloc(cleanup)
    return slot == 0xFFFF_FFFF ? 0 : cast(u64, slot) + 1
}

func __hostThreadStorageFree(id: u64)
{
    if id
    {
        discard __Win32RT.FlsFree(cast(u32, (id - 1)))
    }
}

func __hostThreadStorageGet(id: u64)->maybe *void => id ? __Win32RT.FlsGetValue(cast(u32, (id - 1))) : null

func __hostThreadStorageSet(id: u64, value: maybe *void)->bool => id != 0 and __Win32RT.FlsSetValue(cast(u32, (id - 1)), value) != 0

func __hostCurrentThreadId()->u64 => __Win32RT.GetCurrentThreadId()

// EXECUTION RESOURCES

// Starts one host thread running `entry` with `param`, or returns null when the host refuses.
func __hostThreadCreate(entry: __Win32RT.THREAD_START_ROUTINE, param: maybe *void)->maybe *void => __Win32RT.CreateThread(null, 0, entry, param, 0, null)

func __hostSetThreadName(handle: maybe *void, name: string)->bool
{
    if not name.count or name.count >= Swag.S32.Max
    {
        return false
    }

    for byte in cast([..] const u8, name) where byte == 0
    {
        return false
    }

    // Older Windows builds only expose this entry point through KernelBase.
    let kernel = __Win32RT.GetModuleHandleA(("kernelbase.dll").buffer)
    if not kernel
    {
        return false
    }

    let address = __Win32RT.GetProcAddress(kernel, ("SetThreadDescription").buffer)
    if not address
    {
        return false
    }

    let memory = __bootstrapAlloc((name.count + 1) * #sizeof(u16))
    if not memory
    {
        return false
    }
    defer __bootstrapFree(memory)

    let text  = cast([*] u16, memory)
    let count = cast(s32, name.count)
    const InvalidUtf8IsError = 8_u32
    let length = __Win32RT.MultiByteToWideChar(__Win32RT.CP_UTF8, InvalidUtf8IsError, name.buffer, count, text, count)
    if not length
    {
        return false
    }

    text[length] = 0
    let setName = cast(__Win32RT.SetThreadDescriptionFn, address)
    return setName(handle orelse __Win32RT.GetCurrentThread(), text) >= 0
}

// Waits for a host thread to finish and releases the handle this runtime owns for it.
func __hostThreadJoin(handle: maybe *void)
{
    if not handle
    {
        return
    }

    discard __Win32RT.WaitForSingleObject(handle, __Win32RT.INFINITE)
    discard __Win32RT.CloseHandle(handle)
}

// Lowers the calling thread below normal priority, and returns the priority to restore.
func __hostThreadEnterBackground()->s32
{
    let thread   = __Win32RT.GetCurrentThread()
    let previous = __Win32RT.GetThreadPriority(thread)
    discard __Win32RT.SetThreadPriority(thread, -1)
    return previous
}

// Restores the priority [[__hostThreadEnterBackground]] returned.
func __hostThreadLeaveBackground(previous: s32)
{
    discard __Win32RT.SetThreadPriority(__Win32RT.GetCurrentThread(), previous)
}

// Yields the remainder of the calling thread's time slice.
func __hostThreadYield()
{
    discard __Win32RT.SwitchToThread()
}

// Suspends the calling thread for at least `milliseconds`.
func __hostThreadSleep(milliseconds: u32)
{
    __Win32RT.Sleep(milliseconds)
}

// Returns how many logical processors the process can run on.
func __hostProcessorCount()->u32
{
    let count = __Win32RT.GetActiveProcessorCount(__Win32RT.ALL_PROCESSOR_GROUPS)
    return count == 0 ? 1 : count
}

// Called once under the shared scheduler lock, before any pool thread starts.
func __hostRuntimeThreadLimit()->u32
{
    var buffer: [11] u8
    let length = __Win32RT.GetEnvironmentVariableA("SWAG_RUNTIME_THREADS".buffer, ref buffer[0], cast(u32, buffer.count))
    if length < buffer.count
    {
        let value = cast(string, Swag.makeSlice(ref buffer[0], cast(u64, length)))
        let (limit, valid) = Swag.parseRuntimeThreadLimit(value)
        if valid
        {
            return limit
        }
    }

    Swag.panic("SWAG_RUNTIME_THREADS accepts 1 to 10 decimal digits with a value from 0 through 4294967295", #curlocation)
}

// GetSystemTimes includes idle time in kernel time. Above one processor group it cannot
// be compared to process-wide CPU time, so retain memory admission without that CPU signal.
func __hostWorkPressure()->Swag.WorkPressure
{
    var result: Swag.WorkPressure
    var idle, kernel, user, creation, exit, processKernel, processUser: u64
    if __hostProcessorCount() <= 64
    {
        let systemRead  = __Win32RT.GetSystemTimes(ref idle, ref kernel, ref user)
        let processRead = __Win32RT.GetProcessTimes(__Win32RT.GetCurrentProcess(),
                                                    ref creation,
                                                    ref exit,
                                                    ref processKernel,
                                                    ref processUser)
        result.cpuValid     = systemRead != 0 and processRead != 0
        result.totalTicks   = kernel + user
        result.idleTicks    = idle
        result.processTicks = processKernel + processUser
    }

    var memory: __Win32RT.MEMORYSTATUSEX
    memory.dwLength             = cast(u32, #sizeof(__Win32RT.MEMORYSTATUSEX))
    result.memoryValid          = __Win32RT.GlobalMemoryStatusEx(ref memory) != 0
    result.physicalBytes        = memory.ullTotalPhys
    result.availableBytes       = memory.ullAvailPhys
    result.commitBytes          = memory.ullTotalPageFile
    result.availableCommitBytes = memory.ullAvailPageFile
    return result
}

// Reads the monotonic host counter without wall-clock adjustments.
func __hostMonotonicTicks()->u64
{
    var counter: s64
    discard __Win32RT.QueryPerformanceCounter(ref counter)
    return cast(u64, counter)
}

// Returns the number of monotonic host ticks per second.
func __hostMonotonicFrequency()->u64
{
    var frequency: s64
    discard __Win32RT.QueryPerformanceFrequency(ref frequency)
    return cast(u64, frequency)
}

// LOCKS AND CONDITIONS

func __hostLockExclusive(lock: *__Win32RT.SRWLOCK)          => __Win32RT.AcquireSRWLockExclusive(lock)
func __hostUnlockExclusive(lock: *__Win32RT.SRWLOCK)        => __Win32RT.ReleaseSRWLockExclusive(lock)
func __hostTryLockExclusive(lock: *__Win32RT.SRWLOCK)->bool => __Win32RT.TryAcquireSRWLockExclusive(lock) != 0
func __hostLockShared(lock: *__Win32RT.SRWLOCK)             => __Win32RT.AcquireSRWLockShared(lock)
func __hostUnlockShared(lock: *__Win32RT.SRWLOCK)           => __Win32RT.ReleaseSRWLockShared(lock)
func __hostTryLockShared(lock: *__Win32RT.SRWLOCK)->bool    => __Win32RT.TryAcquireSRWLockShared(lock) != 0

func __hostConditionInit(condition: *__Win32RT.CONDITION_VARIABLE)    => __Win32RT.InitializeConditionVariable(condition)
func __hostConditionWake(condition: *__Win32RT.CONDITION_VARIABLE)    => __Win32RT.WakeConditionVariable(condition)
func __hostConditionWakeAll(condition: *__Win32RT.CONDITION_VARIABLE) => __Win32RT.WakeAllConditionVariable(condition)

// Atomically releases `lock`, waits for a wake, and reacquires it. Returns false on timeout.
func __hostConditionWait(condition: *__Win32RT.CONDITION_VARIABLE, lock: *__Win32RT.SRWLOCK, milliseconds: u32)->bool => __Win32RT.SleepConditionVariableSRW(condition, lock, milliseconds, 0) != __Win32RT.FALSE

// PROCESS-WIDE ANCHOR

// Opens zero-initialized, process-wide storage shared by independently loaded artifacts.
// The mapped view remains valid for the lifetime of the process.
#[Swag.Safety(.ValueBorrow, false)]
func __hostProcessStorage(key: u32, size: u32)->maybe *void
{
    // "Local\Swag.Rt.<pid>.<key>", built without any allocation or string formatting.
    const Prefix = "Local\\Swag.Rt."
    var name: [64] __Win32RT.WCHAR
    var length = 0_u64

    for c in Prefix
    {
        name[length] = cast(__Win32RT.WCHAR, c)
        length       += 1
    }

    __hostAppendHex(ref name, ref length, __Win32RT.GetCurrentProcessId())
    name[length] = cast(__Win32RT.WCHAR, 46)     // '.'
    length       += 1
    __hostAppendHex(ref name, ref length, key)
    name[length] = 0

    let mapping = __Win32RT.CreateFileMappingW(__Win32RT.INVALID_HANDLE, null, __Win32RT.PAGE_READWRITE_MAP, 0, size, ref name[0])
    if not mapping
    {
        return null
    }

    // Keep the handle as well as the view for the process lifetime. Closing the last
    // handle removes the name even while a view remains, so another artifact would
    // create an independent registry instead of joining this one.
    let view = __Win32RT.MapViewOfFile(mapping, __Win32RT.FILE_MAP_ALL_ACCESS, 0, 0, size)
    if not view
    {
        discard __Win32RT.CloseHandle(mapping)
    }

    return view
}

// Publishes `candidate` as the one process-wide value for `key`, and returns the value that
// actually won. Every artifact of one process carries its own copy of the runtime, so a
// scheduler stored in an ordinary global would exist once per executable and per shared
// library. The anchor is a named, process-scoped section: the first artifact to ask installs
// its candidate, and every later artifact -- including one loaded dynamically, and one running
// on a thread the operating system created -- reads back the same pointer.
//
// A host that refuses the section leaves the caller with its own candidate, which stays correct
// for a single-artifact program.
#[Swag.Safety(.ValueBorrow, false)]
func __hostProcessSingleton(key: u32, candidate: *void)->*void
{
    let view = __hostProcessStorage(key, 8)
    if not view
    {
        return candidate
    }

    let slot     = cast(*u64, view)
    let previous = Swag.atomicCompareExchange(slot, 0, cast(u64, candidate))
    return previous == 0 ? candidate : cast(*void, previous)
}

#[Swag.Safety(.ValueBorrow, false)]
private func __hostAppendHex(name: *[64] __Win32RT.WCHAR, length: *u64, value: u32)
{
    const Digits = "0123456789abcdef"
    var shift = 28_s32
    var seen  = false

    while shift >= 0
    {
        let digit = (value >> cast(u32, shift)) & 0xF
        if digit != 0 or seen or shift == 0
        {
            seen         = true
            (deref name)[deref length] = cast(__Win32RT.WCHAR, Digits[digit])
            deref length += 1
        }

        shift -= 4
    }
}

func __hostPageReserve(size: u64)->maybe [*] u8 => cast(maybe [*] u8, __Win32RT.VirtualAlloc(null, size, __Win32RT.MEM_RESERVE, __Win32RT.PAGE_READWRITE))

func __hostPageCommit(address: maybe *void, size: u64)->bool => __Win32RT.VirtualAlloc(address, size, __Win32RT.MEM_COMMIT, __Win32RT.PAGE_READWRITE) != null

func __hostPageDecommit(address: maybe *void, size: u64)
{
    #static if #safety(Swag.SafetyWhat.ValueBorrow)
    {
        if address
        {
            let location = #curlocation
            Swag.__valueBorrowWrite(address, size, ref location)
        }
    }

    discard __Win32RT.VirtualFree(address, size, __Win32RT.MEM_DECOMMIT)
}

func __hostPageRelease(address: maybe *void, size: u64)
{
    #static if #safety(Swag.SafetyWhat.ValueBorrow)
    {
        if address
        {
            let location = #curlocation
            Swag.__valueBorrowWrite(address, size, ref location)
        }
    }

    discard size
    discard __Win32RT.VirtualFree(address, 0, __Win32RT.MEM_RELEASE)
}

func allocatorHostPageRelease(address: maybe *void, reservedSize, committedSize: u64)
{
    #static if #safety(Swag.SafetyWhat.ValueBorrow)
    {
        if address
        {
            let location = #curlocation
            Swag.__valueBorrowWrite(address, committedSize, ref location)
        }
    }

    discard reservedSize
    discard __Win32RT.VirtualFree(address, 0, __Win32RT.MEM_RELEASE)
}

// Returns the base of the reservation holding 'address', committed there or not, when that base is
// itself a committed, readable page; zero otherwise, so that the caller never touches a page that
// would fault.
func __hostPageAllocationBase(address: u64)->u64
{
    using __Win32RT
    var info: MEMORY_BASIC_INFORMATION
    if VirtualQuery(cast(*const void, address), ref info, #sizeof(info)) == 0 or info.State == MEM_FREE
    {
        return 0
    }

    let base = info.AllocationBase
    if VirtualQuery(base, ref info, #sizeof(info)) == 0 or info.State != MEM_COMMIT
    {
        return 0
    }

    if info.Protect & (PAGE_NOACCESS | PAGE_GUARD)
    {
        return 0
    }

    return cast(u64, base)
}

// MUTEX

#[Swag.NoDoc]
struct MutexRW
{
    v: __Win32RT.SRWLOCK = __Win32RT.SRWLOCK_INIT
}

#[Swag.NoDoc]
impl MutexRW
{
    mtd lock()
    {
        __Win32RT.AcquireSRWLockExclusive(ref .v)
    }

    mtd unlock()
    {
        __Win32RT.ReleaseSRWLockExclusive(ref .v)
    }
}

// LIBC

namespace __Win32RT
{
    #[Swag.Foreign(module: "ucrtbase", link: "ucrt", callconv: Swag.CallConv.C)]
    {
        func sinf(val: f32)->f32
        func cosf(val: f32)->f32
        func tanf(val: f32)->f32
        func sinhf(val: f32)->f32
        func coshf(val: f32)->f32
        func tanhf(val: f32)->f32
        func asinf(val: f32)->f32
        func acosf(val: f32)->f32
        func atanf(val: f32)->f32
        func logf(val: f32)->f32
        func log2f(val: f32)->f32
        func log10f(val: f32)->f32
        func expf(val: f32)->f32
        func exp2f(val: f32)->f32

        func sin(val: f64)->f64
        func cos(val: f64)->f64
        func tan(val: f64)->f64
        func sinh(val: f64)->f64
        func cosh(val: f64)->f64
        func tanh(val: f64)->f64
        func asin(val: f64)->f64
        func acos(val: f64)->f64
        func atan(val: f64)->f64
        func log(val: f64)->f64
        func log2(val: f64)->f64
        func log10(val: f64)->f64
        func exp(val: f64)->f64
        func exp2(val: f64)->f64

        func powf(val1, val2: f32)->f32
        func atan2f(val1, val2: f32)->f32
        func pow(val1, val2: f64)->f64
        func atan2(val1, val2: f64)->f64
    }
}

// INTRINSIC WRAPPERS

{
    func sin(value: f32)->f32 => __Win32RT.sinf(value)
    func sin(value: f64)->f64 => __Win32RT.sin(value)
    func cos(value: f32)->f32 => __Win32RT.cosf(value)
    func cos(value: f64)->f64 => __Win32RT.cos(value)
    func tan(value: f32)->f32 => __Win32RT.tanf(value)
    func tan(value: f64)->f64 => __Win32RT.tan(value)

    func sinh(value: f32)->f32 => __Win32RT.sinhf(value)
    func sinh(value: f64)->f64 => __Win32RT.sinh(value)
    func cosh(value: f32)->f32 => __Win32RT.coshf(value)
    func cosh(value: f64)->f64 => __Win32RT.cosh(value)
    func tanh(value: f32)->f32 => __Win32RT.tanhf(value)
    func tanh(value: f64)->f64 => __Win32RT.tanh(value)

    func asin(value: f32)->f32 => __Win32RT.asinf(value)
    func asin(value: f64)->f64 => __Win32RT.asin(value)
    func acos(value: f32)->f32 => __Win32RT.acosf(value)
    func acos(value: f64)->f64 => __Win32RT.acos(value)
    func atan(value: f32)->f32 => __Win32RT.atanf(value)
    func atan(value: f64)->f64 => __Win32RT.atan(value)

    func log(value: f32)->f32   => __Win32RT.logf(value)
    func log(value: f64)->f64   => __Win32RT.log(value)
    func log2(value: f32)->f32  => __Win32RT.log2f(value)
    func log2(value: f64)->f64  => __Win32RT.log2(value)
    func log10(value: f32)->f32 => __Win32RT.log10f(value)
    func log10(value: f64)->f64 => __Win32RT.log10(value)

    func exp(value: f32)->f32  => __Win32RT.expf(value)
    func exp(value: f64)->f64  => __Win32RT.exp(value)
    func exp2(value: f32)->f32 => __Win32RT.exp2f(value)
    func exp2(value: f64)->f64 => __Win32RT.exp2(value)

    func pow(value1, value2: f32)->f32 => __Win32RT.powf(value1, value2)
    func pow(value1, value2: f64)->f64 => __Win32RT.pow(value1, value2)

    func atan2(value1, value2: f32)->f32 => __Win32RT.atan2f(value1, value2)
    func atan2(value1, value2: f64)->f64 => __Win32RT.atan2(value1, value2)
}

// Decode Windows quoting before converting each argument to process-lifetime UTF-8 storage.
// Splitting the raw command line loses escaped quotes and backslashes inside quoted arguments.
#[Swag.Safety(.ValueBorrow, false)]
func __hostSetupProcessArguments()->bool
{
    using __Win32RT
    Swag.processInfo().args = __osCommandLine()

    let wide = GetCommandLineW()
    if not wide
    {
        return false
    }

    var count: s32
    let values = CommandLineToArgvW(wide, ref count)
    if not values
    {
        return false
    }

    defer discard LocalFree(values)

    var size = cast(u64, count) * #sizeof(string)
    for index in count
    {
        let bytes = WideCharToMultiByte(CP_UTF8, 0, values[index], -1, null, 0, null, null)
        if bytes <= 0
        {
            return false
        }

        size += cast(u64, bytes)
    }

    let memory = VirtualAlloc(null, size, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE)
    if not memory
    {
        return false
    }

    let arguments = cast([*] string, memory)
    var buffer    = cast([*] u8, memory) + cast(u64, count) * #sizeof(string)
    var remaining = size - cast(u64, count) * #sizeof(string)
    for index in count
    {
        let bytes = WideCharToMultiByte(CP_UTF8, 0, values[index], -1, buffer, cast(s32, remaining), null, null)
        if bytes <= 0
        {
            discard VirtualFree(memory, 0, MEM_RELEASE)
            return false
        }

        arguments[index] = Swag.makeString(buffer, cast(u64, bytes - 1))
        buffer           += bytes
        remaining        -= cast(u64, bytes)
    }

    Swag.processInfo().arguments = Swag.makeSlice(arguments, cast(u64, count))
    return true
}

func __osCommandLine()->maybe string
{
    // The system states the command line in both eight-bit and wide forms, and only the wide one
    // carries what the user actually typed: the eight-bit one is folded into the machine's legacy
    // code page, where every character outside it becomes a question mark. A path is then a path
    // that does not exist, which is how a program launched on a file whose name holds an accent
    // opened nothing at all. The conversion below is the only place this run does it, and the
    // buffer it writes into is never released, matching the lifetime the system's own has.
    using __Win32RT
    let wide = GetCommandLineW()
    if wide
    {
        let bytes = WideCharToMultiByte(CP_UTF8, 0, wide, -1, null, 0, null, null)
        if bytes > 1
        {
            let buffer = cast(maybe [*] u8, VirtualAlloc(null, cast(u64, bytes), MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE))
            if buffer and WideCharToMultiByte(CP_UTF8, 0, wide, -1, buffer, bytes, null, null) == bytes
            {
                return Swag.makeString(buffer, cast(u64, (bytes - 1)))
            }
        }
    }

    let cmdLine = GetCommandLineA()
    if not cmdLine
    {
        return null
    }

    return Swag.makeString(cmdLine, cast(const cstring, cmdLine).count)
}

// Windows answers this only once the operating system has enabled YMM state, which is exactly
// what the VEX-encoded forms the backend emits depend on. A CPUID bit alone would not prove it.
func __hostHasAvx2()->bool => __Win32RT.IsProcessorFeaturePresent(__Win32RT.PF_AVX2_INSTRUCTIONS_AVAILABLE) != __Win32RT.FALSE

func __printString(message: maybe string)
{
    if not message or not message.count
    {
        return
    }

    using __Win32RT
    let handle = GetStdHandle(STD_OUTPUT_HANDLE)
    var offset = 0_u64
    while offset < message.count
    {
        let remaining = message.count - offset
        let length    = remaining > Swag.U32.Max ? Swag.U32.Max : cast(u32, remaining)
        var written: u32
        if not WriteFile(handle, message.buffer + offset, length, ref written, null) or not written
        {
            break
        }

        offset += written
    }
}

#[Swag.Safety(.ValueBorrow, false)]
func __raiseException666(message: maybe string, loc: Swag.SourceCodeLocation, kind: Swag.ExceptionKind)
{
    // JIT assertions normally raise an exception for the compiler to report. An active panic
    // catcher owns the assertion, so route it through the same hook as a native assertion.
    let cxt = Swag.getContext()
    if kind == .Assert and cxt.panicCatch
    {
        Swag.panic(message, loc)
    }

    // A failed check belongs to the running test, which goes on. The compiler running a JIT
    // test records it the same way when the exception below returns.
    if kind == .Check and not Swag.jit() and __testCheckFailed(message, loc)
    {
        return
    }

    // In a native binary there is no compiler above us to catch the exception:
    // route the failure through the panic path (which the native #test runner
    // hooks), instead of dying silently on an unhandled SEH exception.
    let hostedPanic = cxt.compilerRaise and (kind == .Panic or kind == .Safety)
    if not Swag.jit() and not hostedPanic
    {
        var msg = message
        if not msg
        {
            switch kind
            {
            case .Assert: msg = "assertion does not hold"
            case .Safety: msg = "runtime safety contract does not hold"
            case .Check:  msg = "check does not hold"
            default:      msg = "runtime error"
            }
        }

        Swag.panic(msg, loc)
    }

    cxt.exceptionLoc       = loc
    cxt.exceptionParams[0] = cast(*const void, ref cxt.exceptionLoc)
    cxt.exceptionParams[1] = cast(maybe *const void, message.buffer)
    cxt.exceptionParams[2] = cast(*const void, cast(u64, message.count))
    cxt.exceptionParams[3] = cast(*const void, cast(u64, kind))

    // A check resumes where it failed, with every borrow still live.
    if kind != .Check
    {
        Swag.__valueBorrowReset()
    }

    __Win32RT.RaiseException(666, 0, 4, ref cxt.exceptionParams[0])
}

func __loaddll(name: string) => __Win32RT.LoadLibraryA(name.buffer)

#[Swag.NoReturn]
func __exit()
{
    __Win32RT.ExitProcess(0)
}

#[Swag.NoReturn]
func __exitError()
{
    __Win32RT.ExitProcess(cast #bit (u32, -666))
}

// Windows context recovery for the common native #test runner. A failed test is abandoned without
// unwinding, matching the process-abort semantics a native panic had before tests could continue.
private var g_TestContextBuf: [1360] u8

private func __hostTestResumeContext()->*void
{
    // RtlCaptureContext/RtlRestoreContext require a 16-byte aligned CONTEXT.
    let addr = cast(u64, ref g_TestContextBuf[0])
    return cast(*void, ((addr + 15) & 0xFFFF_FFFF_FFFF_FFF0))
}

#[Swag.NoReturn]
func __hostTestResume()
{
    Swag.__valueBorrowReset()
    __Win32RT.RtlRestoreContext(__hostTestResumeContext(), null)
}

#[Swag.NoReturn]
func __hostTestAbort()
{
    // ExitProcess runs DLL detach hooks, which can wait for the very tasks whose owning frames
    // recovery would abandon. Stop all threads without callbacks or runtime shutdown instead.
    discard __Win32RT.TerminateProcess(__Win32RT.GetCurrentProcess(), cast #bit (u32, -666))
    for
    {
        __Win32RT.Sleep(__Win32RT.INFINITE)
    }
}

// A resume point for 'catchPanic', in storage the caller keeps alive.
//
// RtlCaptureContext and RtlRestoreContext need a 16-byte aligned CONTEXT, so the
// storage leaves room to align one.
const HostResumeStorageSize = 1360 + 15

private func __hostAlignResume(storage: *u8)->*void => cast(*void, (cast(u64, storage) + 15) & 0xFFFF_FFFF_FFFF_FFF0)

// Calls `fn` with a resume point captured in this frame, which stays alive while `fn` runs.
// [[__hostResume]] on the same storage comes back here as if `fn` had returned, with
// `resumed` set by whoever resumed.
#[Swag.Optimize(false)]
func __hostCatchCall(storage: *u8, resumed: *bool, fn: func||())
{
    __Win32RT.RtlCaptureContext(__hostAlignResume(storage))
    if deref resumed
    {
        return
    }

    fn()
}

#[Swag.NoReturn]
func __hostResume(storage: *u8)
{
    __Win32RT.RtlRestoreContext(__hostAlignResume(storage), null)
}

// Keeps the captured frame alive while a test runs. A panic or hardware fault restores this
// context, then returns through this function to the common runner.
#[Swag.Optimize(false)]
func __hostTestCall(fn: *void)
{
    __Win32RT.RtlCaptureContext(__hostTestResumeContext())
    if g_TestFailed
    {
        return
    }

    let call = cast(func(), fn)
    call()
}

private struct __HostExceptionRecord
{
    code:           u32
    flags:          u32
    nested:         maybe *void
    address:        maybe *void
    parameterCount: u32
    padding:        u32
    information:    [15] u64
}

private struct __HostExceptionPointers
{
    record:  *__HostExceptionRecord
    context: *void
}

#[Swag.CallingConvention(.C)]
private func __hostTestUnhandledFilter(exceptionPointers: *void)->s32
{
    if not g_TestRunning or __hostCurrentThreadId() != g_TestThreadId
    {
        return 0
    }     // EXCEPTION_CONTINUE_SEARCH

    let pointers = cast(*const __HostExceptionPointers, exceptionPointers)
    let record   = pointers.record
    var accessKind, accessAddress: u64
    if record.parameterCount >= 2
    {
        accessKind    = record.information[0]
        accessAddress = record.information[1]
    }

    __testHardwareException(record.code, cast(u64, record.address), accessKind, accessAddress)
    return 0
}

func __hostTestInstallHardwareFilter()->maybe *void => __Win32RT.SetUnhandledExceptionFilter(cast(maybe *void, ref __hostTestUnhandledFilter))

func __hostTestRestoreHardwareFilter(previous: maybe *void)
{
    discard __Win32RT.SetUnhandledExceptionFilter(previous)
}

func __captureStack(skip: u32, wh: [..] maybe *void)->u32
{
    using __Win32RT
    return RtlCaptureStackBackTrace(skip + 1, cast(ULONG, wh.count), cast(**void, wh.buffer), null)
}

// Returns the image that owns an address without changing its loader reference count.
func __hostImageBaseForAddress(address: *void)->maybe *void
{
    var result: maybe *void
    if __Win32RT.GetModuleHandleExA(6, cast(*const u8, address), ref result) == 0
    {
        return null
    }

    return result
}

private func __peU16(p: [*] u8, off: u64)->u16 => deref cast(*const u16, (ref p[off]))
private func __peU32(p: [*] u8, off: u64)->u32 => deref cast(*const u32, (ref p[off]))

func __hostAllocateDebugImage()->maybe *SwagDebugImage
{
    return cast(maybe *SwagDebugImage, __Win32RT.VirtualAlloc(null, #sizeof(SwagDebugImage), __Win32RT.MEM_COMMIT | __Win32RT.MEM_RESERVE, __Win32RT.PAGE_READWRITE))
}

// Locates the linker-owned `.swagdbg` payload in one Windows PE image.
func __hostDebugSection(base: *void, size: *u64)->maybe [*] u8
{
    deref size = 0
    let image = cast([*] u8, base)
    if image[0] != 'M'_u8 or image[1] != 'Z'_u8
    {
        return null
    }

    let ntOff = cast(u64, __peU32(image, 0x3C))
    if ntOff < 64 or __peU32(image, ntOff) != 0x0000_4550
    {
        return null
    }

    let count   = __peU16(image, ntOff + 6)
    let optSize = __peU16(image, ntOff + 20)
    if optSize < 64
    {
        return null
    }

    let optionalHeader = ntOff + 24
    let imageSize      = cast(u64, __peU32(image, optionalHeader + 56))
    let headerSize     = cast(u64, __peU32(image, optionalHeader + 60))
    let sectionTable   = optionalHeader + cast(u64, optSize)
    if imageSize < 64 or
       headerSize > imageSize or
       sectionTable > headerSize or
       cast(u64, count) > (headerSize - sectionTable) / 40
    {
        return null
    }

    var sectionOffset = sectionTable

    let wanted = ".swagdbg"
    for index in count
    {
        var matches = true
        for byte in 8 where image[sectionOffset + cast(u64, byte)] != cast(u8, wanted[byte])
        {
            matches = false
            break
        }

        if matches
        {
            let rva         = __peU32(image, sectionOffset + 12)
            let sectionSize = cast(u64, (__peU32(image, sectionOffset + 8) ? __peU32(image, sectionOffset + 8) : __peU32(image, sectionOffset + 16)))
            if cast(u64, rva) > imageSize or sectionSize > imageSize - cast(u64, rva)
            {
                return null
            }

            deref size = sectionSize
            return cast([*] u8, ref image[cast(u64, rva)])
        }

        sectionOffset += 40
    }

    return null
}

// Own a stable copy of the table so symbol names can outlive the mapped PE image.
func __hostDecodeDebugSection(section: [*] u8, sectionSize: u64, decodedSizeOut: *u64)->maybe [*] u8
{
    func decodeLznt1(source: [*] const u8, sourceSize: u32, target: [*] u8, targetSize: u32)->bool
    {
        let ntdll = __Win32RT.GetModuleHandleA(("ntdll.dll").buffer)
        if not ntdll
        {
            return false
        }

        let address = __Win32RT.GetProcAddress(ntdll, ("RtlDecompressBuffer").buffer)
        if not address
        {
            return false
        }

        let decompress = cast(__Win32RT.RtlDecompressBufferFn, address)
        var finalSize: u32
        let status     = decompress(2, target, targetSize, source, sourceSize, ref finalSize)
        return status >= 0 and finalSize == targetSize
    }

    func allocate(size: u64)->maybe [*] u8
    {
        let flags = __Win32RT.MEM_COMMIT | __Win32RT.MEM_RESERVE
        return cast(maybe [*] u8, __Win32RT.VirtualAlloc(null, size, flags, __Win32RT.PAGE_READWRITE))
    }

    deref decodedSizeOut = 0
    if sectionSize < 16 or __peU32(section, 0) != 0x4244_5753
    {
        return null
    }

    let version = __peU32(section, 4)
    if version == 1
    {
        let decoded = allocate(sectionSize)
        if not decoded
        {
            return null
        }

        Swag.memcpy(decoded, section, sectionSize)
        deref decodedSizeOut = sectionSize
        return decoded
    }

    if version == 4 and not __peU32(section, 12)
    {
        return null
    }

    let packed = Swag.readCompressedDebugTable(section, sectionSize)
    if not packed.decodedSize
    {
        return null
    }

    let decoded = allocate(packed.decodedSize)
    if not decoded
    {
        return null
    }

    let ok = packed.format == 2 ? decodeLznt1(ref section[packed.payloadOffset],
                                              cast(u32, packed.payloadSize),
                                              decoded,
                                              cast(u32, packed.decodedSize))
             : packed.decode(section, decoded)
    if not ok
    {
        discard __Win32RT.VirtualFree(decoded, 0, __Win32RT.MEM_RELEASE)
        return null
    }

    deref decodedSizeOut = packed.decodedSize
    return decoded
}

func __hostReleaseDecodedDebugSection(section: maybe [*] u8)
{
    if section
    {
        discard __Win32RT.VirtualFree(section, 0, __Win32RT.MEM_RELEASE)
    }
}
