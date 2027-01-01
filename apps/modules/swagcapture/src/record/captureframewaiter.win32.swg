#global if #os == Swag.TargetOs.Windows
#global #[Swag.StrictSafety]

using Core, Win32

// Waits for the next video slot without a busy yield loop on Windows.
#[Swag.NoCopy]
struct CaptureFrameWaiter
{
    #[Swag.Owns]
    timer: HANDLE
}

impl CaptureFrameWaiter
{
    mtd open()
    {
        #[Swag.Trusted("Win32 creates a timer handle for this owner; both pointer inputs are null")]
        {
            .timer = CreateWaitableTimerExW(null, null, CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, SYNCHRONIZE | TIMER_MODIFY_STATE)
        }

        if not .timer
        {
            #[Swag.Trusted("Win32 creates a timer handle for this owner; both pointer inputs are null")]
            {
                .timer = CreateWaitableTimerW(null, FALSE, null)
            }
        }
    }

    mtd waitUntil(tick: u64)
    {
        let now = Time.monotonicMicroseconds()
        if tick <= now
        {
            return
        }

        if .timer
        {
            let dueTime: LARGE_INTEGER = -cast(s64, (tick - now) * 10)
            var armed:   bool
            #[Swag.Trusted("Win32 reads the due time during the call and receives no callback address")]
            {
                armed = SetWaitableTimer(.timer, ref dueTime, 0, null, null, FALSE)
            }

            if armed
            {
                let result = catch WaitForSingleObject(.timer, 100)
                {
                    return
                }

                if result == WAIT_OBJECT_0
                {
                    return
                }
            }
        }

        // The native timer may be unavailable. Avoid a full sleep quantum near the slot.
        if tick > now + 20_000
        {
            Threading.Thread.sleep(1_ms)
        }
        else
        {
            Threading.Thread.yield()
        }
    }

    mtd opDrop()
    {
        if .timer
        {
            #[Swag.Trusted("The handle belongs to this owner, and CloseHandle releases it")]
            {
                CloseHandle(.timer)
            }
        }
    }
}
