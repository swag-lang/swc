#global internal
#global namespace Vulkan.Shader.Glsl

using Core

const MaxArguments = 32     // Arguments past this one of an overloaded function are read as values.

impl Body
{
    // Parses the arguments of a function of the shader and calls it. Its name is skipped.
    #[Swag.Propagate]
    mtd parseCall(name: NameId, line: u32)->Operand fail
        where ends .arguments
    {
        let first = .arguments.count
        .parseArguments(.placeArguments(name))
        let function = .findOverload(name, .argumentsFrom(first), line)
        let result   = .callFunction(function, .argumentsFrom(first), line)
        .arguments.resize(first)
        return result
    }

    // Returns the arguments that some overload of `name` takes by address, one bit each.
    private mtd const placeArguments(name: NameId)->u32
    {
        let globals = .unit.globals
        var result  = 0_u32
        var place   = globals.heads[name]
        while place
        {
            let entry = ref globals.entries[place - 1]
            if entry.kind == .Function
            {
                let symbol = ref globals.functions[entry.index]
                for i in Math.min(symbol.count, cast(u32, MaxArguments))
                {
                    if globals.parameters[symbol.first + i].mode >= .Out
                    {
                        result |= 1_u32 << i
                    }
                }
            }

            place = entry.next
        }

        return result
    }

    // Returns the function of [[Scope.functions]] a call names: the one that takes the arguments as
    // they are, else the one that converts them best.
    private mtd const findOverload(name: NameId, arguments: [..] const Operand, line: u32)->u32 fail
    {
        const None = Swag.U32.Max

        let globals   = .unit.globals
        var best      = None
        var ambiguous = false
        var place     = globals.heads[name]
        while place
        {
            let entry = ref globals.entries[place - 1]
            place = entry.next
            if entry.kind != .Function or entry.order > .at
            {
                continue
            }

            let symbol = ref globals.functions[entry.index]
            if symbol.count != arguments.count or not .accepts(symbol, arguments)
            {
                continue
            }

            if best == None
            {
                best = entry.index
                continue
            }

            let order = .compareOverloads(symbol, ref globals.functions[best], arguments)
            if order > 0
            {
                best      = entry.index
                ambiguous = false
            }
            else if not order
            {
                ambiguous = true
            }
        }

        if best == None
        {
            fail .nameError(line, name, "no matching overloaded function found")
        }

        if ambiguous
        {
            fail .nameError(line, name, "ambiguous best function under implicit type conversion")
        }

        return best
    }

    private mtd const accepts(symbol: *const FunctionSymbol, arguments: [..] const Operand)->bool
    {
        for argument, i in arguments
        {
            let parameter = ref .unit.globals.parameters[symbol.first + i]
            let isTaken   = parameter.mode == .Out or canConvert(argument.type, parameter.type)
            let isGiven   = (parameter.mode != .Out and parameter.mode != .InOut) or
                            canConvert(parameter.type, argument.type)
            if not isTaken or not isGiven
            {
                return false
            }
        }

        return true
    }

    // Returns 1 when the arguments fit `a` better than `b`, -1 for the reverse and 0 when neither does.
    private mtd const compareOverloads(a, b: *const FunctionSymbol, arguments: [..] const Operand)->s32
    {
        let ranked = .hasExplicitTypes()
        var betterA, betterB: bool
        for argument, i in arguments
        {
            let typeA = .unit.globals.parameters[a.first + i].type
            let typeB = .unit.globals.parameters[b.first + i].type
            if typeA == typeB
            {
                continue
            }

            let from = scalarOf(argument.type)
            betterA = betterA or isBetterConversion(from, scalarOf(typeB), scalarOf(typeA), ranked)
            betterB = betterB or isBetterConversion(from, scalarOf(typeA), scalarOf(typeB), ranked)
        }

        return betterA == betterB ? 0 : betterA ? 1 : -1
    }

    // Calls a function: `out` and `inout` arguments go through a copy that is written back after.
    #[Swag.Propagate]
    private mtd callFunction(function: u32, arguments: [..] const Operand, line: u32)->Operand fail
    {
        let globals = .unit.globals
        let symbol  = ref globals.functions[function]
        if not symbol.bodyBegin
        {
            fail .nameError(line, symbol.name, "no function definition (body) found")
        }

        let first = .operands.count
        for argument, i in arguments
        {
            let parameter = ref globals.parameters[symbol.first + i]
            let given     = deref argument
            switch parameter.mode
            {
            case .In, .ConstIn:
                .operands.add(.load(.convert(given, parameter.type)))

            case .Pointer:
                const Kept = AccessFlags.ReadOnly | .WriteOnly | .Coherent | .Volatile
                if given.access & Kept & ~parameter.access
                {
                    fail .error(line, "argument cannot drop memory qualifier when passed to formal parameter")
                }

                .operands.add(.pointerTo(given))

            case .Out, .InOut:
                .checkWritable(given)
                if isOwnVariable(given, parameter.type, arguments, i)
                {
                    .operands.add(given.id)
                    continue
                }

                let copy = .newVariable(parameter.type)
                if parameter.mode == .InOut
                {
                    let initial = .loaded(.convert(given, parameter.type))
                    .emitVoid(.Store, [copy, initial.id])
                }

                .operands.add(copy)
            }
        }

        let result = .code.newId()
        .code.code.addList(.FunctionCall,
                           [symbol.returnType, result, symbol.globalId],
                           Swag.makeSlice(.operands.storage() + first, .operands.count - first))
        .code.calls.addOnce(symbol.function)

        for argument, i in arguments
        {
            let parameter = ref globals.parameters[symbol.first + i]
            let pointer   = .operands[first + i]
            let isCopied  = (parameter.mode == .Out or parameter.mode == .InOut) and pointer != argument.id
            if isCopied
            {
                let copy = .place(.Function, parameter.type, parameter.type, pointer, line)
                .store(deref argument, .convert(copy, argument.type))
            }
        }

        .operands.resize(first)
        return symbol.returnType == TypeVoid ? .noValue(line) : .value(symbol.returnType, result, line)
    }
}

// Returns whether an argument is a whole variable of the caller that no other argument names: the
// callee can then write it in place.
private func isOwnVariable(argument: Operand, type: TypeId, arguments: [..] const Operand, index: u64)->bool
{
    if argument.storage != .Function or argument.type != type or not isPlainName(argument)
    {
        return false
    }

    for other, i in arguments
    {
        if i != index and other.kind == .Place and other.id == argument.id
        {
            return false
        }
    }

    return true
}
