#global internal
#global namespace Vulkan.Shader.Glsl

using Core

// Where the parts of a function are, for [[Body.markPrecise]].
private struct PreciseSearch
{
    instructions: Array!{u32}      // By local id, the place of its instruction plus one.
    stores:       Array!{u32}      // Places of the OpStore instructions.
    seen:         Array!{bool}     // By local id.
    pending:      Array!{Ref}
}

impl Body
{
    // Decorates `NoContraction` the float operations that a `precise` variable depends on, through
    // the values and the variables of the function, as glslang does.
    mtd markPrecise()
        where ends any FunctionIr.decorations
    {
        let words = .code.code.words.toSlice()
        var search: PreciseSearch
        search.instructions.resize(.code.idCount)
        search.seen.resize(.code.idCount)

        var at = 0_u64
        while at < words.count
        {
            let op = cast(SpvOp, words[at] & 0xFFFF)
            if op == .Store
            {
                search.stores.add(cast(u32, at))
            }
            else if spvShape(cast(u32, op)).hasType
            {
                search.instructions[words[at + 2]] = cast(u32, at) + 1
            }

            at += words[at] >> 16
        }

        for root in .preciseRoots
        {
            .follow(ref search, root)
        }

        while search.pending.count
        {
            let id    = search.pending.popBack()
            let place = search.instructions[id]
            if not place
            {
                // A variable: everything stored to it counts.
                .followStores(ref search, words, id)
                continue
            }

            let start        = place - 1
            let count        = words[start] >> 16
            let op           = cast(SpvOp, words[start] & 0xFFFF)
            let isArithmetic = (op >= .SNegate and op < .Dot) and isFloating(scalarOf(words[start + 1]))
            if isArithmetic
            {
                .decorate(id, .NoContraction)
            }

            let first: u32 = op == .ExtInst ? 5 : 3
            let last       = lastValue(op, count)
            for i in first until last
            {
                .follow(ref search, words[start + i])
            }
        }
    }

    private mtd follow(search: *PreciseSearch, id: Ref)
    {
        let isKnown = id != NoRef and isLocal(id) and id < .code.idCount
        if isKnown and not search.seen[id]
        {
            search.seen[id] = true
            search.pending.add(id)
        }
    }

    private mtd followStores(search: *PreciseSearch, words: [..] const u32, variable: Ref)
    {
        for place in search.stores
        {
            let pointer = words[place + 1]
            if baseOf(search, words, pointer) == variable
            {
                .follow(search, words[place + 2])
            }
        }
    }
}

// Returns where the operands that the result depends on end in an instruction of `count` words.
private func lastValue(op: SpvOp, count: u32)->u32
{
    switch op
    {
    case .AccessChain:
        return 4     // The indices do not make the value less precise.

    case .CompositeExtract:
        return 4     // The rest are literals.

    case .VectorShuffle:
        return 5

    default:
        return count     // A literal can look like an id: at worst one more is followed.
    }
}

// Returns the variable a pointer leads into.
private func baseOf(search: *PreciseSearch, words: [..] const u32, pointer: Ref)->Ref
{
    if not isLocal(pointer) or not search.instructions[pointer]
    {
        return pointer
    }

    return words[search.instructions[pointer] + 2]
}
