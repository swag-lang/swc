#global #[Swag.StrictSafety]
#global public

using Core

// Repeating timer that sends [[Gui.TimerEvent]] values to one target window.
#[Swag.Opaque]
struct Timer
{
    periodMilliseconds: u64      // Timer period in milliseconds.
    #[Swag.View]
    late target:        *Wnd     // Window receiving timer events.
    stopwatch:          Time.Stopwatch     // Elapsed time since the previous event.
    isPendingRemoval:   bool     // Whether the timer was removed: it sends no event, and is released once the current event is over.
}

impl Timer
{
    // Restarts the period from the current instant.
    mtd restart()
    {
        .stopwatch.reset()
    }
}
