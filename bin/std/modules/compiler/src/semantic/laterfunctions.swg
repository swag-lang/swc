#global internal
#global namespace Semantic

using Core

// Lets a program start before all of its functions are written.
//
// The caller knows, from another program, functions of the imported modules that have no error and that nothing
// calls soon. They have an index, and their code comes when [[lowerLater]] asks for it.
struct LaterFunctions
{
    keys:  maybe *const HashSet!{u64} = null     // Functions that can wait, by their [[functionKey]], or null
    items: Array!{u32}     // Functions left without code, which can be there twice
    texts: HashTable!{TypeId, u64}     // Hashes of the names of the types
}

// Returns whether a function was left for later. Its parameters are known, and its code only stops the program.
func leaveForLater(program: *Program, index: u32)->bool
{
    if program.later.keys == null or program.function(index).bodyState != .Waiting
    {
        return false
    }

    let key = functionKey(program, index)
    if key == 0 or not program.later.keys.contains(key)
    {
        return false
    }

    resolveSignature(program, index)
    let info = deref program.function(index)
    if info.shared != 0 or info.isInferred and info.returnType == Native.Invalid or info.signatureState != .Done
    {
        return false
    }

    var body = Body.forConstants(program, info.unit, info.container)
    body.function   = index
    body.returnType = info.returnType
    openFunction(ref body, info, 0)
    body.locals.clear()     // They are used once the code is there
    body.builder.trap(.Unreachable)
    body.builder.finish()
    body.builder.target.isKept = true
    program.module.functions[info.target] = #move body.builder.target
    program.later.items.add(index)
    return true
}

// Writes the functions that were left, and what they need.
func lowerLater(program: *Program)
{
    program.later.keys = null
    for i in program.later.items.count
    {
        lowerFunction(program, program.later.items[i])
    }

    lowerNeeded(program)
}

// Returns a number that stands for a function of an imported module in every program, or zero for the other functions.
//
// It comes from the place of the source and from the arguments of the generic declarations around.
func functionKey(program: *Program, index: u32)->u64
{
    let info = program.function(index)
    let unit = ref program.units[info.unit]
    if info.kind != .Normal or not unit.isLazy or unit.isOwn or info.node == 0
    {
        return 0
    }

    var result = mixKey(Hash.xxHash64(cast([..] const u8, unit.source.path.toString())), info.node)
    var place  = info.container
    while place != 0
    {
        let symbol = ref program.symbols[place]
        if symbol.index != 0 and (symbol.kind == .Block or symbol.kind == .Struct)
        {
            let instance = ref program.instances[symbol.index - 1]
            for i in program.generics[instance.generic].paramCount
            {
                let argument = ref program.genericArgs[instance.firstArg + i]
                let isType   = argument.kind == .Type
                if isType and not isImported(program, argument.type)
                {
                    return 0
                }

                result = mixKey(result, isType ? typeKey(program, argument.type) : Hash.xxHash64(cast([..] const u8, argumentText(program, argument).toString())))
            }
        }

        place = symbol.parent
    }

    return result
}

private func mixKey(key, value: u64)->u64
{
    let words = [key, value]
    return Hash.xxHash64(Swag.makeSlice(cast([*] const u8, words.buffer), #sizeof(words)))
}

private func typeKey(program: *Program, type: TypeId)->u64
{
    let known = program.later.texts.tryFind(type)
    if known != null
    {
        return known.value
    }

    let name   = fullTypeName(program, type)
    let result = Hash.xxHash64(cast([..] const u8, name.toString()))
    program.later.texts.add(type, result)
    return result
}

// Returns whether a type is made of those of the imported modules and of the language only.
private func isImported(program: *const Program, type: TypeId)->bool
{
    var next = type
    while next != Native.Invalid
    {
        let record = program.types.get(next)
        switch record.kind
        {
        case .Struct:
            let symbol = program.types.structOf(next).symbol
            return symbol != 0 and program.units[program.symbols[symbol].unit].isLazy

        case .Enum:
            let symbol = program.types.enumOf(next).symbol
            return symbol != 0 and program.units[program.symbols[symbol].unit].isLazy

        case .Pointer, .BlockPointer, .Slice, .Array:
            next = record.element

        case .Record, .Interface, .Function, .Closure, .Code, .Variadic:
            return false

        default:
            return true
        }
    }

    return true
}
