#global #[Swag.StrictSafety]
#global public

using Core

// Returns a readable dump of `module`: host functions, relocations, then every function.
//
// It is meant for a person or for a test that compares two dumps, not to be read back. The names of
// the operations and of the types are these of [[Compiler.IrOp]] and [[Compiler.IrType]].
//
// ```
// func fib(v0: I64)->I64
// {
//     b0:
//         v1 = Const.I64 2
//         v2 = LtS.I64 v0, v1
//         Branch v2, b2, b1
// ```
func printModule(module: *const IrModule)->String
{
    var buffer: ConcatBuffer
    for ref host, i in module.hosts
    {
        Format.append(ref buffer, "host % %(", i, host.name)
        for type, p in host.params
        {
            buffer.addBytes(p != 0 ? ", " : "")
            buffer.addBytes(nameOf(type))
        }

        if host.words[0] != .Void
        {
            Format.append(ref buffer, ")->{%, %}\n", nameOf(host.words[0]), nameOf(host.words[1]))
            continue
        }

        Format.append(ref buffer, ")->%\n", nameOf(host.returnType))
    }

    if module.data.count != 0
    {
        Format.append(ref buffer, "data % bytes\n", module.data.count)
    }

    for ref it in module.relocations
    {
        Format.append(ref buffer, "    [%] = address of % %", it.offset, it.isFunction ? "function" : "data", it.target)
        if it.parts != 0xFF
        {
            Format.append(ref buffer, ", parts %", it.parts)
        }

        buffer.addBytes("\n")
    }

    for i in module.functions.count
    {
        appendFunction(ref buffer, module, cast(u32, i))
    }

    return buffer.moveToString()
}

// Returns a readable dump of function `index` of `module`, written as [[Compiler.printModule]] does.
//
// It accepts a function that breaks the invariants of the IR, to help to find out why.
func printFunction(module: *const IrModule, index: u32)->String
{
    var buffer: ConcatBuffer
    appendFunction(ref buffer, module, index)
    return buffer.moveToString()
}

private func appendFunction(buffer: *ConcatBuffer, module: *const IrModule, index: u32)
{
    let function = ref module.functions[index]
    Format.append(buffer, "func %(", function.name)
    for i in function.paramCount
    {
        Format.append(buffer, "%v%: %", i != 0 ? ", " : "", i, typeName(function, i))
    }

    Format.append(buffer, ")->%\n{\n", nameOf(function.returnType))
    for ref slot, i in function.slots
    {
        Format.append(buffer, "    slot % size % align %\n", i, slot.size, slot.align)
    }

    for ref block, i in function.blocks
    {
        Format.append(buffer, "    b%:\n", i)
        for at in block.first until block.first + block.count where at < function.code.count
        {
            buffer.addBytes("        ")
            appendInstruction(buffer, module, function, ref function.code[at])
            buffer.addBytes("\n")
        }
    }

    buffer.addBytes("}\n")
}

private func appendInstruction(buffer: *ConcatBuffer, module: *const IrModule, function: *const IrFunction, inst: *const IrInst)
{
    let traits = traitsOf(inst)
    if traits & .Writes and inst.dst != NoValue
    {
        Format.append(buffer, "v% = ", inst.dst)
    }

    buffer.addBytes(nameOf(inst.op))
    if inst.type != .Void
    {
        Format.append(buffer, ".%", nameOf(inst.type))
    }

    // The type of a conversion is its result, so its source needs its own.
    switch inst.op
    {
    case .Nop:
        break

    case .Const:
        appendConstant(buffer, inst)

    case .ExtendS, .ExtendU, .Truncate, .IntToFloatS, .IntToFloatU,
         .FloatToIntS, .FloatToIntU, .FloatToFloat, .BitCast:
        Format.append(buffer, " v%.%", inst.a, typeName(function, inst.a))

    case .Load, .AtomicLoad:
        appendAddress(buffer, inst)

    case .Store, .AtomicStore, .AtomicAdd, .AtomicAnd, .AtomicOr, .AtomicXor, .AtomicExchange:
        appendAddress(buffer, inst)
        Format.append(buffer, ", v%", inst.b)

    case .Vector:
        let op = #typeof(IrVector).values[cast(u8, vectorOpOf(inst.detail))]
        Format.append(buffer, " % % % [v%], [v%], [v%]", op.name, isWideVector(inst.detail) ? 32 : 16, selectorOf(inst.detail), inst.a, inst.b, inst.imm)

    case .Packed:
        let op = #typeof(IrVector).values[cast(u8, vectorOpOf(inst.detail))]
        Format.append(buffer, " % % % v%, v%, v%", op.name, nameOf(packedLane(inst.detail)), selectorOf(inst.detail), inst.a, inst.b, inst.imm)

    case .Each:
        Format.append(buffer, " % v%, v%, v%", nameOf(eachOpOf(inst.detail)), inst.a, inst.b, inst.imm)
        if isRounded(inst)
        {
            buffer.addBytes(", rounded")
        }

    case .Extract:
        Format.append(buffer, " v% lane %", inst.a, inst.detail)

    case .Insert:
        Format.append(buffer, " v%, v% as lane %", inst.a, inst.b, inst.detail)

    case .Shuffle:
        Format.append(buffer, " v%, v%, lanes", inst.a, inst.b)
        for i in laneCount(inst.type)
        {
            Format.append(buffer, " %", shuffledLane(inst.detail, i))
        }

    case .Compute, .Device:
        Format.append(buffer, " %", #typeof(IrDeviceCall).values[inst.detail & 0xFF].name)
        appendArguments(buffer, function, inst)

    case .ResourceAddress:
        Format.append(buffer, " table %, v%", inst.detail, inst.a)

    case .AtomicCompare:
        Format.append(buffer, " [v%], v% ? v%", inst.a, inst.imm, inst.b)

    case .Prefetch:
        Format.append(buffer, " [v%]", inst.a)

    case .MulAddF:
        Format.append(buffer, " v% * v% + v%", inst.a, inst.b, inst.imm)

    case .Select:
        Format.append(buffer, " v% ? v% : v%", inst.imm, inst.a, inst.b)

    case .SlotAddress:
        Format.append(buffer, " slot % + %", inst.a, inst.imm)

    case .GlobalAddress:
        Format.append(buffer, " data + %", inst.imm)

    case .FuncAddress:
        Format.append(buffer, " %", functionName(module, inst.a))

    case .HostAddress:
        Format.append(buffer, " %", hostName(module, inst.a))

    case .MemCopy:
        Format.append(buffer, " [v%], [v%], % bytes", inst.a, inst.b, inst.imm)

    case .MemEqual:
        Format.append(buffer, " [v%], [v%], v% bytes", inst.a, inst.b, inst.imm)

    case .MemZero:
        Format.append(buffer, " [v%], % bytes", inst.a, inst.imm)

    case .Call:
        Format.append(buffer, " %", functionName(module, inst.a))
        appendArguments(buffer, function, inst)

    case .CallHost:
        Format.append(buffer, " %", hostName(module, inst.a))
        appendArguments(buffer, function, inst)

    case .CallIndirect:
        Format.append(buffer, " [v%]", inst.a)
        appendArguments(buffer, function, inst)

    case .Jump:
        Format.append(buffer, " b%", inst.a)

    case .Branch:
        Format.append(buffer, " v%, b%, b%", inst.dst, inst.a, inst.b)

    case .Trap:
        Format.append(buffer, " %", trapName(inst.imm))

    default:
        if traits & .ReadsA
        {
            Format.append(buffer, " v%", inst.a)
        }

        if traits & .ReadsB
        {
            Format.append(buffer, ", v%", inst.b)
        }

        if isRounded(inst)
        {
            buffer.addBytes(", rounded")
        }
    }
}

// Writes a constant as the number its type makes of the bits, signed for an integer.
private func appendConstant(buffer: *ConcatBuffer, inst: *const IrInst)
{
    switch inst.type
    {
    case .F32:         Format.append(buffer, " %", cast #bit (f32, cast(u32, inst.imm & 0xFFFF_FFFF)))
    case .F64:         Format.append(buffer, " %", cast #bit (f64, inst.imm))
    case .F32x2, .F32x3, .F32x4: Format.append(buffer, " %", cast #bit (f32, cast(u32, inst.imm & 0xFFFF_FFFF)))
    case .V128, .V256: Format.append(buffer, " 0x%{X016}", inst.imm)
    default:           Format.append(buffer, " %", isInteger(inst.type) ? signedOf(inst.imm, inst.type) : signedOf(inst.imm, .I32))
    }
}

private func appendAddress(buffer: *ConcatBuffer, inst: *const IrInst)
{
    let offset = cast #bit (s64, inst.imm)
    if offset == 0
    {
        Format.append(buffer, " [v%]", inst.a)
    }
    else
    {
        Format.append(buffer, " [v% % %]", inst.a, offset < 0 ? "-" : "+", offset < 0 ? 0_u64 - #wrap inst.imm : inst.imm)
    }
}

private func appendArguments(buffer: *ConcatBuffer, function: *const IrFunction, inst: *const IrInst)
{
    buffer.addBytes("(")
    for i in inst.imm where inst.b + i < function.arguments.count
    {
        Format.append(buffer, "%v%", i != 0 ? ", " : "", function.arguments[inst.b + i])
    }

    buffer.addBytes(")")
}

private func typeName(function: *const IrFunction, value: u32)->string
{
    return nameOf(value < function.values.count ? function.values[value] : IrType.Void)
}

private func functionName(module: *const IrModule, index: u32)->string
{
    return index < module.functions.count ? module.functions[index].name.toString() : "?"
}

private func hostName(module: *const IrModule, index: u32)->string
{
    return index < module.hosts.count ? module.hosts[index].name.toString() : "?"
}

private func trapName(code: u64)->String
{
    for trap in IrTrap
    {
        if cast(u8, trap) == code
        {
            return nameOf(trap)
        }
    }

    return Format.toString("%", code)
}
