#global if #os == Swag.TargetOs.Linux
#global namespace Time

// Returns the current value of the monotonic high-resolution counter, in ticks of [[Core.Time.monotonicFrequency]].
public func monotonicTicks()->u64
{
    var value: Linux.timespec
    if Linux.clock_gettime(Linux.CLOCK_MONOTONIC, ref value) != 0
    {
        Swag.panic("cannot read the monotonic clock", #curlocation)
    }

    return cast(u64, value.tv_sec) * 1_000_000_000 + cast(u64, value.tv_nsec)
}

// Returns the frequency of the monotonic counter, in ticks per second.
public func monotonicFrequency()->u64 => 1_000_000_000

// Returns the monotonic time `milliseconds` from now, for the waits that take an absolute deadline.
internal func monotonicDeadline(milliseconds: u64)->Linux.timespec
{
    var deadline: #returntype
    if Linux.clock_gettime(Linux.CLOCK_MONOTONIC, ref deadline) != 0
    {
        Swag.panic("cannot read the monotonic clock", #curlocation)
    }

    deadline.tv_sec  += cast(s64, milliseconds / 1000)
    deadline.tv_nsec += cast(s64, milliseconds % 1000) * 1_000_000
    if deadline.tv_nsec >= 1_000_000_000
    {
        deadline.tv_nsec -= 1_000_000_000
        deadline.tv_sec  += 1
    }

    return deadline
}
