#global private
#global #[Swag.StrictSafety]

using Core

const NodeCount = 12_u32

// Writes the same program with its functions and its values in another order: each function reads its value, which leads to
// the one of another function, and calls up to two others.
func buildProgram(places: [..] const u32)->IrModule
{
    var module: IrModule
    module.data.resize(NodeCount * 32)
    var writers: Array!{u32}
    writers.resize(NodeCount)
    for place, i in places
    {
        writers[place] = cast(u32, i)
    }

    // The function `node` has the index `places[node]`, and its value has the same place in the data.
    for node in writers
    {
        let offset = places[node] * 32_u64
        module.variables.add(IrVariable{offset, 25, 8, node % 3 != 0})
        module.data[offset + 16] = cast(u8, node + 1)

        // The bytes under an address mean nothing.
        module.data[offset] = cast(u8, places[node])
        let isFunction = node % 4 == 1
        let target     = places[(node * 5 + 3) % NodeCount]
        module.relocations.add(IrRelocation{offset, isFunction, isFunction ? target : target * 32_u64 + 16})

        var b   = IrWriter.start(ref module, Format.toString("node%", node), .I64, [])
        var sum = b.op(.Load, .I64, b.op(.GlobalAddress, .I64, imm: offset + 16))
        for callee in [node * 2 + 1, node * 2 + 2] where callee < NodeCount
        {
            sum = b.op(.Add, .I64, sum, b.call(.Call, .I64, places[callee]))
        }

        b.ret(sum)
    }

    return module
}

// Adds a function that nothing calls, with a value that leads to another one.
func addUnused(source: IrModule)->IrModule
{
    var module = source
    let offset = module.data.count
    module.variables.add(IrVariable{offset, 25, 8, true})
    module.data.resize(offset + 32)
    module.relocations.add(IrRelocation{offset: offset + 8, target: 16})
    var b = IrWriter.start(ref module, "unused", .I64, [])
    b.ret(b.op(.Load, .I64, b.op(.GlobalAddress, .I64, imm: offset)))
    return module
}

func orderOf(module: *IrModule, start: u32)->Array!{u32}
{
    var names: ModuleNames
    names.read(module)
    return orderModule(module, ref names, [start])
}

// A program has one form, whatever the order that it was written in.
#test
{
    var places: Array!{u32}
    for i in NodeCount
    {
        places.add(i)
    }

    var first: IrModule
    for seed in 40_u64
    {
        var module = buildProgram(places.toSlice())
        module = addUnused(module)

        // Removing first what is not used changes nothing.
        var other = module
        let moved = removeUnusedFunctions(ref other, [places[0]], dropsData: true)
        let again = orderOf(ref other, moved[places[0]])
        let order = orderOf(ref module, places[0])
        Swag.require(order[places[0]] == 0 and again[moved[places[0]]] == 0 and order.back() == NoValue)
        Swag.require(printModule(ref module) == printModule(ref other) and module.data.toSlice() == other.data.toSlice())
        for ref function, i in module.functions
        {
            Swag.require(function.isLocal == other.functions[i].isLocal)
        }

        Swag.require(verifyModule(ref module).isValid())
        Swag.require(compileVariant(ref module, 0).call(0, 0, 0, 0, 0) == NodeCount * (NodeCount + 1) / 2)
        if seed == 0
        {
            first = module
        }

        Swag.require(printModule(ref module) == printModule(ref first))
        Swag.require(module.data.toSlice() == first.data.toSlice() and module.variables.count == first.variables.count)
        for ref it, i in module.relocations
        {
            let other = ref first.relocations[i]
            Swag.require(it.offset == other.offset and
                         it.target == other.target and
                         it.isFunction == other.isFunction)
        }

        var dice = IrDice{seed}
        for i in 1 until NodeCount
        {
            let other = dice.below(i + 1)
            let place = places[i]
            places[i]     = places[other]
            places[other] = place
        }
    }
}
