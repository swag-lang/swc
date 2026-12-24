#global private
using Swag

// A value loaded only to be the left side of a register compare is compared
// in memory. Every width, signed and unsigned orders, and a load whose right
// side is itself loaded must keep the source answers.

struct Stamp
{
    year:  u16
    month: u8
    day:   s8
    ticks: s32
    size:  u64
}

#[Swag.Optimize(true), Swag.NoInline]
func same(a, b: *const Stamp)->bool => a.year == b.year and
                                       a.month == b.month and
                                       a.day == b.day and
                                       a.ticks == b.ticks and
                                       a.size == b.size

#[Swag.Optimize(true), Swag.NoInline]
func earlierDay(a: *const Stamp, day: s8)->bool => a.day < day

#[Swag.Optimize(true), Swag.NoInline]
func biggerThan(a: *const Stamp, size: u64)->bool => a.size > size

#[Swag.Optimize(true), Swag.NoInline]
func ticksBelow(a: *const Stamp, t: s32)->s32 => a.ticks <= t ? 1 : 2

#test
{
    var a: Stamp = Stamp{year: 2026, month: 9, day: -3, ticks: -100, size: 0x8000000000000001}
    var b        = a
    Swag.require(same(ref a, ref b))
    b.day = 4
    Swag.require(not same(ref a, ref b))
    b      = a
    b.size += 1
    Swag.require(not same(ref a, ref b))

    Swag.require(earlierDay(ref a, 0))
    Swag.require(not earlierDay(ref a, -5))
    Swag.require(biggerThan(ref a, 5))
    Swag.require(not biggerThan(ref a, 0xFFFFFFFFFFFFFFFF))
    Swag.require(ticksBelow(ref a, -100) == 1)
    Swag.require(ticksBelow(ref a, -101) == 2)
}
