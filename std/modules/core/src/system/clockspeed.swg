#global public
#global namespace Hardware
#global #[Swag.StrictSafety]

// How fast a processor runs, as [[Hardware.ProcessorClock.sample]] and [[Hardware.graphicsClock]] measure it.
//
// Heat, a power limit or a power plan lower the clock. An idle processor lowers it too, so a low
// `ratio` tells of a slowed machine only under load.
struct ClockSpeed
{
    public
    {
        ratio: f32     // Clock over the reference one, which is 1: above it in a boost, and zero when the system does not tell.
        load:  f32     // Share of the time that the processors were busy, from 0 to 1. Zero for a graphics processor.
    }
}

// Measures the clock of the processors between two samples.
//
// The first sample of a monitor can take a tenth of a second, as the system then loads its
// counters: take the samples on a background thread.
//
// ```swag
// var clock: Hardware.ProcessorClock
// discard clock.sample()
// Threading.Thread.sleep(1_s)
// let speed = clock.sample()
// if speed.ratio > 0 and speed.ratio < 0.6 and speed.load > 0.5
// {
//     Console.println("the processor is slowed down")
// }
// ```
#[Swag.NoCopy, Swag.Opaque]
struct ProcessorClock
{
    native: ProcessorClockState
}

impl ProcessorClock
{
    // Returns the mean clock of all the processors since the previous sample, over their rated one.
    //
    // The first sample only starts the measure. It returns zeros, as every sample does on a system that does not
    // expose the clock. Linux is such a system for now.
    mtd sample()->ClockSpeed => .native.sample()
}
