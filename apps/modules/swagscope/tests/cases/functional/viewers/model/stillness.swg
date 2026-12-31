#global #[Swag.StrictSafety]
#global private

using Core, Viewers.Model

// Shows a frame every 10 ms until the view rests, and returns when it does.
func rest(still: *Stillness, from, camera, resources: u64)->u64
{
    var now = from
    while still.advance(now, camera, resources)
    {
        Swag.require(now < from + 5000, "the view never rests")
        still.frames += 1
        now += 10
    }

    return now
}

// A view that stands still draws at full size, then rests, and draws again now and then.
#test
{
    var still: Stillness
    let rested = rest(ref still, 1000, 1, 1)
    Swag.require(still.detailed and still.resting)
    Swag.require(not still.advance(rested + 100, 1, 1))
    Swag.require(still.advance(rested + 600, 1, 1), "a resting view must still refresh")
    Swag.require(still.resting)

    // The clock of the materials stops during the rest.
    let clock = still.clock(rested)
    Swag.require(still.clock(rested + 400) == clock)

    // New data brings the frames back at the same size; a new camera also gives the size up.
    Swag.require(still.advance(rested + 1000, 1, 2))
    Swag.require(still.detailed and not still.resting)
    Swag.require(still.clock(rested + 1010) < clock + 100, "the clock jumped over the rest")
    Swag.require(still.advance(rested + 1020, 2, 2))
    Swag.require(not still.detailed)
}

// Data that is still on its way puts off the rest, and never the full size.
#test
{
    var still: Stillness
    discard rest(ref still, 1000, 1, 1)
    for step in 200_u64
    {
        let now = 10_000 + step * 10
        still.rouse(now)
        Swag.require(still.advance(now, 1, 1) and still.detailed)
        still.frames += 1
    }

    discard rest(ref still, 12_000, 1, 1)
}
