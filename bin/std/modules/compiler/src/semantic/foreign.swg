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

// Calls a function that follows the C convention of the system on x86-64: the foreign `function`, or the
// one at `address` when it is `NoValue`.
//
// The values after the first `fixedCount` ones are for a variable number of arguments. With `isWindows`, the
// convention is that of Windows, whatever the system.
func emitNativeCall(body: *Body, function: u32, address: IrValue, values: [..] const Operand, fixedCount: u64, result: TypeId, destination: Operand, node: NodeId, isWindows = false)->Operand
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

    if isWindows or program.system == .Windows
    {
        return emitWindowsCall(body, function, address, values, fixedCount, result, destination, node)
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
        let word = passedScalar(body, value, isExtra)
        arguments.add(builder.target.values[word], word)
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

// Returns the value that C receives for one that takes a register: an integer has 32 bits at least, and an extra
// float has 64.
private func passedScalar(body: *Body, value: Operand, isExtra: bool)->IrValue
{
    let builder = ref body.builder
    let type    = body.irType(value.type)
    let word    = body.scalar(value)
    if type == .I8 or type == .I16
    {
        let isSigned = TypeTable.isSigned(body.program.types.storageKind(value.type))
        return builder.compute(isSigned ? .ExtendS : .ExtendU, .I32, word)
    }

    return type == .F32 and isExtra ? builder.compute(.FloatToFloat, .F64, word) : word
}

// Tells whether the convention of Windows gives a structure to one integer register, whatever it holds.
private func fitsWindowsRegister(size: u64)->bool => size == 1 or size == 2 or size == 4 or size == 8

// Returns the argument of a value for the x64 convention of Windows.
//
// A structure that does not fit a register goes by the address of a copy, which the function can write.
private func passWindows(body: *Body, value: Operand, isExtra: bool)->IrValue
{
    let builder     = ref body.builder
    let isAggregate = body.isPair(value.type) or body.isAggregate(value.type)
    if body.kindOf(value.type) == .Array
    {
        return body.addressOf(value)
    }

    if not isAggregate
    {
        // A function reads its extra arguments from the integer registers.
        let word = passedScalar(body, value, isExtra)
        return isExtra and isFloat(builder.target.values[word]) ? builder.compute(.BitCast, .I64, word) : word
    }

    if body.isPair(value.type)
    {
        let parts = body.pair(value)
        let copy  = builder.addSlot(16, 16)
        builder.store(.I64, copy, 0, parts.first)
        builder.store(.I64, copy, 8, parts.second)
        return copy
    }

    let size = body.sizeOf(value.type)
    let copy = builder.addSlot(Math.max(size, 8), Math.max(body.typeOf(value.type).align, 16))
    builder.copyMemory(copy, 0, body.addressOf(value), 0, size)
    return fitsWindowsRegister(size) ? builder.load(.I64, copy, 0) : copy
}

// Calls a function that follows the x64 convention of Windows: the foreign `function`, or the one at `address`
// when it is `NoValue`. The program can be for another system.
//
// The values after the first `fixedCount` ones are for a variable number of arguments.
private func emitWindowsCall(body: *Body, function: u32, address: IrValue, values: [..] const Operand, fixedCount: u64, result: TypeId, destination: Operand, node: NodeId)->Operand
{
    let program  = body.program
    let builder  = ref body.builder
    let isStored = returnsInMemory(program, result)
    let isWord   = isStored and fitsWindowsRegister(body.sizeOf(result))
    var storage:   Operand
    var arguments: Array!{IrValue}
    body.locate(node)
    if isStored
    {
        // The address of the result goes first.
        storage = destination.kind == .Place and destination.type == result ? destination : body.addStorage(result)
        if not isWord
        {
            arguments.add(body.addressOf(storage))
        }
    }

    for ref value, i in values
    {
        arguments.add(passWindows(body, deref value, i >= fixedCount))
    }

    body.locate(node)
    let type  = isWord ? IrType.I64 : isStored or result == Native.Void ? .Void : body.irType(result)
    var first = NoValue
    if function != NoValue
    {
        let host = hostFor(body, function, arguments.toSlice(), type, [.Void, .Void])
        first = builder.call(.CallHost, type, host, arguments.toSlice())
    }
    else if program.system == .Windows
    {
        first = builder.call(.CallIndirect, type, address, arguments.toSlice())
    }
    else
    {
        // The host that makes the call receives the address after the arguments.
        arguments.add(address)
        let host = windowsHostFor(body, arguments.toSlice(), type)
        first = builder.call(.CallHost, type, host, arguments.toSlice())
    }

    if result == Native.Void
    {
        return Operand.nothing()
    }

    if not isStored
    {
        return Operand.value(result, first)
    }

    if isWord
    {
        let word = builder.addSlot(8, 8)
        builder.store(.I64, word, 0, first)
        builder.copyMemory(body.addressOf(storage), 0, word, 0, body.sizeOf(result))
    }

    return body.isPair(result) ? body.detach(storage) : own(body, storage)
}

// Returns the place in the hosts of the one that calls an address with these arguments and the convention of
// Windows, in a program for another system.
private func windowsHostFor(body: *Body, arguments: [..] const IrValue, type: IrType)->u32
{
    var params: Array!{IrType}
    for value in arguments
    {
        params.add(body.builder.target.values[value])
    }

    let hosts = ref body.program.module.hosts
    for ref known, i in hosts
        where known.isWindows and
              known.returnType == type and
              Slice.equals(known.params.toSlice(), params.toSlice())
    {
        return cast(u32, i)
    }

    hosts.add(IrHostFunction{returnType: type, params: params, isWindows: true})
    return cast(u32, hosts.count - 1)
}

// Returns the place in the hosts of a foreign function called with these arguments.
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

// ------------------------------------------------------------------------------------------------
// Functions that C calls

// Returns the place in the module of the function that C calls in place of one that takes or returns structures,
// or `NoValue` when the values do not all go in registers.
func adapterOf(program: *Program, function: u32)->u32
{
    if let known = program.adapters.tryFind(function)
    {
        return program.function(known.value).target
    }

    let info      = deref program.function(function)
    let isWindows = program.system == .Windows
    if info.attributes.flags & .Windows and not isWindows or info.isFallible or holdsVector(program, info.returnType)
    {
        return NoValue
    }

    let isStored     = returnsInMemory(program, info.returnType)
    let given        = isStored ? classify(program, info.returnType) : Registers{}
    var ints, floats = 0_u32
    if not isWindows and isStored
    {
        // The IR returns one register.
        ints = given.inMemory ? 1 : 0
        if given.parts[1] != .Void and not given.inMemory
        {
            return NoValue
        }
    }

    for ref param in program.paramsOf(function)
    {
        let kind        = program.types.storageKind(param.type)
        let isAggregate = TypeTable.isAggregate(kind) and kind != .Array
        if holdsVector(program, param.type)
        {
            return NoValue
        }

        if isWindows
        {
            continue
        }

        let parts = isAggregate or TypeTable.isPair(kind) ? classify(program, param.type) : Registers{[irTypeOf(kind), .Void]}
        if parts.inMemory
        {
            return NoValue
        }

        for part in parts.parts where part != .Void
        {
            ints   += isFloat(part) ? 0 : 1
            floats += isFloat(part) ? 1 : 0
        }
    }

    // What the stack holds comes in another order.
    if ints > IntegerRegisters or floats > FloatRegisters
    {
        return NoValue
    }

    let index = addFunction(program, {
        kind: .Adapter,
        signatureState: .Done,
        container: RootSymbol,
        firstCapture: function,
        returnType: info.returnType})
    program.adapters.add(function, index)
    return program.function(index).target
}

// Writes the function that receives its arguments as C gives them, and calls the one it stands for.
func lowerAdapter(program: *Program, index: u32)
{
    let function  = program.function(index).firstCapture
    let info      = deref program.function(function)
    let target    = targetOf(program, function)
    let result    = info.returnType
    let isWindows = program.system == .Windows
    let isStored  = returnsInMemory(program, result)
    let parts     = isStored ? classify(program, result) : Registers{}
    let size      = result == Native.Void ? 0_u64 : program.types.sizeOf(result)
    let isWord    = isStored and (isWindows ? fitsWindowsRegister(size) : not parts.inMemory)
    let type      = isStored
                    ? isWord and not isWindows ? parts.parts[0] : IrType.I64
                    : result == Native.Void ? IrType.Void : irTypeOf(program.types.storageKind(result))
    var body    = Body.forConstants(program, info.unit, info.container)
    let builder = ref body.builder
    let name    = Format.toString("%.c", program.fullName(info.symbol).toString())
    builder.start(name.toString(), type)
    let address = isStored and not isWord ? builder.newValue(.I64) : NoValue

    // Every parameter is made before any other instruction.
    var received: Array!{IrValue}
    for ref param in program.paramsOf(function)
    {
        let kind        = program.types.storageKind(param.type)
        let isAggregate = TypeTable.isAggregate(kind) and kind != .Array
        if not isAggregate and not TypeTable.isPair(kind)
        {
            received.add(builder.newValue(kind == .Array ? .I64 : irTypeOf(kind)))
            continue
        }

        if isWindows
        {
            received.add(builder.newValue(.I64))
            continue
        }

        for part in classify(program, param.type).parts where part != .Void
        {
            received.add(builder.newValue(part))
        }
    }

    builder.target.paramCount = cast(u32, builder.target.values.count)
    var arguments: Array!{IrValue}
    let storage = isWord ? builder.addSlot(Math.max(size, 8), 16) : address
    if isStored
    {
        arguments.add(storage)
    }

    var next = 0_u64
    for ref param in program.paramsOf(function)
    {
        let kind  = program.types.storageKind(param.type)
        let bytes = program.types.sizeOf(param.type)
        let first = received[next]
        next += 1
        if TypeTable.isPair(kind)
        {
            arguments.add(isWindows ? builder.load(.I64, first, 0) : first)
            arguments.add(isWindows ? builder.load(.I64, first, 8) : received[next])
            next += isWindows ? 0 : 1
            continue
        }

        if not TypeTable.isAggregate(kind) or kind == .Array or isWindows and not fitsWindowsRegister(bytes)
        {
            arguments.add(first)
            continue
        }

        // The function takes the address of a structure.
        let copy = builder.addSlot(16, 16)
        builder.store(builder.target.values[first], copy, 0, first)
        if not isWindows and bytes > 8
        {
            builder.store(builder.target.values[received[next]], copy, 8, received[next])
            next += 1
        }

        arguments.add(copy)
    }

    let value = builder.call(.Call, isStored ? .Void : type, target, arguments.toSlice())
    if isWord
    {
        builder.leave(builder.load(type, storage, 0))
    }
    else if isStored
    {
        builder.leave(address)
    }
    else if result != Native.Void
    {
        builder.leave(value)
    }

    builder.finish()
    deref ref program.module.functions[program.function(index).target] = #move builder.target
    program.function(index).bodyState = .Done
}

// Returns the function that a call by the program itself reaches when it names one that C calls.
func withoutAdapter(program: *Program, target: u32)->u32
{
    let info = deref program.function(program.owners[target])
    return info.kind == .Adapter ? targetOf(program, info.firstCapture) : target
}
