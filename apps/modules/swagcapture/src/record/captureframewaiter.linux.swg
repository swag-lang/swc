#global if #os == Swag.TargetOs.Linux
#global #[Swag.StrictSafety]

using Core, Linux

struct CaptureFrameWaiter {}

impl CaptureFrameWaiter
{
    mtd open() {}

    mtd waitUntil(tick: u64)
    {
        let deadline = timespec{cast(s64, tick / 1_000_000),
                                cast(s64, (tick % 1_000_000) * 1_000)}
        #[Swag.Trusted("libc reads this live timespec during the call and does not keep its address")]
        {
            discard clock_nanosleep(CLOCK_MONOTONIC, TIMER_ABSTIME, ref deadline, null)
        }
    }
}
