#global private
using Swag

// Divisions and remainders by a constant take the upper half of a 64-bit product, which the lanes of a
// packed loop compute for the even and the odd elements apart. Each loop is compared with its unoptimized
// twin on every length up to a few packs past the widest one, on elements at both ends of their type.

const Longest = 70

#[Swag.Optimize(true), Swag.NoInline]
func divideByTen(a: [..] const u32, o: [..] u32)
{
    for i in o.count
    {
        o[i] = a[i] / 10
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func divideByTenPlain(a: [..] const u32, o: [..] u32)
{
    for i in o.count
    {
        o[i] = a[i] / 10
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func divideBySeven(a: [..] const u32, o: [..] u32)
{
    for i in o.count
    {
        o[i] = a[i] / 7
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func divideBySevenPlain(a: [..] const u32, o: [..] u32)
{
    for i in o.count
    {
        o[i] = a[i] / 7
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func divideByLarge(a: [..] const u32, o: [..] u32)
{
    for i in o.count
    {
        o[i] = a[i] / 641_000
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func divideByLargePlain(a: [..] const u32, o: [..] u32)
{
    for i in o.count
    {
        o[i] = a[i] / 641_000
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func remainderOfTen(a: [..] const u32, o: [..] u32)
{
    for i in o.count
    {
        o[i] = a[i] % 10
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func remainderOfTenPlain(a: [..] const u32, o: [..] u32)
{
    for i in o.count
    {
        o[i] = a[i] % 10
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func divideSigned(a: [..] const s32, o: [..] s32)
{
    for i in o.count
    {
        o[i] = a[i] / 10
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func divideSignedPlain(a: [..] const s32, o: [..] s32)
{
    for i in o.count
    {
        o[i] = a[i] / 10
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func divideSignedBySeven(a: [..] const s32, o: [..] s32)
{
    for i in o.count
    {
        o[i] = a[i] / 7
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func divideSignedBySevenPlain(a: [..] const s32, o: [..] s32)
{
    for i in o.count
    {
        o[i] = a[i] / 7
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func divideByNegative(a: [..] const s32, o: [..] s32)
{
    for i in o.count
    {
        o[i] = a[i] / -13
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func divideByNegativePlain(a: [..] const s32, o: [..] s32)
{
    for i in o.count
    {
        o[i] = a[i] / -13
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func divideByNegativePower(a: [..] const s32, o: [..] s32)
{
    for i in o.count
    {
        o[i] = a[i] / -8
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func divideByNegativePowerPlain(a: [..] const s32, o: [..] s32)
{
    for i in o.count
    {
        o[i] = a[i] / -8
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func remainderOfNegative(a: [..] const s32, o: [..] s32)
{
    for i in o.count
    {
        o[i] = a[i] % -16
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func remainderOfNegativePlain(a: [..] const s32, o: [..] s32)
{
    for i in o.count
    {
        o[i] = a[i] % -16
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func divideByLowest(a: [..] const s32, o: [..] s32)
{
    for i in o.count
    {
        o[i] = a[i] / Swag.S32.Min
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func divideByLowestPlain(a: [..] const s32, o: [..] s32)
{
    for i in o.count
    {
        o[i] = a[i] / Swag.S32.Min
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func remainderSigned(a: [..] const s32, o: [..] s32)
{
    for i in o.count
    {
        o[i] = a[i] % 1000
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func remainderSignedPlain(a: [..] const s32, o: [..] s32)
{
    for i in o.count
    {
        o[i] = a[i] % 1000
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func divideBytes(a: [..] const u8, o: [..] u8)
{
    for i in o.count
    {
        o[i] = cast(u8, cast(u32, a[i]) * 100 / 255)
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func divideBytesPlain(a: [..] const u8, o: [..] u8)
{
    for i in o.count
    {
        o[i] = cast(u8, cast(u32, a[i]) * 100 / 255)
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func quotientToFloat(a: [..] const s32, o: [..] f32)
{
    for i in o.count
    {
        o[i] = cast(f32, cast(s64, a[i] / 7))
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func quotientToFloatPlain(a: [..] const s32, o: [..] f32)
{
    for i in o.count
    {
        o[i] = cast(f32, cast(s64, a[i] / 7))
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func sumQuotients(a: [..] const s32)->s64
{
    var sum = 0_s64
    for value in a
    {
        sum += value / 7
    }

    return sum
}

#[Swag.Optimize(false), Swag.NoInline]
func sumQuotientsPlain(a: [..] const s32)->s64
{
    var sum = 0_s64
    for value in a
    {
        sum += value / 7
    }

    return sum
}

#[Swag.Optimize(true), Swag.NoInline]
func sumRemainders(a: [..] const u32)->u64
{
    var sum = 0_u64
    for value in a
    {
        sum += value % 1000
    }

    return sum
}

#[Swag.Optimize(false), Swag.NoInline]
func sumRemaindersPlain(a: [..] const u32)->u64
{
    var sum = 0_u64
    for value in a
    {
        sum += value % 1000
    }

    return sum
}

// The upper half of a product that a loop asks for itself, and another part of it, which stays scalar.
#[Swag.Optimize(true), Swag.NoInline]
func upperHalf(a: [..] const u32, o: [..] u32)
{
    for i in o.count
    {
        o[i] = cast(u32, (cast(u64, a[i]) * 0xFFFF_FFFF) >> 32)
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func upperHalfPlain(a: [..] const u32, o: [..] u32)
{
    for i in o.count
    {
        o[i] = cast(u32, (cast(u64, a[i]) * 0xFFFF_FFFF) >> 32)
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func upperSigned(a: [..] const s32, o: [..] s32)
{
    for i in o.count
    {
        o[i] = cast(s32, (cast(s64, a[i]) * -0x7FFF_FFFF) >> 40)
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func upperSignedPlain(a: [..] const s32, o: [..] s32)
{
    for i in o.count
    {
        o[i] = cast(s32, (cast(s64, a[i]) * -0x7FFF_FFFF) >> 40)
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func middlePart(a: [..] const u32, o: [..] u32)
{
    for i in o.count
    {
        o[i] = cast #wrap (u32, (cast(u64, a[i]) * 0xFFFF_FFFF) >> 20)
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func middlePartPlain(a: [..] const u32, o: [..] u32)
{
    for i in o.count
    {
        o[i] = cast #wrap (u32, (cast(u64, a[i]) * 0xFFFF_FFFF) >> 20)
    }
}

#test
{
    var a: [Longest] u32
    for i in cast(u64, Longest)
    {
        a[i] = cast #wrap (u32, i * 2654435761 + 255)
    }

    a[3]  = Swag.U32.Max
    a[12] = 0

    for n in Longest + 1
    {
        scope
        {
            var x, y: [Longest] u32
            divideByTen(a, x[0 until n])
            divideByTenPlain(a, y[0 until n])
            Swag.require(x == y)
        }

        scope
        {
            var x, y: [Longest] u32
            divideBySeven(a, x[0 until n])
            divideBySevenPlain(a, y[0 until n])
            Swag.require(x == y)
        }

        scope
        {
            var x, y: [Longest] u32
            divideByLarge(a, x[0 until n])
            divideByLargePlain(a, y[0 until n])
            Swag.require(x == y)
        }

        scope
        {
            var x, y: [Longest] u32
            remainderOfTen(a, x[0 until n])
            remainderOfTenPlain(a, y[0 until n])
            Swag.require(x == y)
        }

        scope
        {
            var x, y: [Longest] u32
            upperHalf(a, x[0 until n])
            upperHalfPlain(a, y[0 until n])
            Swag.require(x == y)
        }

        scope
        {
            var x, y: [Longest] u32
            middlePart(a, x[0 until n])
            middlePartPlain(a, y[0 until n])
            Swag.require(x == y)
        }

        Swag.require(sumRemainders(a[0 until n]) == sumRemaindersPlain(a[0 until n]))
    }
}

#test
{
    var a: [Longest] s32
    for i in cast(u64, Longest)
    {
        a[i] = cast #wrap (s32, i * 2654435761 + 0x7FFF_FFFF)
    }

    a[3]  = Swag.S32.Min
    a[12] = Swag.S32.Max

    for n in Longest + 1
    {
        scope
        {
            var x, y: [Longest] s32
            divideSigned(a, x[0 until n])
            divideSignedPlain(a, y[0 until n])
            Swag.require(x == y)
        }

        scope
        {
            var x, y: [Longest] s32
            divideSignedBySeven(a, x[0 until n])
            divideSignedBySevenPlain(a, y[0 until n])
            Swag.require(x == y)
        }

        scope
        {
            var x, y: [Longest] s32
            divideByNegative(a, x[0 until n])
            divideByNegativePlain(a, y[0 until n])
            Swag.require(x == y)
        }

        scope
        {
            var x, y: [Longest] s32
            divideByNegativePower(a, x[0 until n])
            divideByNegativePowerPlain(a, y[0 until n])
            Swag.require(x == y)
        }

        scope
        {
            var x, y: [Longest] s32
            remainderOfNegative(a, x[0 until n])
            remainderOfNegativePlain(a, y[0 until n])
            Swag.require(x == y)
        }

        scope
        {
            var x, y: [Longest] s32
            divideByLowest(a, x[0 until n])
            divideByLowestPlain(a, y[0 until n])
            Swag.require(x == y)
        }

        scope
        {
            var x, y: [Longest] s32
            remainderSigned(a, x[0 until n])
            remainderSignedPlain(a, y[0 until n])
            Swag.require(x == y)
        }

        scope
        {
            var x, y: [Longest] s32
            upperSigned(a, x[0 until n])
            upperSignedPlain(a, y[0 until n])
            Swag.require(x == y)
        }

        Swag.require(sumQuotients(a[0 until n]) == sumQuotientsPlain(a[0 until n]))
    }
}

#test
{
    var a: [Longest] s32
    for i in cast(u64, Longest)
    {
        a[i] = cast #wrap (s32, i * 2654435761 + 0x7FFF_FFFF)
    }

    a[3]  = Swag.S32.Min
    a[12] = Swag.S32.Max

    for n in Longest + 1
    {
        scope
        {
            var x, y: [Longest] f32
            quotientToFloat(a, x[0 until n])
            quotientToFloatPlain(a, y[0 until n])
            Swag.require(x == y)
        }
    }
}

#test
{
    var a: [Longest] u8
    for i in cast(u64, Longest)
    {
        a[i] = cast #wrap (u8, i * 2654435761 + 255)
    }

    a[3]  = 255
    a[12] = 0

    for n in Longest + 1
    {
        scope
        {
            var x, y: [Longest] u8
            divideBytes(a, x[0 until n])
            divideBytesPlain(a, y[0 until n])
            Swag.require(x == y)
        }
    }
}
