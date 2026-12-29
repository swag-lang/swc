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

#[Swag.NoInline, Swag.Optimize(true)]
func flipBits()
{
    for i in Count
    {
        output[i] = ((left[i] * 5 + right[i]) ^ (left[i] >> 2)) - right[i]
    }
}

#[Swag.NoInline, Swag.Optimize(true)]
func wrappedProduct()
{
    for i in Count
    {
        output[i] = ((left[i] * #wrap 3 + right[i]) ^ (left[i] >> 3)) - right[i]
    }
}

#test
{
    for i in Count
    {
        left[i]  = Swag.U32.Max / 5 - cast(u32, i)
        right[i] = cast(u32, i * 5)
    }

    flipBits()
    for i in Count
    {
        Swag.require(output[i] == Swag.U32.Max - (left[i] >> 2) - right[i])
    }

    // A wrapping product can be smaller than its factor. The XOR then
    // clears the entire sum, and subtraction must still fail at that lane.
    for stop in Count
    {
        for i in Count
        {
            left[i]   = 1
            right[i]  = 2
            output[i] = 0
        }

        left[stop]  = Swag.U32.Max / 3 + 1
        right[stop] = (left[stop] >> 3) - 2
        let caught = Swag.catchPanic(func() { wrappedProduct() })
        Swag.require(caught.raised)
        for i in Count
        {
            Swag.require(output[i] == (i < stop ? 3 : 0))
        }
    }
}
