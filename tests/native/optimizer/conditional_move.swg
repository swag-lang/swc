#global private

// Integer selects lower to a compare and a conditional move instead of a
// branch: a ternary, a select with constant arms, a nested clamp, and the
// same shapes inside a loop. The arm of a select that reads memory the
// condition guards must keep its branch, or the load would run on the path
// that never reaches it.

#[Swag.Optimize(true)]
func selectMin(a, b: s32)->s32 => a < b ? a : b

#[Swag.Optimize(true)]
func selectMaxU64(a, b: u64)->u64 => a > b ? a : b

#[Swag.Optimize(true)]
func selectConstant(flag: bool)->s32 => flag ? 7 : 9

#[Swag.Optimize(true)]
func clampByte(v: s32)->s32 => v < 0 ? 0 : (v > 255 ? 255 : v)

#[Swag.Optimize(true)]
func selectGuardedLoad(buf: [*] s32, i, n: u64)->s32 => i < n ? buf[i] : -1

#[Swag.Optimize(true)]
func selectWithArithmetic(a, b: s32)->s32 => a < b ? a + 1 : b * 2

#[Swag.Optimize(true)]
func clampLoop(dst: [*] u8, src: [*] s32, n: u64)
{
    for i in 0 until n
    {
        var v = src[i]
        v      = v < 0 ? 0 : (v > 255 ? 255 : v)
        dst[i] = cast(u8, v)
    }
}

// The same selects written as early returns: each `if … { return }` is a
// triangle whose body ends the function, and the chain folds into one
// return fed by conditional moves.
#[Swag.Optimize(true)]
func clampEarly(v, lo, hi: s32)->s32
{
    if v < lo
    {
        return lo
    }
    if v > hi
    {
        return hi
    }
    return v
}

#[Swag.Optimize(true)]
func absEarly(v: s32)->s32
{
    if v < 0
    {
        return -v
    }
    return v
}

#[Swag.Optimize(true)]
func selectEarlyConstant(count: u64)->u64
{
    if count == 0
    {
        return 1
    }
    return count * 2
}

#[Swag.Optimize(true)]
func absDiffSum(a, b: [*] s32, n: u64)->s64
{
    var sum = 0_s64
    for i in 0 until n
    {
        let d = a[i] - b[i]
        sum += d < 0 ? -d : d
    }

    return sum
}

// A branch over several copies selects them all on one condition: the
// smaller child of a heap node hands over its index and its value together.
#[Swag.Optimize(true)]
func smallerChild(heap: [*] u64, l, n: u64)->u64
{
    let r      = l + 1
    var m      = l
    var childD = heap[l]
    if r < n
    {
        let rightD = heap[r]
        if rightD < childD
        {
            m      = r
            childD = rightD
        }
    }

    return m * 1000 + childD
}

#test
{
    Swag.require(selectMin(3, 5) == 3)
    Swag.require(selectMin(5, 3) == 3)
    Swag.require(selectMin(-7, 7) == -7)
    Swag.require(selectMaxU64(3, 5) == 5)
    Swag.require(selectMaxU64(0xFFFF_FFFF_FFFF_FFFF, 5) == 0xFFFF_FFFF_FFFF_FFFF)
    Swag.require(selectConstant(true) == 7)
    Swag.require(selectConstant(false) == 9)
    Swag.require(clampByte(-5) == 0)
    Swag.require(clampByte(300) == 255)
    Swag.require(clampByte(77) == 77)
    var cells: [2] s32 = [42, 43]
    Swag.require(selectGuardedLoad(ref cells[0], 1, 2) == 43)
    Swag.require(selectGuardedLoad(ref cells[0], 0x7FFF_FFFF_FFFF, 2) == -1)
    Swag.require(selectWithArithmetic(1, 2) == 2)
    Swag.require(selectWithArithmetic(5, 2) == 4)

    var src: [4] s32 = [-5, 10, 300, 255]
    var dst: [4] u8
    clampLoop(ref dst[0], ref src[0], 4)
    Swag.require(dst[0] == 0 and dst[1] == 10 and dst[2] == 255 and dst[3] == 255)

    var a: [4] s32 = [1, 9, -3, 4]
    var b: [4] s32 = [4, 2, 3, 4]
    Swag.require(absDiffSum(ref a[0], ref b[0], 4) == 3 + 7 + 6 + 0)

    Swag.require(clampEarly(-5, 0, 10) == 0)
    Swag.require(clampEarly(50, 0, 10) == 10)
    Swag.require(clampEarly(5, 0, 10) == 5)
    Swag.require(clampEarly(-2147483648, -10, 10) == -10)
    Swag.require(absEarly(-3) == 3)
    Swag.require(absEarly(4) == 4)
    Swag.require(absEarly(0) == 0)
    Swag.require(selectEarlyConstant(0) == 1)
    Swag.require(selectEarlyConstant(21) == 42)

    var heap: [4] u64 = [5, 3, 4, 4]
    Swag.require(smallerChild(ref heap[0], 0, 4) == 1003)
    Swag.require(smallerChild(ref heap[0], 0, 1) == 5)
    Swag.require(smallerChild(ref heap[0], 1, 4) == 1003)
    Swag.require(smallerChild(ref heap[0], 2, 4) == 2004)
}
