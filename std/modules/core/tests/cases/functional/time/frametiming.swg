#global #[Swag.StrictSafety]
#global private

using Swag

#test
{
    var timing = Time.FrameTiming{minimumDeltaSeconds: 10, maximumDeltaSeconds: 20}

    timing.update()
    timing.update()

    Swag.require(timing.frameCount == 2)
    Swag.require(timing.deltaSeconds == timing.minimumDeltaSeconds)
}

#test
{
    var timing = Time.FrameTiming{minimumDeltaSeconds: 0.00001, maximumDeltaSeconds: 0.001}

    timing.update()
    Threading.Thread.sleep(10_ms)
    timing.update()

    Swag.require(timing.frameCount == 2)
    Swag.require(timing.deltaSeconds == timing.maximumDeltaSeconds)
}

#test
{
    var timing       = Time.FrameTiming{}
    let initialDelta = timing.deltaSeconds
    timing.pause()
    timing.update()
    Swag.require(timing.isPaused and timing.frameCount == 0 and timing.deltaSeconds == initialDelta)

    timing.resume()
    Swag.require(not timing.isPaused)
    timing.resume()
    timing.update()
    Swag.require(timing.frameCount == 1)
    Swag.require(timing.deltaSeconds >= timing.minimumDeltaSeconds)
    Swag.require(timing.deltaSeconds <= timing.maximumDeltaSeconds)
}

#test
{
    var timing = Time.FrameTiming{minimumDeltaSeconds: 0.02, maximumDeltaSeconds: 0.02}
    Swag.require(not timing.isPaused)
    let initialDelta = timing.deltaSeconds

    timing.update()
    Swag.require(timing.frameCount == 1)
    Swag.require(timing.deltaSeconds == initialDelta)

    timing.update()
    Swag.require(timing.frameCount == 2)
    Swag.require(timing.deltaSeconds == 0.02)

    timing.pause()
    Swag.require(timing.isPaused)
    let pausedDelta = timing.deltaSeconds
    timing.update()
    Swag.require(timing.frameCount == 2)
    Swag.require(timing.deltaSeconds == pausedDelta)

    timing.resume()
    Swag.require(not timing.isPaused)
    timing.update()
    Swag.require(timing.frameCount == 3)
    Swag.require(timing.deltaSeconds == 0.02)
}
