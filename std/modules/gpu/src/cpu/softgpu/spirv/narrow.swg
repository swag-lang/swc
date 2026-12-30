#global namespace SoftGpu.Spirv
#global #[Swag.StrictSafety]

using Swag, Core, Gpu.SoftGpu.Image

// Operations of the instructions on 8 and 16-bit integers.
//
// The operands of the family `TypedFamily.Narrow` are `[sub, bits, d, a, b, lanes, bStride]`: `sub` is
// a [[Gpu.SoftGpu.Spirv.Wide]], `bits` the width of the first operand. The second operand is a shift
// amount of any width, with `bStride` two for a 64-bit one, or a component like the first.
// A 32-bit integer shifted by a 64-bit amount is the only instruction with `bits` at 32.

impl Decoder
{
    // Emits `lanes` operations on narrow integers.
    mtd emitNarrowOp(sub: Wide, bits, d, a, b, lanes, bStride: u32)
        where ends any Module.code
        where ends any Module.sites
    {
        .emitTyped(.Narrow, [cast(u32, sub), bits, d, a, b, lanes, bStride])
    }

    // Emits an instruction whose first operand has 8 or 16-bit integers.
    mtd emitNarrow(at, len: u32, opcode: SpvOp) fail
        where ends any Module.code
        where ends any Module.sites
    {
        let first = .word(at, 3)
        let kind  = .valueKind(first)
        var ok    = false
        var sub   = wideOp(opcode, ref ok)
        switch opcode
        {
        case SpvOp.BitwiseAnd:
            sub = .And

        case SpvOp.BitwiseOr:
            sub = .Or

        case SpvOp.BitwiseXor:
            sub = .Xor

        case SpvOp.Not:
            sub = .Not

        default:
            if not ok
            {
                try .unsupportedWidth(kind, opcode)
            }
        }

        let second = len > 4 ? .word(at, 4) : first
        .emitNarrowOp(sub, scalarBits(kind), .operand(at, 2), .slotOf(first), .slotOf(second), .componentsOf(first), scalarWords(.valueKind(second)))
    }

    // Emits a scalar integer operation in the instruction family for its kind.
    mtd emitIntegerOp(sub: Wide, kind: ScalarKind, d, a, b, lanes: u32)
        where ends any Module.code
        where ends any Module.sites
    {
        let bits = scalarBits(kind)
        if bits == 64
        {
            .emitWide(sub, d, a, b, lanes, 2)
        }
        else
        {
            .emitNarrowOp(sub, bits, d, a, b, lanes, 1)
        }
    }

    // Emits a function of GLSL.std.450 on 8, 16 or 64-bit integers.
    mtd emitIntegerFunction(at: u32, kind: ScalarKind) fail
        where ends any Module.code
        where ends any Module.sites
        where ends any Module.template
    {
        let d     = .operand(at, 2)
        let a     = .operand(at, 5)
        let lanes = .componentsOf(.word(at, 5))

        switch cast(GlslOp, .word(at, 4))
        {
        case GlslOp.UMin:
            .emitIntegerOp(.UMin, kind, d, a, .operand(at, 6), lanes)

        case GlslOp.UMax:
            .emitIntegerOp(.UMax, kind, d, a, .operand(at, 6), lanes)

        case GlslOp.SMin:
            .emitIntegerOp(.SMin, kind, d, a, .operand(at, 6), lanes)

        case GlslOp.SMax:
            .emitIntegerOp(.SMax, kind, d, a, .operand(at, 6), lanes)

        case GlslOp.SAbs:
            .emitIntegerOp(.SAbs, kind, d, a, a, lanes)

        case GlslOp.SSign:
            .emitIntegerOp(.SSign, kind, d, a, a, lanes)

        case GlslOp.UClamp, GlslOp.SClamp:
            let signed = .word(at, 4) == cast(u32, GlslOp.SClamp)
            let low    = .alloc(.operandWords(at, 5))
            .emitIntegerOp(signed ? .SMax : .UMax, kind, low, a, .operand(at, 6), lanes)
            .emitIntegerOp(signed ? .SMin : .UMin, kind, d, low, .operand(at, 7), lanes)

        default:
            fail rejection(Format.toString("unsupported GLSL.std.450 instruction % on %-bit integers", glslOpName(.word(at, 4)), scalarBits(kind)))
        }
    }
}

// Executes an instruction on narrow integers from its operands. The result keeps the low bits,
// so its word arithmetic can wrap.
#[Swag.Safety(.Overflow, false)]
func execNarrow(mem: [..] u32, args: [..] const u32)
{
    let op    = cast(Wide, args[0])
    let bits  = args[1]
    let d     = args[2]
    let a     = args[3]
    let b     = args[4]
    let bStep = args[6]
    for i in args[5]
    {
        let x      = mem[a + i]
        let y      = mem[b + i * bStep]
        let sx     = signExtend(x, bits)
        let sy     = signExtend(y, bits)
        let amount = y & (bits - 1)
        var r      = 0_u32
        switch op
        {
        case Wide.Add:
            r = x + y

        case Wide.Sub:
            r = x - y

        case Wide.Mul:
            r = x * y

        case Wide.UDiv:
            r = y == 0 ? 0 : x / y

        case Wide.UMod:
            r = y == 0 ? 0 : x % y

        case Wide.SDiv:
            r = sy == 0 ? 0 : cast #bit (u32, sx / sy)

        case Wide.SRem:
            r = sy == 0 ? 0 : cast #bit (u32, sx % sy)

        case Wide.SMod:
            let rest = sy == 0 ? 0 : sx % sy
            r = cast #bit (u32, rest != 0 and (rest ^ sy) < 0 ? rest + sy : rest)

        case Wide.Shl:
            r = x << amount

        case Wide.ShrL:
            r = x >> amount

        case Wide.ShrA:
            r = cast #bit (u32, sx >> amount)

        case Wide.IEq:
            r = x == y ? 1 : 0

        case Wide.INe:
            r = x != y ? 1 : 0

        case Wide.UGt:
            r = x > y ? 1 : 0

        case Wide.UGe:
            r = x >= y ? 1 : 0

        case Wide.ULt:
            r = x < y ? 1 : 0

        case Wide.ULe:
            r = x <= y ? 1 : 0

        case Wide.SGt:
            r = sx > sy ? 1 : 0

        case Wide.SGe:
            r = sx >= sy ? 1 : 0

        case Wide.SLt:
            r = sx < sy ? 1 : 0

        case Wide.SLe:
            r = sx <= sy ? 1 : 0

        case Wide.Neg:
            r = 0 - x

        case Wide.Not:
            r = ~x

        case Wide.And:
            r = x & y

        case Wide.Or:
            r = x | y

        case Wide.Xor:
            r = x ^ y

        case Wide.UMin:
            r = y < x ? y : x

        case Wide.UMax:
            r = x < y ? y : x

        case Wide.SMin:
            r = sy < sx ? y : x

        case Wide.SMax:
            r = sx < sy ? y : x

        case Wide.SAbs:
            r = sx < 0 ? 0 - x : x

        case Wide.SSign:
            r = sx > 0 ? 1 : (sx < 0 ? 0xFFFF_FFFF : 0)

        case Wide.BitCount:
            r = Swag.countOnes(x)

        default:
            break
        }

        mem[d + i] = r & widthMask(bits)
    }
}

impl Machine
{
    // Checks an instruction on narrow integers from its operands, and writes the masks of its result.
    mtd checkNarrow(mod: *const Module, lane: *Lane, args: [..] const u32)
        where ends .faults
    {
        let mem   = lane.mem.toSlice()
        let unset = lane.unset.toSlice()
        let op    = cast(Wide, args[0])
        let bits  = args[1]
        let width = widthMask(bits)
        let bStep = args[6]
        let unary = op == Wide.Neg or
                    op == Wide.Not or
                    op == Wide.SAbs or
                    op == Wide.SSign or
                    op == Wide.BitCount
        for i in args[5]
        {
            // A variable never set has every bit of its word unset, those above its width too.
            let ta = args[3] + i
            let tb = args[4] + i * bStep
            let d  = args[2] + i
            let ua = unset[ta] & width
            let ub = unary ? 0 : (bStep == 2 ? unset[tb] | unset[tb + 1] : unset[tb])
            switch op
            {
            case Wide.Not:
                unset[d] = ua

            case Wide.And:
                unset[d] = ((ua & ub) | (ua & mem[tb]) | (ub & mem[ta])) & width

            case Wide.Or:
                unset[d] = ((ua & ub) | (ua & ~mem[tb]) | (ub & ~mem[ta])) & width

            case Wide.Xor:
                unset[d] = (ua | ub) & width

            case Wide.Shl, Wide.ShrL, Wide.ShrA:
                if ub != 0
                {
                    unset[d] = width
                    continue
                }

                let amount = mem[tb] & (bits - 1)
                .checkShift(mod, lane, bStep == 2 ? readScalar(mem, tb, .U64, 0) : mem[tb], bits)
                switch op
                {
                case Wide.Shl:  unset[d] = (ua << amount) & width
                case Wide.ShrL: unset[d] = ua >> amount
                default:        unset[d] = cast #bit (u32, signExtend(ua, bits) >> amount) & width
                }

            case Wide.UDiv, Wide.UMod, Wide.SDiv, Wide.SRem, Wide.SMod:
                if (ua | ub) == 0
                {
                    let signed = op != Wide.UDiv and op != Wide.UMod
                    .checkDivision(mod, lane, mem[tb] == 0, signed and mem[tb] == width and mem[ta] == (width >> 1) + 1)
                }

                unset[d] = spread(ua | ub) & width

            case Wide.Mul:
                let zero = (ua == 0 and mem[ta] == 0) or (ub == 0 and mem[tb] == 0)
                unset[d] = zero ? 0 : spread(ua | ub) & width

            default:
                unset[d] = spread(ua | ub) & width
            }
        }
    }
}
