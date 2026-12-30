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
// goes on the stack while registers are left would then take them: they first receive values that the
// function never reads.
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

    // Returns whether a structure goes in the registers that are left.
    mtd const fits(parts: Registers)->bool
    {
        var ints, floats: u32
        for part in parts.parts
        {
            ints   += part == .I64 ? 1 : 0
            floats += part == .F64 ? 1 : 0
        }

        return not parts.inMemory and
               .ints + ints <= IntegerRegisters and
               .floats + floats <= FloatRegisters
    }

    // Adds a word that only the stack can hold.
    mtd push(value: IrValue)
    {
        .stack.add(value)
        .isFull = true
    }

    // Returns all the arguments. `unused` is what the function never reads.
    mtd list(unused: IrValue)->Array!{IrValue}
    {
        while .isFull and .ints < IntegerRegisters
        {
            .add(.I64, unused)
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
    for i in 2_u32 where result.parts[i] == .Void and size > i * 8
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

private func isSmall(type: IrType)->bool => type == .I8 or type == .I16

// Tells whether C can call a function as it is: it takes and returns nothing that needs more than one register, and
// takes no small integer, which a caller widens.
func hasPlainSignature(program: *const Program, index: u32)->bool
{
    for ref param in program.paramsOf(index)
        where not isPlain(program, param.type) or
              isSmall(irTypeOf(program.types.storageKind(param.type)))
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
           ? program.origins[program.rareOf(ref info.attributes).foreign - 1].convention == .C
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
    if info.kind != .Foreign or program.origins[program.rareOf(ref info.attributes).foreign - 1].convention == .Swag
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

    if function != NoValue and not program.hasRuntime and loadsLibrary(program, function)
    {
        meetOthers(program)
        if program.isFile
        {
            // The library looks for the context while the system loads it.
            discard callLibrary(body, "__lendContext", [], node)
        }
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
        type = parts.inMemory ? .I64 : hasWords ? .Void : parts.parts[0]
    }
    else if result != Native.Void
    {
        type = body.irType(result)
    }

    let unused           = arguments.isFull ? builder.constant(.I64, 0) : NoValue
    let list             = arguments.list(unused)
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
    else if not parts.inMemory and type != .Void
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
    if arguments.fits(parts)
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
    if isSmall(type)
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
    let type  = isStored ? IrType.I64 : result == Native.Void ? .Void : body.irType(result)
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

// Returns the argument of the machine that holds each parameter of a foreign function: the address of an array, the
// first word of a string or a slice.
//
// It is `NoValue` for a structure, and for what the arguments of a variable number can move.
func placesOfParams(program: *const Program, function: u32)->Array!{u32}
{
    let params    = program.paramsOf(function)
    let result    = program.functions[function].returnType
    let isWindows = program.system == .Windows
    let isStored  = returnsInMemory(program, result)
    var places:    Array!{u32}
    var arguments: NativeArguments
    if isStored and (isWindows ? not fitsWindowsRegister(program.types.sizeOf(result)) : classify(program, result).inMemory)
    {
        arguments.add(.I64, NoValue)
    }

    for ref param, i in params where not param.isVariadic
    {
        let number = cast(u32, i)
        let kind   = program.types.storageKind(param.type)
        let isPair = TypeTable.isPair(kind)
        if isWindows
        {
            // The position alone chooses the register. A pair goes by the address of a copy.
            arguments.direct.add(isPair or kind != .Array and TypeTable.isAggregate(kind) ? NoValue : number)
        }
        else if isPair
        {
            let fits = arguments.ints + 2 <= IntegerRegisters
            for word in 2_u32
            {
                let value = word == 0 ? number : NoValue
                if fits
                {
                    arguments.add(.I64, value)
                }
                else
                {
                    arguments.push(value)
                }
            }
        }
        else if kind == .Array
        {
            arguments.add(.I64, number)
        }
        else if TypeTable.isAggregate(kind)
        {
            // The place of what follows a structure on the stack depends on its alignment.
            let parts = classify(program, param.type)
            if not arguments.fits(parts)
            {
                break
            }

            for part in parts.parts where part != .Void
            {
                arguments.add(part, NoValue)
            }
        }
        else
        {
            arguments.add(irTypeOf(kind), number)
        }
    }

    let isOpen = params.count != 0 and params[params.count - 1].isVariadic
    let list   = isOpen ? arguments.direct : arguments.list(NoValue)
    places.resize(params.count)
    for i in places.count
    {
        places[i] = NoValue
    }

    for number, i in list where number != NoValue
    {
        places[number] = cast(u32, i)
    }

    return places
}

private func typesOf(body: *const Body, values: [..] const IrValue)->Array!{IrType}
{
    var result: #returntype
    for value in values
    {
        result.add(body.builder.target.values[value])
    }

    return result
}

// Returns the place in the hosts of the one that calls an address with these arguments and the convention of
// Windows, in a program for another system.
private func windowsHostFor(body: *Body, arguments: [..] const IrValue, type: IrType)->u32
{
    var params = typesOf(body, arguments)
    let hosts  = ref body.program.module.hosts
    for ref known, i in hosts
        where known.isWindows and
              known.returnType == type and
              Slice.equals(known.params.toSlice(), params.toSlice())
    {
        return cast(u32, i)
    }

    return addIndexed(hosts, IrHostFunction{returnType: type, params: params, isWindows: true})
}

// Tells whether a foreign function is one of those of the system that load a library.
private func loadsLibrary(program: *const Program, function: u32)->bool
{
    let info   = ref program.functions[function]
    let symbol = program.origins[program.rareOf(ref info.attributes).foreign - 1].symbol
    let name   = program.names.get(symbol != 0 ? symbol : program.symbols[info.symbol].name)
    return Slice.contains(["dlopen", "LoadLibraryA", "LoadLibraryW", "LoadLibraryExA", "LoadLibraryExW"], name)
}

// Returns the place in the hosts of a foreign function called with these arguments.
private func hostFor(body: *Body, function: u32, arguments: [..] const IrValue, type: IrType, words: [2] const IrType)->u32
{
    var params  = typesOf(body, arguments)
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
    where ends program.foreignHosts
    where ends program.module.hosts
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

func addHost(program: *Program, function: u32, params: Array!{IrType}, type: IrType, words: [2] const IrType)->u32
    where ends program.foreignHosts
    where ends program.module.hosts
{
    if function == NoValue
    {
        let place = cast(u32, program.module.hosts.count)
        program.module.hosts.add(IrHostFunction{returnType: type, params: params, words: words, isIndirect: true})
        program.foreignHosts.add(ForeignHost{function, place})
        return place
    }

    let info   = deref program.function(function)
    let origin = program.origins[program.rareOf(ref info.attributes).foreign - 1]
    let symbol = origin.symbol != 0 ? origin.symbol : program.symbols[info.symbol].name
    let place  = cast(u32, program.module.hosts.count)
    var host   = IrHostFunction{
        name: program.names.get(symbol),
        library: program.names.get(origin.library),
        archive: program.names.get(origin.archive),
        returnType: type,
        words: words}
    host.params = params
    program.module.hosts.add(#move host)
    program.foreignHosts.add(ForeignHost{function, place})
    return place
}

// ------------------------------------------------------------------------------------------------
// Functions that C calls

// Returns the function that C calls in the place of one that takes or returns a structure.
func entryOf(program: *Program, index: u32)->u32
{
    if program.function(index).entry == 0
    {
        let added = addFunction(program, {
            kind: .Entry,
            signatureState: .Done,
            container: RootSymbol,
            entry: index + 1,
            returnType: program.function(index).returnType})
        program.function(index).entry = added + 1
    }

    return program.function(index).entry - 1
}

// Returns the function that a call by the program itself reaches when it names one that C calls.
func withoutEntry(program: *Program, target: u32)->u32
    where ends program.module.functions
    where ends program.needed
    where ends program.owners
{
    let info = deref program.function(program.owners[target])
    return info.kind == .Entry ? targetOf(program, info.entry - 1) : target
}

// Tells where the parameters of a function are for C. The values are the numbers of the parameters of the machine.
private struct EntryPlan
{
    arguments: NativeArguments
    types:     Array!{IrType}
}

private impl EntryPlan
{
    mtd add(type: IrType)
    {
        .types.add(type)
        .arguments.add(type, cast(u32, .types.count - 1))
    }

    mtd push()
    {
        .types.add(.I64)
        .arguments.push(cast(u32, .types.count - 1))
    }
}

// Writes the function that receives structures as C gives them, and calls the one that takes their address.
func lowerEntry(program: *Program, index: u32)
{
    let info      = deref program.function(index)
    let inner     = info.entry - 1
    let isOther   = program.function(inner).attributes.flags & .Windows != .Zero
    let isWindows = isOther or program.system == .Windows
    let result    = info.returnType
    let isStored  = returnsInMemory(program, result)
    let size      = program.types.sizeOf(result)
    let returned  = isStored and not isWindows ? classify(program, result) : Registers{}
    let isMemory  = isStored and (isWindows ? not fitsWindowsRegister(size) : returned.inMemory)
    var body      = Body.forConstants(program, 0, RootSymbol)
    let builder   = ref body.builder

    // Choose the place of each part, then declare the parameters in their order.
    var plan:   EntryPlan
    var firsts: Array!{u32}
    if isMemory
    {
        plan.add(.I64)
    }

    let types = ref program.types
    for ref param in program.paramsOf(inner)
    {
        firsts.add(cast(u32, plan.types.count))
        let kind = types.storageKind(param.type)
        if isPlain(program, param.type) or kind == .Array
        {
            // A caller widens a small integer.
            let given = kind == .Array ? IrType.I64 : irTypeOf(kind)
            plan.add(isSmall(given) ? .I32 : given)
            continue
        }

        if isWindows
        {
            plan.add(.I64)
            continue
        }

        let isPair = TypeTable.isPair(kind)
        let count  = (types.sizeOf(param.type) + 7) / 8
        let parts  = isPair ? Registers{parts: [.I64, .I64]} : classify(program, param.type)
        if plan.arguments.fits(parts)
        {
            for i in count
            {
                plan.add(parts.parts[i])
            }

            continue
        }

        if types.get(param.type).align > 8 and plan.arguments.stack.count & 1 != 0
        {
            plan.push()
            firsts[firsts.count - 1] += 1
        }

        for _ in count
        {
            plan.push()
        }
    }

    let hasWords = not isMemory and returned.parts[1] != .Void
    let isWord   = isStored and not isMemory and (isWindows or returned.parts[0] != .Void)
    let wordType = isWindows ? IrType.I64 : returned.parts[0]
    let type     = isMemory or hasWords ? IrType.I64 : isWord ? wordType : isStored or result == Native.Void ? .Void : body.irType(result)
    let name     = Format.toString("%.entry", program.fullName(program.function(inner).symbol).toString())
    builder.start(name.toString(), type)
    var given: Array!{IrValue}
    given.resize(plan.types.count)
    if isWindows
    {
        // Each parameter has its place, whatever its type.
        for partType, i in plan.types
        {
            given[i] = builder.newValue(partType)
        }
    }
    else
    {
        for part in plan.arguments.list(NoValue)
        {
            let value = builder.newValue(part == NoValue ? .I64 : plan.types[part])
            if part != NoValue
            {
                given[part] = value
            }
        }
    }

    builder.target.isWindows  = isOther
    builder.target.paramCount = cast(u32, builder.target.values.count)
    var values: Array!{Operand}
    for ref param, i in program.paramsOf(inner)
    {
        let first = given[firsts[i]]
        let kind  = types.storageKind(param.type)
        if kind == .Array
        {
            values.add(Operand.place(param.type, first))
        }
        else if isPlain(program, param.type)
        {
            let wanted = irTypeOf(kind)
            values.add(Operand.value(param.type, isSmall(wanted) ? builder.compute(.Truncate, wanted, first) : first))
        }
        else if isWindows and not fitsWindowsRegister(types.sizeOf(param.type))
        {
            // The caller made a copy.
            values.add(Operand.place(param.type, first))
        }
        else
        {
            let count = (types.sizeOf(param.type) + 7) / 8
            let slot  = builder.addSlot(count * 8, Math.max(types.get(param.type).align, 8))
            for k in cast(u32, count)
            {
                builder.store(plan.types[firsts[i] + k], slot, cast(u64, k) * 8, given[firsts[i] + k])
            }

            values.add(Operand.place(param.type, slot))
        }
    }

    // C expects the address of a result in memory back.
    var storage = NoValue
    if isStored
    {
        storage = isMemory ? given[0] : builder.addSlot(16, 16)
    }

    let destination = isStored ? Operand.place(result, storage) : Operand.nothing()
    let answer      = emitCall(ref body, .Call, targetOf(program, inner), values.toSlice(), result, destination, 0)
    var last        = NoValue
    if isMemory
    {
        last = storage
    }
    else if hasWords
    {
        // The code that leaves the function reads these words, which nothing tells the optimizer.
        builder.target.words = returned.parts
        for i in 2_u64
        {
            let word = builder.load(.I64, storage, i * 8)
            builder.emit({op: .AtomicStore, type: .I64, dst: NoValue, a: builder.addressAt(storage, i * 8), b: word})
        }

        last = storage
    }
    else if isWord
    {
        last = builder.load(wordType, storage)
    }
    else if type != .Void
    {
        last = body.scalar(answer)
    }

    body.builder.leave(last)
    body.builder.finish()
    deref ref program.module.functions[info.target] = #move body.builder.target
    program.function(index).bodyState = .Done
}
