#global private
using Swag

// Whether an addition or a subtraction wrapped is the carry it leaves in the flags: the comparison
// that asks for it reads them, and a carry added to another value is an addition with carry. Each
// function runs next to its unoptimized twin.

#[Swag.Optimize(true), Swag.NoInline]
func sumBelowLeft(a, b: u64, o: [*] u64)->u64
{
    let s = a + #wrap b
    o[0] = s
    return s < a ? 1 : 0
}

#[Swag.Optimize(false), Swag.NoInline]
func sumBelowLeftPlain(a, b: u64, o: [*] u64)->u64
{
    let s = a + #wrap b
    o[0] = s
    return s < a ? 1 : 0
}

#[Swag.Optimize(true), Swag.NoInline]
func sumBelowRight(a, b: u64, o: [*] u64)->u64
{
    let s = a + #wrap b
    o[0] = s
    return s < b ? 1 : 0
}

#[Swag.Optimize(false), Swag.NoInline]
func sumBelowRightPlain(a, b: u64, o: [*] u64)->u64
{
    let s = a + #wrap b
    o[0] = s
    return s < b ? 1 : 0
}

#[Swag.Optimize(true), Swag.NoInline]
func rightAboveSum(a, b: u64, o: [*] u64)->u64
{
    let s = a + #wrap b
    o[0] = s
    return b > s ? 1 : 0
}

#[Swag.Optimize(false), Swag.NoInline]
func rightAboveSumPlain(a, b: u64, o: [*] u64)->u64
{
    let s = a + #wrap b
    o[0] = s
    return b > s ? 1 : 0
}

#[Swag.Optimize(true), Swag.NoInline]
func sumNotBelow(a, b: u64, o: [*] u64)->u64
{
    let s = a + #wrap b
    o[0] = s
    return s >= b ? 1 : 0
}

#[Swag.Optimize(false), Swag.NoInline]
func sumNotBelowPlain(a, b: u64, o: [*] u64)->u64
{
    let s = a + #wrap b
    o[0] = s
    return s >= b ? 1 : 0
}

#[Swag.Optimize(true), Swag.NoInline]
func rightNotAboveSum(a, b: u64, o: [*] u64)->u64
{
    let s = a + #wrap b
    o[0] = s
    return b <= s ? 1 : 0
}

#[Swag.Optimize(false), Swag.NoInline]
func rightNotAboveSumPlain(a, b: u64, o: [*] u64)->u64
{
    let s = a + #wrap b
    o[0] = s
    return b <= s ? 1 : 0
}

#[Swag.Optimize(true), Swag.NoInline]
func sumAboveRight(a, b: u64, o: [*] u64)->u64
{
    let s = a + #wrap b
    o[0] = s
    return s > b ? 1 : 0
}

#[Swag.Optimize(false), Swag.NoInline]
func sumAboveRightPlain(a, b: u64, o: [*] u64)->u64
{
    let s = a + #wrap b
    o[0] = s
    return s > b ? 1 : 0
}

#[Swag.Optimize(true), Swag.NoInline]
func sumEqualsRight(a, b: u64, o: [*] u64)->u64
{
    let s = a + #wrap b
    o[0] = s
    return s == b ? 1 : 0
}

#[Swag.Optimize(false), Swag.NoInline]
func sumEqualsRightPlain(a, b: u64, o: [*] u64)->u64
{
    let s = a + #wrap b
    o[0] = s
    return s == b ? 1 : 0
}

#[Swag.Optimize(true), Swag.NoInline]
func borrow(a, b: u64, o: [*] u64)->u64
{
    let d = a - #wrap b
    o[0] = d
    return a < b ? 1 : 0
}

#[Swag.Optimize(false), Swag.NoInline]
func borrowPlain(a, b: u64, o: [*] u64)->u64
{
    let d = a - #wrap b
    o[0] = d
    return a < b ? 1 : 0
}

#[Swag.Optimize(true), Swag.NoInline]
func borrowMirrored(a, b: u64, o: [*] u64)->u64
{
    let d = a - #wrap b
    o[0] = d
    return b > a ? 1 : 0
}

#[Swag.Optimize(false), Swag.NoInline]
func borrowMirroredPlain(a, b: u64, o: [*] u64)->u64
{
    let d = a - #wrap b
    o[0] = d
    return b > a ? 1 : 0
}

#[Swag.Optimize(true), Swag.NoInline]
func differenceAboveLeft(a, b: u64, o: [*] u64)->u64
{
    let d = a - #wrap b
    o[0] = d
    return d > a ? 1 : 0
}

#[Swag.Optimize(false), Swag.NoInline]
func differenceAboveLeftPlain(a, b: u64, o: [*] u64)->u64
{
    let d = a - #wrap b
    o[0] = d
    return d > a ? 1 : 0
}

#[Swag.Optimize(true), Swag.NoInline]
func differenceNotAboveLeft(a, b: u64, o: [*] u64)->u64
{
    let d = a - #wrap b
    o[0] = d
    return a >= d ? 1 : 0
}

#[Swag.Optimize(false), Swag.NoInline]
func differenceNotAboveLeftPlain(a, b: u64, o: [*] u64)->u64
{
    let d = a - #wrap b
    o[0] = d
    return a >= d ? 1 : 0
}

#[Swag.Optimize(true), Swag.NoInline]
func differenceBelowRight(a, b: u64, o: [*] u64)->u64
{
    let d = a - #wrap b
    o[0] = d
    return d < b ? 1 : 0
}

#[Swag.Optimize(false), Swag.NoInline]
func differenceBelowRightPlain(a, b: u64, o: [*] u64)->u64
{
    let d = a - #wrap b
    o[0] = d
    return d < b ? 1 : 0
}

#[Swag.Optimize(true), Swag.NoInline]
func signedOrder(a, b: u64, o: [*] u64)->u64
{
    let d = a - #wrap b
    o[0] = d
    return cast #bit (s64, a) < cast #bit (s64, b) ? 1 : 0
}

#[Swag.Optimize(false), Swag.NoInline]
func signedOrderPlain(a, b: u64, o: [*] u64)->u64
{
    let d = a - #wrap b
    o[0] = d
    return cast #bit (s64, a) < cast #bit (s64, b) ? 1 : 0
}

#[Swag.Optimize(true), Swag.NoInline]
func signedOrderMirrored(a, b: u64, o: [*] u64)->u64
{
    let d = a - #wrap b
    o[0] = d
    return cast #bit (s64, b) >= cast #bit (s64, a) ? 1 : 0
}

#[Swag.Optimize(false), Swag.NoInline]
func signedOrderMirroredPlain(a, b: u64, o: [*] u64)->u64
{
    let d = a - #wrap b
    o[0] = d
    return cast #bit (s64, b) >= cast #bit (s64, a) ? 1 : 0
}

#[Swag.Optimize(true), Swag.NoInline]
func equalAfterDifference(a, b: u64, o: [*] u64)->u64
{
    let d = a - #wrap b
    o[0] = d
    return a == b ? 1 : 0
}

#[Swag.Optimize(false), Swag.NoInline]
func equalAfterDifferencePlain(a, b: u64, o: [*] u64)->u64
{
    let d = a - #wrap b
    o[0] = d
    return a == b ? 1 : 0
}

#[Swag.Optimize(true), Swag.NoInline]
func absoluteDifference(a, b: u64, o: [*] u64)->u64
{
    discard o
    let d = a - #wrap b
    return a < b ? b - a : d
}

#[Swag.Optimize(false), Swag.NoInline]
func absoluteDifferencePlain(a, b: u64, o: [*] u64)->u64
{
    discard o
    let d = a - #wrap b
    return a < b ? b - a : d
}

#[Swag.Optimize(true), Swag.NoInline]
func saturatedSum(a, b: u64, o: [*] u64)->u64
{
    discard o
    let s = a + #wrap b
    return s < b ? Swag.U64.Max : s
}

#[Swag.Optimize(false), Swag.NoInline]
func saturatedSumPlain(a, b: u64, o: [*] u64)->u64
{
    discard o
    let s = a + #wrap b
    return s < b ? Swag.U64.Max : s
}

#[Swag.Optimize(true), Swag.NoInline]
func saturatedDifference(a, b: u64, o: [*] u64)->u64
{
    discard o
    let d = a - #wrap b
    return a < b ? 0 : d
}

#[Swag.Optimize(false), Swag.NoInline]
func saturatedDifferencePlain(a, b: u64, o: [*] u64)->u64
{
    discard o
    let d = a - #wrap b
    return a < b ? 0 : d
}

#[Swag.Optimize(true), Swag.NoInline]
func branchOnCarry(a, b: u64, o: [*] u64)->u64
{
    let s = a + #wrap b
    o[0] = s
    if s < b
    {
        o[1] = s ^ 21
        return 5
    }
    return s
}

#[Swag.Optimize(false), Swag.NoInline]
func branchOnCarryPlain(a, b: u64, o: [*] u64)->u64
{
    let s = a + #wrap b
    o[0] = s
    if s < b
    {
        o[1] = s ^ 21
        return 5
    }
    return s
}

#[Swag.Optimize(true), Swag.NoInline]
func reduceModulo(a, b: u64, o: [*] u64)->u64
{
    discard b, o
    let d = a - #wrap 1000
    return a >= 1000 ? d : a
}

#[Swag.Optimize(false), Swag.NoInline]
func reduceModuloPlain(a, b: u64, o: [*] u64)->u64
{
    discard b, o
    let d = a - #wrap 1000
    return a >= 1000 ? d : a
}

#[Swag.Optimize(true), Swag.NoInline]
func carryAdded(a, b: u64, o: [*] u64)->u64
{
    let s = a + #wrap b
    let c = s < b ? 1_u64 : 0_u64
    o[0] = s
    return (a ^ b) + #wrap c
}

#[Swag.Optimize(false), Swag.NoInline]
func carryAddedPlain(a, b: u64, o: [*] u64)->u64
{
    let s = a + #wrap b
    let c = s < b ? 1_u64 : 0_u64
    o[0] = s
    return (a ^ b) + #wrap c
}

#[Swag.Optimize(true), Swag.NoInline]
func carrySubtracted(a, b: u64, o: [*] u64)->u64
{
    let s = a + #wrap b
    let c = s < b ? 1_u64 : 0_u64
    o[0] = s
    return (a ^ b) - #wrap c
}

#[Swag.Optimize(false), Swag.NoInline]
func carrySubtractedPlain(a, b: u64, o: [*] u64)->u64
{
    let s = a + #wrap b
    let c = s < b ? 1_u64 : 0_u64
    o[0] = s
    return (a ^ b) - #wrap c
}

#[Swag.Optimize(true), Swag.NoInline]
func absenceAdded(a, b: u64, o: [*] u64)->u64
{
    let s = a + #wrap b
    let c = s >= b ? 1_u64 : 0_u64
    o[0] = s
    return (a ^ b) + #wrap c
}

#[Swag.Optimize(false), Swag.NoInline]
func absenceAddedPlain(a, b: u64, o: [*] u64)->u64
{
    let s = a + #wrap b
    let c = s >= b ? 1_u64 : 0_u64
    o[0] = s
    return (a ^ b) + #wrap c
}

#[Swag.Optimize(true), Swag.NoInline]
func absenceSubtracted(a, b: u64, o: [*] u64)->u64
{
    let s = a + #wrap b
    let c = s >= b ? 1_u64 : 0_u64
    o[0] = s
    return (a ^ b) - #wrap c
}

#[Swag.Optimize(false), Swag.NoInline]
func absenceSubtractedPlain(a, b: u64, o: [*] u64)->u64
{
    let s = a + #wrap b
    let c = s >= b ? 1_u64 : 0_u64
    o[0] = s
    return (a ^ b) - #wrap c
}

#[Swag.Optimize(true), Swag.NoInline]
func carryKept(a, b: u64, o: [*] u64)->u64
{
    let s = a + #wrap b
    let c = s < b ? 1_u64 : 0_u64
    o[0] = s
    o[1] = c
    return (a ^ b) + #wrap c
}

#[Swag.Optimize(false), Swag.NoInline]
func carryKeptPlain(a, b: u64, o: [*] u64)->u64
{
    let s = a + #wrap b
    let c = s < b ? 1_u64 : 0_u64
    o[0] = s
    o[1] = c
    return (a ^ b) + #wrap c
}

#[Swag.Optimize(true), Swag.NoInline]
func sumBelowLeft32(a, b: u32, o: [*] u32)->u32
{
    let s = a + #wrap b
    o[0] = s
    return s < a ? 1 : 0
}

#[Swag.Optimize(false), Swag.NoInline]
func sumBelowLeft32Plain(a, b: u32, o: [*] u32)->u32
{
    let s = a + #wrap b
    o[0] = s
    return s < a ? 1 : 0
}

#[Swag.Optimize(true), Swag.NoInline]
func sumBelowRight32(a, b: u32, o: [*] u32)->u32
{
    let s = a + #wrap b
    o[0] = s
    return s < b ? 1 : 0
}

#[Swag.Optimize(false), Swag.NoInline]
func sumBelowRight32Plain(a, b: u32, o: [*] u32)->u32
{
    let s = a + #wrap b
    o[0] = s
    return s < b ? 1 : 0
}

#[Swag.Optimize(true), Swag.NoInline]
func rightAboveSum32(a, b: u32, o: [*] u32)->u32
{
    let s = a + #wrap b
    o[0] = s
    return b > s ? 1 : 0
}

#[Swag.Optimize(false), Swag.NoInline]
func rightAboveSum32Plain(a, b: u32, o: [*] u32)->u32
{
    let s = a + #wrap b
    o[0] = s
    return b > s ? 1 : 0
}

#[Swag.Optimize(true), Swag.NoInline]
func sumNotBelow32(a, b: u32, o: [*] u32)->u32
{
    let s = a + #wrap b
    o[0] = s
    return s >= b ? 1 : 0
}

#[Swag.Optimize(false), Swag.NoInline]
func sumNotBelow32Plain(a, b: u32, o: [*] u32)->u32
{
    let s = a + #wrap b
    o[0] = s
    return s >= b ? 1 : 0
}

#[Swag.Optimize(true), Swag.NoInline]
func rightNotAboveSum32(a, b: u32, o: [*] u32)->u32
{
    let s = a + #wrap b
    o[0] = s
    return b <= s ? 1 : 0
}

#[Swag.Optimize(false), Swag.NoInline]
func rightNotAboveSum32Plain(a, b: u32, o: [*] u32)->u32
{
    let s = a + #wrap b
    o[0] = s
    return b <= s ? 1 : 0
}

#[Swag.Optimize(true), Swag.NoInline]
func sumAboveRight32(a, b: u32, o: [*] u32)->u32
{
    let s = a + #wrap b
    o[0] = s
    return s > b ? 1 : 0
}

#[Swag.Optimize(false), Swag.NoInline]
func sumAboveRight32Plain(a, b: u32, o: [*] u32)->u32
{
    let s = a + #wrap b
    o[0] = s
    return s > b ? 1 : 0
}

#[Swag.Optimize(true), Swag.NoInline]
func sumEqualsRight32(a, b: u32, o: [*] u32)->u32
{
    let s = a + #wrap b
    o[0] = s
    return s == b ? 1 : 0
}

#[Swag.Optimize(false), Swag.NoInline]
func sumEqualsRight32Plain(a, b: u32, o: [*] u32)->u32
{
    let s = a + #wrap b
    o[0] = s
    return s == b ? 1 : 0
}

#[Swag.Optimize(true), Swag.NoInline]
func borrow32(a, b: u32, o: [*] u32)->u32
{
    let d = a - #wrap b
    o[0] = d
    return a < b ? 1 : 0
}

#[Swag.Optimize(false), Swag.NoInline]
func borrow32Plain(a, b: u32, o: [*] u32)->u32
{
    let d = a - #wrap b
    o[0] = d
    return a < b ? 1 : 0
}

#[Swag.Optimize(true), Swag.NoInline]
func borrowMirrored32(a, b: u32, o: [*] u32)->u32
{
    let d = a - #wrap b
    o[0] = d
    return b > a ? 1 : 0
}

#[Swag.Optimize(false), Swag.NoInline]
func borrowMirrored32Plain(a, b: u32, o: [*] u32)->u32
{
    let d = a - #wrap b
    o[0] = d
    return b > a ? 1 : 0
}

#[Swag.Optimize(true), Swag.NoInline]
func differenceAboveLeft32(a, b: u32, o: [*] u32)->u32
{
    let d = a - #wrap b
    o[0] = d
    return d > a ? 1 : 0
}

#[Swag.Optimize(false), Swag.NoInline]
func differenceAboveLeft32Plain(a, b: u32, o: [*] u32)->u32
{
    let d = a - #wrap b
    o[0] = d
    return d > a ? 1 : 0
}

#[Swag.Optimize(true), Swag.NoInline]
func differenceNotAboveLeft32(a, b: u32, o: [*] u32)->u32
{
    let d = a - #wrap b
    o[0] = d
    return a >= d ? 1 : 0
}

#[Swag.Optimize(false), Swag.NoInline]
func differenceNotAboveLeft32Plain(a, b: u32, o: [*] u32)->u32
{
    let d = a - #wrap b
    o[0] = d
    return a >= d ? 1 : 0
}

#[Swag.Optimize(true), Swag.NoInline]
func differenceBelowRight32(a, b: u32, o: [*] u32)->u32
{
    let d = a - #wrap b
    o[0] = d
    return d < b ? 1 : 0
}

#[Swag.Optimize(false), Swag.NoInline]
func differenceBelowRight32Plain(a, b: u32, o: [*] u32)->u32
{
    let d = a - #wrap b
    o[0] = d
    return d < b ? 1 : 0
}

#[Swag.Optimize(true), Swag.NoInline]
func signedOrder32(a, b: u32, o: [*] u32)->u32
{
    let d = a - #wrap b
    o[0] = d
    return cast #bit (s32, a) < cast #bit (s32, b) ? 1 : 0
}

#[Swag.Optimize(false), Swag.NoInline]
func signedOrder32Plain(a, b: u32, o: [*] u32)->u32
{
    let d = a - #wrap b
    o[0] = d
    return cast #bit (s32, a) < cast #bit (s32, b) ? 1 : 0
}

#[Swag.Optimize(true), Swag.NoInline]
func signedOrderMirrored32(a, b: u32, o: [*] u32)->u32
{
    let d = a - #wrap b
    o[0] = d
    return cast #bit (s32, b) >= cast #bit (s32, a) ? 1 : 0
}

#[Swag.Optimize(false), Swag.NoInline]
func signedOrderMirrored32Plain(a, b: u32, o: [*] u32)->u32
{
    let d = a - #wrap b
    o[0] = d
    return cast #bit (s32, b) >= cast #bit (s32, a) ? 1 : 0
}

#[Swag.Optimize(true), Swag.NoInline]
func equalAfterDifference32(a, b: u32, o: [*] u32)->u32
{
    let d = a - #wrap b
    o[0] = d
    return a == b ? 1 : 0
}

#[Swag.Optimize(false), Swag.NoInline]
func equalAfterDifference32Plain(a, b: u32, o: [*] u32)->u32
{
    let d = a - #wrap b
    o[0] = d
    return a == b ? 1 : 0
}

#[Swag.Optimize(true), Swag.NoInline]
func absoluteDifference32(a, b: u32, o: [*] u32)->u32
{
    discard o
    let d = a - #wrap b
    return a < b ? b - a : d
}

#[Swag.Optimize(false), Swag.NoInline]
func absoluteDifference32Plain(a, b: u32, o: [*] u32)->u32
{
    discard o
    let d = a - #wrap b
    return a < b ? b - a : d
}

#[Swag.Optimize(true), Swag.NoInline]
func saturatedSum32(a, b: u32, o: [*] u32)->u32
{
    discard o
    let s = a + #wrap b
    return s < b ? Swag.U32.Max : s
}

#[Swag.Optimize(false), Swag.NoInline]
func saturatedSum32Plain(a, b: u32, o: [*] u32)->u32
{
    discard o
    let s = a + #wrap b
    return s < b ? Swag.U32.Max : s
}

#[Swag.Optimize(true), Swag.NoInline]
func saturatedDifference32(a, b: u32, o: [*] u32)->u32
{
    discard o
    let d = a - #wrap b
    return a < b ? 0 : d
}

#[Swag.Optimize(false), Swag.NoInline]
func saturatedDifference32Plain(a, b: u32, o: [*] u32)->u32
{
    discard o
    let d = a - #wrap b
    return a < b ? 0 : d
}

#[Swag.Optimize(true), Swag.NoInline]
func branchOnCarry32(a, b: u32, o: [*] u32)->u32
{
    let s = a + #wrap b
    o[0] = s
    if s < b
    {
        o[1] = s ^ 21
        return 5
    }
    return s
}

#[Swag.Optimize(false), Swag.NoInline]
func branchOnCarry32Plain(a, b: u32, o: [*] u32)->u32
{
    let s = a + #wrap b
    o[0] = s
    if s < b
    {
        o[1] = s ^ 21
        return 5
    }
    return s
}

#[Swag.Optimize(true), Swag.NoInline]
func reduceModulo32(a, b: u32, o: [*] u32)->u32
{
    discard b, o
    let d = a - #wrap 1000
    return a >= 1000 ? d : a
}

#[Swag.Optimize(false), Swag.NoInline]
func reduceModulo32Plain(a, b: u32, o: [*] u32)->u32
{
    discard b, o
    let d = a - #wrap 1000
    return a >= 1000 ? d : a
}

#[Swag.Optimize(true), Swag.NoInline]
func carryAdded32(a, b: u32, o: [*] u32)->u32
{
    let s = a + #wrap b
    let c = s < b ? 1_u32 : 0_u32
    o[0] = s
    return (a ^ b) + #wrap c
}

#[Swag.Optimize(false), Swag.NoInline]
func carryAdded32Plain(a, b: u32, o: [*] u32)->u32
{
    let s = a + #wrap b
    let c = s < b ? 1_u32 : 0_u32
    o[0] = s
    return (a ^ b) + #wrap c
}

#[Swag.Optimize(true), Swag.NoInline]
func carrySubtracted32(a, b: u32, o: [*] u32)->u32
{
    let s = a + #wrap b
    let c = s < b ? 1_u32 : 0_u32
    o[0] = s
    return (a ^ b) - #wrap c
}

#[Swag.Optimize(false), Swag.NoInline]
func carrySubtracted32Plain(a, b: u32, o: [*] u32)->u32
{
    let s = a + #wrap b
    let c = s < b ? 1_u32 : 0_u32
    o[0] = s
    return (a ^ b) - #wrap c
}

#[Swag.Optimize(true), Swag.NoInline]
func absenceAdded32(a, b: u32, o: [*] u32)->u32
{
    let s = a + #wrap b
    let c = s >= b ? 1_u32 : 0_u32
    o[0] = s
    return (a ^ b) + #wrap c
}

#[Swag.Optimize(false), Swag.NoInline]
func absenceAdded32Plain(a, b: u32, o: [*] u32)->u32
{
    let s = a + #wrap b
    let c = s >= b ? 1_u32 : 0_u32
    o[0] = s
    return (a ^ b) + #wrap c
}

#[Swag.Optimize(true), Swag.NoInline]
func absenceSubtracted32(a, b: u32, o: [*] u32)->u32
{
    let s = a + #wrap b
    let c = s >= b ? 1_u32 : 0_u32
    o[0] = s
    return (a ^ b) - #wrap c
}

#[Swag.Optimize(false), Swag.NoInline]
func absenceSubtracted32Plain(a, b: u32, o: [*] u32)->u32
{
    let s = a + #wrap b
    let c = s >= b ? 1_u32 : 0_u32
    o[0] = s
    return (a ^ b) - #wrap c
}

#[Swag.Optimize(true), Swag.NoInline]
func carryKept32(a, b: u32, o: [*] u32)->u32
{
    let s = a + #wrap b
    let c = s < b ? 1_u32 : 0_u32
    o[0] = s
    o[1] = c
    return (a ^ b) + #wrap c
}

#[Swag.Optimize(false), Swag.NoInline]
func carryKept32Plain(a, b: u32, o: [*] u32)->u32
{
    let s = a + #wrap b
    let c = s < b ? 1_u32 : 0_u32
    o[0] = s
    o[1] = c
    return (a ^ b) + #wrap c
}

#[Swag.Optimize(true), Swag.NoInline]
func addLimbs(x, y: [..] const u64, o: [..] u64)->u64
{
    var c = 0_u64
    for i in o.count
    {
        var s = x[i] + #wrap c
        c    = s < c ? 1 : 0
        s    += #wrap y[i]
        c    += s < y[i] ? 1 : 0
        o[i] = s
    }
    return c
}

#[Swag.Optimize(false), Swag.NoInline]
func addLimbsPlain(x, y: [..] const u64, o: [..] u64)->u64
{
    var c = 0_u64
    for i in o.count
    {
        var s = x[i] + #wrap c
        c    = s < c ? 1 : 0
        s    += #wrap y[i]
        c    += s < y[i] ? 1 : 0
        o[i] = s
    }
    return c
}

#[Swag.Optimize(true), Swag.NoInline]
func subtractLimbs(x, y: [..] const u64, o: [..] u64)->u64
{
    var c = 0_u64
    for i in o.count
    {
        let a = x[i]
        let d = a - #wrap y[i]
        let e = d - #wrap c
        c    = (a < y[i] ? 1_u64 : 0_u64) + (d < c ? 1_u64 : 0_u64)
        o[i] = e
    }
    return c
}

#[Swag.Optimize(false), Swag.NoInline]
func subtractLimbsPlain(x, y: [..] const u64, o: [..] u64)->u64
{
    var c = 0_u64
    for i in o.count
    {
        let a = x[i]
        let d = a - #wrap y[i]
        let e = d - #wrap c
        c    = (a < y[i] ? 1_u64 : 0_u64) + (d < c ? 1_u64 : 0_u64)
        o[i] = e
    }
    return c
}

#[Swag.Optimize(true), Swag.NoInline]
func addPair(x, y: [..] const u64, o: [..] u64)->u64
{
    let low = x[0] + #wrap y[0]
    let c   = low < x[0] ? 1_u64 : 0_u64
    o[0] = low
    o[1] = x[1] + #wrap y[1] + #wrap c
    return c
}

#[Swag.Optimize(false), Swag.NoInline]
func addPairPlain(x, y: [..] const u64, o: [..] u64)->u64
{
    let low = x[0] + #wrap y[0]
    let c   = low < x[0] ? 1_u64 : 0_u64
    o[0] = low
    o[1] = x[1] + #wrap y[1] + #wrap c
    return c
}

#[Swag.Optimize(true), Swag.NoInline]
func addInPlace(x, y: [..] const u64, o: [..] u64)->u64
{
    // The store may change what the comparison reads again.
    var c = 0_u64
    for i in o.count
    {
        let s = o[i] + #wrap y[i]
        o[i] = s
        c    += s < y[i] ? 1 : 0
    }
    return c + #wrap x[0]
}

#[Swag.Optimize(false), Swag.NoInline]
func addInPlacePlain(x, y: [..] const u64, o: [..] u64)->u64
{
    // The store may change what the comparison reads again.
    var c = 0_u64
    for i in o.count
    {
        let s = o[i] + #wrap y[i]
        o[i] = s
        c    += s < y[i] ? 1 : 0
    }
    return c + #wrap x[0]
}

#[Swag.Optimize(true), Swag.NoInline]
func sumWide(x, y: [..] const u64, o: [..] u64)->u64
{
    var low, high: u64
    for v in x
    {
        low += #wrap v
        if low < v
        {
            high += 1
        }
    }
    o[0] = low
    return high ^ y[0]
}

#[Swag.Optimize(false), Swag.NoInline]
func sumWidePlain(x, y: [..] const u64, o: [..] u64)->u64
{
    var low, high: u64
    for v in x
    {
        low += #wrap v
        if low < v
        {
            high += 1
        }
    }
    o[0] = low
    return high ^ y[0]
}

#test
{
    let values: [?] u64 = [0, 1, 2, 7, 999, 1000, 1001, 0x7FFF_FFFF, 0x8000_0000, 0xFFFF_FFFF, 0x1_0000_0000, 0x7FFF_FFFF_FFFF_FFFF, 0x8000_0000_0000_0000, 0xFFFF_FFFF_FFFF_FFFE, 0xFFFF_FFFF_FFFF_FFFF]
    for a in values
    {
        for b in values
        {
            var fast, plain:     [2] u64
            var fast32, plain32: [2] u32
            let a32 = cast #wrap (u32, a)
            let b32 = cast #wrap (u32, b)
            Swag.require(sumBelowLeft(a, b, ref fast[0]) == sumBelowLeftPlain(a, b, ref plain[0]))
            Swag.require(sumBelowLeft32(a32, b32, ref fast32[0]) == sumBelowLeft32Plain(a32, b32, ref plain32[0]))
            Swag.require(fast[0] == plain[0] and
                         fast[1] == plain[1] and
                         fast32[0] == plain32[0] and
                         fast32[1] == plain32[1])
            Swag.require(sumBelowRight(a, b, ref fast[0]) == sumBelowRightPlain(a, b, ref plain[0]))
            Swag.require(sumBelowRight32(a32, b32, ref fast32[0]) == sumBelowRight32Plain(a32, b32, ref plain32[0]))
            Swag.require(fast[0] == plain[0] and
                         fast[1] == plain[1] and
                         fast32[0] == plain32[0] and
                         fast32[1] == plain32[1])
            Swag.require(rightAboveSum(a, b, ref fast[0]) == rightAboveSumPlain(a, b, ref plain[0]))
            Swag.require(rightAboveSum32(a32, b32, ref fast32[0]) == rightAboveSum32Plain(a32, b32, ref plain32[0]))
            Swag.require(fast[0] == plain[0] and
                         fast[1] == plain[1] and
                         fast32[0] == plain32[0] and
                         fast32[1] == plain32[1])
            Swag.require(sumNotBelow(a, b, ref fast[0]) == sumNotBelowPlain(a, b, ref plain[0]))
            Swag.require(sumNotBelow32(a32, b32, ref fast32[0]) == sumNotBelow32Plain(a32, b32, ref plain32[0]))
            Swag.require(fast[0] == plain[0] and
                         fast[1] == plain[1] and
                         fast32[0] == plain32[0] and
                         fast32[1] == plain32[1])
            Swag.require(rightNotAboveSum(a, b, ref fast[0]) == rightNotAboveSumPlain(a, b, ref plain[0]))
            Swag.require(rightNotAboveSum32(a32, b32, ref fast32[0]) == rightNotAboveSum32Plain(a32, b32, ref plain32[0]))
            Swag.require(fast[0] == plain[0] and
                         fast[1] == plain[1] and
                         fast32[0] == plain32[0] and
                         fast32[1] == plain32[1])
            Swag.require(sumAboveRight(a, b, ref fast[0]) == sumAboveRightPlain(a, b, ref plain[0]))
            Swag.require(sumAboveRight32(a32, b32, ref fast32[0]) == sumAboveRight32Plain(a32, b32, ref plain32[0]))
            Swag.require(fast[0] == plain[0] and
                         fast[1] == plain[1] and
                         fast32[0] == plain32[0] and
                         fast32[1] == plain32[1])
            Swag.require(sumEqualsRight(a, b, ref fast[0]) == sumEqualsRightPlain(a, b, ref plain[0]))
            Swag.require(sumEqualsRight32(a32, b32, ref fast32[0]) == sumEqualsRight32Plain(a32, b32, ref plain32[0]))
            Swag.require(fast[0] == plain[0] and
                         fast[1] == plain[1] and
                         fast32[0] == plain32[0] and
                         fast32[1] == plain32[1])
            Swag.require(borrow(a, b, ref fast[0]) == borrowPlain(a, b, ref plain[0]))
            Swag.require(borrow32(a32, b32, ref fast32[0]) == borrow32Plain(a32, b32, ref plain32[0]))
            Swag.require(fast[0] == plain[0] and
                         fast[1] == plain[1] and
                         fast32[0] == plain32[0] and
                         fast32[1] == plain32[1])
            Swag.require(borrowMirrored(a, b, ref fast[0]) == borrowMirroredPlain(a, b, ref plain[0]))
            Swag.require(borrowMirrored32(a32, b32, ref fast32[0]) == borrowMirrored32Plain(a32, b32, ref plain32[0]))
            Swag.require(fast[0] == plain[0] and
                         fast[1] == plain[1] and
                         fast32[0] == plain32[0] and
                         fast32[1] == plain32[1])
            Swag.require(differenceAboveLeft(a, b, ref fast[0]) == differenceAboveLeftPlain(a, b, ref plain[0]))
            Swag.require(differenceAboveLeft32(a32, b32, ref fast32[0]) == differenceAboveLeft32Plain(a32, b32, ref plain32[0]))
            Swag.require(fast[0] == plain[0] and
                         fast[1] == plain[1] and
                         fast32[0] == plain32[0] and
                         fast32[1] == plain32[1])
            Swag.require(differenceNotAboveLeft(a, b, ref fast[0]) == differenceNotAboveLeftPlain(a, b, ref plain[0]))
            Swag.require(differenceNotAboveLeft32(a32, b32, ref fast32[0]) == differenceNotAboveLeft32Plain(a32, b32, ref plain32[0]))
            Swag.require(fast[0] == plain[0] and
                         fast[1] == plain[1] and
                         fast32[0] == plain32[0] and
                         fast32[1] == plain32[1])
            Swag.require(differenceBelowRight(a, b, ref fast[0]) == differenceBelowRightPlain(a, b, ref plain[0]))
            Swag.require(differenceBelowRight32(a32, b32, ref fast32[0]) == differenceBelowRight32Plain(a32, b32, ref plain32[0]))
            Swag.require(fast[0] == plain[0] and
                         fast[1] == plain[1] and
                         fast32[0] == plain32[0] and
                         fast32[1] == plain32[1])
            Swag.require(signedOrder(a, b, ref fast[0]) == signedOrderPlain(a, b, ref plain[0]))
            Swag.require(signedOrder32(a32, b32, ref fast32[0]) == signedOrder32Plain(a32, b32, ref plain32[0]))
            Swag.require(fast[0] == plain[0] and
                         fast[1] == plain[1] and
                         fast32[0] == plain32[0] and
                         fast32[1] == plain32[1])
            Swag.require(signedOrderMirrored(a, b, ref fast[0]) == signedOrderMirroredPlain(a, b, ref plain[0]))
            Swag.require(signedOrderMirrored32(a32, b32, ref fast32[0]) == signedOrderMirrored32Plain(a32, b32, ref plain32[0]))
            Swag.require(fast[0] == plain[0] and
                         fast[1] == plain[1] and
                         fast32[0] == plain32[0] and
                         fast32[1] == plain32[1])
            Swag.require(equalAfterDifference(a, b, ref fast[0]) == equalAfterDifferencePlain(a, b, ref plain[0]))
            Swag.require(equalAfterDifference32(a32, b32, ref fast32[0]) == equalAfterDifference32Plain(a32, b32, ref plain32[0]))
            Swag.require(fast[0] == plain[0] and
                         fast[1] == plain[1] and
                         fast32[0] == plain32[0] and
                         fast32[1] == plain32[1])
            Swag.require(absoluteDifference(a, b, ref fast[0]) == absoluteDifferencePlain(a, b, ref plain[0]))
            Swag.require(absoluteDifference32(a32, b32, ref fast32[0]) == absoluteDifference32Plain(a32, b32, ref plain32[0]))
            Swag.require(fast[0] == plain[0] and
                         fast[1] == plain[1] and
                         fast32[0] == plain32[0] and
                         fast32[1] == plain32[1])
            Swag.require(saturatedSum(a, b, ref fast[0]) == saturatedSumPlain(a, b, ref plain[0]))
            Swag.require(saturatedSum32(a32, b32, ref fast32[0]) == saturatedSum32Plain(a32, b32, ref plain32[0]))
            Swag.require(fast[0] == plain[0] and
                         fast[1] == plain[1] and
                         fast32[0] == plain32[0] and
                         fast32[1] == plain32[1])
            Swag.require(saturatedDifference(a, b, ref fast[0]) == saturatedDifferencePlain(a, b, ref plain[0]))
            Swag.require(saturatedDifference32(a32, b32, ref fast32[0]) == saturatedDifference32Plain(a32, b32, ref plain32[0]))
            Swag.require(fast[0] == plain[0] and
                         fast[1] == plain[1] and
                         fast32[0] == plain32[0] and
                         fast32[1] == plain32[1])
            Swag.require(branchOnCarry(a, b, ref fast[0]) == branchOnCarryPlain(a, b, ref plain[0]))
            Swag.require(branchOnCarry32(a32, b32, ref fast32[0]) == branchOnCarry32Plain(a32, b32, ref plain32[0]))
            Swag.require(fast[0] == plain[0] and
                         fast[1] == plain[1] and
                         fast32[0] == plain32[0] and
                         fast32[1] == plain32[1])
            Swag.require(reduceModulo(a, b, ref fast[0]) == reduceModuloPlain(a, b, ref plain[0]))
            Swag.require(reduceModulo32(a32, b32, ref fast32[0]) == reduceModulo32Plain(a32, b32, ref plain32[0]))
            Swag.require(fast[0] == plain[0] and
                         fast[1] == plain[1] and
                         fast32[0] == plain32[0] and
                         fast32[1] == plain32[1])
            Swag.require(carryAdded(a, b, ref fast[0]) == carryAddedPlain(a, b, ref plain[0]))
            Swag.require(carryAdded32(a32, b32, ref fast32[0]) == carryAdded32Plain(a32, b32, ref plain32[0]))
            Swag.require(fast[0] == plain[0] and
                         fast[1] == plain[1] and
                         fast32[0] == plain32[0] and
                         fast32[1] == plain32[1])
            Swag.require(carrySubtracted(a, b, ref fast[0]) == carrySubtractedPlain(a, b, ref plain[0]))
            Swag.require(carrySubtracted32(a32, b32, ref fast32[0]) == carrySubtracted32Plain(a32, b32, ref plain32[0]))
            Swag.require(fast[0] == plain[0] and
                         fast[1] == plain[1] and
                         fast32[0] == plain32[0] and
                         fast32[1] == plain32[1])
            Swag.require(absenceAdded(a, b, ref fast[0]) == absenceAddedPlain(a, b, ref plain[0]))
            Swag.require(absenceAdded32(a32, b32, ref fast32[0]) == absenceAdded32Plain(a32, b32, ref plain32[0]))
            Swag.require(fast[0] == plain[0] and
                         fast[1] == plain[1] and
                         fast32[0] == plain32[0] and
                         fast32[1] == plain32[1])
            Swag.require(absenceSubtracted(a, b, ref fast[0]) == absenceSubtractedPlain(a, b, ref plain[0]))
            Swag.require(absenceSubtracted32(a32, b32, ref fast32[0]) == absenceSubtracted32Plain(a32, b32, ref plain32[0]))
            Swag.require(fast[0] == plain[0] and
                         fast[1] == plain[1] and
                         fast32[0] == plain32[0] and
                         fast32[1] == plain32[1])
            Swag.require(carryKept(a, b, ref fast[0]) == carryKeptPlain(a, b, ref plain[0]))
            Swag.require(carryKept32(a32, b32, ref fast32[0]) == carryKept32Plain(a32, b32, ref plain32[0]))
            Swag.require(fast[0] == plain[0] and
                         fast[1] == plain[1] and
                         fast32[0] == plain32[0] and
                         fast32[1] == plain32[1])
        }
    }
}

#test
{
    const COUNT = 15
    let values: [?] u64 = [0, 0xFFFF_FFFF_FFFF_FFFF, 1, 0x8000_0000_0000_0000, 0xFFFF_FFFF_FFFF_FFFE, 0xFFFF_FFFF_FFFF_FFFF, 0, 5]
    var x, y:   [COUNT] u64
    for shift in 8
    {
        for i in COUNT
        {
            x[i] = values[(i * 3 + shift) & 7]
            y[i] = values[(i + shift * 5) & 7]
        }
        for length in 2 until COUNT
        {
            var fast, plain: [COUNT] u64
            fast  = y
            plain = y
            Swag.require(addLimbs(x[0 until length], y[0 until length], fast[0 until length]) == addLimbsPlain(x[0 until length], y[0 until length], plain[0 until length]))
            Swag.require(addLimbs(x[0 until length], fast[0 until length], fast[0 until length]) == addLimbsPlain(x[0 until length], plain[0 until length], plain[0 until length]))
            for i in COUNT
            {
                Swag.require(fast[i] == plain[i])
            }
            fast  = y
            plain = y
            Swag.require(subtractLimbs(x[0 until length], y[0 until length], fast[0 until length]) == subtractLimbsPlain(x[0 until length], y[0 until length], plain[0 until length]))
            Swag.require(subtractLimbs(x[0 until length], fast[0 until length], fast[0 until length]) == subtractLimbsPlain(x[0 until length], plain[0 until length], plain[0 until length]))
            for i in COUNT
            {
                Swag.require(fast[i] == plain[i])
            }
            fast  = y
            plain = y
            Swag.require(addPair(x[0 until length], y[0 until length], fast[0 until length]) == addPairPlain(x[0 until length], y[0 until length], plain[0 until length]))
            Swag.require(addPair(x[0 until length], fast[0 until length], fast[0 until length]) == addPairPlain(x[0 until length], plain[0 until length], plain[0 until length]))
            for i in COUNT
            {
                Swag.require(fast[i] == plain[i])
            }
            fast  = y
            plain = y
            Swag.require(addInPlace(x[0 until length], y[0 until length], fast[0 until length]) == addInPlacePlain(x[0 until length], y[0 until length], plain[0 until length]))
            Swag.require(addInPlace(x[0 until length], fast[0 until length], fast[0 until length]) == addInPlacePlain(x[0 until length], plain[0 until length], plain[0 until length]))
            for i in COUNT
            {
                Swag.require(fast[i] == plain[i])
            }
            fast  = y
            plain = y
            Swag.require(sumWide(x[0 until length], y[0 until length], fast[0 until length]) == sumWidePlain(x[0 until length], y[0 until length], plain[0 until length]))
            Swag.require(sumWide(x[0 until length], fast[0 until length], fast[0 until length]) == sumWidePlain(x[0 until length], plain[0 until length], plain[0 until length]))
            for i in COUNT
            {
                Swag.require(fast[i] == plain[i])
            }
        }
    }
}
