#global private
#global #[Swag.Safety(.Overflow, true)]

// Four pairs of eight 32-bit lanes followed by three scalar turns.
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

var differences: [Count] s32

#[Swag.NoInline, Swag.Optimize(true)]
func subtractWords()
{
    for i in Count
    {
        differences[i] = cast(s32, left[i]) - cast(s32, right[i])
    }
}

#[Swag.NoInline, Swag.Optimize(true)]
func subtractScaled()
{
    for i in Count
    {
        differences[i] = cast(s32, left[i] * 3) - cast(s32, right[i])
    }
}

// Check both signs and the combination with an ordinary overflow mask.
// The product can wrap to a small positive word before the conversion.
#test
{
    for kind in 5
    {
        for stop in Count
        {
            for i in Count
            {
                left[i]        = 7
                right[i]       = 3
                differences[i] = -1
            }

            right[Count - 1] = Swag.U32.Max
            if kind == 4
            {
                left[stop] = Swag.U32.Max / 3 + 1
            }
            else if kind == 2
            {
                left[stop] = Swag.U32.Max / 3
            }
            else if kind == 0
            {
                left[stop] = 0x8000_0000
            }
            else
            {
                right[stop] = 0x8000_0000
            }

            let caught = kind < 2 ? Swag.catchPanic(func() { subtractWords() }) : Swag.catchPanic(func() { subtractScaled() })
            Swag.require(caught.raised)
            for i in Count
            {
                Swag.require(differences[i] == (i < stop ? (kind < 2 ? 4 : 18) : -1))
            }
        }
    }

    for i in Count
    {
        left[i]  = 0
        right[i] = 0x7FFF_FFFF
    }

    subtractWords()
    for value in differences
    {
        Swag.require(value == -2147483647)
    }
}

var signedLeft, signedRight, signedResult: [Count] s32

#[Swag.NoInline, Swag.Optimize(true)]
func addSigned()
{
    for i in Count
    {
        signedResult[i] = signedLeft[i] + signedRight[i]
    }
}

#[Swag.NoInline, Swag.Optimize(true)]
func subtractSigned()
{
    for i in Count
    {
        signedResult[i] = signedLeft[i] - signedRight[i]
    }
}

#[Swag.NoInline, Swag.Optimize(true)]
func incrementSigned()
{
    for i in Count
    {
        signedResult[i] = signedLeft[i] + 1
    }
}

// Exercise the sign of the overflow expression in both directions, and
// the signed comparison used when one operand is a positive constant.
#test
{
    for kind in 5
    {
        for stop in Count
        {
            for i in Count
            {
                signedLeft[i]   = -7
                signedRight[i]  = 2
                signedResult[i] = 0
            }

            signedLeft[stop]  = kind & 1 == 0 ? Swag.S32.Max : Swag.S32.Min
            signedRight[stop] = kind == 1 or kind == 2 ? -1 : 1
            let caught = kind < 2 ? Swag.catchPanic(func() { addSigned() }) :
                         kind < 4 ? Swag.catchPanic(func() { subtractSigned() }) :
                                    Swag.catchPanic(func() { incrementSigned() })
            Swag.require(caught.raised)
            let expected = kind < 2 ? -5 : kind < 4 ? -9 : -6
            for i in Count
            {
                Swag.require(signedResult[i] == (i < stop ? expected : 0))
            }
        }
    }

    for i in Count
    {
        signedLeft[i]  = Swag.S32.Min
        signedRight[i] = Swag.S32.Max
    }

    addSigned()
    for value in signedResult
    {
        Swag.require(value == -1)
    }
}

var wideLeft, wideRight: [Count] s64

#[Swag.NoInline, Swag.Optimize(true)]
func updateWide()
{
    for i in Count
    {
        wideLeft[i] = wideLeft[i] + wideRight[i] - 0x1_0000_0000
    }
}

// Both the addition and the subtraction must succeed before a lane can
// change its input. The subtraction needs a constant wider than 32 bits.
#test
{
    for kind in 3
    {
        for stop in Count
        {
            for i in Count
            {
                wideLeft[i]  = 0x1_0000_0001
                wideRight[i] = 4
            }

            let before = kind == 0 ? Swag.S64.Max : Swag.S64.Min
            wideLeft[stop]  = before
            wideRight[stop] = kind == 1 ? -1 : 1
            let caught = Swag.catchPanic(func() { updateWide() })
            Swag.require(caught.raised)
            for i in Count
            {
                Swag.require(wideLeft[i] == (i < stop ? 5 : i == stop ? before : 0x1_0000_0001))
            }
        }
    }
}

var words, offsets, totals: [Count] u64

#[Swag.NoInline, Swag.Optimize(true)]
func adjustWords()
{
    for i in Count
    {
        totals[i] = words[i] + offsets[i] - 3
    }
}

#[Swag.NoInline, Swag.Optimize(true)]
func narrowWords()
{
    for i in Count
    {
        wideLeft[i] = cast(s64, words[i] + offsets[i])
    }
}

// Crossing the sign bit in either direction is safe. Unsigned overflow
// and underflow still trap at the first failing element.
#test
{
    const Top = 0x8000_0000_0000_0000_u64
    for kind in 2
    {
        for stop in Count
        {
            for i in Count
            {
                words[i]    = Top - 1
                offsets[i]  = 2
                totals[i]   = 0
                wideLeft[i] = 0
            }

            words[stop] = kind == 0 ? Swag.U64.Max : 0
            let caught = Swag.catchPanic(func() { adjustWords() })
            Swag.require(caught.raised)
            for i in Count
            {
                Swag.require(totals[i] == (i < stop ? Top - 2 : 0))
                words[i] = Top - 3
            }

            // A wrapped sum can fit in s64 even when the addition failed.
            words[stop] = kind == 0 ? Swag.U64.Max : Top - 2
            let failed = Swag.catchPanic(func() { narrowWords() })
            Swag.require(failed.raised)
            for i in Count
            {
                Swag.require(wideLeft[i] == (i < stop ? Swag.S64.Max : 0))
            }
        }
    }
}

var aligned: [64] s32

#[Swag.NoInline, Swag.Optimize(true)]
func incrementAligned()
{
    for i in aligned.count
    {
        aligned[i] = aligned[i] + 1
    }
}

// A complete last row needs no scalar tail. If that row fails, restart
// it at its first lane so that earlier updates happen exactly once.
#test
{
    for i in aligned.count
    {
        aligned[i] = 4
    }

    incrementAligned()
    for value in aligned
    {
        Swag.require(value == 5)
    }

    aligned[62] = Swag.S32.Max
    let caught = Swag.catchPanic(func() { incrementAligned() })
    Swag.require(caught.raised)
    for value, i in aligned
    {
        Swag.require(value == (i < 62 ? 6 : i == 62 ? Swag.S32.Max : 5))
    }
}

var factors: [64] u32

#[Swag.NoInline, Swag.Optimize(true)]
func scaleFactors()
{
    for i in factors.count
    {
        factors[i] = factors[i] * 3
    }
}

// Unsigned multiplication uses a mask of successful comparisons. Both
// halves must pass even when only the last lane of a pair overflows.
#test
{
    for stop in cast(u32, factors.count)
    {
        for i in factors.count
        {
            factors[i] = 4
        }

        factors[stop] = Swag.U32.Max
        let caught = Swag.catchPanic(func() { scaleFactors() })
        Swag.require(caught.raised)
        for value, i in factors
        {
            Swag.require(value == (i < stop ? 12 : i == stop ? Swag.U32.Max : 4))
        }
    }
}

const SmallCount = 131
var bytesA, bytesB: [SmallCount] u8
var bytesOut:       [SmallCount] s8
var wordsA, wordsB: [SmallCount] u16
var wordsOut:       [SmallCount] s16

#[Swag.NoInline, Swag.Optimize(true)]
func adjustBytes()
{
    for i in SmallCount
    {
        bytesOut[i] = cast(s8, bytesA[i] + bytesB[i]) + cast(s8, bytesB[i])
    }
}

#[Swag.NoInline, Swag.Optimize(true)]
func adjustHalves()
{
    for i in SmallCount
    {
        wordsOut[i] = cast(s16, wordsA[i] + wordsB[i]) + cast(s16, wordsB[i])
    }
}

// Fail the unsigned sum, the conversion and the signed sum in turn.
// Bit 7 is set in the ordinary 16-bit inputs and must not signal failure.
#test
{
    for kind in 3
    {
        for stop in SmallCount
        {
            for i in SmallCount
            {
                bytesA[i]   = 17
                bytesB[i]   = 1
                bytesOut[i] = 0
                wordsA[i]   = 128
                wordsB[i]   = 1
                wordsOut[i] = 0
            }

            bytesA[stop] = kind == 0 ? 255 : kind == 1 ? 127 : 126
            wordsA[stop] = kind == 0 ? 65535 : kind == 1 ? 32767 : 32766
            let byteTrap = Swag.catchPanic(func() { adjustBytes() })
            let wordTrap = Swag.catchPanic(func() { adjustHalves() })
            Swag.require(byteTrap.raised and wordTrap.raised)
            for i in SmallCount
            {
                Swag.require(bytesOut[i] == (i < stop ? 19 : 0))
                Swag.require(wordsOut[i] == (i < stop ? 130 : 0))
            }
        }
    }
}
