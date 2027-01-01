#global private
#global #[Swag.StrictSafety]

using Core

// How the choices follow each other in the loop.
enum ChoiceShape
{
    Apart        // Each choice has its own test, and its own two sides
    Ready        // The same, between numbers that come from before the tests, and the variables change after all of them
    Together     // One test, whose side changes everything
}

// Writes `loop(from, count)`, which reads numbers and changes `Choices` variables on the same condition.
//
// The first step of an arithmetic decoder looks like this, and goes either way at random.
func writeChoices(module: *IrModule, shape: ChoiceShape, choices: u32)
{
    var b     = IrWriter.start(module, "loop", .I64, [.I64, .I64])
    let zero  = b.integer(.I64, 0)
    let index = b.value(.I64)
    b.copy(index, zero)
    var variables: Array!{u32}
    for i in choices
    {
        variables.add(b.value(.I64))
        b.copy(variables.back(), b.integer(.I64, cast(s64, i) + 3))
    }

    let loop = b.addBlock()
    let done = b.addBlock()
    b.jump(loop)
    b.begin(loop)
    let number = b.op(.Load, .I64, b.op(.Add, .I64, 0, b.op(.Shl, .I64, index, b.integer(.I64, 3))))
    let test   = b.op(.LtS, .I64, b.op(.Xor, .I64, number, variables[0]), zero)
    if shape != .Together
    {
        var sums: Array!{u32}
        for variable in variables where shape == .Ready
        {
            sums.add(b.op(.Add, .I64, variable, number))
        }

        for variable, i in variables
        {
            let yes  = b.addBlock()
            let no   = b.addBlock()
            let next = b.addBlock()
            let new  = b.value(.I64)
            b.branch(test, yes, no)
            b.begin(yes)
            b.copy(new, shape == .Ready ? sums[i] : b.op(.Add, .I64, variable, number))
            b.jump(next)
            b.begin(no)
            b.copy(new, variable)
            b.jump(next)
            b.begin(next)
            if shape == .Ready
            {
                sums[i] = new
            }
            else
            {
                b.copy(variable, new)
            }
        }

        for sum, i in sums
        {
            b.copy(variables[i], sum)
        }
    }
    else
    {
        let yes  = b.addBlock()
        let next = b.addBlock()
        b.branch(test, yes, next)
        b.begin(yes)
        for variable in variables
        {
            b.copy(variable, b.op(.Add, .I64, variable, number))
        }

        b.jump(next)
        b.begin(next)
    }

    b.nextTurn(index, 1, loop, done)
    var total = zero
    for variable in variables
    {
        total = b.op(.Add, .I64, b.op(.Mul, .I64, total, b.integer(.I64, 31)), variable)
    }

    b.ret(total)
}

// Up to three choices on one condition need no branch, wherever the test is. The only one left is that of the loop.
#test
{
    #[Swag.CallingConvention(.C)]
    alias Loop = func(*const u64, u64)->u64

    for shape in ChoiceShape
    {
        for choices in 1_u32 until 4
        {
            var plain, module: IrModule
            writeChoices(ref plain, shape, choices)
            writeChoices(ref module, shape, choices)
            Swag.require(verifyModule(ref plain).isValid())
            optimizeSafely(ref module)

            var branches, selections: u32
            for ref inst in module.functions[0].code
            {
                branches   += inst.op == .Branch ? 1 : 0
                selections += inst.op == .Select ? 1 : 0
            }

            let text = Format.toString("% % branches % selections %", shape, choices, branches, selections)
            Swag.require(branches == 1 and selections == choices, text.toString())

            var numbers: [50] u64
            for ref number, i in numbers
            {
                deref number = cast(u64, i + 1) * #wrap 0x9E37_79B9_7F4A_7C15
            }

            let expected = expect JitProgram.compile(ref plain)
            let found    = expect JitProgram.compile(ref module)
            for count in 1_u64 until 50
            {
                var expectedLoop, foundLoop: Loop
                #[Swag.Trusted("IrWriter emits loop with the Loop signature and C calling convention")]
                {
                    expectedLoop = cast(Loop, expected.address(0))
                    foundLoop    = cast(Loop, found.address(0))
                }

                let x = expectedLoop(ref numbers, count)
                Swag.require(foundLoop(ref numbers, count) == x)
            }
        }
    }
}

// What tells where the next turn of a loop reads keeps its branch, as in `while text[i] != 34 { if text[i] == 92 { i += 1 }; i += 1 }`.
// A selection would make each load wait for the one before.
#test
{
    var module: IrModule
    var b      = IrWriter.start(ref module, "scan", .I64, [.I64, .I64])
    let i      = b.value(.I64)
    let count  = b.value(.I64)
    let zero   = b.integer(.I64, 0)
    let one    = b.integer(.I64, 1)
    let outer  = b.addBlock()
    let first  = b.addBlock()
    let head   = b.addBlock()
    let body   = b.addBlock()
    let escape = b.addBlock()
    let next   = b.addBlock()
    let after  = b.addBlock()
    let done   = b.addBlock()
    b.copy(i, zero)
    b.copy(count, zero)
    b.jump(outer)
    b.begin(outer)
    b.branch(b.op(.LtU, .I64, i, 1), first, done)
    b.begin(first)
    b.copy(i, b.op(.Add, .I64, i, one))
    b.jump(head)
    b.begin(head)
    b.branch(b.op(.Ne, .I8, b.op(.Load, .I8, b.op(.Add, .I64, 0, i)), b.integer(.I8, 34)), body, after)
    b.begin(body)
    b.branch(b.op(.Eq, .I8, b.op(.Load, .I8, b.op(.Add, .I64, 0, i)), b.integer(.I8, 92)), escape, next)
    b.begin(escape)
    b.copy(i, b.op(.Add, .I64, i, one))
    b.jump(next)
    b.begin(next)
    b.copy(i, b.op(.Add, .I64, i, one))
    b.copy(count, b.op(.Add, .I64, count, one))
    b.jump(head)
    b.begin(after)
    b.copy(i, b.op(.Add, .I64, i, one))
    b.jump(outer)
    b.begin(done)
    b.ret(count)
    requireValid(ref module)
    optimizeSafely(ref module)
    for ref inst in module.functions[0].code
    {
        Swag.require(inst.op != .Select, printModule(ref module).toString())
    }
}

// A choice of two positive limits always admits the first turn. A negative limit distinguishes signed and unsigned tests.
#test
{
    #[Swag.CallingConvention(.C)]
    alias Test = func(u64)->u8

    for other in [1000_s64, -1_s64]
    {
        for op in [IrOp.LtS, IrOp.LtU]
        {
            for reverse in [false, true]
            {
                var module: IrModule
                var b      = IrWriter.start(ref module, "limit", .I8, [.I64])
                let zero   = b.integer(.I64, 0)
                let test   = b.op(.Eq, .I64, 0, zero)
                let limit  = b.op(.Select, .I64, b.integer(.I64, 1), b.integer(.I64, other), test)
                b.ret(b.op(op, .I64, reverse ? limit : zero, reverse ? zero : limit))
                optimizeSafely(ref module)
                let differs = other < 0 and op == .LtS
                for ref inst in module.functions[0].code where not differs or not reverse
                {
                    Swag.require(inst.op != .Select and inst.op != op, printModule(ref module).toString())
                }

                let code = expect JitProgram.compile(ref module)
                var run: Test
                #[Swag.Trusted("IrWriter emits limit with the Test signature and C calling convention")]
                {
                    run = cast(Test, code.address(0))
                }

                Swag.require(run(0) == (reverse ? 0 : 1))
                Swag.require(run(1) == (reverse == differs ? 1 : 0))
            }
        }
    }
}
