#global #[Swag.StrictSafety]

// The first sample only starts the measure, and the next ones stay within what a processor can do.
#test
{
    var clock: Hardware.ProcessorClock
    Swag.require(clock.sample().ratio == 0)
    Threading.Thread.sleep(50_ms)
    let speed = clock.sample()
    Swag.require(speed.ratio >= 0 and speed.ratio < 10 and speed.load >= 0 and speed.load <= 1)
}

// An adapter that does not exist has no clock.
#test
{
    Swag.require(Hardware.graphicsClock(0).ratio == 0)
    Swag.require(Hardware.graphicsClock(0x7FFF_FFFF_FFFF_FFFF).ratio == 0)
}
