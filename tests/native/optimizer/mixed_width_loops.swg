#global private
using Swag

// Loops whose elements in memory are narrower than the lanes that compute on them: bytes and words are
// widened as they are read, narrowed as they are stored, and picked out of groups of two, three or four.
// Each loop is compared with its unoptimized twin on every length up to a few packs past the widest
// one, on elements that reach both ends of their type, and with the bytes around the output guarded.

const Longest = 70
const Guard   = 9

#[Swag.Optimize(true), Swag.NoInline]
func widenBytes(a: [..] const u8, o: [..] u32)
{
    for i in o.count
    {
        o[i] = a[i]
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func widenBytesPlain(a: [..] const u8, o: [..] u32)
{
    for i in o.count
    {
        o[i] = a[i]
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func widenSignedBytes(a: [..] const s8, o: [..] s32)
{
    for i in o.count
    {
        o[i] = a[i]
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func widenSignedBytesPlain(a: [..] const s8, o: [..] s32)
{
    for i in o.count
    {
        o[i] = a[i]
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func widenWords(a: [..] const u16, o: [..] u32)
{
    for i in o.count
    {
        o[i] = cast(u32, a[i]) * 3
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func widenWordsPlain(a: [..] const u16, o: [..] u32)
{
    for i in o.count
    {
        o[i] = cast(u32, a[i]) * 3
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func widenSignedWords(a: [..] const s16, o: [..] s32)
{
    for i in o.count
    {
        o[i] = cast(s32, a[i]) * 1000 - 5
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func widenSignedWordsPlain(a: [..] const s16, o: [..] s32)
{
    for i in o.count
    {
        o[i] = cast(s32, a[i]) * 1000 - 5
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func scaleWords(a: [..] const u16, o: [..] f32)
{
    for i in o.count
    {
        o[i] = cast(f32, a[i]) * 0.5
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func scaleWordsPlain(a: [..] const u16, o: [..] f32)
{
    for i in o.count
    {
        o[i] = cast(f32, a[i]) * 0.5
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func scaleSignedBytes(a: [..] const s8, o: [..] f32)
{
    for i in o.count
    {
        o[i] = cast(f32, a[i]) + 0.25
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func scaleSignedBytesPlain(a: [..] const s8, o: [..] f32)
{
    for i in o.count
    {
        o[i] = cast(f32, a[i]) + 0.25
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func lowBytes(a: [..] const u32, o: [..] u8)
{
    for i in o.count
    {
        o[i] = cast(u8, a[i] & 0xFF)
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func lowBytesPlain(a: [..] const u32, o: [..] u8)
{
    for i in o.count
    {
        o[i] = cast(u8, a[i] & 0xFF)
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func topBytes(a: [..] const u32, o: [..] u8)
{
    for i in o.count
    {
        o[i] = cast(u8, a[i] >> 24)
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func topBytesPlain(a: [..] const u32, o: [..] u8)
{
    for i in o.count
    {
        o[i] = cast(u8, a[i] >> 24)
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func wrapBytes(a: [..] const u32, o: [..] u8)
{
    for i in o.count
    {
        o[i] = cast #wrap (u8, a[i] >> 3)
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func wrapBytesPlain(a: [..] const u32, o: [..] u8)
{
    for i in o.count
    {
        o[i] = cast #wrap (u8, a[i] >> 3)
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func wrapWords(a: [..] const u32, o: [..] u16)
{
    for i in o.count
    {
        o[i] = cast #wrap (u16, a[i] ^ 0x1234_5678)
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func wrapWordsPlain(a: [..] const u32, o: [..] u16)
{
    for i in o.count
    {
        o[i] = cast #wrap (u16, a[i] ^ 0x1234_5678)
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func signedWords(a: [..] const s32, o: [..] s16)
{
    for i in o.count
    {
        o[i] = cast #wrap (s16, a[i] >> 5)
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func signedWordsPlain(a: [..] const s32, o: [..] s16)
{
    for i in o.count
    {
        o[i] = cast #wrap (s16, a[i] >> 5)
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func fillBytes(a: [..] const u32, o: [..] u8)
{
    for i in o.count
    {
        o[i] = cast(u8, a[i] > 1000 ? 7_u32 : 9_u32)
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func fillBytesPlain(a: [..] const u32, o: [..] u8)
{
    for i in o.count
    {
        o[i] = cast(u8, a[i] > 1000 ? 7_u32 : 9_u32)
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func weighThree(a: [..] const u8, o: [..] u8)
{
    for i in o.count
    {
        o[i] = cast(u8, (cast(u32, a[i * 3]) * 77 + cast(u32, a[i * 3 + 1]) * 150 + cast(u32, a[i * 3 + 2]) * 29) >> 8)
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func weighThreePlain(a: [..] const u8, o: [..] u8)
{
    for i in o.count
    {
        o[i] = cast(u8, (cast(u32, a[i * 3]) * 77 + cast(u32, a[i * 3 + 1]) * 150 + cast(u32, a[i * 3 + 2]) * 29) >> 8)
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func weighFour(a: [..] const u8, o: [..] u16)
{
    for i in o.count
    {
        o[i] = cast(u16, cast(u32, a[i * 4]) * 7 + cast(u32, a[i * 4 + 1]) * 15 + cast(u32, a[i * 4 + 3]) * 29)
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func weighFourPlain(a: [..] const u8, o: [..] u16)
{
    for i in o.count
    {
        o[i] = cast(u16, cast(u32, a[i * 4]) * 7 + cast(u32, a[i * 4 + 1]) * 15 + cast(u32, a[i * 4 + 3]) * 29)
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func weighPairs(a: [..] const u8, o: [..] u32)
{
    for i in o.count
    {
        o[i] = cast(u32, a[i * 2]) * 256 + cast(u32, a[i * 2 + 1])
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func weighPairsPlain(a: [..] const u8, o: [..] u32)
{
    for i in o.count
    {
        o[i] = cast(u32, a[i * 2]) * 256 + cast(u32, a[i * 2 + 1])
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func lastOfThree(a: [..] const u8, o: [..] u32)
{
    for i in o.count
    {
        o[i] = cast(u32, a[i * 3 + 2])
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func lastOfThreePlain(a: [..] const u8, o: [..] u32)
{
    for i in o.count
    {
        o[i] = cast(u32, a[i * 3 + 2])
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func outerOfThree(a: [..] const u8, o: [..] f32)
{
    for i in o.count
    {
        o[i] = cast(f32, cast(u32, a[i * 3]) + cast(u32, a[i * 3 + 2]))
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func outerOfThreePlain(a: [..] const u8, o: [..] f32)
{
    for i in o.count
    {
        o[i] = cast(f32, cast(u32, a[i * 3]) + cast(u32, a[i * 3 + 2]))
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func convertWhole(a: [..] const u32, o: [..] f32)
{
    for i in o.count
    {
        o[i] = cast(f32, a[i])
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func convertWholePlain(a: [..] const u32, o: [..] f32)
{
    for i in o.count
    {
        o[i] = cast(f32, a[i])
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func convertSigned(a: [..] const s32, o: [..] f32)
{
    for i in o.count
    {
        o[i] = cast(f32, cast(s64, a[i]))
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func convertSignedPlain(a: [..] const s32, o: [..] f32)
{
    for i in o.count
    {
        o[i] = cast(f32, cast(s64, a[i]))
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func averageBytes(a: [..] const u8, o: [..] u8)
{
    for i in o.count
    {
        o[i] = cast(u8, (cast(u32, a[i]) * 5 + 3) >> 3)
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func averageBytesPlain(a: [..] const u8, o: [..] u8)
{
    for i in o.count
    {
        o[i] = cast(u8, (cast(u32, a[i]) * 5 + 3) >> 3)
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func squareWords(a: [..] const u16, o: [..] u32)
{
    for i in o.count
    {
        o[i] = cast(u32, a[i]) * cast(u32, a[i])
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func squareWordsPlain(a: [..] const u16, o: [..] u32)
{
    for i in o.count
    {
        o[i] = cast(u32, a[i]) * cast(u32, a[i])
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func scaledSignedBytes(a: [..] const s8, o: [..] s16)
{
    for i in o.count
    {
        o[i] = cast(s16, cast(s32, a[i]) * 256)
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func scaledSignedBytesPlain(a: [..] const s8, o: [..] s16)
{
    for i in o.count
    {
        o[i] = cast(s16, cast(s32, a[i]) * 256)
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func scaleSumOver(a: [..] const u8, o: [..] u8)
{
    for i in o.count
    {
        o[i] = cast #wrap (u8, ((cast(u32, a[i]) + cast(u32, a[i] >> 1)) * 1129) >> 8)
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func scaleSumOverPlain(a: [..] const u8, o: [..] u8)
{
    for i in o.count
    {
        o[i] = cast #wrap (u8, ((cast(u32, a[i]) + cast(u32, a[i] >> 1)) * 1129) >> 8)
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func scaleSignedOver(a: [..] const u8, o: [..] u8)
{
    for i in o.count
    {
        o[i] = cast #wrap (u8, ((cast(s32, a[i]) - 77) * 1129) >> 8)
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func scaleSignedOverPlain(a: [..] const u8, o: [..] u8)
{
    for i in o.count
    {
        o[i] = cast #wrap (u8, ((cast(s32, a[i]) - 77) * 1129) >> 8)
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func wrapDifference(a: [..] const u8, o: [..] u8)
{
    for i in o.count
    {
        o[i] = cast #wrap (u8, (cast(u32, a[i]) - #wrap 77_u32) >> 8)
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func wrapDifferencePlain(a: [..] const u8, o: [..] u8)
{
    for i in o.count
    {
        o[i] = cast #wrap (u8, (cast(u32, a[i]) - #wrap 77_u32) >> 8)
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func flipSigned(a: [..] const s8, o: [..] s8)
{
    for i in o.count
    {
        o[i] = cast #wrap (s8, (cast(s32, a[i]) ^ 0x1234) >> 6)
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func flipSignedPlain(a: [..] const s8, o: [..] s8)
{
    for i in o.count
    {
        o[i] = cast #wrap (s8, (cast(s32, a[i]) ^ 0x1234) >> 6)
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func clampBelow(a: [..] const s16, o: [..] s16)
{
    for i in o.count
    {
        o[i] = cast(s16, Swag.min(cast(s32, a[i]) + 1000, 32766))
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func clampBelowPlain(a: [..] const s16, o: [..] s16)
{
    for i in o.count
    {
        o[i] = cast(s16, Swag.min(cast(s32, a[i]) + 1000, 32766))
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func clampRange(a: [..] const s16, o: [..] s16)
{
    for i in o.count
    {
        o[i] = cast(s16, Swag.max(Swag.min(cast(s32, a[i]) * 3, 30000), -20000))
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func clampRangePlain(a: [..] const s16, o: [..] s16)
{
    for i in o.count
    {
        o[i] = cast(s16, Swag.max(Swag.min(cast(s32, a[i]) * 3, 30000), -20000))
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func firstOfFour(a: [..] const u8, o: [..] u32)
{
    for i in o.count
    {
        o[i] = cast(u32, a[i * 4]) + 1
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func firstOfFourPlain(a: [..] const u8, o: [..] u32)
{
    for i in o.count
    {
        o[i] = cast(u32, a[i * 4]) + 1
    }
}

// The same region read as bytes and written as doublewords: the vector passes must give way whenever a
// store reaches an element that is still to be read.
#[Swag.Optimize(true), Swag.NoInline]
func spread(a: [*] const u8, o: [*] u32, n: u64)
{
    for i in n
    {
        o[i] = cast(u32, a[i]) + 1
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func spreadPlain(a: [*] const u8, o: [*] u32, n: u64)
{
    for i in n
    {
        o[i] = cast(u32, a[i]) + 1
    }
}

// Words updated where they stand, through a 32-bit product.
#[Swag.Optimize(true), Swag.NoInline]
func fade(a: [..] u16, first: u64, scale: u32)
{
    var i = first
    while i < a.count
    {
        a[i] = cast(u16, (cast(u32, a[i]) * scale) >> 16)
        i    += 1
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func fadePlain(a: [..] u16, first: u64, scale: u32)
{
    var i = first
    while i < a.count
    {
        a[i] = cast(u16, (cast(u32, a[i]) * scale) >> 16)
        i    += 1
    }
}

// Products of a doubleword, summed as they are and as the unsigned value their register holds.
#[Swag.Optimize(true), Swag.NoInline]
func sumProducts(a, b: [..] const s16)->u64
{
    var signed   = 0_s64
    var unsigned = 0_u64
    for i in a.count
    {
        signed += cast(s32, a[i]) * cast(s32, b[i])
    }

    for i in a.count
    {
        unsigned += cast #wrap (u32, cast(s32, a[i]) * cast(s32, b[i]))
    }

    return unsigned ^ cast #wrap (u64, signed * 3)
}

#[Swag.Optimize(false), Swag.NoInline]
func sumProductsPlain(a, b: [..] const s16)->u64
{
    var signed   = 0_s64
    var unsigned = 0_u64
    for i in a.count
    {
        signed += cast(s32, a[i]) * cast(s32, b[i])
    }

    for i in a.count
    {
        unsigned += cast #wrap (u32, cast(s32, a[i]) * cast(s32, b[i]))
    }

    return unsigned ^ cast #wrap (u64, signed * 3)
}

// A byte of the group is read again after a store that may have changed it.
#[Swag.Optimize(true), Swag.NoInline]
func readAround(a: [*] const u8, o: [*] u32, p: [*] u32, n: u64)
{
    for i in n
    {
        let first = cast(u32, a[i * 4])
        o[i] = first * 3
        p[i] = first + cast(u32, a[i * 4 + 1])
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func readAroundPlain(a: [*] const u8, o: [*] u32, p: [*] u32, n: u64)
{
    for i in n
    {
        let first = cast(u32, a[i * 4])
        o[i] = first * 3
        p[i] = first + cast(u32, a[i * 4 + 1])
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func shiftWords(a: [*] const u16, o: [*] u16, n: u64)
{
    for i in n
    {
        o[i] = cast(u16, (cast(u32, a[i]) * 40000) >> 16)
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func shiftWordsPlain(a: [*] const u16, o: [*] u16, n: u64)
{
    for i in n
    {
        o[i] = cast(u16, (cast(u32, a[i]) * 40000) >> 16)
    }
}

#test
{
    var a: [Longest * 1] u8
    for i in cast(u64, Longest * 1)
    {
        a[i] = cast #wrap (u8, i * 73 + (i % 5 == 0 ? 255 : 0))
    }

    for n in Longest + 1
    {
        scope
        {
            var x, y: [Longest + 2 * Guard] u32
            widenBytes(a, x[Guard until Guard + n])
            widenBytesPlain(a, y[Guard until Guard + n])
            Swag.require(x == y)
        }
    }
}

#test
{
    var a: [Longest * 1] s8
    for i in cast(u64, Longest * 1)
    {
        a[i] = cast #wrap (s8, i * 73 + 128)
    }

    for n in Longest + 1
    {
        scope
        {
            var x, y: [Longest + 2 * Guard] s32
            widenSignedBytes(a, x[Guard until Guard + n])
            widenSignedBytesPlain(a, y[Guard until Guard + n])
            Swag.require(x == y)
        }
    }
}

#test
{
    var a: [Longest * 1] u16
    for i in cast(u64, Longest * 1)
    {
        a[i] = cast #wrap (u16, i * 24593 + 65535)
    }

    for n in Longest + 1
    {
        scope
        {
            var x, y: [Longest + 2 * Guard] u32
            widenWords(a, x[Guard until Guard + n])
            widenWordsPlain(a, y[Guard until Guard + n])
            Swag.require(x == y)
        }

        scope
        {
            var x, y: [Longest + 2 * Guard] u32
            squareWords(a, x[Guard until Guard + n])
            squareWordsPlain(a, y[Guard until Guard + n])
            Swag.require(x == y)
        }
    }
}

#test
{
    var a: [Longest * 1] s16
    for i in cast(u64, Longest * 1)
    {
        a[i] = cast #wrap (s16, i * 24593 + 32768)
    }

    for n in Longest + 1
    {
        scope
        {
            var x, y: [Longest + 2 * Guard] s32
            widenSignedWords(a, x[Guard until Guard + n])
            widenSignedWordsPlain(a, y[Guard until Guard + n])
            Swag.require(x == y)
        }
    }
}

#test
{
    var a: [Longest * 1] u16
    for i in cast(u64, Longest * 1)
    {
        a[i] = cast #wrap (u16, i * 24593 + 65535)
    }

    for n in Longest + 1
    {
        scope
        {
            var x, y: [Longest + 2 * Guard] f32
            scaleWords(a, x[Guard until Guard + n])
            scaleWordsPlain(a, y[Guard until Guard + n])
            Swag.require(x == y)
        }
    }
}

#test
{
    var a: [Longest * 1] s8
    for i in cast(u64, Longest * 1)
    {
        a[i] = cast #wrap (s8, i * 73 + 128)
    }

    for n in Longest + 1
    {
        scope
        {
            var x, y: [Longest + 2 * Guard] f32
            scaleSignedBytes(a, x[Guard until Guard + n])
            scaleSignedBytesPlain(a, y[Guard until Guard + n])
            Swag.require(x == y)
        }
    }
}

#test
{
    var a: [Longest * 1] u32
    for i in cast(u64, Longest * 1)
    {
        a[i] = cast #wrap (u32, i * 2654435761 + 255)
    }

    for n in Longest + 1
    {
        scope
        {
            var x, y: [Longest + 2 * Guard] u8
            lowBytes(a, x[Guard until Guard + n])
            lowBytesPlain(a, y[Guard until Guard + n])
            Swag.require(x == y)
        }

        scope
        {
            var x, y: [Longest + 2 * Guard] u8
            topBytes(a, x[Guard until Guard + n])
            topBytesPlain(a, y[Guard until Guard + n])
            Swag.require(x == y)
        }

        scope
        {
            var x, y: [Longest + 2 * Guard] u8
            wrapBytes(a, x[Guard until Guard + n])
            wrapBytesPlain(a, y[Guard until Guard + n])
            Swag.require(x == y)
        }

        scope
        {
            var x, y: [Longest + 2 * Guard] u8
            fillBytes(a, x[Guard until Guard + n])
            fillBytesPlain(a, y[Guard until Guard + n])
            Swag.require(x == y)
        }
    }
}

#test
{
    var a: [Longest * 1] u32
    for i in cast(u64, Longest * 1)
    {
        a[i] = cast #wrap (u32, i * 2654435761 + 255)
    }

    for n in Longest + 1
    {
        scope
        {
            var x, y: [Longest + 2 * Guard] u16
            wrapWords(a, x[Guard until Guard + n])
            wrapWordsPlain(a, y[Guard until Guard + n])
            Swag.require(x == y)
        }
    }
}

#test
{
    var a: [Longest * 1] s32
    for i in cast(u64, Longest * 1)
    {
        a[i] = cast #wrap (s32, i * 2654435761 + 0x7FFF_FFFF)
    }

    for n in Longest + 1
    {
        scope
        {
            var x, y: [Longest + 2 * Guard] s16
            signedWords(a, x[Guard until Guard + n])
            signedWordsPlain(a, y[Guard until Guard + n])
            Swag.require(x == y)
        }
    }
}

#test
{
    var a: [Longest * 3] u8
    for i in cast(u64, Longest * 3)
    {
        a[i] = cast #wrap (u8, i * 73 + (i % 5 == 0 ? 255 : 0))
    }

    for n in Longest + 1
    {
        scope
        {
            var x, y: [Longest + 2 * Guard] u8
            weighThree(a, x[Guard until Guard + n])
            weighThreePlain(a, y[Guard until Guard + n])
            Swag.require(x == y)
        }
    }
}

#test
{
    var a: [Longest * 4] u8
    for i in cast(u64, Longest * 4)
    {
        a[i] = cast #wrap (u8, i * 73 + (i % 5 == 0 ? 255 : 0))
    }

    for n in Longest + 1
    {
        scope
        {
            var x, y: [Longest + 2 * Guard] u16
            weighFour(a, x[Guard until Guard + n])
            weighFourPlain(a, y[Guard until Guard + n])
            Swag.require(x == y)
        }
    }
}

#test
{
    var a: [Longest * 2] u8
    for i in cast(u64, Longest * 2)
    {
        a[i] = cast #wrap (u8, i * 73 + (i % 5 == 0 ? 255 : 0))
    }

    for n in Longest + 1
    {
        scope
        {
            var x, y: [Longest + 2 * Guard] u32
            weighPairs(a, x[Guard until Guard + n])
            weighPairsPlain(a, y[Guard until Guard + n])
            Swag.require(x == y)
        }
    }
}

#test
{
    var a: [Longest * 3] u8
    for i in cast(u64, Longest * 3)
    {
        a[i] = cast #wrap (u8, i * 73 + (i % 5 == 0 ? 255 : 0))
    }

    for n in Longest + 1
    {
        scope
        {
            var x, y: [Longest + 2 * Guard] u32
            lastOfThree(a, x[Guard until Guard + n])
            lastOfThreePlain(a, y[Guard until Guard + n])
            Swag.require(x == y)
        }
    }
}

#test
{
    var a: [Longest * 3] u8
    for i in cast(u64, Longest * 3)
    {
        a[i] = cast #wrap (u8, i * 73 + (i % 5 == 0 ? 255 : 0))
    }

    for n in Longest + 1
    {
        scope
        {
            var x, y: [Longest + 2 * Guard] f32
            outerOfThree(a, x[Guard until Guard + n])
            outerOfThreePlain(a, y[Guard until Guard + n])
            Swag.require(x == y)
        }
    }
}

#test
{
    var a: [Longest * 1] u32
    for i in cast(u64, Longest * 1)
    {
        a[i] = cast #wrap (u32, i * 2654435761 + 255)
    }

    for n in Longest + 1
    {
        scope
        {
            var x, y: [Longest + 2 * Guard] f32
            convertWhole(a, x[Guard until Guard + n])
            convertWholePlain(a, y[Guard until Guard + n])
            Swag.require(x == y)
        }
    }
}

#test
{
    var a: [Longest * 1] s32
    for i in cast(u64, Longest * 1)
    {
        a[i] = cast #wrap (s32, i * 2654435761 + 0x7FFF_FFFF)
    }

    for n in Longest + 1
    {
        scope
        {
            var x, y: [Longest + 2 * Guard] f32
            convertSigned(a, x[Guard until Guard + n])
            convertSignedPlain(a, y[Guard until Guard + n])
            Swag.require(x == y)
        }
    }
}

#test
{
    var a: [Longest * 1] u8
    for i in cast(u64, Longest * 1)
    {
        a[i] = cast #wrap (u8, i * 73 + (i % 5 == 0 ? 255 : 0))
    }

    for n in Longest + 1
    {
        scope
        {
            var x, y: [Longest + 2 * Guard] u8
            averageBytes(a, x[Guard until Guard + n])
            averageBytesPlain(a, y[Guard until Guard + n])
            Swag.require(x == y)
        }

        scope
        {
            var x, y: [Longest + 2 * Guard] u8
            scaleSumOver(a, x[Guard until Guard + n])
            scaleSumOverPlain(a, y[Guard until Guard + n])
            Swag.require(x == y)
        }

        scope
        {
            var x, y: [Longest + 2 * Guard] u8
            scaleSignedOver(a, x[Guard until Guard + n])
            scaleSignedOverPlain(a, y[Guard until Guard + n])
            Swag.require(x == y)
        }

        scope
        {
            var x, y: [Longest + 2 * Guard] u8
            wrapDifference(a, x[Guard until Guard + n])
            wrapDifferencePlain(a, y[Guard until Guard + n])
            Swag.require(x == y)
        }
    }
}

#test
{
    var a: [Longest * 1] s8
    for i in cast(u64, Longest * 1)
    {
        a[i] = cast #wrap (s8, i * 73 + 128)
    }

    for n in Longest + 1
    {
        scope
        {
            var x, y: [Longest + 2 * Guard] s16
            scaledSignedBytes(a, x[Guard until Guard + n])
            scaledSignedBytesPlain(a, y[Guard until Guard + n])
            Swag.require(x == y)
        }
    }
}

#test
{
    var a: [Longest * 1] s8
    for i in cast(u64, Longest * 1)
    {
        a[i] = cast #wrap (s8, i * 73 + 128)
    }

    for n in Longest + 1
    {
        scope
        {
            var x, y: [Longest + 2 * Guard] s8
            flipSigned(a, x[Guard until Guard + n])
            flipSignedPlain(a, y[Guard until Guard + n])
            Swag.require(x == y)
        }
    }
}

#test
{
    var a: [Longest * 1] s16
    for i in cast(u64, Longest * 1)
    {
        a[i] = cast #wrap (s16, i * 24593 + 32768)
    }

    for n in Longest + 1
    {
        scope
        {
            var x, y: [Longest + 2 * Guard] s16
            clampBelow(a, x[Guard until Guard + n])
            clampBelowPlain(a, y[Guard until Guard + n])
            Swag.require(x == y)
        }

        scope
        {
            var x, y: [Longest + 2 * Guard] s16
            clampRange(a, x[Guard until Guard + n])
            clampRangePlain(a, y[Guard until Guard + n])
            Swag.require(x == y)
        }
    }
}

#test
{
    var a: [Longest * 4] u8
    for i in cast(u64, Longest * 4)
    {
        a[i] = cast #wrap (u8, i * 73 + (i % 5 == 0 ? 255 : 0))
    }

    for n in Longest + 1
    {
        scope
        {
            var x, y: [Longest + 2 * Guard] u32
            firstOfFour(a, x[Guard until Guard + n])
            firstOfFourPlain(a, y[Guard until Guard + n])
            Swag.require(x == y)
        }
    }
}

#test
{
    for shift in 80_u64
    {
        for n in [7_u64, 8, 31, 32, 40]
        {
            var x, y: [80] u32
            let xb = cast([*] u8, ref x[0])
            let yb = cast([*] u8, ref y[0])
            for i in 320
            {
                xb[i] = cast #wrap (u8, i * 7)
                yb[i] = xb[i]
            }

            spread(ref xb[shift * 3], ref x[20], n)
            spreadPlain(ref yb[shift * 3], ref y[20], n)
            Swag.require(x == y)
        }
    }
}

#test
{
    var a, b: [Longest] s16
    for i in cast(u64, Longest)
    {
        a[i] = cast #wrap (s16, i * 24593 + 32768)
        b[i] = i % 3 == 0 ? -32768 : cast #wrap (s16, i * 7919)
    }

    for n in Longest + 1
    {
        Swag.require(sumProducts(a[0 until n], b[0 until n]) == sumProductsPlain(a[0 until n], b[0 until n]))
    }
}

#test
{
    for shift in 160_u64
    {
        var x, y: [80] u32
        var p, q: [32] u32
        let xb = cast([*] u8, ref x[0])
        let yb = cast([*] u8, ref y[0])
        for i in 320_u64
        {
            xb[i] = cast #wrap (u8, i * 7)
            yb[i] = xb[i]
        }

        readAround(ref xb[shift], ref x[20], ref p[0], 32)
        readAroundPlain(ref yb[shift], ref y[20], ref q[0], 32)
        Swag.require(x == y)
        Swag.require(p == q)
    }
}

#test
{
    for first in 12_u64
    {
        for n in Longest + 1
        {
            var x, y: [Longest] u16
            for i in cast(u64, Longest)
            {
                x[i] = cast #wrap (u16, i * 24593 + 65535)
                y[i] = x[i]
            }

            fade(x[0 until n], first, 0xFFFF)
            fadePlain(y[0 until n], first, 0xFFFF)
            Swag.require(x == y)
        }
    }
}

#test
{
    for source in 40_u64
    {
        for target in 40_u64
        {
            var x, y: [110] u16
            for i in 110_u64
            {
                x[i] = cast #wrap (u16, i * 24593 + 65535)
                y[i] = x[i]
            }

            shiftWords(ref x[source], ref x[target], 66)
            shiftWordsPlain(ref y[source], ref y[target], 66)
            Swag.require(x == y)
        }
    }
}
