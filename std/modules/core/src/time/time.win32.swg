#global if WINDOWS
#global namespace Time
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Win32

var g_PerfCounterFreq: u64

#init
{
    #[Swag.Trusted("The system writes one number of 64 bits")]
    {
        QueryPerformanceFrequency(cast(*LARGE_INTEGER, ref g_PerfCounterFreq))
    }
}

// Returns the current value of the monotonic high-resolution counter, in ticks of [[Core.Time.monotonicFrequency]].
public func monotonicTicks()->u64
{
    var counter: u64
    #[Swag.Trusted("The system writes one number of 64 bits")]
    {
        QueryPerformanceCounter(cast(*LARGE_INTEGER, ref counter))
    }

    return counter
}

// Returns the frequency of the monotonic counter, in ticks per second.
public func monotonicFrequency()->u64 => g_PerfCounterFreq
