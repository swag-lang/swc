#global private
#global #[Swag.Safety(.Overflow, true)]

const Count = 67
var left:   [Count] u32
var right:  [Count] u32
var output: [Count] u32

#[Swag.NoInline, Swag.Optimize(true)]
func compute()
{
    for i in Count
    {
        output[i] = left[i] * 3 + right[i] - 2
    }
}

#[Swag.NoInline, Swag.Optimize(true)]
func update()
{
    for i in Count
    {
        left[i] = left[i] + right[i]
    }
}

// A shifted destination would feed a later lane. Keep this loop scalar.
#[Swag.NoInline, Swag.Optimize(true)]
func propagate()
{
    for i in Count - 1
    {
        left[i + 1] = left[i] + right[i]
    }
}

// Exercise each failing lane, including the scalar tail. A second failure at a
// later index must never prevent an earlier element from being written.
#test
{
    for kind in 3
    {
        for stop in Count
        {
            for i in Count
            {
                left[i]   = cast(u32, i + 1)
                right[i]  = 4
                output[i] = 0
            }

            left[Count - 1] = Swag.U32.Max
            if kind == 0
            {
                left[stop] = Swag.U32.Max
            }
            else if kind == 1
            {
                left[stop] = Swag.U32.Max / 3
            }
            else
            {
                left[stop]  = 0
                right[stop] = 1
            }

            let caught = Swag.catchPanic(func() { compute() })
            Swag.require(caught.raised)
            for i in Count
            {
                Swag.require(output[i] == (i < stop ? cast(u32, i * 3 + 5) : 0))
            }
        }
    }

    for i in Count
    {
        left[i]  = Swag.U32.Max - cast(u32, i)
        right[i] = cast(u32, i)
    }

    update()
    for i in Count
    {
        Swag.require(left[i] == Swag.U32.Max)
    }

    left[0] = 0
    propagate()
    for i in Count
    {
        Swag.require(left[i] == cast(u32, i * (i + 1) / 2 - i))
    }
}
