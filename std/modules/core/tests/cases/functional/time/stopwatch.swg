#global #[Swag.StrictSafety]
#global private

using Swag

// Returns once the monotonic clock has advanced by 2 ms. 'Thread.sleep' can return earlier than that clock says.
func passTime()
{
    let start = Time.monotonicTicks()
    let ticks = Time.monotonicFrequency() / 500
    Threading.waitUntil("2 ms pass on the monotonic clock", func|start, ticks|()->bool => Time.monotonicTicks() - start >= ticks)
}

#test
{
    var stopwatch: Time.Stopwatch
    Swag.require(not stopwatch.isRunning())
    Swag.require(stopwatch.elapsedTicks() == 0)

    stopwatch.start()
    Swag.require(stopwatch.isRunning())
    passTime()
    Swag.require(stopwatch.elapsedTicks() > 0)
    Swag.require(stopwatch.elapsedMicroseconds() > 0)
    Swag.require(stopwatch.elapsedMilliseconds() > 0)

    stopwatch.stop()
    Swag.require(not stopwatch.isRunning())
    let stoppedTicks = stopwatch.elapsedTicks()
    Threading.Thread.sleep(1_ms)
    Swag.require(stopwatch.elapsedTicks() == stoppedTicks)

    stopwatch.restart()
    Swag.require(stopwatch.isRunning())
    stopwatch.reset()
    Swag.require(not stopwatch.isRunning())
    Swag.require(stopwatch.elapsedTicks() == 0)
}

#test
{
    var stopwatch: Time.Stopwatch

    stopwatch.start()
    passTime()
    let firstElapsed = stopwatch.elapsedTicks()
    Swag.require(firstElapsed > 0)

    stopwatch.start()
    Swag.require(stopwatch.elapsedTicks() >= firstElapsed)
    passTime()
    stopwatch.stop()
    let stoppedElapsed = stopwatch.elapsedTicks()
    Swag.require(stoppedElapsed >= firstElapsed)

    Threading.Thread.sleep(1_ms)
    stopwatch.stop()
    Swag.require(stopwatch.elapsedTicks() == stoppedElapsed)
}
