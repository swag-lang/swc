#global internal

using Core

// Measures the clocks of the processors while a view draws, on a thread of its own: the system can
// take a tenth of a second to open its counters.
#[Swag.NoCopy]
struct ClockWatch
{
    executor:  Swag.Executor
    sampling:  Swag.Work
    clock:     Hardware.ProcessorClock
    measured:  struct {cpu, gpu: Hardware.ClockSpeed}     // Written by `sampling`, read once it has finished.
    cpu:       Hardware.ClockSpeed
    gpu:       Hardware.ClockSpeed
    nextAt:    u64     // Monotonic milliseconds of the next sample.
}

impl ClockWatch
{
    // Long enough to average the bursts of a load, short enough to tell why a picture just slowed down.
    const PeriodMs = 2000_u64

    mtd opDrop()
    {
        .sampling.wait()
        .executor.close()
    }

    // Takes the last measure, and starts the next one when it is due.
    mtd update(adapter, now: u64)
    {
        if now < .nextAt or .sampling.isPending()
        {
            return
        }

        if not .executor.isStarted()
        {
            .executor.start("Prism Clock Watch", .Background)
        }

        .cpu    = .measured.cpu
        .gpu    = .measured.gpu
        .nextAt = now + PeriodMs
        let watch = me
        .sampling.submit(func|watch, adapter|()
        {
            watch.measured.cpu = watch.clock.sample()
            watch.measured.gpu = Hardware.graphicsClock(adapter)
        },
                         executor: ref .executor)
    }
}
