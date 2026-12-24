#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

// Adds a function that works on its parameter so that a call to it counts.
private func addStep(module: *IrModule, factor: s64)->u32
{
    var b = IrWriter.start(module, "step", .I64, [.I64])
    b.ret(b.op(.Add, .I64, b.op(.Mul, .I64, 0, b.integer(.I64, factor)), b.integer(.I64, 7)))
    return b.index
}

// Returns how many instructions of the last function call another one.
private func callCount(module: *const IrModule)->u32
{
    var result = 0_u32
    for ref inst in module.functions.back().code where isCall(inst.op)
    {
        result += 1
    }

    return result
}

// Merges the ends of the blocks, and requires that the program does what it did.
private func checkTails(module: *IrModule, calls: u32)
{
    let reference = deref module
    mergeTails(module)
    let state = verifyModule(module)
    Swag.require(state.isValid(), state.message.toString())
    Swag.require(callCount(module) == calls, Format.toString("% calls", callCount(module)).toString())
    Swag.require(checkModule(module, ref reference))
}

// Copies the block that each jump leads to in place of the jump.
private func copyTargets(function: *IrFunction)
{
    var code:   Array!{IrInst}
    var blocks: Array!{IrBlock}
    for block in function.blocks
    {
        let first = cast(u32, code.count)
        code.add(function.code.toSlice()[block.first until block.first + block.count])
        if code.back().op == .Jump
        {
            let target = function.blocks[code.back().a]
            code.removeBack()
            for at in target.first until target.first + target.count
            {
                // Each call has its own list of arguments.
                var inst = function.code[at]
                if isCall(inst.op)
                {
                    let list = cast(u32, function.arguments.count)
                    for i in inst.imm
                    {
                        function.arguments.add(function.arguments[inst.b + i])
                    }

                    inst.b = list
                }

                code.add(inst)
            }
        }

        blocks.add({first, cast(u32, code.count) - first})
    }

    function.code   = #move code
    function.blocks = #move blocks
}

// Each early return does the last steps of the later ones: every step stays once.
#test
{
    var module: IrModule
    let first  = addStep(ref module, 3)
    let second = addStep(ref module, 5)
    let third  = addStep(ref module, 11)
    var b      = IrWriter.start(ref module, "leave", .I64, [.I64, .I64, .I64, .I64])
    let slot   = b.slot(8)
    b.store(.I64, b.op(.SlotAddress, .I64, slot), 3)
    for i in 3_u32
    {
        let leaves = b.addBlock()
        let stays  = b.addBlock()
        b.branch(b.op(.Eq, .I64, i, b.integer(.I64, 1)), leaves, stays)
        b.begin(leaves)
        for step, k in [first, second, third] where k >= i
        {
            let address = b.op(.SlotAddress, .I64, slot)
            b.store(.I64, address, b.call(.Call, .I64, step, [b.op(.Load, .I64, address)]))
        }

        b.ret(b.op(.Load, .I64, b.op(.SlotAddress, .I64, slot)))
        b.begin(stays)
    }

    b.ret(b.integer(.I64, 40))
    Swag.require(callCount(ref module) == 6)
    checkTails(ref module, 3)
}

// Two ends that do the same steps on other values stay apart, except for what follows these.
#test
{
    var module: IrModule
    let step = addStep(ref module, 3)
    var b    = IrWriter.start(ref module, "values", .I64, [.I64, .I64, .I64, .I64])
    let yes  = b.addBlock()
    let no   = b.addBlock()
    let into = b.value(.I64)
    b.branch(b.op(.LtU, .I64, 0, 1), yes, no)
    b.begin(yes)
    b.copy(into, b.call(.Call, .I64, step, [2]))
    b.copy(into, b.call(.Call, .I64, step, [into]))
    b.ret(into)
    b.begin(no)
    b.copy(into, b.call(.Call, .I64, step, [3]))
    b.copy(into, b.call(.Call, .I64, step, [into]))
    b.ret(into)
    checkTails(ref module, 3)
}

// Two traps stay apart when they come from two source lines.
#test
{
    for isSame in [false, true]
    {
        var module: IrModule
        var b     = IrWriter.start(ref module, "stops", .I64, [.I64, .I64, .I64, .I64])
        let first = b.addBlock()
        let next  = b.addBlock()
        let last  = b.addBlock()
        let done  = b.addBlock()
        b.branch(b.op(.Eq, .I64, 0, b.integer(.I64, 1)), first, next)
        b.begin(first)
        b.emit(IrInst{op: .Trap, dst: NoValue, imm: cast(u8, IrTrap.Assert), position: 5})
        b.begin(next)
        b.branch(b.op(.Eq, .I64, 1, b.integer(.I64, 100)), last, done)
        b.begin(last)
        b.emit(IrInst{op: .Trap, dst: NoValue, imm: cast(u8, IrTrap.Assert), position: isSame ? 5_u32 : 9})
        b.begin(done)
        b.ret(0)
        mergeTails(ref module)
        Swag.require(verifyModule(ref module).isValid())
        var traps = 0_u32
        for ref inst in module.functions[0].code where inst.op == .Trap
        {
            traps += 1
        }

        Swag.require(traps == (isSame ? 1_u32 : 2))
    }
}

// The place where a part of a loop is shared never lets the code into another loop.
#test
{
    var module: IrModule
    let step = addStep(ref module, 3)
    var b    = IrWriter.start(ref module, "loops", .I64, [.I64, .I64, .I64, .I64])
    let sum  = b.value(.I64)
    b.copy(sum, 0)
    for i in 2_u32
    {
        let count = b.value(.I64)
        b.copy(count, b.integer(.I64, 5))
        let head = b.addBlock()
        let odd  = b.addBlock()
        let even = b.addBlock()
        let next = b.addBlock()
        let done = b.addBlock()
        b.jump(head)
        b.begin(head)
        b.branch(b.op(.Truncate, .I8, b.op(.And, .I64, b.op(.Xor, .I64, sum, count), b.integer(.I64, 1))), odd, even)
        b.begin(odd)
        b.copy(sum, b.op(.Xor, .I64, sum, i + 1))
        b.copy(sum, b.call(.Call, .I64, step, [sum]))
        b.jump(next)
        b.begin(even)
        b.copy(sum, b.op(.Add, .I64, sum, i + 2))
        b.copy(sum, b.call(.Call, .I64, step, [sum]))
        b.jump(next)
        b.begin(next)
        b.copy(count, b.op(.Sub, .I64, count, b.integer(.I64, 1)))
        b.branch(b.op(.Ne, .I64, count, b.integer(.I64, 0)), head, done)
        b.begin(done)
    }

    b.ret(sum)
    checkTails(ref module, 2)
}

// Random programs keep their results, once their copied blocks are merged again.
#test
{
    var merged = 0_u32
    for seed in seedCount(100)
    {
        var fuzzer    = IrFuzzer{size: 120}
        var reference = IrFuzzer{size: 120}
        fuzzer.build(seed)
        reference.build(seed)
        let module = ref fuzzer.builder.module
        let before = ref reference.builder.module
        for ref function in module.functions
        {
            copyTargets(function)
        }

        let copied = deref module
        mergeTails(module, 1)
        let state = verifyModule(module)
        Swag.require(state.isValid(), state.message.toString())
        for ref function, i in module.functions where function.code.count < copied.functions[i].code.count
        {
            merged += 1
        }

        Swag.require(checkModule(module, before), Format.toString("seed %", seed).toString())
    }

    Swag.require(merged >= 100, Format.toString("% functions", merged).toString())
}
