#global #[Swag.StrictSafety]
#global private

using Core

// Adds a function that divides its parameter by `divisor`, then calls `callee` if there is one.
func addQuotient(module: *IrModule, divisor: s64, position = 0_u32, callee = NoValue)->u32
{
    var b     = IrWriter.start(module, "quotient", .I64, [.I64])
    var value = b.op(.DivS, .I64, 0, b.integer(.I64, divisor))
    let code  = ref b.function().code
    code[code.count - 1].position = position
    if callee != NoValue
    {
        value = b.call(.Call, .I64, callee, [value])
    }

    b.ret(value)
    return b.index
}

// Returns the function that each function of `module` calls first, once the equal ones are merged.
func calleesOf(module: *IrModule, merged: u32, comparesPlaces = false)->Array!{u32}
{
    Swag.require(mergeFunctions(module, comparesPlaces) == merged)
    Swag.require(verifyModule(module).isValid())
    var result: Array!{u32}
    for ref function in module.functions
    {
        var callee = NoValue
        for ref inst in function.code where inst.op == .Call and callee == NoValue
        {
            callee = inst.a
        }

        result.add(callee)
    }

    return result
}

// Functions with the same code are one for their callers, which can then be the same in turn.
#test
{
    var module: IrModule
    for _ in 3
    {
        discard addQuotient(ref module, 3)
    }

    for i in 3_u32
    {
        discard addQuotient(ref module, 5, callee: i)
    }

    for i in 3_u32
    {
        discard addQuotient(ref module, 7, callee: i + 3)
    }

    let callees = calleesOf(ref module, 6)
    Swag.require(callees.toSlice() == [NoValue, NoValue, NoValue, 0, 0, 0, 3, 3, 3])
    Swag.require(mergeFunctions(ref module) == 6)
    Swag.require(calleesOf(ref module, 6).toSlice() == callees.toSlice())
}

// A function that calls itself is equal to one that does the same, and not to one that calls another function.
#test
{
    var module: IrModule
    for i in 3_u32
    {
        discard addQuotient(ref module, 3, callee: i)
    }

    discard addQuotient(ref module, 4, callee: 3)
    discard addQuotient(ref module, 3, callee: 3)
    discard addQuotient(ref module, 9, callee: 2)
    Swag.require(calleesOf(ref module, 2).toSlice() == [0, 0, 0, 3, 3, 0])
}

// What shows the difference between two functions keeps both.
#test
{
    var module: IrModule
    let first = addQuotient(ref module, 3)
    discard addQuotient(ref module, 4)
    discard addQuotient(ref module, 3, 8)
    let kept = ref module.functions[addQuotient(ref module, 3)]
    kept.isKept = true
    let inlined = ref module.functions[addQuotient(ref module, 3)]
    inlined.isInlined = true
    let strict = ref module.functions[addQuotient(ref module, 3)]
    strict.isStrictFloat = true
    let slotted = ref module.functions[addQuotient(ref module, 3)]
    discard slotted.addSlot(8, 8)
    Swag.require(mergeFunctions(ref module) == 0)

    // The place of the constant only shows in a debugger.
    let moved = ref module.functions[addQuotient(ref module, 3)]
    moved.code[0].position = 5
    Swag.require(mergeFunctions(ref module, true) == 0)
    Swag.require(mergeFunctions(ref module) == 1)

    // An address still leads to the function that it names.
    let copy = addQuotient(ref module, 3)
    var b    = IrWriter.start(ref module, "main", .I64)
    b.ret(b.op(.Sub, .I64, b.op(.FuncAddress, .I64, copy), b.op(.FuncAddress, .I64, first)))
    let source = module
    Swag.require(mergeFunctions(ref module) == 2)
    Swag.require(module.functions.back().code.count == source.functions.back().code.count)
    Swag.require(module.functions.back().code[0].a == copy)
}

// A program that calls copies of its functions, some of them changed, does the same once they are merged. The
// merged ones stay: a changed program can see addresses, which depend on the number of functions.
#test
{
    var merged = 0_u32
    for seed in seedCount(300)
    {
        var module = buildRandomModule(seed)
        var dice   = IrDice{seed}
        let count  = cast(u32, module.functions.count)
        for i in count
        {
            var copy = module.functions[i]
            for ref inst in copy.code where inst.op == .Const and dice.chance(2)
            {
                inst.imm ^= 1
            }

            module.functions.add(copy)
        }

        for ref function in module.functions
        {
            for ref inst in function.code where inst.op == .Call and dice.chance(50)
            {
                inst.a = inst.a < count ? inst.a + count : inst.a - count
            }
        }

        let a      = seed * #wrap 0x9E37_79B9
        let wanted = observe(ref module, a, seed & 3)
        merged += mergeFunctions(ref module, seed & 1 != 0)
        Swag.require(verifyModule(ref module).isValid())
        let found = observe(ref module, a, seed & 3)
        Swag.require(wanted.result.status == .OutOfBudget or areSame(ref wanted, ref found), Format.toString("seed %", seed).toString())
    }

    Swag.require(merged > 100)
}
