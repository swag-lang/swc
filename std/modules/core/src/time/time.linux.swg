#global if #os == Swag.TargetOs.Linux
#global namespace Time
#global #[Swag.StrictSafety, Swag.NeverLocks]

// Reads the monotonic clock.
#[Swag.Inline]
private func readMonotonicClock()->Linux.timespec
{
    var value: #returntype
    var error: s32
    #[Swag.Trusted("The system writes one time")]
    {
        error = Linux.clock_gettime(Linux.CLOCK_MONOTONIC, ref value)
    }

    if error != 0
    {
        Swag.panic("cannot read the monotonic clock", #curlocation)
    }

    return value
}

// Returns the current value of the monotonic high-resolution counter, in ticks of [[Core.Time.monotonicFrequency]].
public func monotonicTicks()->u64
{
    let value = readMonotonicClock()
    return cast(u64, value.tv_sec) * 1_000_000_000 + cast(u64, value.tv_nsec)
}

// Returns the frequency of the monotonic counter, in ticks per second.
public func monotonicFrequency()->u64 => 1_000_000_000

// Returns the monotonic time `milliseconds` from now, for the waits that take an absolute deadline.
internal func monotonicDeadline(milliseconds: u64)->Linux.timespec
{
    var deadline = readMonotonicClock()
    deadline.tv_sec  += cast(s64, milliseconds / 1000)
    deadline.tv_nsec += cast(s64, milliseconds % 1000) * 1_000_000
    if deadline.tv_nsec >= 1_000_000_000
    {
        deadline.tv_nsec -= 1_000_000_000
        deadline.tv_sec  += 1
    }

    return deadline
}
