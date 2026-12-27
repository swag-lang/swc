#global namespace SoftGpu.Spirv

using Swag, Core

// Operations of the instructions on 64-bit integers.
//
// A 64-bit integer takes two words of the register layout, the low word first, which is also its
// byte order in a buffer. An instruction `Ins.Int64` is `[op, sub, d, a, b, lanes, bStride]`:
// `lanes` counts the 64-bit elements, `bStride` is the word distance between elements of the
// second operand (two for a 64-bit shift amount, one for a 32-bit one, zero for a scalar).
#[Swag.Incomplete]
enum Wide: u32
{
    Add
    Sub
    Mul
    UDiv
    SDiv
    UMod
    SRem
    SMod
    Shl
    ShrL
    ShrA
    IEq
    INe
    UGt
    SGt
    UGe
    SGe
    ULt
    SLt
    ULe
    SLe
    Neg
    UMin
    UMax
    SMin
    SMax
    ZeroExtend     // 32-bit unsigned integer to 64 bits.
    SignExtend     // 32-bit signed integer to 64 bits.
    Truncate       // The low 32 bits of a 64-bit integer.
    SToF           // Signed 64-bit integer to float.
    UToF           // Unsigned 64-bit integer to float.
    FToS           // Float to signed 64-bit integer.
    FToU           // Float to unsigned 64-bit integer.
    BitCount
    SAbs
    SSign
    Not     // This one and the next three only on 8 and 16-bit integers: whole words need no other instruction.
    And
    Or
    Xor
}

// Operations of an atomic instruction on a 64-bit word, `Ins.Atomic64` is `[op, kind, d, p, a, b]`.
#[Swag.Incomplete]
enum Atomic64Kind: u32
{
    Add
    Sub
    SMin
    SMax
    UMin
    UMax
    And
    Or
    Xor
    Exch
    Cas
    Load
    Store
    Inc
    Dec
}

// Reads the 64-bit integer at word `at`.
#[Swag.Inline]
func get64(mem: [*] u32, at: u32)->u64 => cast(u64, mem[at]) | (cast(u64, mem[at + 1]) << 32)

// Writes the 64-bit integer `value` at word `at`.
#[Swag.Inline]
func set64(mem: [*] u32, at: u32, value: u64)
{
    mem[at]     = cast(u32, value & 0xFFFF_FFFF)
    mem[at + 1] = cast(u32, value >> 32)
}

// Converts a float to a 64-bit integer, saturating, NaN to zero.
func floatToS64(f: f32)->s64
{
    if Math.isNaN(f)
    {
        return 0
    }

    if f >= 9223372036854775808.0
    {
        return 0x7FFF_FFFF_FFFF_FFFF
    }

    if f <= -9223372036854775808.0
    {
        return cast #bit (s64, 0x8000_0000_0000_0000_u64)
    }

    return cast(s64, f)
}

// Converts a float to an unsigned 64-bit integer, saturating, NaN and negative values to zero.
func floatToU64(f: f32)->u64
{
    if Math.isNaN(f) or f <= 0.0
    {
        return 0
    }

    if f >= 18446744073709551616.0
    {
        return 0xFFFF_FFFF_FFFF_FFFF
    }

    return cast(u64, f)
}

// Executes an `Ins.Int64` instruction. It is not inlined for the reason that machine.swg gives.
#[Swag.NoInline, Swag.Safety(.All, false)]
func execInt64(mem: [*] u32, rec: [*] u32)
{
    let op    = cast(Wide, rec[1])
    let d     = rec[2]
    let a     = rec[3]
    let b     = rec[4]
    let lanes = rec[5]
    let bStep = rec[6]
    let memf  = asF32(mem)
    for i in lanes
    {
        let x  = get64(mem, a + i * 2)
        let y  = get64(mem, b + i * bStep)
        let sx = cast #bit (s64, x)
        let sy = cast #bit (s64, y)
        switch op
        {
        case Wide.Add:
            set64(mem, d + i * 2, x + y)

        case Wide.Sub:
            set64(mem, d + i * 2, x - y)

        case Wide.Mul:
            set64(mem, d + i * 2, x * y)

        case Wide.UDiv:
            set64(mem, d + i * 2, y == 0 ? 0 : x / y)

        case Wide.UMod:
            set64(mem, d + i * 2, y == 0 ? 0 : x % y)

        case Wide.SDiv:
            set64(mem, d + i * 2, y == 0 ? 0 : (sy == -1 ? 0 - x : cast #bit (u64, sx / sy)))

        case Wide.SRem:
            set64(mem, d + i * 2, (sy == 0 or sy == -1) ? 0 : cast #bit (u64, sx % sy))

        case Wide.SMod:
            var r = 0_s64
            if sy != 0 and sy != -1
            {
                r = sx % sy
                if r != 0 and ((r ^ sy) < 0)
                {
                    r += sy
                }
            }

            set64(mem, d + i * 2, cast #bit (u64, r))

        case Wide.Shl:
            set64(mem, d + i * 2, x << (y & 63))

        case Wide.ShrL:
            set64(mem, d + i * 2, x >> (y & 63))

        case Wide.ShrA:
            set64(mem, d + i * 2, cast #bit (u64, sx >> (y & 63)))

        case Wide.IEq:
            mem[d + i] = x == y ? 1 : 0

        case Wide.INe:
            mem[d + i] = x != y ? 1 : 0

        case Wide.UGt:
            mem[d + i] = x > y ? 1 : 0

        case Wide.UGe:
            mem[d + i] = x >= y ? 1 : 0

        case Wide.ULt:
            mem[d + i] = x < y ? 1 : 0

        case Wide.ULe:
            mem[d + i] = x <= y ? 1 : 0

        case Wide.SGt:
            mem[d + i] = sx > sy ? 1 : 0

        case Wide.SGe:
            mem[d + i] = sx >= sy ? 1 : 0

        case Wide.SLt:
            mem[d + i] = sx < sy ? 1 : 0

        case Wide.SLe:
            mem[d + i] = sx <= sy ? 1 : 0

        case Wide.Neg:
            set64(mem, d + i * 2, 0 - x)

        case Wide.UMin:
            set64(mem, d + i * 2, y < x ? y : x)

        case Wide.UMax:
            set64(mem, d + i * 2, x < y ? y : x)

        case Wide.SMin:
            set64(mem, d + i * 2, sy < sx ? y : x)

        case Wide.SMax:
            set64(mem, d + i * 2, sx < sy ? y : x)

        case Wide.SAbs:
            set64(mem, d + i * 2, sx < 0 ? 0 - x : x)

        case Wide.SSign:
            set64(mem, d + i * 2, sx > 0 ? 1 : (sx < 0 ? Swag.U64.Max : 0))

        case Wide.BitCount:
            mem[d + i] = cast(u32, Swag.countOnes(x))

        case Wide.ZeroExtend:
            set64(mem, d + i * 2, cast(u64, mem[a + i]))

        case Wide.SignExtend:
            set64(mem, d + i * 2, cast #bit (u64, cast(s64, cast #bit (s32, mem[a + i]))))

        case Wide.Truncate:
            mem[d + i] = mem[a + i * 2]

        case Wide.SToF:
            memf[d + i] = cast(f32, sx)

        case Wide.UToF:
            memf[d + i] = cast(f32, x)

        case Wide.FToS:
            set64(mem, d + i * 2, cast #bit (u64, floatToS64(memf[a + i])))

        case Wide.FToU:
            set64(mem, d + i * 2, floatToU64(memf[a + i]))

        default:
            break
        }
    }
}

impl Machine
{
    // Returns the two words that an atomic operation on a 64-bit integer reads and writes, or a
    // sink for an access outside the memory.
    mtd atomicWords(mod: *const Module, lane: *Lane, w0, w1: u32)->[*] u32
        where result from me or lane
    {
        switch w0 & 15
        {
        case SpaceLocal:
            if mod.holdsVariables(w1, 2)
            {
                return lane.mem.storage() + w1
            }

        case SpaceShared:
            if w1 + 2 <= .shared.count
            {
                return .shared.storage() + w1
            }

        case SpaceBuffer:
            var size = 0_u64
            let base = .bytesOf(w0, ref size)
            if base != null and (w1 & 3) == 0 and w1 + 8 <= size
            {
                return cast([*] u32, cast(*void, base + w1))
            }

        default:
            break
        }

        .sink64[0] = 0
        .sink64[1] = 0
        return .sink64.buffer
    }

    // Executes an `Ins.Atomic64` instruction.
    mtd execAtomic64(mod: *const Module, lane: *Lane, rec: [*] u32)
    {
        let mem    = lane.mem.storage()
        let kind   = cast(Atomic64Kind, rec[1])
        let d      = rec[2]
        let target = .atomicWords(mod, lane, mem[rec[3]], mem[rec[3] + 1])
        let old    = get64(target, 0)
        let value  = kind == Atomic64Kind.Inc or kind == Atomic64Kind.Dec ? 1_u64 : (kind == Atomic64Kind.Load ? 0_u64 : get64(mem, rec[4]))
        var result = old
        var write  = not lane.helper
        switch kind
        {
        case Atomic64Kind.Add, Atomic64Kind.Inc:
            result = old + value

        case Atomic64Kind.Sub, Atomic64Kind.Dec:
            result = old - value

        case Atomic64Kind.SMin:
            write  = write and cast #bit (s64, old) > cast #bit (s64, value)
            result = value

        case Atomic64Kind.SMax:
            write  = write and cast #bit (s64, old) < cast #bit (s64, value)
            result = value

        case Atomic64Kind.UMin:
            write  = write and old > value
            result = value

        case Atomic64Kind.UMax:
            write  = write and old < value
            result = value

        case Atomic64Kind.And:
            result = old & value

        case Atomic64Kind.Or:
            result = old | value

        case Atomic64Kind.Xor:
            result = old ^ value

        case Atomic64Kind.Exch, Atomic64Kind.Store:
            result = value

        case Atomic64Kind.Cas:
            write  = write and old == get64(mem, rec[5])
            result = value

        default:
            write = false
        }

        if write
        {
            set64(target, 0, result)
        }

        if kind != Atomic64Kind.Store
        {
            set64(mem, d, old)
        }
    }
}
