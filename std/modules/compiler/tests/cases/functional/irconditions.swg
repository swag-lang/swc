#global private

using Core

// Writes a function of one integer made of tests against constants, joined by jumps and by selections.
struct TestWriter
{
    b:      IrBuilder
    dice:   IrDice
    type:   IrType
    base:   u64     // The constants are near it
    spread: u32
}

impl TestWriter
{
    mtd test(value: IrValue)->IrValue
    {
        const Ops: [8] IrOp = [.Eq, .Eq, .Eq, .Ne, .LtU, .LeU, .LtS, .LeS]
        if .dice.chance(15)
        {
            return .b.compare(.dice.pick([IrOp.LtU, IrOp.LeS]), .I64, 2, 3)
        }

        let bits  = (.base + #wrap .dice.below(.spread)) & maskOf(.type)
        let limit = .b.constant(.type, bits)
        let op    = Ops[.dice.below(8)]
        return .dice.chance(30) ? .b.compare(op, .type, limit, value) : .b.compare(op, .type, value, limit)
    }

    // Joins tests as values.
    mtd combine(value: IrValue, depth: u32)->IrValue
    {
        if depth == 0
        {
            return .test(value)
        }

        let a = .combine(value, depth - 1)
        let c = .combine(value, .dice.below(depth))
        switch .dice.below(6)
        {
        case 0:  return .b.binary(.And, .I8, a, c)
        case 1:  return .b.binary(.Or, .I8, a, c)
        case 2:  return .b.compare(.Eq, .I8, a, .b.constant(.I8, 0))
        case 3:  return .b.emit(.Select, .I8, .I8, a, .b.constant(.I8, 0), c)
        case 4:  return .b.emit(.Select, .I8, .I8, .b.constant(.I8, 1), a, c)
        default: return .b.emit(.Select, .I8, .I8, a, c, .test(value))
        }
    }

    mtd write(seed: u64)
    {
        const Types:   [4] IrType = [.I8, .I16, .I32, .I64]
        const Spreads: [4] u32    = [4, 20, 70, 300]
        const Bases:   [5] u64    = [0, 0, 1, 97, 0xFFFF_FFFF_FFFF_FFF8]
        .dice   = IrDice{seed}
        .type   = Types[.dice.below(4)]
        .spread = Spreads[.dice.below(4)]
        .base   = Bases[.dice.below(5)]
        if .dice.chance(20)
        {
            .base = maskOf(.type) / 2 - 3
        }

        // The value is often near the constants.
        discard .b.begin("tests", .I64, [.I64, .I64, .I64, .I64])
        let place = .b.emit(.SlotAddress, .I64, .I64, .b.slot(8))
        .b.store(.I64, place, 2)
        let sum   = .b.binary(.Add, .I64, .b.binary(.And, .I64, 0, .b.constant(.I64, 63)), .b.constant(.I64, .base + #wrap .dice.below(.spread)))
        let wide  = .b.emit(.Select, .I64, .I64, sum, 0, .b.compare(.LtU, .I64, 1, .b.constant(.I64, 100)))
        let value = .type == .I64 ? wide : .b.emit(.Truncate, .type, .type, wide)
        let total = .b.value(.I64)
        .b.copy(total, .b.constant(.I64, 0))

        // Jumps from one test to the next, to one of two or three ends.
        let ends:  [3] u32 = [.b.newBlock(), .b.newBlock(), .b.newBlock()]
        let done           = .b.newBlock()
        let count          = 1 + .dice.below(6)
        let isWide         = .dice.chance(25)
        var later: Array!{u32}
        for _ in count
        {
            later.add(.b.newBlock())
        }

        .b.jump(later[0])
        for i in count
        {
            .b.enter(later[i])
            if .dice.chance(10)
            {
                .b.copy(total, .b.binary(.Add, .I64, total, .b.constant(.I64, 100)))
            }

            let condition = .combine(value, .dice.chance(70) ? 0 : .dice.below(3))
            var targets: [2] u32
            for k in 2
            {
                let isLast = i + 1 == count or .dice.chance(40)
                targets[k] = isLast ? ends[.dice.below(isWide ? 3 : 2)] : later[i + 1 + .dice.below(count - i - 1)]
            }

            .b.branch(condition, targets[0], targets[1])
        }

        // The load keeps one of the ends from being a selection.
        for i in 3_u64
        {
            .b.enter(ends[i])
            .b.copy(total, .b.binary(.Add, .I64, total, i == 1 ? .b.load(.I64, place) : .b.constant(.I64, i + 1)))
            .b.jump(done)
        }

        .b.enter(done)
        let truth = .b.emit(.ExtendU, .I64, .I64, .combine(value, 1 + .dice.below(3)))
        .b.ret(.I64, .b.binary(.Add, .I64, .b.binary(.Shl, .I64, total, .b.constant(.I64, 1)), truth))
    }
}

// Runs random tests of one integer, before and after they are merged.
#test
{
    for seed in 0_u64 until 3000
    {
        var writer: TestWriter
        writer.write(seed)
        let source = ref writer.b.module
        let check  = verifyModule(source)
        if not check.isValid()
        {
            Console.println(check.message)
            Swag.require(false)
        }

        var module = deref source
        optimizeModule(ref module, .Full)
        Swag.require(verifyModule(ref module).isValid())
        if not checkModule(ref module, source)
        {
            Console.println("seed ", seed)
            Swag.require(false)
        }
    }
}

// Returns how many blocks are left of `if c - b < range { x = c * factor + d }`, where `x` is `c` or another variable.
func countUpdateBlocks(factor: u64, isSame: bool, range = 10_u64, isSwapped = false)->u64
{
    var b: IrBuilder
    discard b.begin("update", .I64, [.I64, .I64, .I64, .I64])
    let source = b.value(.I64)
    let other  = b.value(.I64)
    b.copy(source, 2)
    b.copy(other, 3)
    let yes  = b.newBlock()
    let join = b.newBlock()
    let loop = b.newBlock()
    let done = b.newBlock()
    b.jump(loop)
    b.enter(loop)
    let limit = b.constant(.I64, range)
    let index = b.binary(.Sub, .I64, source, 1)
    if isSwapped
    {
        b.branch(b.compare(.LtU, .I64, limit, index), join, yes)
    }
    else
    {
        b.branch(b.compare(.LtU, .I64, index, limit), yes, join)
    }

    b.enter(yes)
    let product = b.binary(.Mul, .I64, source, b.constant(.I64, factor))
    b.copy(isSame ? source : other, b.binary(.Add, .I64, product, 3))
    b.jump(join)
    b.enter(join)
    b.copy(source, b.binary(.Xor, .I64, source, 0))
    b.branch(b.compare(.LtU, .I64, source, b.constant(.I64, 5)), loop, done)
    b.enter(done)
    b.ret(.I64, b.binary(.Add, .I64, source, other))
    optimizeModule(ref b.module, .Full)
    return b.module.functions[0].blocks.count
}

// A product that a variable needs for its next value stays behind a branch that is seldom taken, unless it is a short one.
#test
{
    let short = countUpdateBlocks(factor: 3, isSame: true)
    Swag.require(countUpdateBlocks(factor: 10, isSame: true) > short)
    Swag.require(countUpdateBlocks(factor: 10, isSame: false) == short)
    Swag.require(countUpdateBlocks(factor: 9, isSame: true) == short)
    Swag.require(countUpdateBlocks(factor: 10, isSame: true, isSwapped: true) > short)

    // Many values pass this test: a branch would often be wrong.
    Swag.require(countUpdateBlocks(factor: 10, isSame: true, range: 100) == short)
    Swag.require(countUpdateBlocks(factor: 10, isSame: true, range: 100, isSwapped: true) == short)
}

// Returns how many blocks are left of `a < b and c < d ? 1 : 0`, where the second test can do more.
func countGuardBlocks(hasEffect, isOr: bool)->u64
{
    var b: IrBuilder
    discard b.begin("guards", .I64, [.I64, .I64, .I64, .I64])
    let inner = b.newBlock()
    let yes   = b.newBlock()
    let no    = b.newBlock()
    let first = b.compare(.LtS, .I64, 0, 1)
    b.branch(first, isOr ? no : inner, isOr ? inner : no)
    b.enter(inner)
    if hasEffect
    {
        b.store(.I64, 0, 1)
    }

    b.branch(b.compare(.LtS, .I64, 2, 3), isOr ? no : yes, isOr ? yes : no)
    b.enter(yes)
    b.ret(.I64, b.constant(.I64, 1))
    b.enter(no)
    b.ret(.I64, b.constant(.I64, 0))
    if not hasEffect
    {
        let source = b.module
        optimizeModule(ref b.module, .Full)
        Swag.require(checkModule(ref b.module, ref source))
    }
    else
    {
        optimizeModule(ref b.module, .Full)
    }

    return b.module.functions[0].blocks.count
}

#test
{
    Swag.require(countGuardBlocks(hasEffect: false, isOr: false) == 1)
    Swag.require(countGuardBlocks(hasEffect: false, isOr: true) == 1)
    Swag.require(countGuardBlocks(hasEffect: true, isOr: false) > 1)
}

// Tells what `x = 5; if a ? b and c ? d { x += 3 }` is made of.
struct OnlySide
{
    op:       IrOp
    isOr:     bool
    isTurned: bool     // The first test leads to the other way when it holds
    isReal:   bool     // The variable is a float
}

// Returns how many blocks are left of this function.
func countOnlySideBlocks(test: OnlySide)->u64
{
    #[Swag.CallingConvention(.C)]
    alias Side = func(u64, u64, u64, u64)->u64

    var module: IrModule
    let type   = test.isReal ? IrType.F64 : .I64
    var b      = IrWriter.start(ref module, "side", .I64, [.I64, .I64, .I64, .I64])
    let result = b.value(type)
    let inner  = b.addBlock()
    let side   = b.addBlock()
    let end    = b.addBlock()
    let near   = test.isOr ? side : inner
    let far    = test.isOr ? inner : end
    b.copy(result, test.isReal ? b.float(5) : b.integer(type, 5))
    b.branch(b.op(test.op, .I64, 0, 1), test.isTurned ? far : near, test.isTurned ? near : far)
    b.begin(inner)
    b.branch(b.op(test.op, .I64, 2, 3), side, end)
    b.begin(side)
    b.copy(result, test.isReal ? b.float(8) : b.op(.Add, type, result, b.integer(type, 3)))
    b.jump(end)
    b.begin(end)
    b.ret(test.isReal ? b.op(.FloatToIntS, .I64, result) : result)
    Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
    let source = module
    optimizeModule(ref module)
    let expected = expect JitProgram.compile(ref source)
    let found    = expect JitProgram.compile(ref module)
    for i in 81_u64
    {
        let x = cast(Side, expected.address(0))(i % 3, i / 3 % 3, i / 9 % 3, i / 27)
        let y = cast(Side, found.address(0))(i % 3, i / 3 % 3, i / 9 % 3, i / 27)
        Swag.require(x == y)
    }

    return module.functions[0].blocks.count
}

// Two tests before one short side are a single choice, but not when the choice of a float needs the flags of one of them.
#test
{
    for op in [IrOp.Ne, .LtS, .LeU]
    {
        for bits in 4_u32
        {
            Swag.require(countOnlySideBlocks(OnlySide{op, bits & 1 != 0, bits & 2 != 0, false}) == 1, Format.toString("% %", op, bits).toString())
            Swag.require(countOnlySideBlocks(OnlySide{op, bits & 1 != 0, bits & 2 != 0, true}) > 2, Format.toString("float % %", op, bits).toString())
        }
    }
}

// Returns how many comparisons and branches are left in the test of `values`, joined by `or`.
func countTests(type: IrType, values: [..] const u64, hasEffect = false)->u32
{
    var b: IrBuilder
    discard b.begin("chain", .I64, [.I64, .I64])
    let value = type == .I64 ? 0_u32 : b.emit(.Truncate, type, type, 0)
    let yes   = b.newBlock()
    let no    = b.newBlock()
    for bits in values
    {
        let next = b.newBlock()
        b.branch(b.compare(.Eq, type, value, b.constant(type, bits)), yes, next)
        b.enter(next)
        if hasEffect
        {
            b.store(.I64, 1, 0)
        }
    }

    b.jump(no)
    b.enter(yes)
    b.store(.I64, 1, b.constant(.I64, 1))
    b.ret(.I64, 0)
    b.enter(no)
    b.ret(.I64, 1)
    optimizeModule(ref b.module, .Full)

    var count = 0_u32
    for ref inst in b.module.functions[0].code
    {
        let isTest = inst.op >= .Eq and inst.op <= .LeU
        count += isTest or inst.op == .Branch ? 1_u32 : 0
    }

    return count
}

#test
{
    // One comparison and one branch.
    Swag.require(countTests(.I32, [5, 6, 7]) == 2)
    Swag.require(countTests(.I8, [255, 0, 1]) == 2)
    Swag.require(countTests(.I8, ['a', 'A']) == 2)
    Swag.require(countTests(.I8, [32, 9, 10, 13]) == 2)
    Swag.require(countTests(.I64, [1000, 1010, 1063]) == 2)

    // A distant first key cannot join the range at the end. A range at
    // the front can also leave a second one for the following branch.
    Swag.require(countTests(.I32, [5, 1000, 1001, 1002]) == 4)
    Swag.require(countTests(.I64, [5, 6, 1000, 1001, 1002]) == 4)

    // Too far from each other, too few, or, for the first one, with something to do after it.
    Swag.require(countTests(.I64, [1000, 1010, 1064]) == 6)
    Swag.require(countTests(.I32, [1, 40]) == 4)
    Swag.require(countTests(.I32, [5, 6, 7], hasEffect: true) == 4)
}

// Three instructions on each side can produce the two choices in parallel.
// A longer return keeps its branch, even for the same total instruction count.
#test
{
    for balanced in [false, true]
    {
        var b: IrBuilder
        discard b.begin("classify", .I64, [.I64, .I64, .I64, .I64])
        let yes = b.newBlock()
        let no  = b.newBlock()
        b.branch(b.compare(.LtU, .I64, 0, 1), yes, no)
        b.enter(yes)
        let a = b.binary(.Xor, .I64, 0, 2)
        let x = b.binary(.Mul, .I64, a, 3)
        b.ret(.I64, balanced ? b.binary(.Add, .I64, x, 1) : x)
        b.enter(no)
        let c = b.binary(.And, .I64, 1, 3)
        let y = b.binary(.Mul, .I64, c, 2)
        let z = b.binary(.Add, .I64, y, 0)
        b.ret(.I64, balanced ? z : b.binary(.Xor, .I64, z, 1))

        var graph:     FlowGraph
        var converter: IfConverter
        let function = ref b.module.functions[0]
        graph.build(function)
        graph.findLoops()
        Swag.require(converter.run(function, ref graph) == balanced)
        Swag.require(verifyModule(ref b.module).isValid(), verifyModule(ref b.module).message)
        let variant = compileVariant(ref b.module, 0)
        Swag.require(variant.call(0, 2, 5, 6, 3) == (balanced ? 17 : 12))
        Swag.require(variant.call(0, 7, 5, 6, 3) == (balanced ? 13 : 8))
    }
}

// Both addresses are read before choosing which record to copy. The destination
// can overlap the unchosen record, even on the first turn after the sample.
#test
{
    enum Shape
    {
        Pair
        Guarded
        ShortCopy
        OtherSource
        OtherTarget
        OtherStep
        OtherWrite
        ExtraEntry
    }

    for shape in Shape
    {
        var module: IrModule
        var b      = IrWriter.start(ref module, "take", .I64, [.I64, .I64, .I64, .I64])
        let zero   = b.integer(.I64, 0)
        let one    = b.integer(.I64, 1)
        let stride = b.integer(.I64, 8)
        let i      = b.value(.I64)
        let j      = b.value(.I64)
        let k      = b.value(.I64)
        let head   = b.addBlock()
        let body   = b.addBlock()
        let yes    = b.addBlock()
        let no     = b.addBlock()
        let join   = b.addBlock()
        let guard  = shape == .Guarded ? b.addBlock() : NoValue
        let done   = b.addBlock()
        b.copy(i, zero)
        b.copy(j, zero)
        b.copy(k, zero)
        b.branch(b.op(.LtS, .I64, zero, 3), head, shape == .ExtraEntry ? body : done)
        b.begin(head)
        b.branch(b.op(.LtS, .I64, j, 3), body, done)
        b.begin(body)
        let a       = b.op(.Add, .I64, 0, b.op(.Mul, .I64, i, stride))
        let x       = b.op(.Load, .I32, a)
        let c       = b.op(.Add, .I64, 1, b.op(.Mul, .I64, j, stride))
        let y       = b.op(.Load, .I32, c)
        let earlier = b.op(.LtU, .I32, x, y)
        let target  = b.op(.Add, .I64, 2, b.op(.Mul, .I64, k, stride))
        b.branch(earlier, yes, no)
        b.begin(yes)
        b.emit({op: .MemCopy, dst: NoValue, a: target, b: a, imm: 8})
        b.copy(i, b.op(.Add, .I64, i, shape == .OtherStep ? j : one))
        b.jump(join)
        b.begin(no)
        b.emit({op: .MemCopy, dst: NoValue, a: shape == .OtherTarget ? a : target,
                b: shape == .OtherSource ? 0 : c, imm: shape == .ShortCopy ? 4 : 8})
        b.copy(j, b.op(.Add, .I64, j, one))
        if shape == .OtherWrite
        {
            b.store(.I64, target, zero)
        }

        b.jump(join)
        b.begin(join)
        b.copy(k, b.op(.Add, .I64, k, one))
        if shape == .Guarded
        {
            b.branch(b.op(.Eq, .I64, k, b.integer(.I64, 19)), done, guard)
            b.begin(guard)
        }

        b.branch(b.op(.LtS, .I64, i, 3), head, done)
        b.begin(done)
        b.ret(k)

        let original = module
        let function = ref module.functions[0]
        var converter: IfConverter
        var graph:     FlowGraph
        graph.build(function)
        let converted = converter.run(function, ref graph, isLate: true)
        Swag.require(converted == (shape == .Pair or shape == .Guarded), Format.toString("%", shape))
        Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
        if not converted
        {
            continue
        }

        let before = compileVariant(ref original, 0)
        let after  = compileVariant(ref module, 0)

        // Ties choose the second stream, also after the first four decisions.
        var first, second: [256] u64
        var output:        [512] u64
        for index in 256
        {
            first[index]  = (1_u64 << 32) + cast(u64, index)
            second[index] = (2_u64 << 32) + cast(u64, index)
        }

        let used = after.call(0, cast(u64, ref first[0]), cast(u64, ref second[0]), cast(u64, ref output[0]), 256)
        Swag.require(used == (shape == .Guarded ? 19 : 511))
        for index in used
        {
            Swag.require(output[index] == (index & 1 == 0 ? second[index / 2] : first[index / 2]))
        }

        for count in [0_u64, 1, 4, 127, 128, 256, Swag.U64.Max]
        {
            var left: [256] u64
            var data: [512] u64
            for index in 256
            {
                let key = cast(u64, index)
                left[index]     = (1_u64 << 32) + key * 2 + 1
                data[index + 2] = (2_u64 << 32) + key * 2 + (index < 2 ? 0 : 2)
            }

            var other    = data
            let expected = before.call(0, cast(u64, ref left[0]), cast(u64, ref data[2]), cast(u64, ref data[0]), count)
            let found    = after.call(0, cast(u64, ref left[0]), cast(u64, ref other[2]), cast(u64, ref other[0]), count)
            Swag.require(found == expected)
            for index in 512
            {
                Swag.require(data[index] == other[index])
            }
        }
    }
}
