#global private
using Swag

// Sums of values computed from elements narrower than the register that adds them. Each loop is
// compared with its unoptimized twin, on every length up to a few packs past the widest one and on the
// extremes of both signs, where a lane too narrow for a product, a pair or a difference would show.

const Longest = 75

#[Swag.Optimize(true), Swag.NoInline]
func distances(a, b: [..] const u8)->u64
{
    var sum = 0_u64
    for i in Swag.min(a.count, b.count)
    {
        let d = cast(s32, a[i]) - cast(s32, b[i])
        sum += cast(u64, d < 0 ? -d : d)
    }

    return sum
}

#[Swag.Optimize(false), Swag.NoInline]
func distancesPlain(a, b: [..] const u8)->u64
{
    var sum = 0_u64
    for i in Swag.min(a.count, b.count)
    {
        let d = cast(s32, a[i]) - cast(s32, b[i])
        sum += cast(u64, d < 0 ? -d : d)
    }

    return sum
}

#[Swag.Optimize(true), Swag.NoInline]
func distancesNarrow(a, b: [..] const u8)->u32
{
    var sum = 0_u32
    for i in Swag.min(a.count, b.count)
    {
        let d = cast(s32, a[i]) - cast(s32, b[i])
        sum += cast(u32, d < 0 ? -d : d)
    }

    return sum
}

#[Swag.Optimize(false), Swag.NoInline]
func distancesNarrowPlain(a, b: [..] const u8)->u32
{
    var sum = 0_u32
    for i in Swag.min(a.count, b.count)
    {
        let d = cast(s32, a[i]) - cast(s32, b[i])
        sum += cast(u32, d < 0 ? -d : d)
    }

    return sum
}

#[Swag.Optimize(true), Swag.NoInline]
func distancesOrdered(a, b: [..] const u8)->u32
{
    var sum = 0_u32
    for i in Swag.min(a.count, b.count)
    {
        sum += a[i] > b[i] ? cast(u32, a[i]) - b[i] : cast(u32, b[i]) - a[i]
    }

    return sum
}

#[Swag.Optimize(false), Swag.NoInline]
func distancesOrderedPlain(a, b: [..] const u8)->u32
{
    var sum = 0_u32
    for i in Swag.min(a.count, b.count)
    {
        sum += a[i] > b[i] ? cast(u32, a[i]) - b[i] : cast(u32, b[i]) - a[i]
    }

    return sum
}

#[Swag.Optimize(true), Swag.NoInline]
func distancesSigned(a, b: [..] const s8)->u64
{
    var sum = 0_u64
    for i in Swag.min(a.count, b.count)
    {
        let d = cast(s32, a[i]) - cast(s32, b[i])
        sum += cast(u64, d > 0 ? d : -d)
    }

    return sum
}

#[Swag.Optimize(false), Swag.NoInline]
func distancesSignedPlain(a, b: [..] const s8)->u64
{
    var sum = 0_u64
    for i in Swag.min(a.count, b.count)
    {
        let d = cast(s32, a[i]) - cast(s32, b[i])
        sum += cast(u64, d > 0 ? d : -d)
    }

    return sum
}

#[Swag.Optimize(true), Swag.NoInline]
func distancesWord(a, b: [..] const u16)->u64
{
    var sum = 0_u64
    for i in Swag.min(a.count, b.count)
    {
        let d = cast(s32, a[i]) - cast(s32, b[i])
        sum += cast(u64, d < 0 ? -d : d)
    }

    return sum
}

#[Swag.Optimize(false), Swag.NoInline]
func distancesWordPlain(a, b: [..] const u16)->u64
{
    var sum = 0_u64
    for i in Swag.min(a.count, b.count)
    {
        let d = cast(s32, a[i]) - cast(s32, b[i])
        sum += cast(u64, d < 0 ? -d : d)
    }

    return sum
}

#[Swag.Optimize(true), Swag.NoInline]
func distancesSignedWord(a, b: [..] const s16)->u32
{
    var sum = 0_u32
    for i in Swag.min(a.count, b.count)
    {
        let d = cast(s32, a[i]) - cast(s32, b[i])
        sum += cast(u32, d < 0 ? -d : d)
    }

    return sum
}

#[Swag.Optimize(false), Swag.NoInline]
func distancesSignedWordPlain(a, b: [..] const s16)->u32
{
    var sum = 0_u32
    for i in Swag.min(a.count, b.count)
    {
        let d = cast(s32, a[i]) - cast(s32, b[i])
        sum += cast(u32, d < 0 ? -d : d)
    }

    return sum
}

#[Swag.Optimize(true), Swag.NoInline]
func negatedDistances(a, b: [..] const u8)->s64
{
    var sum = 0_s64
    for i in Swag.min(a.count, b.count)
    {
        let d = cast(s32, a[i]) - cast(s32, b[i])
        sum += d < 0 ? d : -d
    }

    return sum
}

#[Swag.Optimize(false), Swag.NoInline]
func negatedDistancesPlain(a, b: [..] const u8)->s64
{
    var sum = 0_s64
    for i in Swag.min(a.count, b.count)
    {
        let d = cast(s32, a[i]) - cast(s32, b[i])
        sum += d < 0 ? d : -d
    }

    return sum
}

#[Swag.Optimize(true), Swag.NoInline]
func squares(a, b: [..] const u8)->u32
{
    var sum = 0_u32
    for i in Swag.min(a.count, b.count)
    {
        let d = cast(s32, a[i]) - cast(s32, b[i])
        sum += cast(u32, d * d)
    }

    return sum
}

#[Swag.Optimize(false), Swag.NoInline]
func squaresPlain(a, b: [..] const u8)->u32
{
    var sum = 0_u32
    for i in Swag.min(a.count, b.count)
    {
        let d = cast(s32, a[i]) - cast(s32, b[i])
        sum += cast(u32, d * d)
    }

    return sum
}

#[Swag.Optimize(true), Swag.NoInline]
func squaresWide(a, b: [..] const u8)->s64
{
    var sum = 0_s64
    for i in Swag.min(a.count, b.count)
    {
        let d = cast(s32, a[i]) - cast(s32, b[i])
        sum += d * d
    }

    return sum
}

#[Swag.Optimize(false), Swag.NoInline]
func squaresWidePlain(a, b: [..] const u8)->s64
{
    var sum = 0_s64
    for i in Swag.min(a.count, b.count)
    {
        let d = cast(s32, a[i]) - cast(s32, b[i])
        sum += d * d
    }

    return sum
}

#[Swag.Optimize(true), Swag.NoInline]
func productsByte(a, b: [..] const u8)->u32
{
    var sum = 0_u32
    for i in Swag.min(a.count, b.count)
    {
        sum += cast(u32, a[i]) * b[i]
    }

    return sum
}

#[Swag.Optimize(false), Swag.NoInline]
func productsBytePlain(a, b: [..] const u8)->u32
{
    var sum = 0_u32
    for i in Swag.min(a.count, b.count)
    {
        sum += cast(u32, a[i]) * b[i]
    }

    return sum
}

#[Swag.Optimize(true), Swag.NoInline]
func productsSignedByte(a, b: [..] const s8)->s64
{
    var sum = 0_s64
    for i in Swag.min(a.count, b.count)
    {
        sum += cast(s32, a[i]) * b[i]
    }

    return sum
}

#[Swag.Optimize(false), Swag.NoInline]
func productsSignedBytePlain(a, b: [..] const s8)->s64
{
    var sum = 0_s64
    for i in Swag.min(a.count, b.count)
    {
        sum += cast(s32, a[i]) * b[i]
    }

    return sum
}

#[Swag.Optimize(true), Swag.NoInline]
func productsWord(a, b: [..] const s16)->s32
{
    var sum = 0_s32
    for i in Swag.min(a.count, b.count)
    {
        sum = sum + #wrap cast(s32, a[i]) * b[i]
    }

    return sum
}

#[Swag.Optimize(false), Swag.NoInline]
func productsWordPlain(a, b: [..] const s16)->s32
{
    var sum = 0_s32
    for i in Swag.min(a.count, b.count)
    {
        sum = sum + #wrap cast(s32, a[i]) * b[i]
    }

    return sum
}

#[Swag.Optimize(true), Swag.NoInline]
func productsWordWide(a, b: [..] const s16)->s64
{
    var sum = 0_s64
    for i in Swag.min(a.count, b.count)
    {
        sum += cast(s64, a[i]) * b[i]
    }

    return sum
}

#[Swag.Optimize(false), Swag.NoInline]
func productsWordWidePlain(a, b: [..] const s16)->s64
{
    var sum = 0_s64
    for i in Swag.min(a.count, b.count)
    {
        sum += cast(s64, a[i]) * b[i]
    }

    return sum
}

#[Swag.Optimize(true), Swag.NoInline]
func subtractedProducts(a, b: [..] const s16)->s64
{
    var sum = 0_s64
    for i in Swag.min(a.count, b.count)
    {
        sum -= cast(s64, a[i]) * b[i]
    }

    return sum
}

#[Swag.Optimize(false), Swag.NoInline]
func subtractedProductsPlain(a, b: [..] const s16)->s64
{
    var sum = 0_s64
    for i in Swag.min(a.count, b.count)
    {
        sum -= cast(s64, a[i]) * b[i]
    }

    return sum
}

#[Swag.Optimize(true), Swag.NoInline]
func productsUnsignedWord(a, b: [..] const u16)->u32
{
    var sum = 0_u32
    for i in Swag.min(a.count, b.count)
    {
        sum = sum + #wrap cast(u32, a[i]) * #wrap b[i]
    }

    return sum
}

#[Swag.Optimize(false), Swag.NoInline]
func productsUnsignedWordPlain(a, b: [..] const u16)->u32
{
    var sum = 0_u32
    for i in Swag.min(a.count, b.count)
    {
        sum = sum + #wrap cast(u32, a[i]) * #wrap b[i]
    }

    return sum
}

#[Swag.Optimize(true), Swag.NoInline]
func productsUnsignedWordWide(a, b: [..] const u16)->u64
{
    var sum = 0_u64
    for i in Swag.min(a.count, b.count)
    {
        sum += cast(u64, a[i]) * b[i]
    }

    return sum
}

#[Swag.Optimize(false), Swag.NoInline]
func productsUnsignedWordWidePlain(a, b: [..] const u16)->u64
{
    var sum = 0_u64
    for i in Swag.min(a.count, b.count)
    {
        sum += cast(u64, a[i]) * b[i]
    }

    return sum
}

#[Swag.Optimize(true), Swag.NoInline]
func productsDword(a, b: [..] const s32)->s64
{
    var sum = 0_s64
    for i in Swag.min(a.count, b.count)
    {
        sum = sum + #wrap cast(s64, a[i]) * b[i]
    }

    return sum
}

#[Swag.Optimize(false), Swag.NoInline]
func productsDwordPlain(a, b: [..] const s32)->s64
{
    var sum = 0_s64
    for i in Swag.min(a.count, b.count)
    {
        sum = sum + #wrap cast(s64, a[i]) * b[i]
    }

    return sum
}

#[Swag.Optimize(true), Swag.NoInline]
func productsUnsignedDword(a, b: [..] const u32)->u64
{
    var sum = 0_u64
    for i in Swag.min(a.count, b.count)
    {
        sum = sum + #wrap cast(u64, a[i]) * b[i]
    }

    return sum
}

#[Swag.Optimize(false), Swag.NoInline]
func productsUnsignedDwordPlain(a, b: [..] const u32)->u64
{
    var sum = 0_u64
    for i in Swag.min(a.count, b.count)
    {
        sum = sum + #wrap cast(u64, a[i]) * b[i]
    }

    return sum
}

#[Swag.Optimize(true), Swag.NoInline]
func sumByte(a, b: [..] const s8)->s32
{
    var sum = 0_s32
    for i in Swag.min(a.count, b.count)
    {
        sum += a[i] + cast(s32, b[i])
    }

    return sum
}

#[Swag.Optimize(false), Swag.NoInline]
func sumBytePlain(a, b: [..] const s8)->s32
{
    var sum = 0_s32
    for i in Swag.min(a.count, b.count)
    {
        sum += a[i] + cast(s32, b[i])
    }

    return sum
}

#[Swag.Optimize(true), Swag.NoInline]
func sumWord(a, b: [..] const s16)->s32
{
    var sum = 0_s32
    for i in Swag.min(a.count, b.count)
    {
        sum += a[i]
    }

    return sum
}

#[Swag.Optimize(false), Swag.NoInline]
func sumWordPlain(a, b: [..] const s16)->s32
{
    var sum = 0_s32
    for i in Swag.min(a.count, b.count)
    {
        sum += a[i]
    }

    return sum
}

#[Swag.Optimize(true), Swag.NoInline]
func sumWordWide(a, b: [..] const s16)->s64
{
    var sum = 0_s64
    for i in Swag.min(a.count, b.count)
    {
        sum -= b[i]
    }

    return sum
}

#[Swag.Optimize(false), Swag.NoInline]
func sumWordWidePlain(a, b: [..] const s16)->s64
{
    var sum = 0_s64
    for i in Swag.min(a.count, b.count)
    {
        sum -= b[i]
    }

    return sum
}

#[Swag.Optimize(true), Swag.NoInline]
func sumUnsignedWord(a, b: [..] const u16)->u64
{
    var sum = 0_u64
    for i in Swag.min(a.count, b.count)
    {
        sum += a[i]
    }

    return sum
}

#[Swag.Optimize(false), Swag.NoInline]
func sumUnsignedWordPlain(a, b: [..] const u16)->u64
{
    var sum = 0_u64
    for i in Swag.min(a.count, b.count)
    {
        sum += a[i]
    }

    return sum
}

#[Swag.Optimize(true), Swag.NoInline]
func sumDword(a, b: [..] const s32)->s64
{
    var sum = 0_s64
    for i in Swag.min(a.count, b.count)
    {
        sum += a[i]
    }

    return sum
}

#[Swag.Optimize(false), Swag.NoInline]
func sumDwordPlain(a, b: [..] const s32)->s64
{
    var sum = 0_s64
    for i in Swag.min(a.count, b.count)
    {
        sum += a[i]
    }

    return sum
}

#[Swag.Optimize(true), Swag.NoInline]
func sumUnsignedDword(a, b: [..] const u32)->u64
{
    var sum = 0_u64
    for i in Swag.min(a.count, b.count)
    {
        sum += b[i]
    }

    return sum
}

#[Swag.Optimize(false), Swag.NoInline]
func sumUnsignedDwordPlain(a, b: [..] const u32)->u64
{
    var sum = 0_u64
    for i in Swag.min(a.count, b.count)
    {
        sum += b[i]
    }

    return sum
}

#[Swag.Optimize(true), Swag.NoInline]
func weighted(a, b: [..] const u8)->u64
{
    var sum = 0_u64
    for i in Swag.min(a.count, b.count)
    {
        sum += (cast(u32, a[i]) * 77 + cast(u32, b[i]) * 150) >> 8
    }

    return sum
}

#[Swag.Optimize(false), Swag.NoInline]
func weightedPlain(a, b: [..] const u8)->u64
{
    var sum = 0_u64
    for i in Swag.min(a.count, b.count)
    {
        sum += (cast(u32, a[i]) * 77 + cast(u32, b[i]) * 150) >> 8
    }

    return sum
}

#[Swag.Optimize(true), Swag.NoInline]
func scaled(a, b: [..] const s16)->s64
{
    var sum = 0_s64
    for i in Swag.min(a.count, b.count)
    {
        sum += (cast(s32, a[i]) * 3 - b[i]) >> 2
    }

    return sum
}

#[Swag.Optimize(false), Swag.NoInline]
func scaledPlain(a, b: [..] const s16)->s64
{
    var sum = 0_s64
    for i in Swag.min(a.count, b.count)
    {
        sum += (cast(s32, a[i]) * 3 - b[i]) >> 2
    }

    return sum
}

#test
{
    let u8Edges  = [0_u8, 255, 1, 128, 127, 254, 3]
    let s8Edges  = [0_s8, 127, -128, -1, 1, -127, 64]
    let u16Edges = [0_u16, 65535, 1, 32768, 32767, 65534, 300]
    let s16Edges = [-32768_s16, -32768, 32767, -1, 0, 1, -32767, 300]
    let s32Edges = [-2147483648_s32, 2147483647, 0, -1, 1, 65536, -65537]
    let u32Edges = [4294967295_u32, 0, 1, 2147483648, 2147483647, 65536, 3]
    var u8A, u8B:   [Longest] u8
    var s8A, s8B:   [Longest] s8
    var u16A, u16B: [Longest] u16
    var s16A, s16B: [Longest] s16
    var s32A, s32B: [Longest] s32
    var u32A, u32B: [Longest] u32

    for rotation in 9
    {
        for i in Longest
        {
            u8A[i]  = u8Edges[(i / (rotation + 1)) % u8Edges.count]
            u8B[i]  = u8Edges[(i * rotation + rotation / 3) % u8Edges.count]
            s8A[i]  = s8Edges[(i / (rotation + 1)) % s8Edges.count]
            s8B[i]  = s8Edges[(i * rotation + rotation / 3) % s8Edges.count]
            u16A[i] = u16Edges[(i / (rotation + 1)) % u16Edges.count]
            u16B[i] = u16Edges[(i * rotation + rotation / 3) % u16Edges.count]
            s16A[i] = s16Edges[(i / (rotation + 1)) % s16Edges.count]
            s16B[i] = s16Edges[(i * rotation + rotation / 3) % s16Edges.count]
            s32A[i] = s32Edges[(i / (rotation + 1)) % s32Edges.count]
            s32B[i] = s32Edges[(i * rotation + rotation / 3) % s32Edges.count]
            u32A[i] = u32Edges[(i / (rotation + 1)) % u32Edges.count]
            u32B[i] = u32Edges[(i * rotation + rotation / 3) % u32Edges.count]
        }

        for count in Longest + 1
        {
            Swag.require(distances(u8A[0 until count], u8B[0 until count]) == distancesPlain(u8A[0 until count], u8B[0 until count]))
            Swag.require(distancesNarrow(u8A[0 until count], u8B[0 until count]) == distancesNarrowPlain(u8A[0 until count], u8B[0 until count]))
            Swag.require(distancesOrdered(u8A[0 until count], u8B[0 until count]) == distancesOrderedPlain(u8A[0 until count], u8B[0 until count]))
            Swag.require(distancesSigned(s8A[0 until count], s8B[0 until count]) == distancesSignedPlain(s8A[0 until count], s8B[0 until count]))
            Swag.require(distancesWord(u16A[0 until count], u16B[0 until count]) == distancesWordPlain(u16A[0 until count], u16B[0 until count]))
            Swag.require(distancesSignedWord(s16A[0 until count], s16B[0 until count]) == distancesSignedWordPlain(s16A[0 until count], s16B[0 until count]))
            Swag.require(negatedDistances(u8A[0 until count], u8B[0 until count]) == negatedDistancesPlain(u8A[0 until count], u8B[0 until count]))
            Swag.require(squares(u8A[0 until count], u8B[0 until count]) == squaresPlain(u8A[0 until count], u8B[0 until count]))
            Swag.require(squaresWide(u8A[0 until count], u8B[0 until count]) == squaresWidePlain(u8A[0 until count], u8B[0 until count]))
            Swag.require(productsByte(u8A[0 until count], u8B[0 until count]) == productsBytePlain(u8A[0 until count], u8B[0 until count]))
            Swag.require(productsSignedByte(s8A[0 until count], s8B[0 until count]) == productsSignedBytePlain(s8A[0 until count], s8B[0 until count]))
            Swag.require(productsWord(s16A[0 until count], s16B[0 until count]) == productsWordPlain(s16A[0 until count], s16B[0 until count]))
            Swag.require(productsWordWide(s16A[0 until count], s16B[0 until count]) == productsWordWidePlain(s16A[0 until count], s16B[0 until count]))
            Swag.require(subtractedProducts(s16A[0 until count], s16B[0 until count]) == subtractedProductsPlain(s16A[0 until count], s16B[0 until count]))
            Swag.require(productsUnsignedWord(u16A[0 until count], u16B[0 until count]) == productsUnsignedWordPlain(u16A[0 until count], u16B[0 until count]))
            Swag.require(productsUnsignedWordWide(u16A[0 until count], u16B[0 until count]) == productsUnsignedWordWidePlain(u16A[0 until count], u16B[0 until count]))
            Swag.require(productsDword(s32A[0 until count], s32B[0 until count]) == productsDwordPlain(s32A[0 until count], s32B[0 until count]))
            Swag.require(productsUnsignedDword(u32A[0 until count], u32B[0 until count]) == productsUnsignedDwordPlain(u32A[0 until count], u32B[0 until count]))
            Swag.require(sumByte(s8A[0 until count], s8B[0 until count]) == sumBytePlain(s8A[0 until count], s8B[0 until count]))
            Swag.require(sumWord(s16A[0 until count], s16B[0 until count]) == sumWordPlain(s16A[0 until count], s16B[0 until count]))
            Swag.require(sumWordWide(s16A[0 until count], s16B[0 until count]) == sumWordWidePlain(s16A[0 until count], s16B[0 until count]))
            Swag.require(sumUnsignedWord(u16A[0 until count], u16B[0 until count]) == sumUnsignedWordPlain(u16A[0 until count], u16B[0 until count]))
            Swag.require(sumDword(s32A[0 until count], s32B[0 until count]) == sumDwordPlain(s32A[0 until count], s32B[0 until count]))
            Swag.require(sumUnsignedDword(u32A[0 until count], u32B[0 until count]) == sumUnsignedDwordPlain(u32A[0 until count], u32B[0 until count]))
            Swag.require(weighted(u8A[0 until count], u8B[0 until count]) == weightedPlain(u8A[0 until count], u8B[0 until count]))
            Swag.require(scaled(s16A[0 until count], s16B[0 until count]) == scaledPlain(s16A[0 until count], s16B[0 until count]))
        }
    }
}
