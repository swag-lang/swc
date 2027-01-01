#global public
#global namespace Env
#global #[Swag.StrictSafety, Swag.NeverLocks]

// The steps of an update of the running program.
//
// A user interface drives them and whoever knows where releases come from supplies them, so
// neither depends on the other: `Net.selfUpdate` builds one that replaces the installation.
struct UpdateSteps
{
    public
    {
        available: bool     // False where this build cannot update itself.
        check:     maybe func||()->String fail            // Required, on a worker: the newer version, or an empty text.
        prepare:   maybe func||(*UpdateProgress) fail     // Required, on a worker: downloads and readies the release.
        install:   maybe func||() fail                    // Required: installs what was prepared.
        cancel:    maybe func||()                         // Stops a running `prepare`, from another thread.
        openPage:  maybe func||()                         // Shows the release, offered after a failure.
    }
}

// How far a preparation is. The worker reports, and the interface reads.
struct UpdateProgress
{
    internal
    {
        received: u64
        total:    u64
    }
}

impl UpdateProgress
{
    // Tells how many bytes of `total` have arrived; zero `total` means unknown. Safe from the worker.
    mtd report(received, total: u64)
    {
        discard Atomic.exchange(ref .total, total)
        discard Atomic.exchange(ref .received, received)
    }

    // The part done, from 0 to 100.
    mtd percent()->u32
    {
        let total   = Atomic.add(ref .total, 0)
        let current = Atomic.add(ref .received, 0)
        if not total
        {
            return 0
        }

        let received = Math.min(current, total)
        let whole    = total / 100
        let fraction = total % 100
        var low      = 0_u32
        var high     = 100_u32

        // Compare exact percentage thresholds without multiplying the byte count by 100.
        while low < high
        {
            let percent  = low + (high - low + 1) / 2
            let required = whole * percent + (fraction * percent + 99) / 100
            if received >= required
            {
                low = percent
            }
            else
            {
                high = percent - 1
            }
        }

        return low
    }
}
