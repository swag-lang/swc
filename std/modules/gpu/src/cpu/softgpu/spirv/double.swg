#global namespace SoftGpu.Spirv
#global #[Swag.StrictFloat, Swag.StrictSafety]

using Swag, Core

// Instructions on 64-bit floats.
//
// A 64-bit float takes two words, the low one first, like a 64-bit integer. Every operation rounds to
// nearest even in 64 bits, keeps subnormals, and gives `QuietNaN64` for a NaN. A function of several
// steps rounds each product then each sum, from the first component to the last.
//
// `TypedFamily.Double` is `[op, d, a, b, lanes, bStep]`: `op` is the SPIR-V opcode, or
// [[Gpu.SoftGpu.Spirv.DoubleMulAdd]] that adds the product to `d`, and `bStep` is zero for a scalar second operand.
// `TypedFamily.DoubleDot` is `[d, a, b, n]`.
// `TypedFamily.DoubleFunction` is `[op, d, second, lanes, a, aLanes, b, c]`: `op` is the GLSL.std.450
// instruction, and `second` the slot of its second result.

// Operation of a `TypedFamily.Double` that adds a product to its result.
const DoubleMulAdd = 0_u32

impl Decoder
{
    // Emits an instruction whose first operand has 64-bit floats.
    mtd emitDouble(at: u32, opcode: SpvOp) fail
        where ends any Module.code
        where ends any Module.sites
    {
        let res = .word(at, 2)
        let d   = .slotOf(res)
        let a   = .operand(at, 3)
        let typ = .typeOf(.ids[.word(at, 3)].type)
        let n   = .componentsOf(.word(at, 3))
        switch opcode
        {
        case SpvOp.FNegate, SpvOp.IsNan, SpvOp.IsInf:
            .emitDoubleOp(cast(u32, opcode), d, a, a, n, 2)

        case SpvOp.FAdd, SpvOp.FSub, SpvOp.FMul, SpvOp.FDiv, SpvOp.FRem,
             SpvOp.FMod, SpvOp.FOrdEqual, SpvOp.FUnordEqual, SpvOp.FOrdNotEqual,
             SpvOp.FUnordNotEqual, SpvOp.FOrdLessThan, SpvOp.FUnordLessThan,
             SpvOp.FOrdGreaterThan, SpvOp.FUnordGreaterThan, SpvOp.FOrdLessThanEqual,
             SpvOp.FUnordLessThanEqual, SpvOp.FOrdGreaterThanEqual,
             SpvOp.FUnordGreaterThanEqual, SpvOp.Ordered, SpvOp.Unordered:
            .emitDoubleOp(cast(u32, opcode), d, a, .operand(at, 4), n, 2)

        case SpvOp.VectorTimesScalar, SpvOp.MatrixTimesScalar:
            .emitDoubleOp(cast(u32, SpvOp.FMul), d, a, .operand(at, 4), n, 0)

        case SpvOp.Dot:
            .emitTyped(.DoubleDot, [d, a, .operand(at, 4), n])

        case SpvOp.VectorTimesMatrix:
            for c in .typeOf(.ids[.word(at, 4)].type).count
            {
                .emitTyped(.DoubleDot, [d + c * 2, a, .operand(at, 4) + c * n * 2, n])
            }

        case SpvOp.MatrixTimesVector:
            .emitDoubleColumns(d, a, .operand(at, 4), typ.count, n / typ.count)

        case SpvOp.MatrixTimesMatrix:
            let rows = n / typ.count
            for c in .typeOf(.ids[.word(at, 4)].type).count
            {
                .emitDoubleColumns(d + c * rows * 2, a, .operand(at, 4) + c * typ.count * 2, typ.count, rows)
            }

        case SpvOp.OuterProduct:
            for c in .componentsOf(.word(at, 4))
            {
                .emitDoubleOp(cast(u32, SpvOp.FMul), d + c * n * 2, a, .operand(at, 4) + c * 2, n, 0)
            }

        case SpvOp.Transpose:
            let rows = n / typ.count
            for c in typ.count
            {
                for r in rows
                {
                    .emitCopy(d + (r * typ.count + c) * 2, a + (c * rows + r) * 2, 2)
                }
            }

        default:
            try .unsupportedWidth(.F64, opcode)
        }
    }

    // Emits `lanes` operations on 64-bit floats.
    mtd emitDoubleOp(op, d, a, b, lanes, bStep: u32)
        where ends any Module.code
        where ends any Module.sites
    {
        .emitTyped(.Double, [op, d, a, b, lanes, bStep])
    }

    // Emits the product of a matrix of `columns` columns at `a` by the vector at `v`.
    mtd emitDoubleColumns(d, a, v, columns, rows: u32)
        where ends any Module.code
        where ends any Module.sites
    {
        for c in columns
        {
            .emitDoubleOp(c == 0 ? cast(u32, SpvOp.FMul) : DoubleMulAdd, d, a + c * rows * 2, v + c * 2, rows, 0)
        }
    }

    // Emits a function of GLSL.std.450 on 64-bit floats.
    mtd emitDoubleFunction(at, len: u32) fail
        where ends any Module.code
        where ends any Module.sites
        where ends any Module.template
    {
        let op     = cast(GlslOp, .word(at, 4))
        let res    = .word(at, 2)
        let first  = .word(at, 5)
        let d      = .slotOf(res)
        let inputs = .componentsOf(first)
        var lanes  = inputs
        var second = d
        switch op
        {
        case GlslOp.Round, GlslOp.RoundEven, GlslOp.Trunc, GlslOp.FAbs, GlslOp.FSign, GlslOp.Floor,
             GlslOp.Ceil, GlslOp.Fract, GlslOp.Sqrt, GlslOp.InverseSqrt, GlslOp.MatrixInverse,
             GlslOp.FMin, GlslOp.FMax, GlslOp.FClamp, GlslOp.FMix, GlslOp.Step, GlslOp.SmoothStep,
             GlslOp.Fma, GlslOp.Ldexp, GlslOp.Cross, GlslOp.Normalize, GlslOp.FaceForward,
             GlslOp.Reflect, GlslOp.Refract, GlslOp.NMin, GlslOp.NMax, GlslOp.NClamp:
            break

        case GlslOp.Determinant, GlslOp.Length, GlslOp.Distance:
            lanes = 1

        case GlslOp.ModfStruct, GlslOp.FrexpStruct:
            second = d + lanes * 2

        case GlslOp.Modf, GlslOp.Frexp:
            second = .alloc(lanes * 2)

        case GlslOp.UnpackDouble2x32:
            .emitCopy(d, .slotOf(first), 2)
            return

        default:
            fail rejection(Format.toString("unsupported GLSL.std.450 instruction % on 64-bit floats", glslOpName(.word(at, 4))))
        }

        let split = op == GlslOp.Modf or op == GlslOp.Frexp
        var b     = len > 6 and not split ? .operand(at, 6) : 0
        var c     = len > 7 ? .operand(at, 7) : 0
        if op == GlslOp.Ldexp and scalarBits(.valueKind(.word(at, 6))) != 32
        {
            try .unsupportedWidth(.valueKind(.word(at, 6)), .ExtInst)
        }

        if op == GlslOp.Refract and .valueKind(.word(at, 7)) != .F64
        {
            // The ratio of indices has its own width.
            c = .alloc(2)
            .emitConvert(.valueKind(.word(at, 7)), .F64, c, .operand(at, 7), 1)
        }

        .emitTyped(.DoubleFunction, [cast(u32, op), d, second, lanes, .slotOf(first), inputs, b, c])
        if split
        {
            try .emitSecondResult(res, .word(at, 6), second)
        }
    }
}

// Returns component `i` of the vector of 64-bit floats at `at`.
#[Swag.Inline]
func getDouble(mem: [..] const u32, at: u32, i: u32 = 0)->f64 => cast #bit (f64, readScalar(mem, at, .F64, i))

// Writes component `i` of the vector of 64-bit floats at `at`.
#[Swag.Inline]
func setDouble(mem: [..] u32, at, i: u32, value: f64)
{
    writeScalar(mem, at, .F64, i, floatBits(value, .F64))
}

// Returns `value` with the sign of `sign`.
func withSign(value, sign: f64)->f64
{
    let mask = 0x8000_0000_0000_0000_u64
    return cast #bit (f64, (cast #bit (u64, value) & ~mask) | (cast #bit (u64, sign) & mask))
}

// Returns `value * 2^exponent`, rounded once.
func scaleDouble(value: f64, exponent: s32)->f64
{
    // Each step stays in the range of the exponents. A step down leaves 53 bits above the smallest
    // normal value, so that only the last one rounds.
    var x = value
    var n = Math.clamp(exponent, -4000, 4000)
    for _ in 3 where n > 1023
    {
        x *= cast #bit (f64, 0x7FE0_0000_0000_0000_u64)
        n -= 1023
    }

    for _ in 3 where n < -1022
    {
        x *= cast #bit (f64, 0x0360_0000_0000_0000_u64)
        n += 969
    }

    n = Math.clamp(n, -1022, 1023)
    return x * cast #bit (f64, cast(u64, n + 1023) << 52)
}

// Splits a value into a significand in [0.5, 1) and a power of two. Zero, an infinity and a NaN stay
// whole.
func splitDouble(value: f64, exponent: *s32)->f64
{
    deref exponent = 0
    if value == 0 or not Math.isFinite(value)
    {
        return value
    }

    var bits = cast #bit (u64, value)
    var bias = 1022_s32
    if ((bits >> 52) & 0x7FF) == 0
    {
        // A subnormal value becomes a normal one first.
        bits = cast #bit (u64, value * 18446744073709551616.0)
        bias += 64
    }

    deref exponent = cast(s32, (bits >> 52) & 0x7FF) - bias
    return cast #bit (f64, (bits & 0x800F_FFFF_FFFF_FFFF) | 0x3FE0_0000_0000_0000)
}

// Returns the determinant of the matrix `m` of `n` columns without the column `column` and the row
// `row`, which are `n` for the whole matrix.
func minorDouble(m: [..] const f64, n, column, row: u32)->f64
{
    var part: [16] f64
    var size = 0_u32
    for c in n where c != column
    {
        for r in n where r != row
        {
            part[size] = m[c * n + r]
            size       += 1
        }
    }

    return determinantDouble(part[0 until size], row == n ? n : n - 1)
}

// Returns the determinant of a matrix of `n` columns, expanded along its first column.
func determinantDouble(m: [..] const f64, n: u32)->f64
{
    if n == 1
    {
        return m[0]
    }

    if n == 2
    {
        return Math.mulAdd(m[0], m[3], -(m[2] * m[1]))
    }

    var sum = m[0] * minorDouble(m, n, 0, 0)
    for r in 1 until n
    {
        sum = Math.mulAdd((r & 1) == 0 ? m[r] : -m[r], minorDouble(m, n, 0, r), sum)
    }

    return sum
}

// Returns the number of columns of a square matrix of `count` components.
func squareColumns(count: u32)->u32 => count == 16 ? 4 : (count == 9 ? 3 : 2)

// Returns the dot product of two vectors at `a` and `b`.
func dotDouble(mem: [..] const u32, a, b, n: u32)->f64
{
    var sum = getDouble(mem, a) * getDouble(mem, b)
    for i in 1 until n
    {
        sum = Math.mulAdd(getDouble(mem, a, i), getDouble(mem, b, i), sum)
    }

    return sum
}

// Executes a `TypedFamily.DoubleDot` from its operands.
func execDoubleDot(mem: [..] u32, args: [..] const u32)
{
    setDouble(mem, args[0], 0, dotDouble(mem, args[1], args[2], args[3]))
}

// Executes a `TypedFamily.Double` from its operands. Floating-point division and arithmetic keep
// IEEE infinities and NaNs.
#[Swag.Safety(.Math | .NaN, false)]
func execDouble(mem: [..] u32, args: [..] const u32)
{
    let d = args[1]
    if args[0] == DoubleMulAdd
    {
        for i in args[4]
        {
            setDouble(mem, d, i, Math.mulAdd(getDouble(mem, args[2], i), getDouble(mem, args[3] + i * args[5]), getDouble(mem, d, i)))
        }

        return
    }

    let op = cast(SpvOp, args[0])
    for i in args[4]
    {
        let x         = getDouble(mem, args[2], i)
        let y         = getDouble(mem, args[3] + i * args[5])
        let unordered = Math.isNaN(x) or Math.isNaN(y)
        var truth     = false
        switch op
        {
        case SpvOp.FNegate:
            writeScalar(mem, d, .F64, i, readScalar(mem, args[2], .F64, i) ^ 0x8000_0000_0000_0000)
            continue

        case SpvOp.FAdd:
            setDouble(mem, d, i, x + y)
            continue

        case SpvOp.FSub:
            setDouble(mem, d, i, x - y)
            continue

        case SpvOp.FMul:
            setDouble(mem, d, i, x * y)
            continue

        case SpvOp.FDiv:
            setDouble(mem, d, i, x / y)
            continue

        case SpvOp.FRem:
            setDouble(mem, d, i, Math.mulAdd(-y, Math.trunc(x / y), x))
            continue

        case SpvOp.FMod:
            setDouble(mem, d, i, Math.mulAdd(-y, Math.floor(x / y), x))
            continue

        case SpvOp.FOrdEqual:
            truth = not unordered and x == y

        case SpvOp.FUnordEqual:
            truth = unordered or x == y

        case SpvOp.FOrdNotEqual:
            truth = not unordered and x != y

        case SpvOp.FUnordNotEqual:
            truth = unordered or x != y

        case SpvOp.FOrdLessThan:
            truth = not unordered and x < y

        case SpvOp.FUnordLessThan:
            truth = unordered or x < y

        case SpvOp.FOrdGreaterThan:
            truth = not unordered and x > y

        case SpvOp.FUnordGreaterThan:
            truth = unordered or x > y

        case SpvOp.FOrdLessThanEqual:
            truth = not unordered and x <= y

        case SpvOp.FUnordLessThanEqual:
            truth = unordered or x <= y

        case SpvOp.FOrdGreaterThanEqual:
            truth = not unordered and x >= y

        case SpvOp.FUnordGreaterThanEqual:
            truth = unordered or x >= y

        case SpvOp.Ordered:
            truth = not unordered

        case SpvOp.Unordered, SpvOp.IsNan:
            truth = unordered

        case SpvOp.IsInf:
            truth = (readScalar(mem, args[2], .F64, i) << 1) == 0xFFE0_0000_0000_0000

        default:
            break
        }

        mem[d + i] = truth ? 1 : 0
    }
}

// Executes a `TypedFamily.DoubleFunction` from its operands. Numeric results keep IEEE infinities
// and NaNs, with undefined domains reported separately by `checkDoubleFunction`.
#[Swag.Safety(.Math | .NaN, false)]
func execDoubleFunction(mem: [..] u32, args: [..] const u32)
{
    let op    = cast(GlslOp, args[0])
    let d     = args[1]
    let lanes = args[3]
    let a     = args[4]
    let n     = args[5]
    let b     = args[6]
    let c     = args[7]
    switch op
    {
    case GlslOp.Determinant, GlslOp.MatrixInverse:
        var m: [16] f64
        for i in n
        {
            m[i] = getDouble(mem, a, i)
        }

        let matrix = m[0 until n]
        let size   = squareColumns(n)
        let det    = determinantDouble(matrix, size)
        if op == GlslOp.Determinant
        {
            setDouble(mem, d, 0, det)
            return
        }

        // The transpose of the cofactors, over the determinant.
        for col in size
        {
            for row in size
            {
                let minor = minorDouble(matrix, size, row, col)
                setDouble(mem, d, col * size + row, (((col + row) & 1) == 0 ? minor : -minor) / det)
            }
        }

        return

    case GlslOp.Length:
        setDouble(mem, d, 0, Math.sqrt(dotDouble(mem, a, a, n)))
        return

    case GlslOp.Distance:
        var sum = 0.0_f64
        for i in n
        {
            let diff = getDouble(mem, a, i) - getDouble(mem, b, i)
            sum = Math.mulAdd(diff, diff, sum)
        }

        setDouble(mem, d, 0, Math.sqrt(sum))
        return

    case GlslOp.Cross:
        for i in 3
        {
            let j = (i + 1) % 3
            let k = (i + 2) % 3
            setDouble(mem, d, i, Math.mulAdd(getDouble(mem, a, j), getDouble(mem, b, k), -(getDouble(mem, a, k) * getDouble(mem, b, j))))
        }

        return

    default:
        break
    }

    // What the whole vectors give to each component.
    var whole  = 0.0_f64
    var second = 0.0_f64
    switch op
    {
    case GlslOp.Normalize:
        whole = Math.sqrt(dotDouble(mem, a, a, n))

    case GlslOp.FaceForward:
        whole = dotDouble(mem, c, b, n)

    case GlslOp.Reflect:
        whole = 2.0 * dotDouble(mem, b, a, n)

    case GlslOp.Refract:
        let eta = getDouble(mem, c)
        let dot = dotDouble(mem, b, a, n)
        let k   = Math.mulAdd(-(eta * eta), Math.mulAdd(-dot, dot, 1.0), 1.0)
        whole  = k < 0 ? 0.0_f64 : eta
        second = k < 0 ? 0.0_f64 : Math.mulAdd(eta, dot, Math.sqrt(k))

    default:
        break
    }

    for i in lanes
    {
        let x = getDouble(mem, a, i)
        let y = b != 0 and op != GlslOp.Ldexp ? getDouble(mem, b, i) : 0.0_f64
        let z = c != 0 and op != GlslOp.Refract ? getDouble(mem, c, i) : 0.0_f64
        var r = 0.0_f64
        switch op
        {
        case GlslOp.Round:
            r = withSign(Math.round(x), x)

        case GlslOp.RoundEven:
            r = withSign(Math.roundEven(x), x)

        case GlslOp.Trunc:
            r = withSign(Math.trunc(x), x)

        case GlslOp.FAbs:
            r = withSign(x, 1.0)

        case GlslOp.FSign:
            r = x > 0 ? 1.0_f64 : (x < 0 ? -1.0_f64 : 0.0_f64)

        case GlslOp.Floor:
            r = Math.floor(x)

        case GlslOp.Ceil:
            r = withSign(Math.ceil(x), x)

        case GlslOp.Fract:
            r = x - Math.floor(x)

        case GlslOp.Sqrt:
            r = Math.sqrt(x)

        case GlslOp.InverseSqrt:
            r = 1.0 / Math.sqrt(x)

        case GlslOp.FMin:
            r = y < x ? y : x

        case GlslOp.FMax:
            r = x < y ? y : x

        case GlslOp.NMin:
            r = Math.isNaN(x) or y < x ? y : x

        case GlslOp.NMax:
            r = Math.isNaN(x) or x < y ? y : x

        case GlslOp.FClamp, GlslOp.NClamp:
            let low = Math.isNaN(x) or x < y ? y : x
            r = z < low ? z : low

        case GlslOp.FMix:
            r = Math.mulAdd(x, 1.0 - z, y * z)

        case GlslOp.Step:
            r = y < x ? 0.0_f64 : 1.0_f64

        case GlslOp.SmoothStep:
            let q = (z - x) / (y - x)
            let t = q < 0 ? 0.0_f64 : (q > 1 ? 1.0_f64 : q)
            r = t * t * Math.mulAdd(-2.0, t, 3.0)

        case GlslOp.Fma:
            r = Math.fma(x, y, z)

        case GlslOp.Ldexp:
            r = scaleDouble(x, cast #bit (s32, mem[b + i]))

        case GlslOp.Modf, GlslOp.ModfStruct:
            let integral = Math.trunc(x)
            setDouble(mem, args[2], i, withSign(integral, x))
            r = withSign(Math.isFinite(x) ? x - integral : x - x, x)

        case GlslOp.Frexp, GlslOp.FrexpStruct:
            var exponent: s32
            r = splitDouble(x, ref exponent)
            mem[args[2] + i] = cast #bit (u32, exponent)

        case GlslOp.Normalize:
            r = x / whole

        case GlslOp.FaceForward:
            r = whole < 0 ? x : -x

        case GlslOp.Reflect:
            r = Math.mulAdd(-whole, y, x)

        case GlslOp.Refract:
            r = Math.mulAdd(whole, x, -(second * y))

        default:
            break
        }

        setDouble(mem, d, i, r)
    }
}

// Returns the bits that hold no value in any of `count` words of a bounded mask array.
#[Swag.Inline]
func anyUnset(unset: [..] const u32, first, count: u32)->u32
{
    var result = 0_u32
    for i in count
    {
        result |= unset[first + i]
    }

    return result
}

// Writes the definedness masks within a bounded range of `unset`.
#[Swag.Inline]
func fillUnset(unset: [..] u32, first, count, mask: u32)
{
    Slice.fill(unset[first until cast(u64, first) + count], mask)
}

// Writes the definedness mask of a `TypedFamily.DoubleDot` result.
func checkDoubleDot(unset: [..] u32, args: [..] const u32)
{
    let words = args[3] * 2
    let mask  = anyUnset(unset, args[1], words) | anyUnset(unset, args[2], words)
    fillUnset(unset, args[0], 2, spread(mask))
}

impl Machine
{
    // Checks a `TypedFamily.Double`, and writes the masks of its result.
    mtd checkDouble(lane: *Lane, args: [..] const u32)
    {
        let unset = lane.unset.toSlice()
        let op    = cast(SpvOp, args[0])
        let d     = args[1]
        for i in args[4]
        {
            var mask = anyUnset(unset, args[2] + i * 2, 2) | anyUnset(unset, args[3] + i * args[5], 2)
            if args[0] == DoubleMulAdd
            {
                mask |= anyUnset(unset, d + i * 2, 2)
            }

            if args[0] == DoubleMulAdd or (op >= SpvOp.FNegate and op <= SpvOp.FMod)
            {
                fillUnset(unset, d + i * 2, 2, spread(mask))
            }
            else
            {
                unset[d + i] = spread(mask)
            }
        }
    }

    // Checks a `TypedFamily.DoubleFunction`, and writes the masks of its results.
    mtd checkDoubleFunction(mod: *const Module, lane: *Lane, args: [..] const u32)
        where ends .faults
    {
        let unset = lane.unset.toSlice()
        let mem   = lane.mem.toSlice()
        let op    = cast(GlslOp, args[0])
        let d     = args[1]
        let a     = args[4]
        let n     = args[5]
        let b     = args[6]
        let c     = args[7]
        if mixesComponents(op) or
           op == GlslOp.Determinant or
           op == GlslOp.Length or
           op == GlslOp.Distance
        {
            var mask = anyUnset(unset, a, n * 2)
            mask |= b != 0 ? anyUnset(unset, b, n * 2) : 0
            mask |= c != 0 ? anyUnset(unset, c, op == GlslOp.Refract ? 2 : n * 2) : 0
            fillUnset(unset, d, args[3] * 2, spread(mask))
            if op != GlslOp.MatrixInverse or mask != 0
            {
                return
            }

            var m: [16] f64
            for i in n
            {
                m[i] = getDouble(mem, a, i)
            }

            if determinantDouble(m[0 until n], squareColumns(n)) == 0
            {
                discard .report(mod, lane, .Domain, "inverts a matrix that has no inverse")
            }

            return
        }

        for i in args[3]
        {
            let scale = op == GlslOp.Ldexp
            var mask  = anyUnset(unset, a + i * 2, 2)
            mask |= b == 0 ? 0 : (scale ? unset[b + i] : anyUnset(unset, b + i * 2, 2))
            mask |= c == 0 ? 0 : anyUnset(unset, c + i * 2, 2)
            fillUnset(unset, d + i * 2, 2, spread(mask))
            if op == GlslOp.Frexp or op == GlslOp.FrexpStruct
            {
                unset[args[2] + i] = spread(mask)
            }
            else if op == GlslOp.Modf or op == GlslOp.ModfStruct
            {
                fillUnset(unset, args[2] + i * 2, 2, spread(mask))
            }

            if mask != 0
            {
                continue
            }

            let x       = getDouble(mem, a, i)
            let y       = b != 0 and not scale ? getDouble(mem, b, i) : 0.0_f64
            let z       = c != 0 ? getDouble(mem, c, i) : 0.0_f64
            var outside = false
            switch op
            {
            case GlslOp.Sqrt:        outside = x < 0
            case GlslOp.InverseSqrt: outside = x <= 0
            case GlslOp.FClamp, GlslOp.NClamp: outside = y > z
            case GlslOp.SmoothStep:  outside = x >= y
            case GlslOp.Ldexp:       outside = cast #bit (s32, mem[b + i]) > 1024
            default: break
            }

            if not outside
            {
                continue
            }

            if scale
            {
                discard .report(mod, lane, .Domain, "arguments %, % outside its domain", x, cast #bit (s32, mem[b + i]))
            }
            else if c != 0
            {
                discard .report(mod, lane, .Domain, "arguments %, %, % outside its domain", x, y, z)
            }
            else
            {
                discard .report(mod, lane, .Domain, "argument % outside its domain", x)
            }
        }
    }
}
