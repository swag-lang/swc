#global internal

using Core

// States where a value that is written once comes from, when that lets an operand avoid a register.
private enum Origin: u8
{
    Unknown
    Constant     // `bits` is its value
    Slot         // `bits` is its offset in the frame
}

private struct ValueInfo
{
    bits:    u64
    writes:  u32
    reads:   u32     // Reads that need the register
    slotEnd: u32     // End of the slot in the frame, for a slot address
    origin:  Origin
}

// Translates the functions of a verified module to the form the interpreter runs.
struct Decoder
{
    module:       maybe *const IrModule                 // Module that has the host functions
    sources:      Array!{*const IrFunction}             // Its functions, or others to run instead
    places:       maybe *const HashTable!{u32, u32}     // Index of each function that the code names, which is the name itself without it
    dataAddress:  u64                                   // Address of the module data in the interpreter
    tokenAddress: u64                                   // Address that stands for function zero
    code:         Array!{ByteInst}
    positions:    Array!{u32}     // Source position of each instruction
    lists:        Array!{u32}     // Registers of the call arguments
    functions:    Array!{ByteFunction}
    signatures:   HashTable!{String, u32}     // Index of each signature, by its types
    shorter:      Array!{u32}     // Signature without the last parameter of each one when that is an address, or `NoValue`
    wideMultiply: u32             // Function that one instruction replaces, or `NoValue`
    fuses:        bool            // Works on the code to make it run faster

    private
    {
        function:    maybe *const IrFunction
        split:       IrFunction     // The function, when its values had the lanes of a device
        spilled:     IrFunction     // The function, when its vector values had to go in memory
        values:      Array!{ValueInfo}
        slotOffsets: Array!{u32}
        blockStarts: Array!{u32}
        fixups:      Array!{u32}     // Jumps whose `d` is still a block index
        position:    u32
        scratch:     u32     // First of the two registers no value uses
    }
}

// Index of the instruction that decodes a function when it is called.
private const DecodePlace = 2_u32

impl Decoder
{
    // Forgets everything.
    mtd clear()
        where ends .signatures
    {
        .module = null
        .places = null
        .sources.clear()
        .code.clear()
        .positions.clear()
        .lists.clear()
        .functions.clear()
        .signatures.clear()
        .shorter.clear()
    }

    // Adds the instructions that belong to no function.
    mtd start()
        where ends .code
        where ends .positions
    {
        // A call that is refused something goes on after the first instruction, which ends it.
        .code.add(ByteInst{op: .Move})
        .code.add(ByteInst{op: .Stop})
        .code.add(ByteInst{op: .Decode})
        .positions.add([0_u32, 0, 0])
    }

    // Returns the index of the signature that takes `params` and returns `returnType`.
    mtd signatureOf(returnType: IrType, params: [..] const IrType)->u32
        where ends .shorter
    {
        var key: String
        key.append(cast(u8, '0'_u8 + cast(u8, returnType)))
        for type in params
        {
            key.append(cast(u8, '0'_u8 + cast(u8, type)))
        }

        if let known = .signatures.tryFind(key)
        {
            return known.value
        }

        let hasLast = params.count != 0 and params[params.count - 1] == .I64
        let less    = hasLast ? .signatureOf(returnType, params.count == 1 ? [] : params[0 until params.count - 1]) : NoValue
        let index   = cast(u32, .signatures.count)
        .signatures.add(#move key, index)
        .shorter.add(less)
        return index
    }

    // Returns the type that a byte of the key of a signature stands for.
    func typeOf(letter: u8)->IrType
    {
        for type in IrType where cast(u8, type) + '0'_u8 == letter
        {
            return type
        }

        return .Void
    }

    // Adds function `index`, whose code waits for its first call. Returns false when its frame is too large.
    mtd addFunction(index: u32)->bool
        where ends .functions
        where ends .slotOffsets
    {
        .select(index)
        let function = unwrap .function
        let frame    = .placeSlots()
        if frame > MaxFrameSize
        {
            return false
        }

        .functions.add(ByteFunction{
            code: DecodePlace,
            registers: cast(u32, function.values.count) + 2,
            frame: cast(u32, frame),
            params: function.paramCount,
            signature: NoValue})
        return true
    }

    // Finds the signature of each function, which only the calls by address compare.
    mtd addSignatures()
        where ends .shorter
    {
        if .functions.isEmpty() or .functions[0].signature != NoValue
        {
            return
        }

        for function, i in .sources
        {
            .functions[i].signature = .signatureOf(function.returnType, rangeOf(ref function.values, 0, function.paramCount))
        }
    }

    // Writes the code of function `index`.
    mtd decodeFunction(index: u32)
    {
        .select(index)
        let function = unwrap .function
        let first    = cast(u32, .code.count)
        .scratch = cast(u32, function.values.count)
        discard .placeSlots()
        .inspectValues()

        .blockStarts.clear()
        .fixups.clear()
        for ref block, i in function.blocks
        {
            .blockStarts.add(cast(u32, .code.count))
            .decodeBlock(block, cast(u32, i))
        }

        if .fuses
        {
            var fuser = ByteFuser{ref .code, ref .positions, ref .lists, ref .fixups, ref .blockStarts}
            fuser.run(first, .scratch + 2)
        }

        // A jump goes to an instruction relative to the one that follows it.
        for at in .fixups
        {
            let jump = ref .code[at]
            jump.d = .blockStarts[jump.d] - #wrap at - #wrap 1
        }

        .functions[index].code  = first
        .functions[index].count = cast(u32, .code.count) - first
    }
}

private impl Decoder
{
    // Makes function `index` the current one, with its vector values in memory.
    mtd select(index: u32)
    {
        var function = .sources[index]
        if hasLaneValues(function)
        {
            splitLaneValues(function, ref .split)
            function = ref .split
        }

        if hasVectorValues(function)
        {
            spillVectorValues(function, ref .spilled)
            function = ref .spilled
        }

        .function = function
    }

    // Returns the index of a function that the code names.
    mtd const placeOf(name: u32)->u32 => .places == null ? name : .places.find(name).value

    // Gives each slot its offset, and returns the size of the frame.
    mtd placeSlots()->u64
    {
        var size = 0_u64
        .slotOffsets.clear()
        for ref slot in .function!.slots
        {
            size = Memory.align(size, slot.align)
            .slotOffsets.add(cast(u32, size & 0xFFFF_FFFF))
            size += slot.size
        }

        return Memory.align(size, 16)
    }

    // Finds which values are constants, and how many reads need each register.
    mtd inspectValues()
    {
        let function = unwrap .function
        .values.clear()
        .values.resize(function.values.count)
        for i in function.paramCount
        {
            .values[i].writes = 1
        }

        for ref inst in function.code where inst.dst != NoValue and traitsOf(inst.op) & .Writes
        {
            let info = ref .values[inst.dst]
            info.writes += 1
            info.origin = .Constant
            switch inst.op
            {
            case .Const:
                info.bits = inst.imm & maskOf(inst.type)

            case .GlobalAddress:
                info.bits = .dataAddress + inst.imm

            case .FuncAddress:
                info.bits = .tokenAddress + cast(u64, .placeOf(inst.a)) * FunctionTokenSize

            case .HostAddress:
                info.bits = cast(u64, .module!.hosts[inst.a].address)

            case .SlotAddress:
                info.origin  = .Slot
                info.bits    = .slotOffsets[inst.a] + inst.imm
                info.slotEnd = .slotOffsets[inst.a] + function.slots[inst.a].size

            default:
                info.origin = .Unknown
            }
        }

        for ref info in .values where info.writes > 1
        {
            info.origin = .Unknown
        }

        for ref inst in function.code
        {
            let traits = traitsOf(inst)
            if traits & .ReadsA and not .slotAccess(inst)
            {
                .values[inst.a].reads += 1
            }

            if traits & .ReadsB
            {
                .values[inst.b].reads += 1
            }

            if traits & .ReadsImm
            {
                .values[inst.imm].reads += 1
            }

            if traits & .ReadsDst
            {
                .values[inst.dst].reads += 1
            }

            if traits & .ReadsList
            {
                for value in rangeOf(ref function.arguments, inst.b, inst.imm)
                {
                    .values[value].reads += 1
                }
            }

            // One of these reads becomes a constant of the instruction.
            if not (traits & .ReadsB) or inst.op == .Store or inst.op == .MemCopy or traits & .ReadsImm
            {
                continue
            }

            let plain = .operandsOf(inst)
            if .fitsImmediate(inst, plain.b)
            {
                .values[plain.b].reads -= 1
            }
        }
    }

    // Returns the operands with a constant last whenever the operation allows it.
    mtd operandsOf(inst: *const IrInst)->struct {a, b: u32}
    {
        if traitsOf(inst.op) & .Commutes and .values[inst.a].origin == .Constant
        {
            return {inst.b, inst.a}
        }

        return {inst.a, inst.b}
    }

    // Tells whether the last operand of `inst` can be a signed 32-bit constant of the instruction.
    mtd fitsImmediate(inst: *const IrInst, value: u32)->bool
    {
        let info = ref .values[value]
        if info.origin != .Constant
        {
            return false
        }

        switch inst.op
        {
        case .Add, .Sub, .Mul, .And:    return fitsSigned(info.bits, inst.type)
        case .Or, .Xor, .Eq, .Ne, .LtU: return cast #bit (s64, info.bits) == signExtend32(info.bits)

        // `x <= c` can become `x < c + 1`, which must exist.
        case .LeS: return fitsSigned(info.bits, inst.type) and signedOf(info.bits, inst.type) != Swag.S32.Max
        case .LeU: return info.bits < Swag.S32.Max
        case .Shl, .ShrS, .ShrU: return true
        case .LtS: return fitsSigned(info.bits, inst.type)
        default:   return false
        }
    }

    // Tells whether a load, a store or a `MemZero` works inside of a slot, at an offset known now.
    mtd slotAccess(inst: *const IrInst)->bool
    {
        let clears = inst.op == .MemZero
        if inst.op != .Load and inst.op != .Store and not clears
        {
            return false
        }

        let info = ref .values[inst.a]
        let at   = info.bits + #wrap (clears ? 0 : inst.imm)
        let size = clears ? inst.imm : sizeOf(inst.type)
        return info.origin == .Slot and at <= info.slotEnd and size <= info.slotEnd - at
    }

    mtd emit(op: ByteOp, d: u32, a: u32 = 0, b: u32 = 0, size: u8 = 0, extra: u16 = 0)
    {
        .code.add(ByteInst{op, size, extra, d, a, b})
        .positions.add(.position)
    }

    mtd emitConstant(d: u32, bits: u64)
    {
        .emitSize(.Const, d, bits)
    }

    // Emits an instruction that holds a 64-bit number.
    mtd emitSize(op: ByteOp, d: u32, bits: u64)
    {
        .emit(op, d, cast(u32, bits & 0xFFFF_FFFF), cast(u32, bits >> 32))
    }

    // Emits a jump to a block, whose `d` is resolved once the function is decoded.
    mtd emitJump(op: ByteOp, block: u32, a: u32 = 0, b: u32 = 0)
    {
        .fixups.add(cast(u32, .code.count))
        .emit(op, block, a, b)
    }

    // Brings register `d` back in the width of `type`.
    mtd emitNarrow(d: u32, type: IrType, source: u32 = NoValue)
    {
        let from = source == NoValue ? d : source
        switch type
        {
        case .I8:
            .emit(.Zext8, d, from)

        case .I16:
            .emit(.Zext16, d, from)

        case .I32:
            .emit(.Zext32, d, from)

        default:
            if from != d
            {
                .emit(.Move, d, from)
            }
        }
    }

    // Returns a register that holds value `a` sign-extended to 64 bits, `spare` when it takes one.
    mtd emitSigned(a: u32, type: IrType, spare: u32)->u32
    {
        switch type
        {
        case .I8:  .emit(.Sext8, spare, a)
        case .I16: .emit(.Sext16, spare, a)
        case .I32: .emit(.Sext32, spare, a)
        default:   return a
        }

        return spare
    }

    mtd decodeBlock(block: IrBlock, index: u32)
    {
        let function = unwrap .function
        let last     = block.first + block.count - 1
        for at in block.first until last
        {
            let inst = ref function.code[at]

            // The branch that follows a comparison takes its place when nothing else reads it.
            if at + 1 == last and .fusesWith(inst, ref function.code[last])
            {
                .position = inst.position
                .decodeCompareAndBranch(inst, ref function.code[last], index)
                return
            }

            .decode(inst)
        }

        .decodeEnd(ref function.code[last], index)
    }

    mtd fusesWith(inst, branch: *const IrInst)->bool
    {
        if branch.op != .Branch or not (traitsOf(inst.op) & .Compares) or isFloat(inst.type)
        {
            return false
        }

        let result = ref .values[branch.dst]
        return branch.dst == inst.dst and result.reads == 1 and result.writes == 1
    }

    mtd decodeEnd(inst: *const IrInst, index: u32)
    {
        .position = inst.position
        switch inst.op
        {
        case .Jump:
            if inst.a != index + 1
            {
                .emitJump(.Jump, inst.a)
            }

        case .Branch:
            if inst.a == index + 1
            {
                .emitJump(.JumpIfNot, inst.b, inst.dst)
            }
            else
            {
                .emitJump(.JumpIf, inst.a, inst.dst)
                if inst.b != index + 1
                {
                    .emitJump(.Jump, inst.b)
                }
            }

        case .Return:
            if inst.type == .Void
            {
                .emit(.Return, 0)
            }
            else
            {
                .emit(.Return, 0, inst.a, size: 1)
            }

        default:
            .emit(.Trap, 0, inst.imm < #typeof(IrTrap).values.count ? cast(u32, inst.imm) : 0)
        }
    }

    // Tests a condition and jumps with one instruction.
    mtd decodeCompareAndBranch(inst, branch: *const IrInst, index: u32)
    {
        // Jumps when the condition holds, unless the block to fall into is the one it selects.
        let inverted  = branch.a == index + 1
        let target    = inverted ? branch.b : branch.a
        let immediate = .fitsImmediate(inst, .operandsOf(inst).b)
        var {a, b}    = .operandsOf(inst)
        var type      = inst.type
        if (inst.op == .LtS or inst.op == .LeS) and type < .I32
        {
            // Narrow operands are compared as 64-bit ones.
            a = .emitSigned(a, type, .scratch)
            if not immediate
            {
                b = .emitSigned(b, type, .scratch + 1)
            }

            type = .I64
        }

        if immediate
        {
            .emitImmediateJump(inst, type, inverted, target, a, .values[b].bits)
        }
        else
        {
            switch inst.op
            {
            case .Eq:
                .emitJump(inverted ? .JumpNe : .JumpEq, target, a, b)

            case .Ne:
                .emitJump(inverted ? .JumpEq : .JumpNe, target, a, b)

            case .LtU, .LeU:
                let orEqual = (inst.op == .LeU) != inverted
                .emitJump(orEqual ? .JumpLeU : .JumpLtU, target, inverted ? b : a, inverted ? a : b)

            default:
                .emitSignedJump(inst.op == .LeS, inverted, target, a, b, type)
            }
        }

        let other = inverted ? branch.a : branch.b
        if other != index + 1
        {
            .emitJump(.Jump, other)
        }
    }

    mtd emitSignedJump(orEqual, inverted: bool, target, a, b: u32, type: IrType)
    {
        let left   = inverted ? b : a
        let right  = inverted ? a : b
        let equals = orEqual != inverted
        if type == .I64
        {
            .emitJump(equals ? .JumpLeS64 : .JumpLtS64, target, left, right)
        }
        else
        {
            .emitJump(equals ? .JumpLeS32 : .JumpLtS32, target, left, right)
        }
    }

    // Emits a comparison of `a` with a constant and its jump.
    mtd emitImmediateJump(inst: *const IrInst, type: IrType, inverted: bool, target, a: u32, bits: u64)
    {
        if inst.op == .Eq or inst.op == .Ne
        {
            .emitJump((inst.op == .Eq) != inverted ? .JumpEqI : .JumpNeI, target, a, lowBits(bits))
            return
        }

        // Only `<` and `>=` exist: `x <= c` is `x < c + 1`.
        let signed = inst.op == .LtS or inst.op == .LeS
        var bound  = signed ? signedOf(bits, inst.type) : cast #bit (s64, bits)
        if inst.op == .LeS or inst.op == .LeU
        {
            bound += 1
        }

        var op = inverted ? ByteOp.JumpGeUI : ByteOp.JumpLtUI
        if signed and type == .I64
        {
            op = inverted ? .JumpGeS64I : .JumpLtS64I
        }
        else if signed
        {
            op = inverted ? .JumpGeS32I : .JumpLtS32I
        }

        .emitJump(op, target, a, lowBits(cast #bit (u64, bound)))
    }

    mtd decode(inst: *const IrInst)
    {
        .position = inst.position
        let d    = inst.dst
        let type = inst.type
        switch inst.op
        {
        case .Nop:
            break

        case .Const, .GlobalAddress, .FuncAddress, .HostAddress:
            let info = ref .values[d]
            if info.writes > 1
            {
                .emitConstant(d, .constantOf(inst))
            }
            else if info.reads != 0
            {
                .emitConstant(d, info.bits)
            }

        case .SlotAddress:
            if .values[d].writes > 1 or .values[d].reads != 0
            {
                .emit(.SlotAddress, d, 0, .slotOffsets[inst.a] + cast(u32, inst.imm))
            }

        case .Copy, .BitCast, .ExtendU:
            .emit(.Move, d, inst.a)

        case .ExtendS:
            discard .emitSigned(inst.a, .typeOf(inst.a), d)
            .emitNarrow(d, type)

        case .Truncate:
            .emitNarrow(d, type, inst.a)

        case .Add, .Sub, .Mul, .And, .Or, .Xor, .Shl, .ShrS, .ShrU:
            .decodeInteger(inst)

        case .DivS:
            .emit(.DivS, d, inst.a, inst.b, cast(u8, 64 - sizeOf(type) * 8))

        case .RemS:
            .emit(.RemS, d, inst.a, inst.b, cast(u8, 64 - sizeOf(type) * 8))

        case .DivU:
            .emit(.DivU, d, inst.a, inst.b)

        case .RemU:
            .emit(.RemU, d, inst.a, inst.b)

        case .Neg:
            .emit(type == .I32 ? .Neg32 : .Neg64, d, inst.a)
            if type < .I32
            {
                .emitNarrow(d, type)
            }

        case .Not:
            .emit(.XorI, d, inst.a, Swag.U32.Max)
            if type < .I64
            {
                .emitNarrow(d, type)
            }

        case .MulHigh:
            .emit(.MulHigh, d, inst.a, inst.b)

        case .CountOnes:
            .emit(.CountOnes, d, inst.a)

        case .LeadingZeros:
            .emit(type == .I32 ? .LeadingZeros32 : .LeadingZeros64, d, inst.a)

        case .TrailingZeros:
            .emit(type == .I32 ? .TrailingZeros32 : .TrailingZeros64, d, inst.a)

        case .LoadThread:
            .emitConstant(d, 0)

        case .SwapBytes:
            .emit(type == .I32 ? .SwapBytes32 : .SwapBytes64, d, inst.a)

        case .Eq, .Ne, .LtS, .LeS, .LtU, .LeU:
            .decodeCompare(inst)

        case .AddF:
            .emit(type == .F32 ? .AddF32 : .AddF64, d, inst.a, inst.b)

        case .SubF:
            .emit(type == .F32 ? .SubF32 : .SubF64, d, inst.a, inst.b)

        case .MulF:
            .emit(type == .F32 ? .MulF32 : .MulF64, d, inst.a, inst.b)

        case .DivF:
            .emit(type == .F32 ? .DivF32 : .DivF64, d, inst.a, inst.b)

        case .NegF:
            .emit(type == .F32 ? .NegF32 : .NegF64, d, inst.a)

        case .SqrtF:
            .emit(type == .F32 ? .SqrtF32 : .SqrtF64, d, inst.a)

        case .FloorF:
            .emit(type == .F32 ? .FloorF32 : .FloorF64, d, inst.a)

        case .CeilF:
            .emit(type == .F32 ? .CeilF32 : .CeilF64, d, inst.a)

        case .TruncF:
            .emit(type == .F32 ? .TruncF32 : .TruncF64, d, inst.a)

        case .RoundF:
            .emit(type == .F32 ? .RoundF32 : .RoundF64, d, inst.a)

        case .MulAddF:
            .emit(type == .F32 ? .MulAddF32 : .MulAddF64, d, inst.a, inst.b)
            .emit(.Next, 0, cast(u32, inst.imm))

        case .EqF:
            .emit(type == .F32 ? .EqF32 : .EqF64, d, inst.a, inst.b)

        case .NeF:
            .emit(type == .F32 ? .NeF32 : .NeF64, d, inst.a, inst.b)

        case .LtF:
            .emit(type == .F32 ? .LtF32 : .LtF64, d, inst.a, inst.b)

        case .LeF:
            .emit(type == .F32 ? .LeF32 : .LeF64, d, inst.a, inst.b)

        case .Select:
            .emit(.Select, d, inst.a, inst.b)
            .emit(.Next, 0, cast(u32, inst.imm))

        case .IntToFloatS:
            let source = .emitSigned(inst.a, .typeOf(inst.a), .scratch)
            .emit(type == .F32 ? .SignedToF32 : .SignedToF64, d, source)

        case .IntToFloatU:
            .emit(type == .F32 ? .UnsignedToF32 : .UnsignedToF64, d, inst.a)

        case .FloatToFloat:
            .emit(type == .F32 ? .F64ToF32 : .F32ToF64, d, inst.a)

        case .FloatToIntS, .FloatToIntU:
            let op = .typeOf(inst.a) == .F32 ? ByteOp.F32ToInt : ByteOp.F64ToInt
            .emit(op, d, inst.a, 0, cast(u8, sizeOf(type) * 8), inst.op == .FloatToIntS ? 1 : 0)

        case .Load, .Store:
            .decodeAccess(inst)

        case .MemCopy:
            .emit(.MemCopy, 0, inst.a, inst.b)
            .emitSize(.Next, 0, inst.imm)

        case .Packed:
            unreachable

        case .Vector:
            .emit(.Vector, 0, inst.a, inst.b, cast(u8, type))
            .emit(.Next, inst.detail, cast(u32, inst.imm))

        case .MemEqual:
            .emit(.MemEqual, d, inst.a, inst.b)
            .emit(.Next, 0, cast(u32, inst.imm))

        case .MemZero:
            if .slotAccess(inst)
            {
                .emitSize(inst.imm == 8 ? .ZeroSlot64 : .ZeroSlot, lowBits(.values[inst.a].bits), inst.imm)
            }
            else
            {
                .emit(.MemZero, 0, inst.a)
                .emitSize(.Next, 0, inst.imm)
            }

        case .Prefetch:
            break

        case .Breakpoint:
            .emit(.Trap, 0, cast(u32, IrTrap.Breakpoint))

        case .AtomicLoad, .AtomicStore, .AtomicAdd, .AtomicAnd,
             .AtomicOr, .AtomicXor, .AtomicExchange, .AtomicCompare:
            let into = d == NoValue ? .scratch : d
            let size = cast(u8, Math.trailingZeros(sizeOf(type)))
            .emit(.Atomic, into, inst.a, inst.op == .AtomicLoad ? inst.a : inst.b, size, cast(u8, inst.op))
            .emit(.Next, 0, inst.op == .AtomicCompare ? cast(u32, inst.imm) : 0)

        case .Call, .CallHost, .CallIndirect:
            .decodeCall(inst)

        case .Compute where inst.imm != 0 and
                            inst.imm <= 2 and
                            cast(u8, inst.detail) < cast(u8, IrDeviceCall.DerivativeX):
            let arguments = rangeOf(ref .function!.arguments, inst.b, inst.imm)
            .emit(.Device, d, arguments[0], arguments[arguments.count - 1], extra: cast(u16, inst.detail))

        case .Compute, .Device, .ResourceAddress:

            // Only a device knows it.
            .emit(.Trap, 0, cast(u32, IrTrap.Unreachable))

        case .Each, .Extract, .Insert, .Spread, .Shuffle:

            // [[Compiler.splitLaneValues]] leaves none.
            unreachable

        case .Jump, .Branch, .Return, .Trap:
            unreachable
        }
    }

    mtd typeOf(value: u32)->IrType => .function!.values[value]

    // Returns the value of an instruction whose result is known now.
    mtd constantOf(inst: *const IrInst)->u64
    {
        switch inst.op
        {
        case .GlobalAddress: return .dataAddress + inst.imm
        case .FuncAddress:   return .tokenAddress + cast(u64, .placeOf(inst.a)) * FunctionTokenSize
        case .HostAddress:   return cast(u64, .module!.hosts[inst.a].address)
        default: return inst.imm & maskOf(inst.type)
        }
    }

    mtd decodeInteger(inst: *const IrInst)
    {
        let d         = inst.dst
        let type      = inst.type
        let {a, b}    = .operandsOf(inst)
        let immediate = .fitsImmediate(inst, b)
        let low       = lowBits(cast #bit (u64, signedOf(.values[b].bits, type)))
        let wide      = type != .I32
        switch inst.op
        {
        case .And: .emit(immediate ? .AndI : .And, d, a, immediate ? low : b)
        case .Or:  .emit(immediate ? .OrI : .Or, d, a, immediate ? lowBits(.values[b].bits) : b)
        case .Xor: .emit(immediate ? .XorI : .Xor, d, a, immediate ? lowBits(.values[b].bits) : b)
        case .Add, .Sub, .Mul: .decodeArithmetic(inst, a, immediate ? low : b, immediate)
        default:   .decodeShift(inst, a, b, immediate, wide)
        }
    }

    mtd decodeArithmetic(inst: *const IrInst, a, b: u32, immediate: bool)
    {
        let narrow = inst.type == .I32
        var op     = ByteOp.Add64
        var right  = b
        switch inst.op
        {
        case .Add:
            op = narrow ? (immediate ? .Add32I : .Add32) : (immediate ? .Add64I : .Add64)

        case .Mul:
            op = narrow ? (immediate ? .Mul32I : .Mul32) : (immediate ? .Mul64I : .Mul64)

        default:
            op = narrow ? .Sub32 : .Sub64
            if immediate
            {
                op    = narrow ? .Add32I : .Add64I
                right = 0_u32 - #wrap b
            }
        }

        // The opposite of the lowest constant does not fit.
        if immediate and inst.op == .Sub and b == 0x8000_0000_u32 and not narrow
        {
            .emit(.Add64I, inst.dst, a, 0x7FFF_FFFF)
            .emit(.Add64I, inst.dst, inst.dst, 1)
        }
        else
        {
            .emit(op, inst.dst, a, right)
        }

        if inst.type < .I32
        {
            .emitNarrow(inst.dst, inst.type)
        }
    }

    mtd decodeShift(inst: *const IrInst, a, b: u32, immediate, wide: bool)
    {
        let d     = inst.dst
        let type  = inst.type
        let count = lowBits(.values[b].bits) & (sizeOf(type) * 8 - 1)
        var left  = a
        if inst.op == .ShrS and type < .I32
        {
            left = .emitSigned(a, type, .scratch)
        }

        var right = b
        if type < .I32 and not immediate
        {
            right = .scratch + 1
            .emit(.AndI, right, b, sizeOf(type) * 8 - 1)
        }

        var op = ByteOp.Shl64
        switch inst.op
        {
        case .Shl:  op = wide ? (immediate ? .Shl64I : .Shl64) : (immediate ? .Shl32I : .Shl32)
        case .ShrU: op = wide ? (immediate ? .ShrU64I : .ShrU64) : (immediate ? .ShrU32I : .ShrU32)
        default:    op = wide ? (immediate ? .ShrS64I : .ShrS64) : (immediate ? .ShrS32I : .ShrS32)
        }

        .emit(op, d, left, immediate ? count : right)
        if type < .I32 and inst.op != .ShrU
        {
            .emitNarrow(d, type)
        }
    }

    mtd decodeCompare(inst: *const IrInst)
    {
        let d         = inst.dst
        let type      = inst.type
        var {a, b}    = .operandsOf(inst)
        var immediate = .fitsImmediate(inst, b)
        let signed    = inst.op == .LtS or inst.op == .LeS
        let bits      = .values[b].bits
        var right     = b
        if immediate
        {
            right = lowBits(signed ? cast #bit (u64, signedOf(bits, type)) : bits)
        }

        if signed and type < .I32
        {
            a = .emitSigned(a, type, .scratch)
            if not immediate
            {
                right = .emitSigned(b, type, .scratch + 1)
            }
        }

        let wide = type != .I32
        var op   = ByteOp.Eq
        switch inst.op
        {
        case .Eq:  op = immediate ? .EqI : .Eq
        case .Ne:  op = immediate ? .NeI : .Ne
        case .LtU: op = immediate ? .LtUI : .LtU
        case .LeU: op = immediate ? .LeUI : .LeU
        case .LtS: op = wide ? (immediate ? .LtS64I : .LtS64) : (immediate ? .LtS32I : .LtS32)
        default:   op = wide ? (immediate ? .LeS64I : .LeS64) : (immediate ? .LeS32I : .LeS32)
        }

        .emit(op, d, a, right)
    }

    mtd decodeAccess(inst: *const IrInst)
    {
        let loads   = inst.op == .Load
        let inSlot  = .slotAccess(inst)
        var address = inst.a
        var offset  = inst.imm
        if inSlot
        {
            offset += #wrap .values[inst.a].bits
        }
        else if cast #bit (s64, offset) != signExtend32(offset)
        {
            // The offset does not fit the instruction.
            .emitConstant(.scratch, offset)
            .emit(.Add64, .scratch, address, .scratch)
            address = .scratch
            offset  = 0
        }

        var op = ByteOp.Load8
        switch sizeOf(inst.type)
        {
        case 1:  op = loads ? (inSlot ? .LoadSlot8 : .Load8) : (inSlot ? .StoreSlot8 : .Store8)
        case 2:  op = loads ? (inSlot ? .LoadSlot16 : .Load16) : (inSlot ? .StoreSlot16 : .Store16)
        case 4:  op = loads ? (inSlot ? .LoadSlot32 : .Load32) : (inSlot ? .StoreSlot32 : .Store32)
        default: op = loads ? (inSlot ? .LoadSlot64 : .Load64) : (inSlot ? .StoreSlot64 : .Store64)
        }

        if loads
        {
            .emit(op, inst.dst, address, lowBits(offset))
        }
        else
        {
            .emit(op, lowBits(offset), address, inst.b)
        }
    }

    mtd decodeCall(inst: *const IrInst)
    {
        let function  = unwrap .function
        let arguments = rangeOf(ref function.arguments, inst.b, inst.imm)
        let first     = cast(u32, .lists.count)
        let d         = inst.dst == NoValue ? .scratch : inst.dst
        if inst.op == .CallIndirect
        {
            // An address says nothing of the function it leads to, so the call states what it expects.
            var types: Array!{IrType}
            for value in arguments
            {
                types.add(function.values[value])
            }

            .addSignatures()
            .lists.add(.signatureOf(inst.type, types.toSlice()))
        }

        .lists.add(arguments)
        let count = cast(u16, arguments.count)
        switch inst.op
        {
        case .Call:     .emit(.placeOf(inst.a) == .wideMultiply ? .MulWide : .Call, d, .placeOf(inst.a), first, extra: count)
        case .CallHost: .emit(.CallHost, d, inst.a, first, extra: count)
        default:        .emit(.CallIndirect, d, inst.a, first, extra: count)
        }
    }
}

// Distance between the addresses that stand for two functions.
const FunctionTokenSize = 16_u64

private const MaxFrameSize = 0x4000_0000_u64

#[Swag.Inline]
{
    private func lowBits(bits: u64)->u32      => cast(u32, bits & 0xFFFF_FFFF)
    private func signExtend32(bits: u64)->s64 => cast #bit (s64, bits << 32) >> 32

    // Tells whether an integer of type `type` is a signed 32-bit number.
    private func fitsSigned(bits: u64, type: IrType)->bool
    {
        let value = signedOf(bits, type)
        return value >= Swag.S32.Min and value <= Swag.S32.Max
    }
}
