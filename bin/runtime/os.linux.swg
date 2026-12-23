#global if #os == Swag.TargetOs.Linux

#foreignlib("c")
#foreignlib("m")

// GNU/Linux x86-64 runtime bootstrap. These declarations cannot depend on std/core.
namespace __LinuxRT
{
    #[Swag.CallingConvention(.C)]
    alias ThreadCleanup = func(maybe *void)

    struct Timespec
    {
        seconds:     s64
        nanoseconds: s64
    }

    const ClockMonotonic   = 1_s32
    const FutexWait        = 0_s32
    const FutexWake        = 1_s32
    const FutexWaitPrivate = 128_s32
    const FutexWakePrivate = 129_s32
    const FutexSyscall     = 202_s64
    const Interrupted      = 4_s32
    const WouldBlock       = 11_s32
    const TimedOut         = 110_s32

    #[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
    {
        func pthread_key_create(key: *u32, cleanup: maybe ThreadCleanup)->s32
        func pthread_key_delete(key: u32)->s32
        func pthread_getspecific(key: u32)->maybe *void
        func pthread_setspecific(key: u32, value: maybe *const void)->s32
        func gettid()->s32
        func clock_gettime(clock: s32, value: *Timespec)->s32
        func nanosleep(duration: *const Timespec, remaining: maybe *Timespec)->s32
        func sched_yield()->s32
        func __errno_location()->*s32

        func syscall(number: s64, args: ...)->s64
    }

    #[Swag.Inline]
    func futex(address: *u32, operation: s32, value: u32, timeout: maybe *const Timespec = null)->s64
        => syscall(FutexSyscall, address, operation, value, timeout, cast(maybe *u32, null), 0_u32)
}

// Linux x86-64 has 4 KiB base pages; huge pages are not part of the bootstrap allocator.
const AllocatorHostCommitGranularity = 4096_u64

func __hostTlsAlloc()->u64
{
    var key: u32
    return __LinuxRT.pthread_key_create(ref key, null) == 0 ? cast(u64, key) : Swag.U64.Max
}

func __hostTlsFree(id: u64)
{
    discard __LinuxRT.pthread_key_delete(cast(u32, id))
}

#[Swag.Inline]
func __hostTlsGet(id: u64)->maybe *void => __LinuxRT.pthread_getspecific(cast(u32, id))
func __hostTlsSet(id: u64, value: maybe *void)->bool => __LinuxRT.pthread_setspecific(cast(u32, id), value) == 0

// Returns the distance from the thread pointer to the value of slot `id`, or 1 when the slot has
// no fixed place there. glibc keeps the values of its first 32 keys inside the thread descriptor,
// which `fs` addresses on x86-64, and every thread shares that layout: generated code then reads
// the slot with one load instead of calling 'pthread_getspecific'. The distance is found by
// writing two probes through the documented calls and keeping the descriptor word that follows
// both, so a C library laid out otherwise only keeps the call. glibc leaves a stale value in that
// word when a key is deleted, which is safe here because the context key is never deleted.
func __hostTlsThreadOffset(id: u64)->u64
{
    const InlineKeys  = 32_u64
    const WindowWords = 0x600_u64 / 8
    if id >= InlineKeys
    {
        return 1
    }

    let key        = cast(u32, id)
    let descriptor = cast([*] const u64, __LinuxRT.pthread_self())
    let saved      = __LinuxRT.pthread_getspecific(key)
    var probes: [2] u64

    discard __LinuxRT.pthread_setspecific(key, ref probes[0])
    var index = 1_u64
    while index < WindowWords and descriptor[index] != cast(u64, ref probes[0])
    {
        index += 1
    }

    discard __LinuxRT.pthread_setspecific(key, ref probes[1])
    let follows = index < WindowWords and descriptor[index] == cast(u64, ref probes[1])
    discard __LinuxRT.pthread_setspecific(key, saved)
    if not follows or descriptor[index] != cast(u64, saved)
    {
        return 1
    }

    return index * 8
}

// Destructor-bearing keys use zero for failure and key + 1 for a live slot.
func __hostThreadStorageAlloc(cleanup: maybe __LinuxRT.ThreadCleanup)->u64
{
    var key: u32
    return __LinuxRT.pthread_key_create(ref key, cleanup) == 0 ? cast(u64, key) + 1 : 0
}

func __hostThreadStorageFree(id: u64)
{
    if id
    {
        discard __LinuxRT.pthread_key_delete(cast(u32, (id - 1)))
    }
}

func __hostThreadStorageGet(id: u64)->maybe *void => id ? __LinuxRT.pthread_getspecific(cast(u32, (id - 1))) : null
func __hostThreadStorageSet(id: u64, value: maybe *void)->bool => id != 0 and __LinuxRT.pthread_setspecific(cast(u32, (id - 1)), value) == 0

// A thread descriptor address names the thread for as long as it runs. Unlike gettid, which is a
// system call on every call, it is one call that reads the thread pointer.
func __hostCurrentThreadId()->u64 => __LinuxRT.pthread_self()

func __hostMonotonicTicks()->u64
{
    var value: __LinuxRT.Timespec
    discard __LinuxRT.clock_gettime(__LinuxRT.ClockMonotonic, ref value)
    return cast(u64, value.seconds) * 1_000_000_000_u64 + cast(u64, value.nanoseconds)
}

func __hostMonotonicFrequency()->u64 => 1_000_000_000

func __hostThreadYield()
{
    discard __LinuxRT.sched_yield()
}

func __hostThreadSleep(milliseconds: u32)
{
    var duration = __LinuxRT.Timespec{seconds: cast(s64, milliseconds / 1000), nanoseconds: cast(s64, milliseconds % 1000) * 1_000_000}
    while __LinuxRT.nanosleep(ref duration, ref duration) != 0
    {
        if deref __LinuxRT.__errno_location() != __LinuxRT.Interrupted
        {
            return
        }
    }
}

// The common lock has one pointer-sized word, initialized to zero. Its low 32 bits hold a reader
// count or the writer bit, plus a bit that a thread sets before it sleeps, so that only the release
// of a lock somebody waits for calls the system. Futex waits need neither a heap object nor
// destruction, and a release never touches the word after the exchange that frees it: the next
// owner may already have destroyed the lock.
private const LinuxWriter     = 0x8000_0000_u32
private const LinuxWaiting    = 0x4000_0000_u32
private const LinuxReaders    = LinuxWaiting - 1     // The bits of the reader count.
private const LinuxSpinRounds = 64

#[Swag.Safety(.ValueBorrow, false)]
private func __linuxWake(address: *u32, count: u32)
{
    discard __LinuxRT.futex(address, __LinuxRT.FutexWakePrivate, count)
}

// A lock in storage several mappings share, such as the process storage that each loaded runtime
// maps at its own address. A private futex is keyed by the address it is given: a wake through one
// mapping misses a thread asleep through another, which then sleeps with the lock free. The
// shared operations are keyed by the page itself.
#[Swag.Safety(.ValueBorrow, false)]
func __linuxLockProcessWide(lock: *maybe *void)
{
    let state = cast(*u32, lock)
    while not __hostTryLockExclusive(lock)
    {
        let observed = Swag.atomicLoad(state)
        if observed
        {
            discard __LinuxRT.futex(state, __LinuxRT.FutexWait, observed)
        }
    }
}

#[Swag.Safety(.ValueBorrow, false)]
func __linuxUnlockProcessWide(lock: *maybe *void)
{
    let state = cast(*u32, lock)
    Swag.atomicStore(state, 0)
    discard __LinuxRT.futex(state, __LinuxRT.FutexWake, 0x7FFF_FFFF)
}

#[Swag.Safety(.ValueBorrow, false)]
func __hostTryLockExclusive(lock: *maybe *void)->bool => Swag.atomicCompareExchange(cast(*u32, lock), 0, LinuxWriter) == 0

// Returns once the lock word may have left the 'observed' state, in which another thread holds it.
#[Swag.Safety(.ValueBorrow, false)]
private func __linuxWaitForLock(state: *u32, observed: u32)
{
    // Most critical sections end sooner than a thread goes to sleep.
    for LinuxSpinRounds
    {
        if Swag.atomicLoad(state) != observed
        {
            return
        }
    }

    let waiting = observed | LinuxWaiting
    if observed == waiting or Swag.atomicCompareExchange(state, observed, waiting) == observed
    {
        discard __LinuxRT.futex(state, __LinuxRT.FutexWaitPrivate, waiting)
    }
}

#[Swag.Safety(.ValueBorrow, false)]
func __hostLockExclusive(lock: *maybe *void)
{
    let state = cast(*u32, lock)
    while not __hostTryLockExclusive(lock)
    {
        let observed = Swag.atomicLoad(state)
        if observed
        {
            __linuxWaitForLock(state, observed)
        }
    }
}

#[Swag.Safety(.ValueBorrow, false)]
func __hostUnlockExclusive(lock: *maybe *void)
{
    let state = cast(*u32, lock)
    if Swag.atomicExchange(state, 0) & LinuxWaiting
    {
        __linuxWake(state, 0x7FFF_FFFF)
    }
}

// Whether a lock in this state refuses one more reader.
#[Swag.Inline]
private func __linuxRefusesReader(state: u32)->bool => (state & LinuxWriter) != 0 or (state & LinuxReaders) == LinuxReaders

#[Swag.Safety(.ValueBorrow, false)]
func __hostTryLockShared(lock: *maybe *void)->bool
{
    let state    = cast(*u32, lock)
    var observed = Swag.atomicLoad(state)
    for
    {
        if __linuxRefusesReader(observed)
        {
            return false
        }

        let previous = Swag.atomicCompareExchange(state, observed, observed + 1_u32)
        if previous == observed
        {
            return true
        }

        observed = previous
    }
}

#[Swag.Safety(.ValueBorrow, false)]
func __hostLockShared(lock: *maybe *void)
{
    let state = cast(*u32, lock)
    while not __hostTryLockShared(lock)
    {
        let observed = Swag.atomicLoad(state)
        if __linuxRefusesReader(observed)
        {
            __linuxWaitForLock(state, observed)
        }
    }
}

#[Swag.Safety(.ValueBorrow, false)]
func __hostUnlockShared(lock: *maybe *void)
{
    let state    = cast(*u32, lock)
    var observed = Swag.atomicLoad(state)
    for
    {
        // The last reader lets a writer in, and one that leaves a full count lets a reader in.
        let readers  = observed & LinuxReaders
        let wakes    = (observed & LinuxWaiting) != 0 and (readers == 1 or readers == LinuxReaders)
        let next     = wakes ? readers - 1 : observed - 1
        let previous = Swag.atomicCompareExchange(state, observed, next)
        if previous == observed
        {
            if wakes
            {
                __linuxWake(state, 0x7FFF_FFFF)
            }

            return
        }

        observed = previous
    }
}

func __hostConditionInit(condition: *maybe *void)
{
    deref condition = null
}

#[Swag.Safety(.ValueBorrow, false)]
func __hostConditionWake(condition: *maybe *void)
{
    let sequence = cast(*u32, condition)
    discard Swag.atomicAdd(sequence, 1)
    __linuxWake(sequence, 1)
}

#[Swag.Safety(.ValueBorrow, false)]
func __hostConditionWakeAll(condition: *maybe *void)
{
    let sequence = cast(*u32, condition)
    discard Swag.atomicAdd(sequence, 1)
    __linuxWake(sequence, 0x7FFF_FFFF)
}

// Snapshot while holding the mutex. FUTEX_WAIT checks that value atomically before sleeping,
// so a wake racing with the unlock cannot disappear between the two operations.
#[Swag.Safety(.ValueBorrow, false)]
func __hostConditionWait(condition: *maybe *void, lock: *maybe *void, milliseconds: u32)->bool
{
    let sequence = cast(*u32, condition)
    let observed = Swag.atomicLoad(sequence)
    let finite   = milliseconds != Swag.InfiniteWait
    let deadline = finite ? __hostMonotonicTicks() + cast(u64, milliseconds) * 1_000_000_u64 : 0_u64
    __hostUnlockExclusive(lock)
    defer __hostLockExclusive(lock)

    for
    {
        var duration: __LinuxRT.Timespec
        var timeout:  maybe *const __LinuxRT.Timespec
        if finite
        {
            let now = __hostMonotonicTicks()
            if now >= deadline
            {
                return false
            }

            let remaining = deadline - now
            duration.seconds     = cast(s64, remaining / 1_000_000_000)
            duration.nanoseconds = cast(s64, remaining % 1_000_000_000)
            timeout = ref duration
        }

        let result = __LinuxRT.futex(sequence, __LinuxRT.FutexWaitPrivate, observed, timeout)
        if result == 0
        {
            return true
        }

        let error = deref __LinuxRT.__errno_location()
        if error != __LinuxRT.Interrupted
        {
            return error == __LinuxRT.WouldBlock
        }
    }
}

#[Swag.NoDoc]
struct MutexRW
{
    v: maybe *void
}

#[Swag.NoDoc]
impl MutexRW
{
    mtd lock()   => __hostLockExclusive(ref .v)
    mtd unlock() => __hostUnlockExclusive(ref .v)
}

// HOSTED MATH

namespace __LinuxRT
{
    #[Swag.Foreign(module: "libm.so.6", link: "m", callconv: Swag.CallConv.C)]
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
    func sin(value: f32)->f32 => __LinuxRT.sinf(value)
    func sin(value: f64)->f64 => __LinuxRT.sin(value)
    func cos(value: f32)->f32 => __LinuxRT.cosf(value)
    func cos(value: f64)->f64 => __LinuxRT.cos(value)
    func tan(value: f32)->f32 => __LinuxRT.tanf(value)
    func tan(value: f64)->f64 => __LinuxRT.tan(value)

    func sinh(value: f32)->f32 => __LinuxRT.sinhf(value)
    func sinh(value: f64)->f64 => __LinuxRT.sinh(value)
    func cosh(value: f32)->f32 => __LinuxRT.coshf(value)
    func cosh(value: f64)->f64 => __LinuxRT.cosh(value)
    func tanh(value: f32)->f32 => __LinuxRT.tanhf(value)
    func tanh(value: f64)->f64 => __LinuxRT.tanh(value)

    func asin(value: f32)->f32 => __LinuxRT.asinf(value)
    func asin(value: f64)->f64 => __LinuxRT.asin(value)
    func acos(value: f32)->f32 => __LinuxRT.acosf(value)
    func acos(value: f64)->f64 => __LinuxRT.acos(value)
    func atan(value: f32)->f32 => __LinuxRT.atanf(value)
    func atan(value: f64)->f64 => __LinuxRT.atan(value)

    func log(value: f32)->f32   => __LinuxRT.logf(value)
    func log(value: f64)->f64   => __LinuxRT.log(value)
    func log2(value: f32)->f32  => __LinuxRT.log2f(value)
    func log2(value: f64)->f64  => __LinuxRT.log2(value)
    func log10(value: f32)->f32 => __LinuxRT.log10f(value)
    func log10(value: f64)->f64 => __LinuxRT.log10(value)

    func exp(value: f32)->f32  => __LinuxRT.expf(value)
    func exp(value: f64)->f64  => __LinuxRT.exp(value)
    func exp2(value: f32)->f32 => __LinuxRT.exp2f(value)
    func exp2(value: f64)->f64 => __LinuxRT.exp2(value)

    func pow(value1, value2: f32)->f32 => __LinuxRT.powf(value1, value2)
    func pow(value1, value2: f64)->f64 => __LinuxRT.pow(value1, value2)

    func atan2(value1, value2: f32)->f32 => __LinuxRT.atan2f(value1, value2)
    func atan2(value1, value2: f64)->f64 => __LinuxRT.atan2(value1, value2)
}
