#global private
#global #[Swag.StrictSafety]

using Core

// Tells what separates two reads of a byte that is zero past the end of the text.
private enum JumpShape
{
    Peek
    Constant      // The join compares what a path wrote with a constant
    Looped        // The reads are in a loop that they end
    Rewritten     // The condition of the second read is another one
    Storing       // Memory changes between them
    Dividing      // The join does something too long to copy
}

private const FirstKept = JumpShape.Rewritten

// Writes `at < count ? text[at] : 0` twice, with a test of the first one before the second one.
//
// The parameters are the text, the number of bytes, and the index.
private func addPeeks(module: *IrModule, shape: JumpShape)
{
    var b       = IrWriter.start(module, "peek", .I64, [.I64, .I64, .I64])
    let start   = b.addBlock()
    let second  = b.addBlock()
    let more    = b.addBlock()
    let done    = b.addBlock()
    let slot    = b.op(.SlotAddress, .I64, b.slot(16))
    let at      = b.value(.I64)
    let sum     = b.value(.I64)
    let isValid = b.value(.I8)
    let one     = b.integer(.I64, 1)

    func peek(b: *IrWriter, condition, at: u32)->u32
    {
        let read   = b.addBlock()
        let none   = b.addBlock()
        let join   = b.addBlock()
        let result = b.value(.I8)
        b.branch(condition, read, none)
        b.begin(read)
        b.copy(result, b.op(.Load, .I8, b.op(.Add, .I64, 0, at)))
        b.jump(join)
        b.begin(none)
        b.copy(result, b.integer(.I8, 0))
        b.jump(join)
        b.begin(join)
        return result
    }

    b.store(.I64, slot, one)
    b.copy(at, 2)
    b.copy(sum, b.integer(.I64, 0))
    b.jump(start)
    b.begin(start)
    b.copy(isValid, b.op(.LtU, .I64, at, 1))
    let first = peek(ref b, isValid, at)
    if shape == .Dividing
    {
        b.copy(sum, b.op(.DivU, .I64, b.op(.Add, .I64, at, b.integer(.I64, 1000)), b.op(.ExtendU, .I64, b.op(.Or, .I8, first, b.integer(.I8, 1)))))
    }

    let limit = shape == .Constant ? 0_s64 : 'x'
    b.branch(b.op(.Eq, .I8, first, b.integer(.I8, limit)), done, second)
    b.begin(second)
    if shape == .Rewritten
    {
        b.copy(isValid, b.op(.LtU, .I64, b.op(.Add, .I64, at, one), 1))
    }

    if shape == .Storing
    {
        b.store(.I8, 0, b.integer(.I8, 7))
    }

    let other = peek(ref b, isValid, at)
    b.copy(sum, b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 31)), b.op(.ExtendU, .I64, other)))
    b.branch(b.op(.Eq, .I8, other, b.integer(.I8, 0)), done, more)
    b.begin(more)
    b.copy(at, b.op(.Add, .I64, at, one))
    if shape == .Looped
    {
        b.jump(start)
    }
    else
    {
        b.jump(done)
    }

    b.begin(done)
    let total = b.op(.Mul, .I64, b.op(.Add, .I64, sum, at), b.op(.Load, .I64, slot))
    b.ret(total)
    Swag.require(verifyModule(module).isValid())
}

private func countOf(module: *const IrModule, op: IrOp, type: IrType)->u32
{
    var count = 0_u32
    for ref inst in module.functions[0].code where inst.op == op and inst.type == type
    {
        count += 1
    }

    return count
}

// The second read of a byte costs nothing when the first one tells it.
#test
{
    #[Swag.CallingConvention(.C)]
    alias Peek = func(*u8, u64, u64)->u64

    for shape in JumpShape
    {
        var plain, threaded: IrModule
        addPeeks(ref plain, shape)
        addPeeks(ref threaded, shape)
        optimizeModule(ref threaded)
        let loads = countOf(ref threaded, .Load, .I8)
        Swag.require((loads == 1) == (shape < FirstKept), Format.toString("% loads for %", loads, shape).toString())

        let expected = expect JitProgram.compile(ref plain)
        let found    = expect JitProgram.compile(ref threaded)
        var expectedPeek, foundPeek: Peek
        #[Swag.Trusted("addPeeks emits peek with the Peek signature and C calling convention")]
        {
            expectedPeek = cast(Peek, expected.address(0))
            foundPeek    = cast(Peek, found.address(0))
        }

        for count in 9_u64
        {
            for at in 10_u64
            {
                var a: [10] u8 = [97, 98, 120, 99, 0, 100, 101, 120, 102, 103]
                var b = a
                let x = expectedPeek(ref a, count, at)
                let y = foundPeek(ref b, count, at)
                Swag.require(x == y)
                for i in 10
                {
                    Swag.require(a[i] == b[i])
                }
            }
        }
    }
}

// A constant that several paths write is only known where all of them do.
//
// The entry can reach the second definition without the first one, and the last block reads either.
#test
{
    #[Swag.CallingConvention(.C)]
    alias Choose = func(u64, u64)->u64

    var module: IrModule
    var b      = IrWriter.start(ref module, "choose", .I64, [.I64, .I64])
    let first  = b.addBlock()
    let second = b.addBlock()
    let last   = b.addBlock()
    let zero   = b.integer(.I64, 0)
    let value  = b.value(.I64)
    let seven  = IrInst{op: .Const, type: .I64, dst: value, imm: 7}
    b.branch(b.op(.Ne, .I64, 0, zero), first, second)
    b.begin(first)
    b.emit(seven)
    b.branch(b.op(.Ne, .I64, 1, zero), last, second)
    b.begin(second)
    b.emit(seven)
    b.jump(last)
    b.begin(last)
    b.ret(b.op(.Add, .I64, value, 1))
    optimizeModule(ref module)
    Swag.require(verifyModule(ref module).isValid())

    let program = expect JitProgram.compile(ref module)
    var choose: Choose
    #[Swag.Trusted("IrWriter emits choose with the Choose signature and C calling convention")]
    {
        choose = cast(Choose, program.address(0))
    }

    for x in 2_u64
    {
        for y in 3_u64
        {
            Swag.require(choose(x, y) == 7 + y)
        }
    }
}

// Tells what a function that can fail does before the code that called it tests the error.
private enum FailShape
{
    Direct
    After      // Another part of the error is written after its address
    Number     // A number that can be zero is written, and not an address
    Over       // Something overwrites a part of the address
    Hidden     // Something writes where nobody knows
}

// Writes a loop that stores the address of an error at parameter 0 for some values, and that stops when there is one.
private func addFailure(module: *IrModule, shape: FailShape)
{
    var b     = IrWriter.start(module, "fail", .I64, [.I64, .I64, .I64])
    let loop  = b.addBlock()
    let fails = b.addBlock()
    let works = b.addBlock()
    let join  = b.addBlock()
    let next  = b.addBlock()
    let done  = b.addBlock()
    let zero  = b.integer(.I64, 0)
    let turn  = b.value(.I64)
    let value = b.value(.I64)
    let sum   = b.value(.I64)
    b.copy(turn, zero)
    b.copy(sum, zero)
    b.store(.I64, 0, zero)
    b.jump(loop)
    b.begin(loop)
    b.branch(b.op(.Eq, .I64, turn, 1), fails, works)
    b.begin(fails)
    let slot = b.op(.SlotAddress, .I64, b.slot(8))
    b.store(.I64, 0, shape == .Number ? 2 : slot)
    switch shape
    {
    case .After:  b.store(.I64, b.op(.Add, .I64, 0, b.integer(.I64, 8)), zero)
    case .Over:   b.store(.I32, b.op(.Add, .I64, 0, b.integer(.I64, 4)), b.integer(.I32, 0))
    case .Hidden: b.store(.I64, 2, zero)
    default:      break
    }

    b.copy(value, b.integer(.I64, 100))
    b.jump(join)
    b.begin(works)
    b.copy(value, turn)
    b.jump(join)
    b.begin(join)
    b.branch(b.op(.Ne, .I64, b.op(.Load, .I64, 0), zero), done, next)
    b.begin(next)
    b.copy(sum, b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 7)), value))
    b.nextTurnBelow(turn, 5, loop, done)
    b.ret(b.op(.Add, .I64, sum, b.op(.Mul, .I64, turn, b.integer(.I64, 1000))))
    requireValid(module)
}

// Tells whether the block that stores the address of the error goes to one that tests it.
private func testsFailure(module: *const IrModule)->bool
{
    let function = ref module.functions[0]
    for block in function.blocks
    {
        var stores = false
        for i in block.first until block.first + block.count
        {
            stores = stores or function.code[i].op == .SlotAddress
        }

        let last = function.code[block.first + block.count - 1]
        if not stores or last.op != .Jump
        {
            continue
        }

        let target = function.blocks[last.a]
        for i in target.first until target.first + target.count where function.code[i].op == .Load
        {
            return true
        }
    }

    return false
}

// A path that has just written an error does not test whether there is one.
#test
{
    #[Swag.CallingConvention(.C)]
    alias Run = func(*u64, u64, u64)->u64

    for shape in FailShape
    {
        var plain, threaded: IrModule
        addFailure(ref plain, shape)
        addFailure(ref threaded, shape)
        optimizeModule(ref threaded)
        if shape <= .After
        {
            Swag.require(not testsFailure(ref threaded), Format.toString("%", shape).toString())
        }

        let expected = expect JitProgram.compile(ref plain)
        let found    = expect JitProgram.compile(ref threaded)
        var expectedRun, foundRun: Run
        #[Swag.Trusted("addFailure emits the Run signature with the C calling convention")]
        {
            expectedRun = cast(Run, expected.address(0))
            foundRun    = cast(Run, found.address(0))
        }
        for at in 7_u64
        {
            for number in 2_u64
            {
                // The number is an address in the last shape.
                var a, b: [3] u64
                let other = shape == .Hidden
                let x     = expectedRun(ref a[0], at, other ? cast(u64, ref a[number]) : number)
                let y     = foundRun(ref b[0], at, other ? cast(u64, ref b[number]) : number)
                Swag.require(x == y and (a[0] == 0) == (b[0] == 0))
            }
        }
    }
}

// Tells what comes between a search and the test of how it ended.
private enum SearchShape
{
    Plain
    Inverted     // The test is the opposite of the one of the search
    Copied       // What is read first has a name of its own, and the variable takes it
    Changed      // It takes it again after the test, with something else
    Other        // It compares with another number
    Written      // One of the ways out writes what was read
    Late         // The join does
}

// Writes a search that its caller tests again. The loop tests at its end, so what it read comes from two places.
private func addSearch(module: *IrModule, shape: SearchShape)
{
    var b     = IrWriter.start(module, "search", .I64, [.I64, .I64])
    let key   = b.op(.Or, .I64, b.op(.And, .I64, 0, b.integer(.I64, 7)), b.integer(.I64, 1))
    let place = b.op(.SlotAddress, .I64, b.slot(64))
    for i in 8
    {
        let item = b.op(.And, .I64, b.op(.ShrU, .I64, 1, b.integer(.I64, i * 3)), b.integer(.I64, i == 7 ? 0 : 7))
        b.store(.I64, place, item, cast(u64, i) * 8)
    }

    let index = b.value(.I64)
    let item  = b.value(.I64)
    let zero  = b.integer(.I64, 0)
    let limit = shape == .Other ? b.integer(.I64, 3) : zero

    func read(b: *IrWriter, place, index, item: u32)
    {
        b.copy(item, b.op(.Load, .I64, b.op(.Add, .I64, place, b.op(.Shl, .I64, index, b.integer(.I64, 3)))))
    }

    let blocks = [b.addBlock(), b.addBlock(), b.addBlock()]
    let join   = b.addBlock()
    let none   = b.addBlock()
    let found  = b.addBlock()
    let leave  = shape == .Written ? b.addBlock() : join
    b.copy(index, b.op(.And, .I64, 0, b.integer(.I64, 3)))
    if shape == .Copied or shape == .Changed
    {
        let first = b.op(.Load, .I64, b.op(.Add, .I64, place, b.op(.Shl, .I64, index, b.integer(.I64, 3))))
        let test  = b.op(.Eq, .I64, first, zero)
        b.copy(item, shape == .Copied ? first : b.op(.Xor, .I64, first, b.integer(.I64, 1)))
        b.branch(test, join, blocks[0])
    }
    else
    {
        read(ref b, place, index, item)
        b.branch(b.op(.Eq, .I64, item, zero), join, blocks[0])
    }

    b.begin(blocks[0])
    b.branch(b.op(.Eq, .I64, item, key), leave, blocks[1])
    b.begin(blocks[1])
    b.copy(index, b.op(.Add, .I64, index, b.integer(.I64, 1)))
    read(ref b, place, index, item)
    b.branch(b.op(.Ne, .I64, item, zero), blocks[2], join)
    b.begin(blocks[2])
    b.branch(b.op(.Ne, .I64, item, key), blocks[1], join)
    if shape == .Written
    {
        b.begin(leave)
        b.copy(item, b.op(.And, .I64, item, b.integer(.I64, 2)))
        b.jump(join)
    }

    b.begin(join)
    if shape == .Late
    {
        b.copy(item, b.op(.And, .I64, item, b.integer(.I64, 4)))
    }

    let test = b.op(shape == .Inverted ? .Ne : .Eq, .I64, item, limit)
    if shape == .Inverted
    {
        b.branch(test, found, none)
    }
    else
    {
        b.branch(test, none, found)
    }

    b.begin(none)
    b.ret(b.op(.Add, .I64, index, b.integer(.I64, 100)))
    b.begin(found)
    b.ret(b.op(.Add, .I64, b.op(.Mul, .I64, index, b.integer(.I64, 1000)), item))
    requireValid(module)
}

// The end of a search is not tested again when what it read is still there.
#test
{
    for shape in SearchShape
    {
        var module: IrModule
        addSearch(ref module, shape)
        let source = module

        var graph: FlowGraph
        graph.build(ref module.functions[0])
        var threader: JumpThreader
        let isThreaded = threader.run(ref module.functions[0], ref graph)
        requireValid(ref module)
        Swag.require(isThreaded == (shape < .Other or shape == .Written), Format.toString("%", shape).toString())
        if isThreaded
        {
            // The first test of the search goes to its end without the other one.
            const Join = 4
            let last  = module.functions[0].terminatorOf(0)
            let tests = last.a == Join or last.b == Join
            Swag.require(tests == (shape == .Changed), Format.toString("%", shape).toString())
        }

        optimizeModule(ref module)

        let expected = expect JitProgram.compile(ref source)
        let found    = expect JitProgram.compile(ref module)

        #[Swag.CallingConvention(.C)]
        alias Search = func(u64, u64)->u64

        var expectedSearch, foundSearch: Search
        #[Swag.Trusted("addSearch emits the Search signature with the C calling convention")]
        {
            expectedSearch = cast(Search, expected.address(0))
            foundSearch    = cast(Search, found.address(0))
        }

        var dice = IrDice{7}
        for at in 400_u64
        {
            let items = cast(u64, dice.below(1 << 21))
            Swag.require(expectedSearch(at, items) == foundSearch(at, items), Format.toString("% %", shape, at).toString())
        }
    }
}

// Writes tests of the same two values, one after the other, each with a second test that only it leads to.
//
// The function returns which one passes, and the total of what the paths computed.
private func addWords(module: *IrModule, dice: *IrDice, count: u32, isWritten: bool)
{
    var b    = IrWriter.start(module, "words", .I64, [.I64, .I64, .I64])
    let size = b.op(.And, .I64, 0, b.integer(.I64, 7))
    let sum  = b.value(.I64)
    var held = b.value(.I64)
    b.copy(sum, b.integer(.I64, 0))
    b.copy(held, size)
    for i in count
    {
        let side  = b.addBlock()
        let found = b.addBlock()
        let next  = b.addBlock()
        let isNot = dice.chance(40)
        let test  = b.op(isNot ? .Ne : .Eq, .I64, isWritten ? held : size, b.integer(.I64, 2 + dice.below(3)))
        b.branch(test, isNot ? next : side, isNot ? side : next)
        b.begin(side)
        b.copy(sum, b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 3)), 2))
        if isWritten
        {
            b.copy(held, b.op(.And, .I64, b.op(.Add, .I64, held, 2), b.integer(.I64, 7)))
        }

        b.branch(b.op(.Eq, .I64, 1, b.integer(.I64, i)), found, next)
        b.begin(found)
        b.ret(b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 100)), b.integer(.I64, i)))
        b.begin(next)
    }

    b.ret(b.op(.Add, .I64, sum, b.integer(.I64, 7)))
}

// Returns the largest number of comparisons of the size on a way from `block` to the end of a function without loops.
private func longestTests(function: *IrFunction, block: u32)->u32
{
    var count = 0_u32
    let it    = function.blocks[block]
    for at in it.first until it.first + it.count
    {
        let inst = ref function.code[at]
        if (inst.op == .Eq or inst.op == .Ne) and inst.type == .I64 and inst.a != 1 and inst.b != 1
        {
            count += 1
        }
    }

    let last = function.terminatorOf(block)
    if last.op == .Return
    {
        return count
    }

    let one = longestTests(function, last.a)
    return count + (last.op == .Branch ? Swag.max(one, longestTests(function, last.b)) : one)
}

// A value that a path found equal to a constant is not compared with others on it, and a value that was found different is not
// compared again: a path then has about one test for each constant.
#test
{
    #[Swag.CallingConvention(.C)]
    alias Words = func(u64, u64, u64)->u64

    for isWritten in [false, true]
    {
        for seed in seedCount(60)
        {
            var module: IrModule
            var dice = IrDice{seed}
            addWords(ref module, ref dice, 10, isWritten)
            requireValid(ref module)
            let source = module
            optimizeModule(ref module)
            requireValid(ref module)
            let expected = expect JitProgram.compile(ref source)
            let found    = expect JitProgram.compile(ref module)
            var expectedWords, foundWords: Words
            #[Swag.Trusted("addWords emits the Words signature with the C calling convention")]
            {
                expectedWords = cast(Words, expected.address(0))
                foundWords    = cast(Words, found.address(0))
            }

            for size in 8_u64
            {
                for word in 11_u64
                {
                    let x = expectedWords(size, word, seed)
                    let y = foundWords(size, word, seed)
                    Swag.require(x == y, Format.toString("seed % size % word %: % and not %", seed, size, word, y, x).toString())
                }
            }

            // Three constants are compared: once each, or nearly. A few programs of a longer run keep two more.
            if not isWritten
            {
                let tests = longestTests(ref module.functions[0], 0)
                Swag.require(tests <= (seed < 60 ? 4_u32 : 6), Format.toString("seed %: % tests", seed, tests).toString())
            }
        }
    }
}

// Writes blocks that each go to one of two later ones, or back to an earlier one, by a test of variables that they also write.
//
// The function returns what the paths computed. The parameters are three small numbers.
private func addPaths(module: *IrModule, dice: *IrDice, count: u32)
{
    var b = IrWriter.start(module, "paths", .I64, [.I64, .I64, .I64])
    var values: Array!{u32}     // The parameters, then the variables
    values.add([0_u32, 1, 2])
    for i in 3_u32
    {
        let variable = b.value(.I64)
        b.copy(variable, i)
        values.add(variable)
    }

    let place = b.op(.SlotAddress, .I64, b.slot(8))
    b.store(.I64, place, 0)
    let sum  = b.value(.I64)
    let left = b.value(.I64)
    let held = b.value(.I8)
    b.copy(sum, b.integer(.I64, 1))
    b.copy(left, b.integer(.I64, 6))
    b.copy(held, b.op(.Eq, .I64, 0, 1))
    var blocks: Array!{u32}
    for _ in count + 1
    {
        blocks.add(b.addBlock())
    }

    // The same tests come again.
    var pool: [3] struct {value: u32, bits: u32}
    for ref it in pool
    {
        deref it = {values[dice.below(values.count)], dice.below(3)}
    }

    let end = blocks[count]
    b.jump(blocks[0])
    for i in count
    {
        b.begin(blocks[i])
        if dice.chance(40)
        {
            b.copy(sum, b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 7)), b.integer(.I64, i)))
        }

        if dice.chance(30)
        {
            let target = values[3 + dice.below(3)]
            switch dice.below(4)
            {
            case 0:  b.copy(target, b.integer(.I64, dice.below(3)))
            case 1:  b.copy(target, values[dice.below(3)])
            case 2:  b.copy(target, b.op(.Load, .I64, place))
            default: b.store(.I64, place, dice.chance(50) ? b.integer(.I64, dice.below(3)) : target)
            }
        }

        let known = pool[dice.below(3)]
        let isOld = dice.chance(60)
        let first = isOld ? known.value : values[dice.below(values.count)]
        let other = isOld ? b.integer(.I64, known.bits) : dice.chance(70) ? b.integer(.I64, dice.below(3)) : values[dice.below(values.count)]
        var test  = b.op(dice.chance(50) ? .Eq : .Ne, .I64, first, other)
        if dice.chance(20)
        {
            b.copy(held, test)
        }

        test = dice.chance(20) ? held : test

        // Many blocks have only one way in. What goes back counts the turns.
        let next   = blocks[i + 1]
        let isBack = dice.chance(20)
        let away   = isBack ? b.addBlock() : blocks[i + 1 + dice.below(Swag.min(6, count - i))]
        let isNext = dice.chance(50)
        b.branch(test, isNext ? next : away, isNext ? away : next)
        if isBack
        {
            b.begin(away)
            b.copy(left, b.op(.Sub, .I64, left, b.integer(.I64, 1)))
            b.branch(b.op(.Eq, .I64, left, b.integer(.I64, 0)), end, blocks[dice.below(i + 1)])
        }
    }

    b.begin(end)
    for i in 3_u32
    {
        b.copy(sum, b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 5)), values[3 + i]))
    }

    b.ret(sum)
}

// Skips the tests of `function` alone, without the passes that make its loops regular.
private func skipTests(function: *IrFunction)
{
    var graph:    FlowGraph
    var threader: JumpThreader
    var cfg:      CfgSimplifier
    threader.start()
    for _ in 4
    {
        graph.build(function)
        if not threader.run(function, ref graph)
        {
            break
        }

        graph.forgetValues()
        discard cfg.run(function)
    }
}

// The tests that the paths skip are the ones whose result they know, whatever order the blocks were changed in.
#test
{
    #[Swag.CallingConvention(.C)]
    alias Paths = func(u64, u64, u64)->u64

    for seed in seedCount(800)
    {
        var module: IrModule
        var dice = IrDice{seed}
        addPaths(ref module, ref dice, 4 + dice.below(14))
        let isAlone = seed % 4 != 0
        requireValid(ref module)
        let source = module
        if isAlone
        {
            skipTests(ref module.functions[0])
        }
        else
        {
            optimizeModule(ref module)
        }

        requireValid(ref module)
        let expected = expect JitProgram.compile(ref source)
        let found    = expect JitProgram.compile(ref module)
        var expectedPaths, foundPaths: Paths
        #[Swag.Trusted("addPaths emits the Paths signature with the C calling convention")]
        {
            expectedPaths = cast(Paths, expected.address(0))
            foundPaths    = cast(Paths, found.address(0))
        }

        for i in 27_u64
        {
            let a = i % 3
            let b = i / 3 % 3
            let c = i / 9
            let x = expectedPaths(a, b, c)
            let y = foundPaths(a, b, c)
            Swag.require(x == y, Format.toString("seed %, % % %: % and not %", seed, a, b, c, y, x).toString())
        }
    }
}

// Writes tests that follow each other, where the fourth one repeats the first, and the last one repeats the third.
//
// The third one reads a variable that the second one chose. The parameters are the numbers that the first two and the fifth
// ones compare, then what the variable holds.
private func addRepeats(module: *IrModule)
{
    var b    = IrWriter.start(module, "repeats", .I64, [.I64, .I64, .I64, .I64])
    let zero = b.integer(.I64, 0)
    let one  = b.integer(.I64, 1)
    let held = b.value(.I64)
    var steps: [7] u32
    for ref it in steps
    {
        deref it = b.addBlock()
    }

    let other = b.addBlock()
    let end   = b.addBlock()
    b.branch(b.op(.Eq, .I64, 0, one), steps[0], end)
    b.begin(steps[0])
    b.copy(held, 3)
    b.branch(b.op(.Eq, .I64, 1, one), other, steps[1])
    b.begin(other)
    b.copy(held, b.op(.Mul, .I64, 3, b.integer(.I64, 5)))
    b.jump(steps[1])
    b.begin(steps[1])
    b.branch(b.op(.Eq, .I64, held, zero), steps[2], end)
    b.begin(steps[2])
    b.branch(b.op(.Eq, .I64, 0, one), steps[3], end)
    b.begin(steps[3])
    b.branch(b.op(.Eq, .I64, 2, one), steps[4], end)
    b.begin(steps[4])
    b.branch(b.op(.Eq, .I64, held, zero), steps[5], steps[6])
    b.begin(steps[5])
    b.ret(b.integer(.I64, 10))
    b.begin(steps[6])
    b.ret(b.integer(.I64, 20))
    b.begin(end)
    b.ret(b.integer(.I64, 30))
}

// A test that is no longer on the way that a path took does not tell which one it was.
#test
{
    #[Swag.CallingConvention(.C)]
    alias Repeats = func(u64, u64, u64, u64)->u64

    for isAlone in [false, true]
    {
        var module: IrModule
        addRepeats(ref module)
        requireValid(ref module)
        if isAlone
        {
            skipTests(ref module.functions[0])
        }
        else
        {
            optimizeModule(ref module)
        }

        let program = expect JitProgram.compile(ref module)
        var repeats: Repeats
        #[Swag.Trusted("addRepeats emits the Repeats signature with the C calling convention")]
        {
            repeats = cast(Repeats, program.address(0))
        }

        for i in 16_u64
        {
            let isEnd = i & 5 != 5 or i & 8 != 0
            let found = repeats(i & 1, i >> 1 & 1, i >> 2 & 1, i >> 3)
            Swag.require(found == (isEnd ? 30_u64 : 10), Format.toString("% gives %", i, found).toString())
        }
    }
}
