#global #[Swag.StrictSafety]
#global private
#global #[Swag.Safety(.Overflow, false)]

using Core

// Describes a function that two others call at each turn of a loop.
struct PairCase
{
    steps:     u32      // Steps that read the memory
    constants: u32      // Steps that only read the second parameter
    isWriting: bool     // It counts its calls in a variable of the module
    isKnown:   bool     // The second parameter is a constant
    callers:   u32
    calls:     PairCalls
}

// When the function makes a call of its own.
enum PairCalls
{
    Never
    Sometimes
    Always
}

// Writes the module of `pair`. The last function calls the ones that call the first one, and adds their results.
func buildPair(b: *IrBuilder, pair: PairCase)
{
    b.module.data.resize(80)
    b.module.variables.add(IrVariable{64, 8, 8, false})
    let shared = b.begin("shared", .I64, [.I64, .I64])
    b.module.functions[shared].isLocal = true
    var kept = b.constant(.I64, 1)
    for i in pair.constants
    {
        kept = b.binary(i & 1 ? .Xor : .Mul, .I64, kept, 1)
    }

    var sum = kept
    for i in pair.steps
    {
        sum = b.binary(.Add, .I64, b.binary(.Mul, .I64, sum, 0), b.load(.I64, 0, i * 8))
    }

    if pair.isWriting
    {
        let place = b.emit(.GlobalAddress, .I64, .I64, imm: 64)
        b.store(.I64, place, b.binary(.Add, .I64, b.load(.I64, place), b.constant(.I64, 1)))
    }

    var inner = 0_u32
    if pair.calls != .Never
    {
        inner = cast(u32, b.module.functions.count)
        let done = b.newBlock()
        if pair.calls == .Sometimes
        {
            let other = b.newBlock()
            b.branch(b.compare(.LtU, .I64, 1, b.constant(.I64, 1000)), done, other)
            b.enter(other)
        }

        discard b.call(.Call, .I64, inner, [0, 1])
        b.jump(done)
        b.enter(done)
    }

    b.ret(.I64, sum)
    if inner
    {
        // Too large to be copied, and it counts its calls.
        discard b.begin("inner", .I64, [.I64, .I64])
        let place = b.emit(.GlobalAddress, .I64, .I64, imm: 64)
        var count = b.load(.I64, place)
        for i in 60
        {
            count = b.binary(i & 1 ? .Add : .Mul, .I64, count, b.constant(.I64, i | 3))
        }

        b.store(.I64, place, count)
        b.ret(.I64, count)
    }

    var callers: Array!{u32}
    for i in pair.callers
    {
        callers.add(b.begin("caller", .I64, [.I64, .I64]))
        let total = b.value(.I64)
        let turn  = b.value(.I64)
        let loop  = b.newBlock()
        let done  = b.newBlock()
        b.copy(total, b.constant(.I64, i))
        b.copy(turn, b.constant(.I64, 0))
        b.jump(loop)
        b.enter(loop)
        let second = pair.isKnown ? b.constant(.I64, i + 3) : b.binary(.Add, .I64, 1, turn)
        let result = b.call(.Call, .I64, shared, [0, second])
        b.copy(total, b.binary(.Xor, .I64, b.binary(.Mul, .I64, total, b.constant(.I64, 7)), result))
        b.nextTurn(turn, 1, loop, done)
        b.ret(.I64, total)
    }

    discard b.begin("main", .I64, [.I64, .I64])
    var total = b.constant(.I64, 0)
    for caller in callers
    {
        total = b.binary(.Add, .I64, b.binary(.Mul, .I64, total, b.constant(.I64, 5)), b.call(.Call, .I64, caller, [0, 1]))
    }

    b.ret(.I64, b.binary(.Add, .I64, total, b.load(.I64, b.emit(.GlobalAddress, .I64, .I64, imm: 64))))
}

// Counts the calls to the first function that remain in the ones that called it.
func callsIn(module: *const IrModule)->u32
{
    var count = 0_u32
    for ref function in module.functions
    {
        for ref inst in function.code where inst.op == .Call and inst.a == 0
        {
            count += 1
        }
    }

    return count
}

func check(pair: PairCase, isCopied: bool)
{
    var b: IrBuilder
    buildPair(ref b, pair)
    Swag.require(verifyModule(ref b.module).isValid())
    var module = b.module
    optimizeModule(ref module, .Full)
    Swag.require((callsIn(ref module) == 0) == isCopied, Format.toString("%", callsIn(ref module)))
    var memory: [128] u64
    for i in memory.count
    {
        memory[i] = i * i + 3
    }

    let main  = cast(u32, module.functions.count) - 1
    let plain = compileVariant(ref b.module, 0)
    let fast  = compileVariant(ref module, 0)
    for turns in [1_u64, 2, 9]
    {
        let address = cast(u64, ref memory[0])
        Swag.require(plain.call(main, address, turns, 0, 0) == fast.call(main, address, turns, 0, 0))
    }
}

// A function of about 55 instructions is copied in its two callers when it writes a variable.
#test
{
    check(PairCase{steps: 16, constants: 0, isWriting: true, isKnown: false, callers: 2}, true)
    check(PairCase{steps: 17, constants: 0, isWriting: false, isKnown: false, callers: 2}, false)
    check(PairCase{steps: 16, constants: 0, isWriting: true, isKnown: false, callers: 3}, false)
    check(PairCase{steps: 30, constants: 0, isWriting: true, isKnown: false, callers: 2}, false)
}

// A larger one is copied too when the constants that it gets remove a third of it.
#test
{
    check(PairCase{steps: 30, constants: 90, isWriting: false, isKnown: true, callers: 2}, true)
    check(PairCase{steps: 30, constants: 90, isWriting: false, isKnown: false, callers: 2}, false)
    check(PairCase{steps: 30, constants: 90, isWriting: false, isKnown: true, callers: 3}, false)
    check(PairCase{steps: 60, constants: 30, isWriting: false, isKnown: true, callers: 2}, false)
    check(PairCase{steps: 90, constants: 160, isWriting: false, isKnown: true, callers: 2}, false)
}

// A function that always makes a call stays called in the loops of its many callers. One that has a way without a call,
// few callers, or constants that remove a third of it, is copied.
#test
{
    check(PairCase{steps: 4, isKnown: false, callers: 5, calls: .Always}, false)
    check(PairCase{steps: 4, isKnown: false, callers: 4, calls: .Always}, true)
    check(PairCase{steps: 4, isKnown: false, callers: 5, calls: .Sometimes}, true)
    check(PairCase{steps: 4, isKnown: false, callers: 5}, true)
    check(PairCase{steps: 4, constants: 40, isKnown: true, callers: 5, calls: .Always}, true)
    check(PairCase{steps: 4, constants: 40, isKnown: false, callers: 5, calls: .Always}, false)
}
