#global public

using Core

// Holds what [[Compiler.verifyModule]] or [[Compiler.verifyFunction]] found.
//
// The indices are [[Compiler.NoValue]] when the defect is not about one function, one block or one
// instruction.
struct IrVerification
{
    public message:     String            // What is wrong, empty when nothing is
    public function:    u32 = NoValue     // Function index in the module
    public block:       u32 = NoValue     // Block index in the function
    public instruction: u32 = NoValue     // Instruction index in [[Compiler.IrFunction.code]]
}

impl IrVerification
{
    // Returns true when no invariant is broken.
    mtd const isValid()->bool => .message.isEmpty()
}

// Checks every invariant the IR states, and returns the first one that `module` breaks.
//
// It checks the module data, the relocations, the host functions, then each function as
// [[Compiler.verifyFunction]] does. A module that passes can be given to any backend, to the
// optimizer and to the interpreter, which index with its operands without checking them.
//
// ```swag
// let check = verifyModule(ref module)
// if not check.isValid()
// {
//     Core.Console.println(check.message)
// }
// ```
func verifyModule(module: *const IrModule)->IrVerification
{
    var result = IrVerification{message: moduleDefect(module, module.data.count)}
    for i in module.functions.count where result.isValid()
    {
        result = verifyFunction(module, cast(u32, i))
    }

    return result
}

// Checks function `index` of `module`: its blocks, its instructions, their operands and their types.
func verifyFunction(module: *const IrModule, index: u32)->IrVerification => verifyCode(module, ref module.functions[index], index, module.data.count)

// Checks a function that calls those of `module`, for `dataCount` bytes of data. Messages name it `index`.
internal func verifyCode(module: *const IrModule, function: *const IrFunction, index: u32, dataCount: u64)->IrVerification
{
    var verifier = IrVerifier{module, function, index, dataCount}
    discard verifier.checkDeclarations() and verifier.checkLayout() and verifier.checkCode()
    return #move verifier.result
}

// Describes what is wrong in the data and the host functions of `module`, or returns an empty text.
private func moduleDefect(module: *const IrModule, dataCount: u64)->String
{
    for ref it, i in module.relocations
    {
        if dataCount < 8 or it.offset > dataCount - 8
        {
            return Format.toString("relocation % writes at offset % of % bytes of data", i, it.offset, dataCount)
        }

        let limit = it.isFunction ? module.functions.count : dataCount + 1
        if it.target >= limit
        {
            return Format.toString("relocation % has target %, which must be below %", i, it.target, limit)
        }
    }

    for ref host, i in module.hosts
    {
        for type, p in host.params
        {
            if type == .Void
            {
                return Format.toString("host function % `%`: parameter % has no type", i, host.name, p)
            }
        }

        let hasWords = host.words[0] != .Void
        let isRight  = (host.words[0] == .I64 or host.words[0] == .F64) and
                       (host.words[1] == .I64 or host.words[1] == .F64) and
                       host.returnType == .Void and
                       not host.params.isEmpty() and
                       host.params.back() == .I64 and
                       (not host.isIndirect or host.params.count > 1 and host.params[host.params.count - 2] == .I64)
        if (hasWords and not isRight) or
           (not hasWords and (host.words[1] != .Void or host.isIndirect)) or
           (host.isWindows and (hasWords or host.params.isEmpty() or host.params.back() != .I64))
        {
            return Format.toString("host function % `%`: the registers of its result are not valid", i, host.name)
        }
    }

    return ""
}

private struct IrVerifier
{
    module:        *const IrModule
    function:      *const IrFunction
    functionIndex: u32
    dataCount:     u64     // Bytes of the module data
    blockIndex:    u32 = NoValue
    codeIndex:     u32 = NoValue
    result:        IrVerification
}

private impl IrVerifier
{
    // Records the defect and returns false, so that a check ends with it.
    mtd fails(fmt: string, values: ...)->bool
    {
        with .result
        {
            .function    = me.functionIndex
            .block       = me.blockIndex
            .instruction = me.codeIndex
        }

        var place = Format.toString("function % `%`", .functionIndex, .function.name)
        if .blockIndex != NoValue
        {
            place += Format.toString(", block %", .blockIndex)
        }

        if .codeIndex != NoValue
        {
            place += Format.toString(", instruction % (%)", .codeIndex, nameOf(.function.code[.codeIndex].op))
        }

        place += ": "
        place += Format.toString(fmt, values)
        .result.message = place
        return false
    }

    mtd checkDeclarations()->bool
    {
        let function = .function
        if function.paramCount > function.values.count
        {
            return .fails("% parameters but only % values", function.paramCount, function.values.count)
        }

        if function.values.count >= NoValue or function.code.count >= NoValue
        {
            return .fails("too large")
        }

        for type, i in function.values
        {
            if type == .Void
            {
                return .fails("value % has no type", i)
            }
        }

        for ref slot, i in function.slots
        {
            if slot.align == 0 or slot.align > 16 or (slot.align & (slot.align - 1)) != 0
            {
                return .fails("slot % has alignment %, not a power of two up to 16", i, slot.align)
            }
        }

        return true
    }

    // Each instruction must belong to one block, and only the last one of a block ends it.
    //
    // The blocks can be stored in another order than their indices: a front end reserves the block
    // that follows a loop before it knows how many blocks the loop takes.
    mtd checkLayout()->bool
    {
        let function = .function
        let total    = function.code.count
        if function.blocks.count == 0
        {
            return .fails("no block")
        }

        // Block that starts at each instruction.
        var starts: Array!{u32}
        starts.resize(total)
        starts.fill(NoValue)
        for ref block, i in function.blocks
        {
            .blockIndex = cast(u32, i)
            if block.count == 0
            {
                return .fails("no instruction")
            }

            if block.first >= total or block.count > total - block.first
            {
                return .fails("ends after the % instructions of the function", total)
            }

            if starts[block.first] != NoValue
            {
                return .fails("starts at instruction %, as block %", block.first, starts[block.first])
            }

            starts[block.first] = .blockIndex
        }

        var end = 0_u32
        for i in cast(u32, total)
        {
            if starts[i] != NoValue
            {
                if i < end
                {
                    let outer = .blockIndex
                    .blockIndex = starts[i]
                    return .fails("starts at instruction %, inside of block %", i, outer)
                }

                .blockIndex = starts[i]
                end         = i + function.blocks[.blockIndex].count
            }

            .codeIndex = i
            if i >= end
            {
                .blockIndex = NoValue
                return .fails("belongs to no block")
            }

            let ends = traitsOf(function.code[i].op) & .Ends
            if (ends != .Zero) != (i + 1 == end)
            {
                return ends ? .fails("ends the block before its last instruction") : .fails("does not end the block")
            }

            .codeIndex = NoValue
        }

        return true
    }

    mtd checkCode()->bool
    {
        for ref block, i in .function.blocks
        {
            .blockIndex = cast(u32, i)
            for at in block.first until block.first + block.count
            {
                .codeIndex = at
                if not .checkInstruction(ref .function.code[at])
                {
                    return false
                }
            }
        }

        return true
    }

    mtd checkInstruction(inst: *const IrInst)->bool
    {
        let traits     = traitsOf(inst)
        let valueCount = .function.values.count

        // Operands come first: the type checks index with them.
        if traits & .ReadsA and inst.a >= valueCount
        {
            return .fails("operand a is %, there are % values", inst.a, valueCount)
        }

        if traits & .ReadsB and inst.b >= valueCount
        {
            return .fails("operand b is %, there are % values", inst.b, valueCount)
        }

        if traits & .ReadsImm and inst.imm >= valueCount
        {
            return .fails("operand imm is %, there are % values", inst.imm, valueCount)
        }

        let usesDst = traits & (IrTraits.Writes | IrTraits.ReadsDst)
        if not usesDst
        {
            if inst.dst != NoValue
            {
                return .fails("writes no value, but dst is %", inst.dst)
            }
        }
        else if inst.dst == NoValue
        {
            if not (traits & .ReadsList)
            {
                return .fails("dst is missing")
            }
        }
        else if inst.dst >= valueCount
        {
            return .fails("dst is %, there are % values", inst.dst, valueCount)
        }

        return .checkTypes(inst)
    }

    #[Swag.Inline]
    mtd typeOf(value: u32)->IrType => .function.values[value]

    mtd require(name: string, value: u32, type: IrType)->bool
    {
        let found = .typeOf(value)
        return found == type or .fails("% is value % of type %, not %", name, value, nameOf(found), nameOf(type))
    }

    mtd requireVector(inst: *const IrInst)->bool
    {
        let code = inst.detail & 0xFF
        if code >= #typeof(IrVector).values.count
        {
            return .fails("vector operation % does not exist", code)
        }

        let op = vectorOpOf(inst.detail)
        return acceptsLanes(op, inst.type) or
               .fails("operation % does not work on lanes of type %", unwrap #typeof(IrVector).values[code].name, nameOf(inst.type))
    }

    // Checks a `Packed`, whose operands are vectors but for the few that take a scalar.
    mtd requirePacked(inst: *const IrInst)->bool
    {
        let detail = inst.detail
        if (detail & 0xFF) >= #typeof(IrVector).values.count or (detail >> 20 & 0xF) >= #typeof(IrType).values.count
        {
            return .fails("vector operation % does not exist", detail)
        }

        let op   = vectorOpOf(detail)
        let lane = packedLane(detail)
        let type = packedType(detail)
        let last = cast(u32, inst.imm)
        if inst.type != packedResult(detail)
        {
            return .fails("gives %, not %", nameOf(packedResult(detail)), nameOf(inst.type))
        }

        if op == .Extract or op == .Insert
        {
            let size = sizeOf(lane)
            if size == 0 or size >= sizeOf(type) or selectorOf(detail) >= sizeOf(type) / size
            {
                return .fails("vectors do not have lane % of type %", selectorOf(detail), nameOf(lane))
            }
        }
        else if op == .CpuId or op == .ReadXcr0 or (op != .Constant and not acceptsLanes(op, lane))
        {
            return .fails("operation % does not work on lanes of type %", unwrap #typeof(IrVector).values[detail & 0xFF].name, nameOf(lane))
        }

        return .require("dst", inst.dst, inst.type) and
               .require("a", inst.a, packedFirst(detail)) and
               (isUnary(op) ? inst.b == inst.a or .fails("operand b is not a") : .require("b", inst.b, packedSecond(detail))) and
               (not readsTarget(op) ? last == inst.a or .fails("operand imm is not a") : .require("imm", last, type))
    }

    mtd requireLanes(type: IrType)->bool => hasLanes(type) or .fails("works on vectors, not on %", nameOf(type))

    // Checks an operation on each lane, whose operands have as many of them as its result.
    mtd requireEach(inst: *const IrInst)->bool
    {
        if (inst.detail & ~RoundedEach) >= #typeof(IrOp).values.count
        {
            return .fails("operation % does not exist", inst.detail)
        }

        let op     = eachOpOf(inst.detail)
        let traits = traitsOf(op)
        let count  = laneCount(inst.type)
        let last   = cast(u32, inst.imm)
        if traits & (.Effect | .ReadsList | .LoadsMemory) or not (traits & .ReadsA)
        {
            return .fails("operation % does not work on lanes", nameOf(op))
        }

        if not (traits & .Compares) and
           op < .ExtendS and
           op != .Select and
           not (.require("a", inst.a, inst.type))
        {
            return false
        }

        return .requireLanes(inst.type) and
               .require("dst", inst.dst, inst.type) and
               (laneCount(.typeOf(inst.a)) == count or .fails("operand a does not have % lanes", count)) and
               (traits & .ReadsB ? .require("b", inst.b, .typeOf(inst.a)) : inst.b == inst.a or .fails("operand b is not a")) and
               (traits & .ReadsImm ? laneCount(.typeOf(last)) == count or .fails("operand imm does not have % lanes", count) : last == inst.a or .fails("operand imm is not a"))
    }

    mtd requireShuffle(inst: *const IrInst)->bool
    {
        let first  = .typeOf(inst.a)
        let second = .typeOf(inst.b)
        for i in laneCount(inst.type) where shuffledLane(inst.detail, i) >= laneCount(first) + laneCount(second)
        {
            return .fails("lane % does not exist", shuffledLane(inst.detail, i))
        }

        return .requireLanes(inst.type) and
               .requireLanes(first) and
               .requireLanes(second) and
               .require("dst", inst.dst, inst.type) and
               ((laneOf(first) == laneOf(inst.type) and laneOf(second) == laneOf(inst.type)) or .fails("the lanes do not have type %", nameOf(laneOf(inst.type))))
    }

    mtd checkDeviceCall(inst: *const IrInst)->bool
    {
        let total = .function.arguments.count
        if inst.b > total or inst.imm > total - inst.b
        {
            return .fails("arguments % to % are out of the % arguments of the function", inst.b, inst.b + #wrap inst.imm, total)
        }

        if inst.detail >= #typeof(IrDeviceCall).values.count
        {
            return .fails("function % of the device does not exist", inst.detail)
        }

        for i in inst.imm where .function.arguments[inst.b + i] >= .function.values.count
        {
            return .fails("argument % is value %, there are % values", i, .function.arguments[inst.b + i], .function.values.count)
        }

        return inst.dst == NoValue or .require("dst", inst.dst, inst.type)
    }

    mtd requireInteger(type: IrType)->bool => isInteger(type) or .fails("works on integers, not on %", nameOf(type))
    mtd requireFloat(type: IrType)->bool   => isFloat(type) or .fails("works on floats, not on %", nameOf(type))

    mtd requireBlock(block: u32)->bool
    {
        let count = .function.blocks.count
        return block < count or .fails("goes to block %, there are % blocks", block, count)
    }

    mtd checkTypes(inst: *const IrInst)->bool
    {
        let type = inst.type
        switch inst.op
        {
        case .Nop, .Trap:
            return true

        case .Const:
            return .require("dst", inst.dst, type)

        case .Copy:
            return .require("dst", inst.dst, type) and .require("a", inst.a, type)

        case .Add, .Sub, .Mul, .DivS, .DivU, .RemS, .RemU, .And, .Or, .Xor, .Shl, .ShrS, .ShrU:
            return .requireInteger(type) and .checkBinary(inst, type)

        case .AddF, .SubF, .MulF, .DivF:
            return .requireFloat(type) and .checkBinary(inst, type)

        case .MulAddF:
            return .requireFloat(type) and
                   .checkBinary(inst, type) and
                   .require("imm", cast(u32, inst.imm), type)

        case .Neg, .Not:
            return .requireInteger(type) and .require("dst", inst.dst, type) and .require("a", inst.a, type)

        case .MulHigh:
            return (type == .I64 or .fails("works on I64, not on %", nameOf(type))) and .checkBinary(inst, type)

        case .CountOnes, .LeadingZeros, .TrailingZeros, .SwapBytes:
            return .requireInteger(type) and
                   (type == .I32 or
                    type == .I64 or
                    .fails("works on 32 or 64 bits, not on %", nameOf(type))) and
                   .require("dst", inst.dst, type) and
                   .require("a", inst.a, type)

        case .NegF, .SqrtF, .FloorF, .CeilF, .TruncF, .RoundF:
            return .requireFloat(type) and .require("dst", inst.dst, type) and .require("a", inst.a, type)

        case .Eq, .Ne, .LtS, .LeS, .LtU, .LeU:
            return .requireInteger(type) and .checkBinary(inst, .I8)

        case .EqF, .NeF, .LtF, .LeF:
            return .requireFloat(type) and .checkBinary(inst, .I8)

        case .Select:
            return .checkBinary(inst, type) and .require("imm", cast(u32, inst.imm), .I8)

        case .ExtendS, .ExtendU, .Truncate, .IntToFloatS, .IntToFloatU,
             .FloatToIntS, .FloatToIntU, .FloatToFloat, .BitCast:
            return .require("dst", inst.dst, type) and .checkConversion(inst)

        case .LoadThread:
            return (type == .I64 or .fails("works on 64 bits, not on %", nameOf(type))) and
                   .require("dst", inst.dst, type) and
                   .require("a", inst.a, .I64)

        case .Load:
            return .require("dst", inst.dst, type) and .require("a", inst.a, .I64)

        case .Store:
            return .require("a", inst.a, .I64) and .require("b", inst.b, type)

        case .MemCopy:
            return .require("a", inst.a, .I64) and .require("b", inst.b, .I64)

        case .Breakpoint:
            return true

        case .MemZero, .Prefetch:
            return .require("a", inst.a, .I64)

        case .AtomicLoad:
            return .requireInteger(type) and .require("dst", inst.dst, type) and .require("a", inst.a, .I64)

        case .AtomicStore:
            return .requireInteger(type) and .require("a", inst.a, .I64) and .require("b", inst.b, type)

        case .AtomicAdd, .AtomicAnd, .AtomicOr, .AtomicXor, .AtomicExchange, .AtomicCompare:
            return .requireInteger(type) and
                   .require("dst", inst.dst, type) and
                   .require("a", inst.a, .I64) and
                   .require("b", inst.b, type) and
                   (inst.op != .AtomicCompare or .require("imm", cast(u32, inst.imm), type))

        case .Vector:
            return .require("a", inst.a, .I64) and
                   .require("b", inst.b, .I64) and
                   .require("imm", cast(u32, inst.imm), .I64) and
                   .requireVector(inst)

        case .Packed:
            return .requirePacked(inst)

        case .Each:
            return .requireEach(inst)

        case .Extract:
            let source = .typeOf(inst.a)
            return (hasLanes(source) and inst.detail < laneCount(source) or .fails("% has no lane %", nameOf(source), inst.detail)) and
                   (type == laneOf(source) or .fails("gives %, not %", nameOf(laneOf(source)), nameOf(type))) and
                   .require("dst", inst.dst, type)

        case .Insert:
            return (inst.detail < laneCount(type) or .fails("% has no lane %", nameOf(type), inst.detail)) and
                   .requireLanes(type) and
                   .require("dst", inst.dst, type) and
                   .require("a", inst.a, type) and
                   .require("b", inst.b, laneOf(type))

        case .Spread:
            return .requireLanes(type) and
                   .require("dst", inst.dst, type) and
                   .require("a", inst.a, laneOf(type))

        case .Shuffle:
            return .requireShuffle(inst)

        case .Compute, .Device:
            return .checkDeviceCall(inst)

        case .ResourceAddress:
            return (inst.detail < .module.device.resources.count or .fails("table % does not exist", inst.detail)) and
                   .require("dst", inst.dst, .I64) and
                   .require("a", inst.a, .I32)

        case .MemEqual:
            return .require("dst", inst.dst, .I8) and
                   .require("a", inst.a, .I64) and
                   .require("b", inst.b, .I64) and
                   .require("imm", cast(u32, inst.imm), .I64)

        case .SlotAddress, .GlobalAddress, .FuncAddress, .HostAddress:
            return .require("dst", inst.dst, .I64) and .checkAddress(inst)

        case .Call, .CallHost, .CallIndirect:
            return .checkCall(inst)

        case .Jump:
            return .requireBlock(inst.a)

        case .Branch:
            return .require("dst", inst.dst, .I8) and .requireBlock(inst.a) and .requireBlock(inst.b)

        case .Return:
            let expected = .function.returnType
            if type != expected
            {
                return .fails("returns %, but the function returns %", nameOf(type), nameOf(expected))
            }

            return type == .Void or .require("a", inst.a, type)
        }
    }

    mtd checkBinary(inst: *const IrInst, result: IrType)->bool
    {
        return .require("dst", inst.dst, result) and
               .require("a", inst.a, inst.type) and
               .require("b", inst.b, inst.type)
    }

    mtd checkConversion(inst: *const IrInst)->bool
    {
        let target   = inst.type
        let from     = .typeOf(inst.a)
        let fromSize = sizeOf(from)
        let toSize   = sizeOf(target)

        var valid = false
        switch inst.op
        {
        case .ExtendS, .ExtendU:         valid = isInteger(from) and isInteger(target) and fromSize < toSize
        case .Truncate:                  valid = isInteger(from) and isInteger(target) and fromSize > toSize
        case .IntToFloatS, .IntToFloatU: valid = isInteger(from) and isFloat(target)
        case .FloatToIntS, .FloatToIntU: valid = isFloat(from) and isInteger(target)
        case .FloatToFloat:              valid = isFloat(from) and isFloat(target) and fromSize != toSize
        default:                         valid = fromSize == toSize
        }

        return valid or .fails("cannot convert % to %", nameOf(from), nameOf(target))
    }

    mtd checkAddress(inst: *const IrInst)->bool
    {
        var index = 0_u64
        var count = 0_u64
        switch inst.op
        {
        case .SlotAddress:
            if inst.a >= .function.slots.count
            {
                return .fails("slot is %, there are % slots", inst.a, .function.slots.count)
            }

            // The end of a slot or of the data is a valid address, as the bound of a range.
            index = inst.imm
            count = cast(u64, .function.slots[inst.a].size) + 1

        case .GlobalAddress:
            index = inst.imm
            count = .dataCount + 1

        case .FuncAddress:
            index = inst.a
            count = .module.functions.count

        default:
            index = inst.a
            count = .module.hosts.count
        }

        return index < count or .fails("refers to %, which must be below %", index, count)
    }

    mtd checkCall(inst: *const IrInst)->bool
    {
        let total = .function.arguments.count
        if inst.b > total or inst.imm > total - inst.b
        {
            return .fails("arguments % to % are out of the % arguments of the function", inst.b, inst.b + #wrap inst.imm, total)
        }

        let arguments = rangeOf(ref .function.arguments, inst.b, inst.imm)
        for value, i in arguments
        {
            if value >= .function.values.count
            {
                return .fails("argument % is value %, there are % values", i, value, .function.values.count)
            }
        }

        if inst.dst != NoValue and not .require("dst", inst.dst, inst.type)
        {
            return false
        }

        if inst.op == .Call
        {
            if inst.a >= .module.functions.count
            {
                return .fails("function is %, there are % functions", inst.a, .module.functions.count)
            }

            let callee = ref .module.functions[inst.a]
            return .checkSignature(inst, callee.returnType, rangeOf(ref callee.values, 0, callee.paramCount), arguments)
        }

        if inst.op == .CallHost
        {
            if inst.a >= .module.hosts.count
            {
                return .fails("host function is %, there are % host functions", inst.a, .module.hosts.count)
            }

            let callee = ref .module.hosts[inst.a]
            return .checkSignature(inst, callee.returnType, callee.params.toSlice(), arguments)
        }

        return .require("a", inst.a, .I64)
    }

    mtd checkSignature(inst: *const IrInst, returnType: IrType, params: [..] const IrType, arguments: [..] const IrValue)->bool
    {
        if inst.type != returnType
        {
            return .fails("has type %, but its callee returns %", nameOf(inst.type), nameOf(returnType))
        }

        if arguments.count != params.count
        {
            return .fails("gives % arguments to a callee with % parameters", arguments.count, params.count)
        }

        for value, i in arguments
        {
            let type = .typeOf(value)
            if type != params[i]
            {
                return .fails("argument % is value % of type %, not %", i, value, nameOf(type), nameOf(params[i]))
            }
        }

        return true
    }
}
