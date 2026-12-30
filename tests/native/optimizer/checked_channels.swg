#global private
#global #[Swag.Safety(.Overflow, true)]

var samples: [64] s16
var output:  [64] s16

#[Swag.NoInline, Swag.Optimize(true)]
func channels(gain: f32)
{
    var state: [2] f32
    for i in 32
    {
        for c in 2
        {
            let sample = cast(f32, samples[i * 2 + c])
            var x      = state[c]
            for _ in 6
            {
                x = (x * gain + sample) * gain + sample
            }

            state[c] = x
            output[i * 2 + c] = cast(s16, x)
        }
    }
}

// Both channels can compute together. Each store still waits for
// its own conversion, and the first failure stops the frame.
#test
{
    for stop in 65
    {
        for i in 64
        {
            samples[i] = i == stop ? 30000 : 0
            output[i]  = -1
        }

        let caught = Swag.catchPanic(func() { channels(0.5) })
        Swag.require(caught.raised == (stop < 64))
        for i in 64
        {
            Swag.require(output[i] == (i < stop ? 0 : -1))
        }
    }

    for i in 64
    {
        samples[i] = cast(s16, i * 75) - 2000
    }

    channels(0.5)
    for c in 2
    {
        var x = 0_f32
        for i in 32
        {
            let at = i * 2 + c
            for _ in 12
            {
                x = x * 0.5 + cast(f32, samples[at])
            }

            Swag.require(output[at] == cast(s16, x))
        }
    }
}
