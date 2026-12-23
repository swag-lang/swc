#global internal
#global namespace Semantic

using Core

// Integer and float registers that the C convention of Linux gives to the arguments of a call.
private const IntegerRegisters = 6
private const FloatRegisters   = 8

// The largest structure that a call copies on the stack.
private const StackLimit = 4096_u64

// Holds the place of a foreign function in the hosts of the module.
struct ForeignHost
{
    function: u32     // Function
    host:     u32     // Its place
}

// Tells which registers hold a structure, one for each part of eight bytes.
private struct Registers
{
    parts:    [2] IrType     // `I64` or `F64`, or `Void` when there is no such part
    inMemory: bool           // It does not fit registers
}

// Gathers the arguments of a call that follows the C convention.
//
// The IR gives the arguments to a call one register at a time, and has no structure. A structure that
// goes on the stack while registers are left would then take them: they first receive zeros, which
// the function never reads.
private struct NativeArguments
{
    direct: Array!{IrValue}     // Those in registers
    stack:  Array!{IrValue}     // Those on the stack
    ints:   u32                 // Integer registers in use
    floats: u32                 // Float registers in use
    isFull: bool                // No integer can go in a register after these
}

private impl NativeArguments
{
    mtd add(type: IrType, value: IrValue)
    {
        let isFloating = isFloat(type)
        let isDirect   = isFloating ? .floats < FloatRegisters : .ints < IntegerRegisters
        if not isDirect
        {
            .stack.add(value)
            return
        }

        .direct.add(value)
        .floats += isFloating ? 1 : 0
        .ints   += isFloating ? 0 : 1
    }

    // Adds a word that only the stack can hold.
    mtd push(value: IrValue)
    {
        .stack.add(value)
        .isFull = true
    }

    mtd list(body: *Body)->Array!{IrValue}
    {
        while .isFull and .ints < IntegerRegisters
        {
            .add(.I64, body.builder.constant(.I64, 0))
        }

        var result: Array!{IrValue}
        result.add(.direct.toSlice())
        result.add(.stack.toSlice())
        return result
    }
}

// Tells how a structure, a string or a slice travels.
//
// Each part of eight bytes is an integer as soon as one of its bytes belongs to one. A structure of
// more than two parts, or with a value that is not aligned, is in memory.
private func classify(program: *const Program, type: TypeId)->Registers
{
    let size = program.types.sizeOf(type)
    if size > 16
    {
        return {inMemory: true}
    }

    var result: Registers
    visit(program, type, 0, ref result)
    for i in 2 where result.parts[i] == .Void and size > i * 8
    {
        // It only holds padding.
        result.parts[i] = .F64
    }

    return result
}

private func visit(program: *const Program, type: TypeId, offset: u64, result: *Registers)
{
    let types = ref program.types
    let kind  = types.storageKind(type)
    if TypeTable.isPair(kind)
    {
        result.parts    = [.I64, .I64]
        result.inMemory = result.inMemory or offset != 0
        return
    }

    if kind == .Array
    {
        let record = deref types.get(type)
        for i in record.count
        {
            visit(program, record.element, offset + i * types.sizeOf(record.element), result)
        }

        return
    }

    if kind == .Struct or kind == .Record
    {
        let layout = types.structOf(type)
        if layout.isDynamic
        {
            var places: Array!{u64}
            addIdentities(types, type, offset, ref places)
            for place in places
            {
                result.parts[place / 8] = .I64
            }
        }

        for i in layout.fieldCount
        {
            let field = ref types.fields[layout.firstField + i]
            visit(program, field.type, offset + field.offset, result)
        }

        return
    }

    let size = types.sizeOf(type)
    if size == 0
    {
        return
    }

    if offset % size != 0
    {
        result.inMemory = true
        return
    }

    let part = ref result.parts[offset / 8]
    deref part = isFloat(irTypeOf(kind)) and deref part != .I64 ? .F64 : .I64
}

// Tells whether a function takes and returns nothing that needs more than one register.
func hasPlainSignature(program: *const Program, index: u32)->bool
{
    for ref param in program.paramsOf(index) where not isPlain(program, param.type)
    {
        return false
    }

    return isPlain(program, program.functions[index].returnType)
}

// Tells whether one register holds the values of a type.
private func isPlain(program: *const Program, type: TypeId)->bool
{
    let kind = program.types.storageKind(type)
    return not TypeTable.isPair(kind) and not TypeTable.isAggregate(kind)
}

// Tells whether a function follows the C convention.
func isNative(program: *const Program, index: u32)->bool
{
    let info = ref program.functions[index]
    return info.kind == .Foreign
           ? program.origins[info.attributes.foreign - 1].convention == .C
           : info.attributes.flags & .Native != .Zero
}

// Returns the flag that the convention of a function gives to its type.
func conventionOf(program: *const Program, index: u32)->TypeFlags
{
    let isWindows = program.functions[index].kind != .Foreign and
                    program.functions[index].attributes.flags & .Windows != .Zero
    return not isNative(program, index) ? .Zero : isWindows ? TypeFlags.Native | .Windows : .Native
}

// Refuses a foreign function that takes or returns a vector, for which the C convention has no rule.
func checkForeignVectors(program: *Program, index: u32)
{
    let info = deref program.function(index)
    if info.kind != .Foreign or program.origins[info.attributes.foreign - 1].convention == .Swag
    {
        return
    }

    var type = info.returnType
    for ref param in program.paramsOf(index)
    {
        if isVector(program, type)
        {
            break
        }

        type = param.type
    }

    if isVector(program, type)
    {
        let token = program.treeOf(info.unit).node(info.node).token
        program.reportToken(info.unit, .SemaErrForeignSimdType, token, {"type", program.typeName(type)})
    }
}

// Tells whether a value is a vector, or has one among its parts.
private func holdsVector(program: *const Program, type: TypeId)->bool
{
    let types = ref program.types
    let kind  = types.storageKind(type)
    if kind == .Array
    {
        return isVector(program, type) or holdsVector(program, types.get(type).element)
    }

    if kind != .Struct and kind != .Record
    {
        return false
    }

    let layout = types.structOf(type)
    for i in layout.fieldCount
    {
        if holdsVector(program, types.fields[layout.firstField + i].type)
        {
            return true
        }
    }

    return false
}

// Calls a function that follows the C convention of Linux on x86-64: the foreign `function`, or the
// one at `address` when it is `NoValue`.
//
// The values after the first `fixedCount` ones are for a variable number of arguments.
func emitNativeCall(body: *Body, function: u32, address: IrValue, values: [..] const Operand, fixedCount: u64, result: TypeId, destination: Operand, node: NodeId)->Operand
{
    let program = body.program
    let builder = ref body.builder
    var arguments: NativeArguments
    body.locate(node)

    // An array travels by address, whatever it holds.
    var hasVector = holdsVector(program, result)
    for ref value in values where isVector(program, value.type) or body.kindOf(value.type) != .Array
    {
        hasVector = hasVector or holdsVector(program, value.type)
    }

    if hasVector
    {
        return body.unsupported(node, "a vector in the call of a C function")
    }

    let isStored = returnsInMemory(program, result)
    var storage: Operand
    var parts:   Registers
    if isStored
    {
        parts   = classify(program, result)
        storage = destination.kind == .Place and destination.type == result ? destination : body.addStorage(result)
        if parts.inMemory
        {
            arguments.add(.I64, body.addressOf(storage))
        }
    }

    for ref value, i in values
    {
        if not addValue(body, ref arguments, deref value, i >= fixedCount, node)
        {
            return Operand.error()
        }
    }

    body.locate(node)

    // The address of two registers goes after everything, where the function does not look.
    let hasWords = isStored and not parts.inMemory and parts.parts[1] != .Void
    var words    = Operand.error()
    if hasWords
    {
        words = Operand.place(result, builder.addSlot(16, 8))
        if function == NoValue
        {
            // A call by address has no description, so it goes through a host that receives the address.
            arguments.push(address)
        }

        arguments.push(words.first)
    }

    var type = IrType.Void
    if isStored
    {
        type = parts.inMemory or hasWords ? .Void : parts.parts[0]
    }
    else if result != Native.Void
    {
        type = body.irType(result)
    }

    let list             = arguments.list(body)
    let kept: [2] IrType = hasWords ? parts.parts : [.Void, .Void]
    let isDescribed      = function != NoValue or hasWords
    let host             = isDescribed ? hostFor(body, function, list.toSlice(), type, kept) : address
    let first            = builder.call(isDescribed ? .CallHost : .CallIndirect, type, host, list.toSlice())
    if result == Native.Void
    {
        return Operand.nothing()
    }

    if not isStored
    {
        return Operand.value(result, first)
    }

    let size = body.sizeOf(result)
    if hasWords
    {
        builder.copyMemory(body.addressOf(storage), 0, words.first, 0, size)
    }
    else if type != .Void
    {
        let word = builder.addSlot(8, 8)
        builder.store(type, word, 0, first)
        builder.copyMemory(body.addressOf(storage), 0, word, 0, size)
    }

    return body.isPair(result) ? body.detach(storage) : own(body, storage)
}

private func addValue(body: *Body, arguments: *NativeArguments, value: Operand, isExtra: bool, node: NodeId)->bool
{
    let builder = ref body.builder
    if body.isPair(value.type)
    {
        let parts = body.pair(value)
        if arguments.ints + 2 <= IntegerRegisters
        {
            arguments.add(.I64, parts.first)
            arguments.add(.I64, parts.second)
        }
        else
        {
            arguments.push(parts.first)
            arguments.push(parts.second)
        }

        return true
    }

    // The function reads and writes an array where it is.
    if body.kindOf(value.type) == .Array
    {
        arguments.add(.I64, body.addressOf(value))
        return true
    }

    if not body.isAggregate(value.type)
    {
        var type = body.irType(value.type)
        var word = body.scalar(value)
        if type == .I8 or type == .I16
        {
            let isSigned = TypeTable.isSigned(body.program.types.storageKind(value.type))
            type = .I32
            word = builder.compute(isSigned ? .ExtendS : .ExtendU, type, word)
        }
        else if type == .F32 and isExtra
        {
            type = .F64
            word = builder.compute(.FloatToFloat, type, word)
        }

        arguments.add(type, word)
        return true
    }

    let size = body.sizeOf(value.type)
    if size > StackLimit
    {
        discard body.unsupported(node, "so large a structure as an argument of a C function")
        return false
    }

    // Words are read whole, so the end of a structure must not be that of the memory.
    let count = (size + 7) / 8
    var start = body.addressOf(value)
    if size % 8 != 0
    {
        let copy = builder.addSlot(count * 8, 8)
        builder.copyMemory(copy, 0, start, 0, size)
        start = copy
    }

    let parts = classify(body.program, value.type)
    var ints, floats: u32
    for part in parts.parts
    {
        ints   += part == .I64 ? 1 : 0
        floats += part == .F64 ? 1 : 0
    }

    if not parts.inMemory and
       arguments.ints + ints <= IntegerRegisters and
       arguments.floats + floats <= FloatRegisters
    {
        for i in count
        {
            arguments.add(parts.parts[i], builder.load(parts.parts[i], start, i * 8))
        }

        return true
    }

    if body.typeOf(value.type).align > 8 and arguments.stack.count & 1 != 0
    {
        arguments.push(builder.constant(.I64, 0))
    }

    for i in count
    {
        arguments.push(builder.load(.I64, start, i * 8))
    }

    return true
}

// Returns the place in the hosts of a foreign function called with these arguments.
// Calls the function at `address`, which follows the x64 convention of Windows, in a program for
// another system.
func emitWindowsCall(body: *Body, address: IrValue, values: [..] const Operand, result: TypeId, node: NodeId)->Operand
{
    let program  = body.program
    var isSimple = result == Native.Void or isPlain(program, result)
    var arguments: Array!{IrValue}
    var params:    Array!{IrType}
    for ref value in values
    {
        isSimple = isSimple and isPlain(program, value.type)
        if isSimple
        {
            arguments.add(body.scalar(value))
            params.add(body.irType(value.type))
        }
    }

    if not isSimple
    {
        return body.unsupported(node, "a structure in a call with the convention of Windows")
    }

    // The host that makes the call receives the address after the arguments.
    arguments.add(address)
    params.add(.I64)
    let type = result == Native.Void ? IrType.Void : body.irType(result)
    var host = cast(u32, program.module.hosts.count)
    for ref known, i in program.module.hosts
        where known.isWindows and
              known.returnType == type and
              Slice.equals(known.params.toSlice(), params.toSlice())
    {
        host = cast(u32, i)
        break
    }

    if host == program.module.hosts.count
    {
        program.module.hosts.add(IrHostFunction{returnType: type, params: params, isWindows: true})
    }

    body.locate(node)
    let first = body.builder.call(.CallHost, type, host, arguments.toSlice())
    return result == Native.Void ? Operand.nothing() : Operand.value(result, first)
}

private func hostFor(body: *Body, function: u32, arguments: [..] const IrValue, type: IrType, words: [2] const IrType)->u32
{
    var params: Array!{IrType}
    for value in arguments
    {
        params.add(body.builder.target.values[value])
    }

    let program = body.program
    for ref known in program.foreignHosts where known.function == function
    {
        // Each list of extra arguments makes another signature.
        let host = ref program.module.hosts[known.host]
        if Slice.equals(host.params.toSlice(), params.toSlice()) and
           host.words[0] == words[0] and
           host.words[1] == words[1]
        {
            return known.host
        }
    }

    return addHost(program, function, #move params, type, words)
}

// Returns the place in the hosts of a foreign function whose address is taken.
func addressedHost(program: *Program, function: u32)->u32
{
    for ref known in program.foreignHosts where known.function == function
    {
        return known.host
    }

    // What a call by address passes, when each value takes one register.
    var params: Array!{IrType}
    var type = IrType.Void
    if hasPlainSignature(program, function)
    {
        for ref param in program.paramsOf(function)
        {
            let machine = irTypeOf(program.types.storageKind(param.type))
            params.add(machine == .I8 or machine == .I16 ? IrType.I32 : machine)
        }

        let result = program.function(function).returnType
        type = result == Native.Void ? .Void : irTypeOf(program.types.storageKind(result))
    }

    return addHost(program, function, #move params, type, [.Void, .Void])
}

private func addHost(program: *Program, function: u32, params: Array!{IrType}, type: IrType, words: [2] const IrType)->u32
{
    if function == NoValue
    {
        let place = cast(u32, program.module.hosts.count)
        program.module.hosts.add(IrHostFunction{returnType: type, params: params, words: words, isIndirect: true})
        program.foreignHosts.add(ForeignHost{function, place})
        return place
    }

    let info   = deref program.function(function)
    let origin = program.origins[info.attributes.foreign - 1]
    let symbol = origin.symbol != 0 ? origin.symbol : program.symbols[info.symbol].name
    let place  = cast(u32, program.module.hosts.count)
    var host   = IrHostFunction{
        name: program.names.get(symbol),
        library: program.names.get(origin.library),
        returnType: type,
        words: words}
    host.params = params
    program.module.hosts.add(#move host)
    program.foreignHosts.add(ForeignHost{function, place})
    return place
}
