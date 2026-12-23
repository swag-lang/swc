#global namespace SoftGpu.Spirv

using Swag, Core

// Instructions on scalars of 8, 16 and 64 bits.
//
// The register layout gives a component of 8 or 16 bits a word of its own, whose other bits are
// zero whatever the sign of the type, and a component of 64 bits two words, the low one first.
// A copy, a phi, a call or a composite moves words, so it does not depend on the width. What does
// decodes into an `Ins.Typed` instruction: `[op, length, family, ...]`, with `length` its number of
// words. A module that declares only 32-bit types decodes into none.

// Families of the `Ins.Typed` instructions, with the operands that follow the family.
#[Swag.Incomplete]
enum TypedFamily: u32
{
    Narrow             // `[sub, bits, d, a, b, lanes, bStride]`, see narrow.swg.
    Convert            // `[source kind, destination kind, d, a, lanes]`.
    Repack             // `[d, a, source bits, source lanes, destination bits, destination lanes]`.
    ExtractWide        // `[d, v, index, n]`: a component of 64 bits.
    InsertWide         // `[d, v, c, index, n]`: a component of 64 bits.
    LoopCount          // `[slot, loops]`: counts an iteration, and clears the counters of the loops inside.
    LoopReset          // `[slot, loops]`: clears the counters of the loops of a function.
    HalfFma            // `[d, a, b, c, lanes]`, see half.swg.
    Double             // `[op, d, a, b, lanes, bStep]`, see double.swg.
    DoubleDot          // `[d, a, b, n]`.
    DoubleFunction     // `[op, d, second, lanes, a, inputs, b, c]`.
}

// Position of the first operand of an `Ins.Typed` instruction, after its family.
const TypedArgs = 3

// Type of the components of a scalar, vector or matrix type.
#[Swag.Incomplete]
enum ScalarKind: u32
{
    None
    Bool
    U8
    S8
    U16
    S16
    U32
    S32
    U64
    S64
    F16
    F32
    F64
}

// Returns the width of a component in bits.
func scalarBits(kind: ScalarKind)->u32
{
    switch kind
    {
    case .U8, .S8:                return 8
    case .U16, .S16, .F16:        return 16
    case .Bool, .U32, .S32, .F32: return 32
    case .U64, .S64, .F64:        return 64
    default:                      return 0
    }
}

// Returns the number of words that a component takes in the register layout.
func scalarWords(kind: ScalarKind)->u32 => scalarBits(kind) == 64 ? 2 : 1

// Returns whether a component is a signed integer.
func isSignedKind(kind: ScalarKind)->bool => kind == .S8 or kind == .S16 or kind == .S32 or kind == .S64

// Returns whether a component is an integer.
func isIntegerKind(kind: ScalarKind)->bool => kind >= .U8 and kind <= .S64

// Returns whether a component is an integer of 8 or 16 bits.
func isNarrowKind(kind: ScalarKind)->bool => kind >= .U8 and kind <= .S16

// Returns the kind of an integer.
func integerKind(bits: u32, signed: bool)->ScalarKind
{
    switch bits
    {
    case 8:  return signed ? .S8 : .U8
    case 16: return signed ? .S16 : .U16
    case 64: return signed ? .S64 : .U64
    default: return signed ? .S32 : .U32
    }
}

// Returns a mask of the lowest `bits` bits of a word.
#[Swag.Inline]
func widthMask(bits: u32)->u32 => bits >= 32 ? 0xFFFF_FFFF : (1_u32 << bits) - 1

// Returns the value of the lowest `bits` bits of a word, as a signed integer.
#[Swag.Inline]
func signExtend(value, bits: u32)->s32 => (cast #bit (s32, value) << (32 - bits)) >> (32 - bits)

// Copies `count` components of 8 or 16 bits from a buffer to the register layout.
func loadComponents(dst: [*] u32, src: [*] const u8, count, bytes: u32)
{
    for i in count
    {
        dst[i] = bytes == 1 ? cast(u32, src[i]) : Math.make16(src[i * 2 + 1], src[i * 2])
    }
}

// Copies `count` components of 8 or 16 bits from the register layout to a buffer.
func storeComponents(dst: [*] u8, src: [*] const u32, count, bytes: u32)
{
    for i in count
    {
        dst[i * bytes] = cast(u8, src[i] & 0xFF)
        if bytes == 2
        {
            dst[i * 2 + 1] = cast(u8, (src[i] >> 8) & 0xFF)
        }
    }
}

// Reads a column of a row-major matrix, whose components are `stride` bytes apart.
func loadRowMajorColumn(mod: *const Module, type, stride: u32, base: [*] u8, size: u64, offset: u32, dst: [*] u32, count: u32)
{
    for r in count
    {
        loadExplicit(mod, type, 0, base, size, offset + r * stride, dst + r * mod.types[type].words)
    }
}

// Writes a column of a row-major matrix, whose components are `stride` bytes apart.
func storeRowMajorColumn(mod: *const Module, type, stride: u32, base: [*] u8, size: u64, offset: u32, src: [*] u32, count: u32)
{
    for r in count
    {
        storeExplicit(mod, type, 0, base, size, offset + r * stride, src + r * mod.types[type].words)
    }
}

// Returns whether a type is a single component.
func isComponent(kind: TypeKind)->bool => kind == .Bool or kind == .Int or kind == .Float

impl Decoder
{
    // Returns the type of the components of a type, `None` when it is not a scalar, a vector or a matrix.
    mtd scalarKind(type: u32)->ScalarKind
    {
        let info = .typeOf(type)
        switch info.kind
        {
        case .Bool:  return .Bool
        case .Int:   return integerKind(info.bits, info.signed)
        case .Vector, .Matrix: return .scalarKind(info.elem)
        case .Float: return info.bits == 16 ? .F16 : (info.bits == 64 ? .F64 : .F32)
        default:     return .None
        }
    }

    // Returns the type of the components of a value, `None` for an id that is not such a value.
    mtd valueKind(id: u32)->ScalarKind
    {
        if id >= .ids.count or .ids[id].kind != .Value
        {
            return .None
        }

        return .scalarKind(.ids[id].type)
    }

    // Returns the number of components of a value: a matrix counts those of every column.
    mtd componentsOf(id: u32)->u32 => .wordsOfValue(id) / scalarWords(.valueKind(id))

    // Returns the first word of a constant or of a switch literal in the register layout. SPIR-V
    // extends the sign of a narrow one.
    mtd registerWord(type, word: u32)->u32
    {
        let kind = .scalarKind(type)
        return isNarrowKind(kind) ? word & widthMask(scalarBits(kind)) : word
    }

    // Emits an `Ins.Typed` instruction from its operands.
    mtd emitTyped(family: TypedFamily, operands: [..] const u32)
    {
        .op(.Typed)
        .emit(cast(u32, operands.count) + TypedArgs)
        .emit(cast(u32, family))
        for value in operands
        {
            .emit(value)
        }
    }

    // Emits the conversion of `lanes` components.
    mtd emitConvert(source, target: ScalarKind, d, a, lanes: u32)
    {
        .emitTyped(.Convert, [cast(u32, source), cast(u32, target), d, a, lanes])
    }

    // Builds the error of an instruction that does not run on the components it is given.
    mtd unsupportedWidth(kind: ScalarKind, opcode: SpvOp) fail
    {
        fail rejection(Format.toString("unsupported %-bit % instruction %",
                                       scalarBits(kind),
                                       isIntegerKind(kind) ? "integer" : "float",
                                       spvOpName(cast(u32, opcode))))
    }

    // Returns the component that a conversion reads: the instruction, not the type, tells its sign.
    mtd sourceKind(id: u32, opcode: SpvOp)->ScalarKind
    {
        let kind = .valueKind(id)
        if not isIntegerKind(kind)
        {
            return kind
        }

        return integerKind(scalarBits(kind), opcode == SpvOp.SConvert or opcode == SpvOp.ConvertSToF)
    }

    // Returns the component that a conversion writes, see [[Prism.SoftGpu.Spirv.Decoder.sourceKind]].
    mtd resultKind(id: u32, opcode: SpvOp)->ScalarKind
    {
        let kind = .valueKind(id)
        if not isIntegerKind(kind)
        {
            return kind
        }

        return integerKind(scalarBits(kind), opcode == SpvOp.SConvert or opcode == SpvOp.ConvertFToS)
    }

    // Emits an instruction whose operands or result have components that are not 32-bit wide, and
    // returns whether it did. What does not depend on the width is left to the common path.
    mtd emitTypedInstruction(at, len: u32, opcode: SpvOp)->bool fail
    {
        if not .typed or .widened or len < 2
        {
            return false
        }

        switch opcode
        {
        case SpvOp.Undef, SpvOp.Load, SpvOp.Store, SpvOp.CopyMemory, SpvOp.AccessChain,
             SpvOp.InBoundsAccessChain, SpvOp.CopyObject, SpvOp.CopyLogical,
             SpvOp.CompositeConstruct, SpvOp.CompositeExtract, SpvOp.CompositeInsert,
             SpvOp.Phi, SpvOp.FunctionCall, SpvOp.FunctionParameter, SpvOp.ArrayLength,
             SpvOp.Variable, SpvOp.Function, SpvOp.SampledImage, SpvOp.Image:
            return false

        case SpvOp.Switch:
            if scalarWords(.valueKind(.word(at, 1))) == 2
            {
                fail reject("unsupported OpSwitch on a 64-bit integer")
            }

            return false

        case SpvOp.VectorShuffle:
            return .emitWideShuffle(at, len)

        case SpvOp.VectorExtractDynamic:
            if scalarWords(.valueKind(.word(at, 3))) != 2
            {
                return false
            }

            .emitTyped(.ExtractWide, [.slotOf(.word(at, 2)), .slotOf(.word(at, 3)), .slotOf(.word(at, 4)), .componentsOf(.word(at, 3))])
            return true

        case SpvOp.VectorInsertDynamic:
            if scalarWords(.valueKind(.word(at, 3))) != 2
            {
                return false
            }

            .emitTyped(.InsertWide, [.slotOf(.word(at, 2)), .slotOf(.word(at, 3)), .slotOf(.word(at, 4)), .slotOf(.word(at, 5)), .componentsOf(.word(at, 3))])
            return true

        case SpvOp.Select:
            if .valueKind(.word(at, 4)) != .F64
            {
                return false
            }

            .emitDoubleSelect(at)
            return true

        case SpvOp.Bitcast:
            return .emitRepack(.word(at, 2), .word(at, 3))

        case SpvOp.UConvert, SpvOp.SConvert, SpvOp.ConvertSToF, SpvOp.ConvertUToF,
             SpvOp.ConvertFToS, SpvOp.ConvertFToU, SpvOp.FConvert:
            return try .emitTypedConversion(at, opcode)

        case SpvOp.AtomicStore:
            return try .checkAtomicWidth(.word(at, 4), opcode)

        case SpvOp.AtomicLoad, SpvOp.AtomicExchange, SpvOp.AtomicCompareExchange,
             SpvOp.AtomicIIncrement, SpvOp.AtomicIDecrement, SpvOp.AtomicIAdd,
             SpvOp.AtomicISub, SpvOp.AtomicSMin, SpvOp.AtomicUMin, SpvOp.AtomicSMax,
             SpvOp.AtomicUMax, SpvOp.AtomicAnd, SpvOp.AtomicOr, SpvOp.AtomicXor:
            return try .checkAtomicWidth(.word(at, 2), opcode)

        case SpvOp.ImageSampleImplicitLod, SpvOp.ImageSampleExplicitLod,
             SpvOp.ImageSampleDrefImplicitLod, SpvOp.ImageSampleDrefExplicitLod,
             SpvOp.ImageSampleProjImplicitLod, SpvOp.ImageSampleProjExplicitLod,
             SpvOp.ImageSampleProjDrefImplicitLod, SpvOp.ImageSampleProjDrefExplicitLod,
             SpvOp.ImageFetch, SpvOp.ImageGather, SpvOp.ImageDrefGather,
             SpvOp.ImageRead, SpvOp.ImageWrite, SpvOp.ImageQueryLod:
            let kind = .valueKind(.word(at, opcode == SpvOp.ImageWrite ? 2 : 4))
            if scalarBits(kind) != 32
            {
                try .unsupportedWidth(kind, opcode)
            }

            return false

        case SpvOp.ExtInst:
            return try .emitTypedFunction(at, len)

        default:
            break
        }

        if len < 4 or not producesValue(cast(u32, opcode))
        {
            return false
        }

        let kind = .valueKind(.word(at, 3))
        if isNarrowKind(kind)
        {
            try .emitNarrow(at, len, opcode)
            return true
        }

        if kind == .F16
        {
            try .emitHalf(at, len, opcode)
            return true
        }

        if kind == .F64
        {
            try .emitDouble(at, opcode)
            return true
        }

        // The amount of a shift has its own width.
        let shift = opcode == SpvOp.ShiftLeftLogical or
                    opcode == SpvOp.ShiftRightLogical or
                    opcode == SpvOp.ShiftRightArithmetic
        if shift and (kind == .U32 or kind == .S32) and scalarWords(.valueKind(.word(at, 4))) == 2
        {
            try .emitNarrow(at, len, opcode)
            return true
        }

        return false
    }

    // Rejects an atomic on components that memory cannot exchange in one operation here.
    mtd checkAtomicWidth(id: u32, opcode: SpvOp)->bool fail
    {
        let kind = .valueKind(id)
        if kind != .U32 and
           kind != .S32 and
           kind != .U64 and
           kind != .S64 and
           kind != .F32 and
           kind != .None
        {
            try .unsupportedWidth(kind, opcode)
        }

        return false
    }

    // Emits a conversion between components of different kinds, when one of them is not 32-bit wide.
    mtd emitTypedConversion(at: u32, opcode: SpvOp)->bool fail
    {
        let res    = .word(at, 2)
        let src    = .word(at, 3)
        let source = .sourceKind(src, opcode)
        let target = .resultKind(res, opcode)
        if scalarBits(source) >= 32 and scalarBits(target) >= 32 and source != .F64 and target != .F64
        {
            return false
        }

        if .decoValue(res, .FPRoundingMode) != 0
        {
            fail reject("unsupported rounding mode of a conversion (only to nearest even is executed)")
        }

        .emitConvert(source, target, .slotOf(res), .slotOf(src), .componentsOf(res))
        return true
    }

    // Emits a shuffle of components of 64 bits.
    mtd emitWideShuffle(at, len: u32)->bool
    {
        let res    = .word(at, 2)
        let first  = .word(at, 3)
        let second = .word(at, 4)
        if scalarWords(.valueKind(first)) != 2
        {
            return false
        }

        let count = .componentsOf(first)
        for i in len - 5 where .word(at, 5 + i) != NoValue
        {
            let sel = .word(at, 5 + i)
            let src = sel < count ? .slotOf(first) + sel * 2 : .slotOf(second) + (sel - count) * 2
            .emitCopy(.slotOf(res) + i * 2, src, 2)
        }

        return true
    }

    // Emits a bit cast between vectors whose components have different widths, and returns whether
    // the words of the value change. The first component holds the lowest bits.
    mtd emitRepack(res, src: u32)->bool
    {
        let source   = scalarBits(.valueKind(src))
        let target   = scalarBits(.valueKind(res))
        let fromBits = Math.min(source, 32)
        let toBits   = Math.min(target, 32)

        // A device address has no scalar kind, and holds the words of an integer of 64 bits.
        if fromBits == toBits or fromBits == 0 or toBits == 0
        {
            return false
        }

        .emitTyped(.Repack, [.slotOf(res), .slotOf(src), fromBits, .wordsOfValue(src), toBits, .wordsOfValue(res)])
        return true
    }

    // Emits a function of GLSL.std.450 on components that are not 32-bit wide, and returns whether it did.
    mtd emitTypedFunction(at, len: u32)->bool fail
    {
        if .word(at, 3) != .glslSet or len < 6
        {
            return false
        }

        let kind = .valueKind(.word(at, 5))
        if isIntegerKind(kind) and scalarBits(kind) != 32
        {
            try .emitIntegerFunction(at, kind)
            return true
        }

        if kind == .F16
        {
            try .emitHalf(at, len, .ExtInst)
            return true
        }

        if kind == .F64
        {
            try .emitDoubleFunction(at, len)
            return true
        }

        if .word(at, 4) == cast(u32, GlslOp.PackDouble2x32)
        {
            .emitCopy(.slotOf(.word(at, 2)), .slotOf(.word(at, 5)), 2)
            return true
        }

        return false
    }
}

// Returns component `i` of the kind `kind` at `at`, with its sign extended to 64 bits.
#[Swag.Inline]
func readInteger(mem: [*] u32, at: u32, kind: ScalarKind, i: u32)->u64
{
    switch kind
    {
    case .U64, .S64: return get64(mem, at + i * 2)
    case .S8:        return cast #bit (u64, cast(s64, signExtend(mem[at + i], 8)))
    case .S16:       return cast #bit (u64, cast(s64, signExtend(mem[at + i], 16)))
    case .S32:       return cast #bit (u64, cast(s64, cast #bit (s32, mem[at + i])))
    default:         return mem[at + i]
    }
}

// Writes the lowest bits of `value` to component `i` of the kind `kind` at `at`.
#[Swag.Inline]
func writeInteger(mem: [*] u32, at: u32, kind: ScalarKind, i: u32, value: u64)
{
    if scalarBits(kind) == 64
    {
        set64(mem, at + i * 2, value)
    }
    else
    {
        mem[at + i] = cast(u32, value & 0xFFFF_FFFF) & widthMask(scalarBits(kind))
    }
}

// Moves `srcLanes` components of `srcBits` bits to components of `dstBits` bits, the lowest first.
func repack(mem: [*] u32, d, a, srcBits, srcLanes, dstBits, dstLanes: u32)
{
    for i in dstLanes
    {
        mem[d + i] = 0
    }

    let srcBytes = srcBits / 8
    let dstBytes = dstBits / 8
    for k in srcBytes * srcLanes
    {
        let byte = (mem[a + k / srcBytes] >> (k % srcBytes * 8)) & 0xFF
        mem[d + k / dstBytes] |= byte << (k % dstBytes * 8)
    }
}

// Executes an `Ins.Typed` instruction.
#[Swag.Safety(.All, false)]
func execTyped(mem: [*] u32, rec: [*] u32)
{
    let args = rec + TypedArgs
    switch cast(TypedFamily, rec[2])
    {
    case TypedFamily.Narrow:
        execNarrow(mem, args)

    case TypedFamily.Convert:
        execConvert(mem, cast(ScalarKind, args[0]), cast(ScalarKind, args[1]), args[2], args[3], args[4])

    case TypedFamily.Repack:
        repack(mem, args[0], args[1], args[2], args[3], args[4], args[5])

    case TypedFamily.ExtractWide:
        let index = mem[args[2]]
        set64(mem, args[0], index < args[3] ? get64(mem, args[1] + index * 2) : 0)

    case TypedFamily.InsertWide:
        let index = mem[args[3]]
        Memory.copy(mem + args[0], mem + args[1], args[4] * 8)
        if index < args[4]
        {
            set64(mem, args[0] + index * 2, get64(mem, args[2]))
        }

    case TypedFamily.LoopCount:
        mem[args[0]] += 1
        Memory.clear(mem + args[0] + 1, args[1] * 4)

    case TypedFamily.LoopReset:
        Memory.clear(mem + args[0], args[1] * 4)

    case TypedFamily.HalfFma:
        execHalfFma(mem, args)

    case TypedFamily.Double:
        execDouble(mem, args)

    case TypedFamily.DoubleDot:
        setDouble(mem, args[0], 0, dotDouble(mem, args[1], args[2], args[3]))

    case TypedFamily.DoubleFunction:
        execDoubleFunction(mem, args)

    default:
        break
    }
}

impl Machine
{
    // Checks an `Ins.Typed` instruction, and writes the masks of its result.
    #[Swag.Safety(.All, false)]
    mtd checkTyped(mod: *const Module, lane: *Lane, rec: [*] u32)
    {
        let args  = rec + TypedArgs
        let mem   = lane.mem.storage()
        let unset = lane.unset.storage()
        switch cast(TypedFamily, rec[2])
        {
        case TypedFamily.Narrow:
            .checkNarrow(mod, lane, args)

        case TypedFamily.Convert:
            .checkConvert(mod, lane, cast(ScalarKind, args[0]), cast(ScalarKind, args[1]), args[2], args[3], args[4])

        case TypedFamily.Repack:
            repack(unset, args[0], args[1], args[2], args[3], args[4], args[5])

        case TypedFamily.ExtractWide:
            let index = args[2]
            .checkIndex(mod, lane, lane.site, index, args[3])
            if unset[index] != 0
            {
                fillUnset(unset + args[0], 2, NoValue)
            }
            else
            {
                let at = args[1] + mem[index] * 2
                for i in 2
                {
                    unset[args[0] + i] = mem[index] < args[3] ? unset[at + i] : 0
                }
            }

        case TypedFamily.InsertWide:
            let index = args[3]
            .checkIndex(mod, lane, lane.site, index, args[4])
            for i in args[4] * 2
            {
                unset[args[0] + i] = unset[index] != 0 ? NoValue : (mem[index] == i / 2 ? unset[args[2] + (i & 1)] : unset[args[1] + i])
            }

        case TypedFamily.HalfFma:
            for i in args[4]
            {
                unset[args[0] + i] = spread(unset[args[1] + i] | unset[args[2] + i] | unset[args[3] + i])
            }

        case TypedFamily.Double:
            .checkDouble(lane, args)

        case TypedFamily.DoubleDot:
            fillUnset(unset + args[0], 2, spread(anyUnset(unset, args[1], args[3] * 2) | anyUnset(unset, args[2], args[3] * 2)))

        case TypedFamily.DoubleFunction:
            .checkDoubleFunction(mod, lane, args)

        default:
            break
        }
    }

    // Checks a conversion of `lanes` components, and writes the masks of its result.
    mtd checkConvert(mod: *const Module, lane: *Lane, source, target: ScalarKind, d, a, lanes: u32)
    {
        let unset = lane.unset.storage()
        let mem   = lane.mem.storage()
        if isIntegerKind(source) and isIntegerKind(target)
        {
            // The bits of an extended sign depend on the bit that they repeat.
            for i in lanes
            {
                let mask = readInteger(unset, a, source, i)
                writeInteger(unset, d, target, i, scalarBits(source) < 32 and not isSignedKind(source) ? mask & widthMask(scalarBits(source)) : mask)
            }

            return
        }

        for i in lanes
        {
            let step = scalarWords(source)
            let mask = anyUnset(unset, a + i * step, step)
            fillUnset(unset + d + i * scalarWords(target), scalarWords(target), spread(mask))
            if mask != 0 or not isIntegerKind(target)
            {
                continue
            }

            // The value is undefined when its integral part does not fit.
            let value = readFloat(mem, a, source, i)
            if not fitsInteger(value, target)
            {
                if let fault = .report(mod, lane, .Domain)
                {
                    fault.detail = Format.toString("converts % to a%signed %-bit integer", value, isSignedKind(target) ? " " : "n un", scalarBits(target))
                }
            }
        }
    }
}
