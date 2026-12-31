#global private

using Core

// Checks that the only functions of two modules return the same number, or stop at the same test.
private func requireSame(seed: u64, source, module: *const IrModule)
{
    const Inputs = 24
    var dice = IrDice{seed}
    for _ in Inputs
    {
        let args   = IrGuardRandomizer.arguments(ref dice)
        var first  = IrInterpreter{module: source, steps: 20000}
        var last   = IrInterpreter{module: module, steps: 20000}
        let wanted = first.run(0, args)
        let found  = last.run(0, args)
        if wanted != found or first.trap != last.trap
        {
            Console.println("seed ", seed, " (", args[0], ", ", args[1], ", ", args[2], ", ", args[3], "): trap ", first.trap, " became ", last.trap)
            Swag.require(false)
        }
    }
}

// Removes the tests of random functions that can be proven, and compares what stops them, or what they return.
#test
{
    var removed:   u32
    var optimizer: Optimizer
    for seed in seedCount(1500)
    {
        let source = IrGuardRandomizer.build(seed)
        let check  = verifyModule(ref source)
        if not check.isValid()
        {
            Console.println("seed ", seed, ": ", check.message)
            Swag.require(false)
        }

        var module   = source
        let function = ref module.functions[0]
        discard optimizer.cfg.run(function)
        optimizer.graph.forgetValues()
        optimizer.graph.build(function)
        let before = countOf(ref module, 0, .Branch)
        if not optimizer.guards.run(function, ref optimizer.graph)
        {
            continue
        }

        removed += before - countOf(ref module, 0, .Branch)
        requireSame(seed, ref source, ref module)
    }

    Swag.require(removed > 1000)
}

// Does the same for the tests that go before a loop. The loops that some of the arguments cannot run safely stay.
#test
{
    var copied:    u32
    var optimizer: Optimizer
    for seed in seedCount(4000)
    {
        let source   = IrGuardRandomizer.build(seed)
        var module   = source
        let function = ref module.functions[0]
        discard optimizer.cfg.run(function)
        optimizer.graph.forgetValues()
        optimizer.graph.build(function)
        optimizer.graph.findLoops()
        if optimizer.safeLoops.run(function, ref optimizer.graph)
        {
            copied += 1
            discard optimizer.cfg.run(function)
            Swag.require(verifyModule(ref module).isValid())
            requireSame(seed, ref source, ref module)
        }
    }

    Swag.require(copied > 100, Format.toString("% functions", copied))
}

// Optimizes them entirely, and runs them in machine code too.
#test
{
    for seed in seedCount(150)
    {
        let source = IrGuardRandomizer.build(seed)
        var module = source
        optimizeModule(ref module, .Full)
        if not verifyModule(ref module).isValid() or not checkModule(ref module, ref source)
        {
            Console.println("seed ", seed)
            Swag.require(false)
        }
    }
}

// Optimizes a source, and returns its module with the function `run`.
private func optimized(source: string, caller: Swag.SourceCodeLocation, marksConstants = false)->struct {module: IrModule, run: u32}
{
    let file = SourceFile.fromText("proofs.swg", source)
    var unit: SyntaxUnit
    unit.parse(ref file)
    let sources = [LoweringSource{ref file, ref unit}]
    var program = lowerSources(sources, {skipsValues: true})
    for ref it in unit.diagnostics.items
    {
        Swag.panic(it.message.toString(), caller)
    }

    var run = NoValue
    for ref function, i in program.module.functions where function.name == "run"
    {
        function.isKept = true
        run = cast(u32, i)
    }

    Swag.require(run != NoValue)
    if marksConstants
    {
        markConstants(ref program.module, 1)
    }

    optimizeModule(ref program.module, .Full)
    return {#move program.module, run}
}

private func requireStops(source: string, count: u32, caller = #callerlocation)
{
    let program = optimized(source, caller)
    let found   = countOf(ref program.module, program.run, .Trap)
    if found != count
    {
        Swag.panic(Format.toString("% tests stay instead of %", found, count), caller)
    }
}

// After the loop writes its final position once, both exits give the
// checked index of the first nonblank byte. The read can reuse that fact.
#test
{
    const Scan = """
        var data: [64] u8
        var pos: s64
        #[Swag.Inline]
        func skip()
        {
            while data[pos] == 32 or data[pos] == 9 or data[pos] == 10 or data[pos] == 13
            {
                pos += 1
            }
        }
        func take()->u8
        {
            pos += 1
            return data[pos - 1]
        }
        func run()->u8
        {
            skip()
            return take()
        }
        """
    requireStops(Scan, 2)
    expectOutput(Format.toString("%\n#main { pos = 62\n data[62] = 32\n data[63] = 42\n Swag.print(run(), pos) }", Scan), "4264")
    expectTrap(Format.toString("%\n#main { pos = 63\n data[63] = 9\n Swag.print(run()) }", Scan), .Bounds, 6, 16)
    expectTrap(Format.toString("%\n#main { pos = -1\n Swag.print(run()) }", Scan), .Bounds, 6, 16)
}

// When the position and its successor arrive together, the bounds check
// on the position leaves room for one increment. Both edges must agree.
#test
{
    for first in [2_s64, 3]
    {
        for second in [1_s64, 2]
        {
            var source: IrModule
            var b     = IrWriter.start(ref source, "advance", .I64, [.I64, .I64, .I64, .I64])
            let left  = b.addBlock()
            let right = b.addBlock()
            let join  = b.addBlock()
            let check = b.addBlock()
            let order = b.addBlock()
            let done  = b.addBlock()
            let bad   = b.addBlock()
            let index = b.value(.I64)
            let after = b.value(.I64)
            let one   = b.integer(.I64, 1)
            let limit = b.integer(.I64, 64)
            b.branch(b.op(.LtU, .I64, 2, 3), left, right)
            b.begin(left)
            b.copy(index, b.op(.Add, .I64, 0, one))
            b.copy(after, b.op(.Add, .I64, 0, b.integer(.I64, first)))
            b.jump(join)
            b.begin(right)
            b.copy(index, 1)
            b.copy(after, b.op(.Add, .I64, 1, b.integer(.I64, second)))
            b.jump(join)
            b.begin(join)
            b.branch(b.op(.LeU, .I64, limit, index), bad, check)
            b.begin(check)
            b.branch(b.op(.LtU, .I64, limit, after), bad, order)
            b.begin(order)
            b.branch(b.op(.LtS, .I64, b.op(.Add, .I64, index, one), after), bad, done)
            b.begin(bad)
            b.trap(.Bounds)
            b.begin(done)
            b.ret(after)
            Swag.require(verifyModule(ref source).isValid())
            var module   = source
            let function = ref module.functions[0]
            var optimizer: Optimizer
            optimizer.graph.build(function)
            Swag.require(optimizer.guards.run(function, ref optimizer.graph) == (first == 2 and second == 1))
            Swag.require((function.terminatorOf(order).op == .Jump) == (first == 2 and second == 1))
            requireSame(724, ref source, ref module)
        }
    }
}

// Each word fits its signed type and is nonnegative, so the difference
// fits as well. Both conversions still have to trap on a set sign bit.
#test
{
    const Difference = "func run(a, b: u32)->s32 => cast(s32, a) - cast(s32, b)"
    requireStops(Difference, 2)
    expectOutput(Format.toString("%\n#main { Swag.print(run(0, 2147483647)) }", Difference), "-2147483647")
    expectTrap(Format.toString("%\n#main { Swag.print(run(2147483648, 0)) }", Difference), .Overflow, 1, 29)
    expectTrap(Format.toString("%\n#main { Swag.print(run(0, 2147483648)) }", Difference), .Overflow, 1, 44)

    // Allowing the sign bit itself admits the most negative signed word.
    const Wider = "func run(a: u32)->s32\n{ if a > 2147483648 { return 0 }\n    return cast #bit(s32, a) - 1 }"
    expectTrap(Format.toString("%\n#main { Swag.print(run(2147483648)) }", Wider), .Overflow, 3, 30)
}

// The test of a loop is the one of its index.
#test
{
    requireStops("func run(a: [..] u32)->u32 { var t = 0_u32\n    for i in a.count { t ^= a[i] }\n    return t }", 0)
    requireStops("func run(a: [..] u32)->u32 { var t = 0_u32\n    var i = 0_u64\n    while i < a.count { t ^= a[i]\n    i += 1 }\n    return t }", 0)
    requireStops("func run(a: [..] u32)->u32 { var t = 0_u32\n    var i = a.count\n    while i > 0 { i -= 1\n    t ^= a[i] }\n    return t }", 0)
    requireStops("func run(a: [..] u32)->u32 { var t = 0_u32\n    for i in 1 until a.count { t ^= a[i] ^ a[i - 1] }\n    return t }", 0)
    requireStops("func run(a: [..] u32)->u32 { var t = 0_u32\n    for i in a.count / 2 { t ^= a[i] }\n    return t }", 0)

    // One turn too many, or a first index before the collection.
    let one = "func run(a: [..] u32)->u32\n{ var t = 0_u32\n for i in 0 to a.count { t ^= a[i] }\n return t }\n#main { var a: [3] u32\n    Swag.print(run(a)) }"
    requireStops(one, 1)
    expectTrap(one, .Bounds, 3, 33)
    let last = "func run(a: [..] u32)->u32\n{ var t = 0_u32\n for i in a.count { t ^= a[i + 1] }\n return t }\n#main { var a: [3] u32\n    Swag.print(run(a)) }"
    requireStops(last, 1)
    expectTrap(last, .Bounds, 3, 28)
    let below = "func run(a: [..] u32)->u32\n{ var t = 0_u32\n for i in a.count { t ^= a[i - 1] }\n return t }\n#main { var a: [3] u32\n    Swag.print(run(a)) }"
    expectTrap(below, .Overflow, 3, 30)
}

// A 32-bit word has at most ten decimal digits. A smaller base can need
// another digit. Testing the old word instead also writes a final zero.
#test
{
    requireStops("func run(a: u32)->u8\n{ var digits: [10] u8\n var n = 0\n var x = a\n for { digits[n] = cast(u8, x % 10)\n n += 1\n x /= 10\n if x == 0 { break } }\n return digits[0] }", 0)
    let short = "func run(a: u32)->u8\n{ var digits: [9] u8\n var n = 0\n var x = a\n for { digits[n] = cast(u8, x % 10)\n n += 1\n x /= 10\n if x == 0 { break } }\n return digits[0] }\n#main { Swag.print(run(1000000000)) }"
    expectTrap(short, .Bounds, 5, 15)
    let radix = "func run(a: u32)->u8\n{ var digits: [10] u8\n var n = 0\n var x = a\n for { digits[n] = cast(u8, x % 9)\n n += 1\n x /= 9\n if x == 0 { break } }\n return digits[0] }\n#main { Swag.print(run(Swag.U32.Max)) }"
    expectTrap(radix, .Bounds, 5, 15)
    let old = "func run(a: u32)->u8\n{ var digits: [10] u8\n var n = 0\n var x = a\n for { digits[n] = cast(u8, x % 10)\n n += 1\n if x == 0 { break }\n x /= 10 }\n return digits[0] }\n#main { Swag.print(run(1000000000)) }"
    expectTrap(old, .Bounds, 5, 15)
}

// The same quotient can be a logical shift. Reversing the exit test
// permits another iteration when the shifted word is already zero.
#test
{
    requireStops("func run(a: u32)->u8\n{ var digits: [8] u8\n var n = 0\n var x = a\n for { digits[n] = cast(u8, x & 15)\n n += 1\n x >>= 4\n if x == 0 { break } }\n return digits[0] }", 0)
    let short = "func run(a: u32)->u8\n{ var digits: [7] u8\n var n = 0\n var x = a\n for { digits[n] = cast(u8, x & 15)\n n += 1\n x >>= 4\n if x == 0 { break } }\n return digits[0] }\n#main { Swag.print(run(Swag.U32.Max)) }"
    expectTrap(short, .Bounds, 5, 15)
    let reversed = "func run(a: u32)->u8\n{ var digits: [8] u8\n var n = 0\n var x = a\n for { digits[n] = cast(u8, x & 15)\n n += 1\n x >>= 4\n if x != 0 { break } }\n return digits[0] }\n#main { Swag.print(run(0)) }"
    expectTrap(reversed, .Bounds, 5, 15)
}

// Testing a nonnegative counter before each unit decrement keeps its index
// in the array. A negative start or a larger decrement can skip zero.
#test
{
    requireStops("func run(a: u32)->u32\n{ var t: [10] u32\n var n = cast(s32, a % 11)\n while n { n -= 1\n t[n] = a }\n return t[0] }", 0)
    let extra = "func run(a: u32)->u32\n{ var t: [10] u32\n var n = cast(s32, a % 12)\n while n { n -= 1\n t[n] = a }\n return t[0] }\n#main { Swag.print(run(11)) }"
    expectTrap(extra, .Bounds, 5, 4)
    let below = "func run(a: u32)->u32\n{ var t: [10] u32\n var n = cast(s32, a % 11) - 1\n while n { n -= 1\n t[n] = a }\n return t[0] }\n#main { Swag.print(run(0)) }"
    expectTrap(below, .Bounds, 5, 4)
    let twice = "func run(a: u32)->u32\n{ var t: [10] u32\n var n = cast(s32, a % 11)\n while n { n -= 2\n t[n] = a }\n return t[0] }\n#main { Swag.print(run(1)) }"
    expectTrap(twice, .Bounds, 5, 4)
}

// Every turn chooses one increment. The maximum applies to every turn,
// even if only one branch takes it. A negative step can lower the sum.
#test
{
    requireStops("func run(a: u32)->s32\n{ var x = 2147483392\n for i in 85 { if a & cast(u32, i) { x += 1 } else { x += 3 } }\n return x }", 0)
    let extra = "func run(a: u32)->s32\n{ var x = 2147483392\n for i in 86 { if a & cast(u32, i) { x += 1 } else {\n x += 3 } }\n return x }\n#main { Swag.print(run(0)) }"
    expectTrap(extra, .Overflow, 4, 4)
    let lower = "func run(a: u32)->s32\n{ var x = -2147483647\n for i in 85 { if a & cast(u32, i) { x += 1 } else {\n x -= 1 } }\n return x }\n#main { Swag.print(run(0)) }"
    expectTrap(lower, .Overflow, 4, 4)
}

// The smallest stride bounds the number of additions. A zero stride or a
// large stride that can wrap the counter does not give that guarantee.
#test
{
    requireStops("func run(a: u32)->s32\n{ var x = 2147483392\n var i = 0_u32\n while i < 85 { x += 3\n i += 1 + (a & 3) }\n return x }", 0)
    let zero = "func run(a: u32)->s32\n{ var x = 2147483392\n var i = 0_u32\n while i < 85 {\n x += 3\n i += a & 3 }\n return x }\n#main { Swag.print(run(0)) }"
    expectTrap(zero, .Overflow, 5, 4)
    let wrapped = "func run(a: u32)->s32\n{ var x = 2147483642\n var i = 250_u8\n while i < 255 {\n x += 1\n i += #wrap cast(u8, 1 + (a & 7)) }\n return x }\n#main { Swag.print(run(7)) }"
    expectTrap(wrapped, .Overflow, 5, 4)
}

// A complete group fits even at the last turn. The first element of the next one need not.
#test
{
    requireStops("func run(a: [..] u8)->u8 { var t = 0_u8\n    for i in a.count / 4 { t ^= a[i * 4 + 3] }\n    return t }", 0)
    requireStops("func run(a: [..] u8)->u8 { var t = 0_u8\n    for i in a.count / 3 { t ^= a[i * 3 + 2] }\n    return t }", 0)
    requireStops("func run(a: [..] u8)->u8 { var t = 0_u8\n    for i in a.count / 4 { t ^= a[i * 4] }\n    return t }", 0)

    // Neither a smaller divisor nor another slice gives the same bound.
    requireStops("func run(a: [..] u8, i: u64)->u8 { if i < a.count / 3 { return a[i * 4 + 3] }\n    return 0 }", 2)
    requireStops("func run(a, b: [..] u8, i: u64)->u8 { if i < b.count / 4 { return a[i * 4 + 3] }\n    return 0 }", 1)
    let next = "func run(a: [..] u8)->u8\n{ var t = 0_u8\n for i in a.count / 4 { t ^= a[i * 4 + 4] }\n return t }\n#main { var a: [4] u8\n    Swag.print(run(a)) }"
    requireStops(next, 1)
    expectTrap(next, .Bounds, 3, 32)
}

// A complete row has a first element. Width zero must still stop at the division.
#test
{
    const Rows = """
        func run(data: [..] const u8, width: u64)->u8
        {
        var t = 0_u8
        for i in data.count / width
        {
        let row = data[i * width until (i + 1) * width]
        t ^= row[0]
        }
        return t
        }
        """
    requireStops(Rows, 1)
    expectTrap(Format.toString("%\n#main { Swag.print(run([1, 2, 3], 0)) }", Rows), .DivideByZero, 4, 21)
    expectOutput(Format.toString("%\n#main { Swag.print(run([1, 2, 3, 4, 5], 2)) }", Rows), "2")

    // A quotient for another width does not protect the product. A zero factor does not preserve strict order.
    let other = "func run(n, w, i: u64)->u64\n{ if i < n / w { return i * n }\n    return 0 }\n#main { Swag.print(run(Swag.U64.Max, 1, 2)) }"
    expectTrap(other, .Overflow, 2, 27)
    let empty = "func run(data: [..] u8, w: u64)->u8\n{ let row = data[w * 3 until w * 5]\n    return row[0] }\n#main { var a: [4] u8\n    Swag.print(run(a, 0)) }"
    expectTrap(empty, .Bounds, 3, 16)

    // The upper end can wrap below the lower one, even though its factor is larger.
    let wrapped = "func run(data: [..] u8, w: u64)->u64\n{ return data[w * #wrap 3 until w * #wrap 5].count }\n#main { var a: [4] u8\n    Swag.print(run(a, Swag.U64.Max / 5 + 1)) }"
    expectTrap(wrapped, .Bounds, 2, 15)
}

// The smallest possible divisor bounds the quotient before conversion to a byte.
#test
{
    requireStops("func run(n: u32)->u8 { if n < 8 { return 0 }\n    return cast(u8, 2047 / n) }", 0)
    let smaller = "func run(n: u32)->u8 { if n < 7 { return 0 }\n    return cast(u8, 2047 / n) }\n#main { Swag.print(run(7)) }"
    expectTrap(smaller, .Overflow, 2, 12)
}

// Scaling a valid index keeps it below the scale, whether each position is
// computed directly or built by adding one truncated step per turn.
#test
{
    requireStops("func run(i, n: u32)->u8 { if n == 0 or i >= n { return 0 }\n    return cast(u8, i * #wrap 256 / n) }", 0)
    requireStops("func run(i, n: u32)->u8 { if n == 0 or i >= n { return 0 }\n    return cast(u8, i * #wrap 255 / n) }", 0)
    requireStops("func run(n: u32)->u8 { if n == 0 { return 0 }\n    let step = 65536 / n\n    var p = 0_u32\n    var t = 0_u8\n    for _ in n { t ^= cast(u8, p >> 8)\n    p += #wrap step }\n    return t }", 0)
    let equal = "func run(i, n: u32)->u8 { if i > n { return 0 }\n    return cast(u8, i * #wrap 256 / n) }\n#main { Swag.print(run(4, 4)) }"
    expectTrap(equal, .Overflow, 2, 12)
    let other = "func run(n, w: u32)->u8 { if w == 0 { return 0 }\n    let step = 65536 / w\n    var p = 0_u32\n    var t = 0_u8\n    for _ in n { t ^= cast(u8, p >> 8)\n    p += #wrap step }\n    return t }\n#main { Swag.print(run(3, 2)) }"
    expectTrap(other, .Overflow, 5, 23)
    let changing = "func run(n: u32)->u8 { var w = n\n    var i = 0_u32\n    var p = 0_u32\n    var t = 0_u8\n    while i < w { t ^= cast(u8, p >> 8)\n    if w < 4 { w += 1 }\n    p += #wrap 65536 / w\n    i += 1 }\n    return t }\n#main { Swag.print(run(1)) }"
    expectTrap(changing, .Overflow, 5, 24)
}

// An optional increment still contributes at most once per turn.
#test
{
    requireStops("func run(a: [257] u8)->u8 { var t = 0_u8\n    for i in 2 until 257 { if a[i] != 0 { t += 1 } }\n    return t }", 0)
    requireStops("func run(n: u32)->u64 { var t = 0_u64\n    for i in n { if i & 1 != 0 { t += 1 } }\n    return t }", 0)
    requireStops("func run(a: [257] u8)->u16 { var t = 0_u16\n    for i in 257 { if a[i] > 4 { t += a[i] } }\n    return t }", 0)
    let extra = "func run(k: u32)->u8 { var t = 0_u8\n    for i in 2 until 258 { if i >= k { t += 1 } }\n    return t }\n#main { Swag.print(run(1)) }"
    expectTrap(extra, .Overflow, 2, 42)
    let twice = "func run(k: u32)->u8 { var t = 0_u8\n    for i in 2 until 257 { if i >= k { t += 2 } else { t += 1 } }\n    return t }\n#main { Swag.print(run(1)) }"
    expectTrap(twice, .Overflow, 2, 42)
    let wide = "func run(k: u8)->u16 { var t = 0_u16\n    for i in 258 { if (i & 127) != k { t += k } }\n    return t }\n#main { Swag.print(run(255)) }"
    expectTrap(wide, .Overflow, 2, 42)
}

// An unsigned factor never exceeds its checked square. After loop rotation
// the comparison can use the square carried over from the previous turn.
#test
{
    requireStops("func run(i: u64)->u8 { if i * i < 256 { return cast(u8, i) }\n    return 0 }", 1)
    requireStops("func run(n: u16)->u64 { var d = 2_u64\n    while d * d <= n { d += 1 }\n    return d }", 0)
    let wrapped = "func run(i: u64)->u8 { if i * #wrap i < 256 { return cast(u8, i) }\n    return 0 }\n#main { Swag.print(run(1_u64 << 32)) }"
    expectTrap(wrapped, .Overflow, 1, 54)
    let zero = "func run(i, k: u64)->u8 { if i * k < 256 { return cast(u8, i) }\n    return 0 }\n#main { Swag.print(run(256, 0)) }"
    expectTrap(zero, .Overflow, 1, 51)
    let seed = "func run(n: u8)->u8 { var d = 300_u64\n    var s = 4_u64\n    var t = 0_u8\n    while s <= n { t ^= cast(u8, d)\n    d += 1\n    s = d * d }\n    return t }\n#main { Swag.print(run(4)) }"
    expectTrap(seed, .Overflow, 4, 25)
    let unchecked = "func run(v: u64)->u8 { var d = 2_u64\n    var s = 4_u64\n    var t = 0_u8\n    while s < 256 { t ^= cast(u8, d)\n    d = v\n    s = d * #wrap d }\n    return t }\n#main { Swag.print(run(1_u64 << 32)) }"
    expectTrap(unchecked, .Overflow, 4, 26)
}

// Two equal counts share their proof, and one that is at least as large does too.
#test
{
    requireStops("func run(a, b: [..] f32)->f32 { if a.count != b.count { return 0 }\n    var t = 0.0\n    for i in a.count { t += a[i] * b[i] }\n    return t }", 0)
    requireStops("func run(a, b: [..] f32)->f32 { if a.count > b.count { return 0 }\n    var t = 0.0\n    for i in a.count { t += a[i] * b[i] }\n    return t }", 0)
    requireStops("func run(a, b: [..] f32)->f32 { var t = 0.0\n    for i in Swag.min(a.count, b.count) { t += a[i] * b[i] }\n    return t }", 0)

    // The test is the wrong way.
    let source = "func run(a, b: [..] f32)->f32\n{ if a.count < b.count { return 0 }\n var t = 0.0\n for i in a.count { t += a[i] * b[i] }\n return t }\n#main { var a: [3] f32\n    var b: [2] f32\n    Swag.print(run(a, b)) }"
    expectTrap(source, .Bounds, 4, 35)
}

// A counter that its loop bounds does not overflow, and neither does what is computed from it.
#test
{
    requireStops("var g: [4096] u32\nfunc run()->u32 { var t = 0_u32\n    for i in 64 { for j in 64 { t ^= g[i * 64 + j] } }\n    return t }", 0)
    requireStops("func run(n: u8)->u32 { var t = 0_u32\n    for i in n { t += cast(u32, i) * 300 }\n    return t }", 0)
    requireStops("func run(a: [..] u32)->u32 { var t = 0_u32\n    for i in a.count { let k = cast(s32, i & 0xFF)\n    t ^= a[i] ^ cast(u32, k * 3 + 1) }\n    return t }", 0)

    // Each product fits, but the sum can overflow before all 255 turns finish.
    let accumulated = "func run(n: u8)->u32\n{ var t = 0_u32\n for i in n { t += cast(u32, i) * 200000 }\n return t }\n#main { Swag.print(run(255)) }"
    requireStops(accumulated, 1)
    expectTrap(accumulated, .Overflow, 3, 17)

    // One more line goes out of the array, then one more bit out of the type.
    let line = "var g: [4096] u32\nfunc run()->u32\n{ var t = 0_u32\n for i in 65 { for j in 64 { t ^= g[i * 64 + j] } }\n return t }\n#main { Swag.print(run()) }"
    requireStops(line, 1)
    expectTrap(line, .Bounds, 4, 37)
    let wide = "func run(n: s32)->s32\n{ var t = 0\n for i in n { t = i * 65536 }\n return t }\n#main { Swag.print(run(32769)) }"
    requireStops(wide, 2)     // The number of turns is tested too
    expectTrap(wide, .Overflow, 3, 21)
}

// Removing one sixteenth of the level keeps samples up to 2047 in a signed word.
// One more unit can take the level to 32768.
#test
{
    requireStops("func run(a: u32)->s32\n{ var level = 0\n var out: [256] s16\n for i in 256 { level += cast(s32, a % 4095) - 2047 - level / 16\n out[i] = cast(s16, level) }\n return out[255] }", 0)
    let extra = "func run(a: u32)->s32\n{ var level = 0\n var out: [256] s16\n for i in 256 { level += cast(s32, a % 4096) - 2047 - level / 16\n out[i] = cast(s16, level) }\n return out[255] }\n#main { Swag.print(run(4095)) }"
    requireStops(extra, 1)
    expectTrap(extra, .Overflow, 5, 11)
}

// Removing one sixteenth after adding the sample leaves at most 15 copies
// of it. The intermediate sum can still contain 16 copies.
#test
{
    requireStops("func run(a: u32)->s32\n{ var level = 0\n var out: [256] s16\n for i in 256 { level += cast(s32, a % 4369) - 2184\n level -= level / 16\n out[i] = cast(s16, level) }\n return out[255] }", 0)
    let extra = "func run(a: u32)->s32\n{ var level = 0\n var out: [256] s16\n for i in 256 { level += cast(s32, a % 4370) - 2184\n level -= level / 16\n out[i] = cast(s16, level) }\n return out[255] }\n#main { Swag.print(run(4369)) }"
    requireStops(extra, 1)
    expectTrap(extra, .Overflow, 6, 11)
    let early = "func run(a: u32)->s32\n{ var level = 0\n var out: [256] s16\n for i in 256 { level += cast(s32, a % 4369) - 2184\n out[i] = cast(s16, level)\n level -= level / 16 }\n return out[255] }\n#main { Swag.print(run(4368)) }"
    expectTrap(early, .Overflow, 5, 11)
    let seed = "func run(a: u32)->s32\n{ var level = 40000\n var out: [256] s16\n for i in 256 { level += cast(s32, a % 4369) - 2184\n level -= level / 16\n out[i] = cast(s16, level) }\n return out[255] }\n#main { Swag.print(run(4368)) }"
    expectTrap(seed, .Overflow, 6, 11)
}

// A product of 64 bits is tested on its high half, or on the number that a constant multiplies.
#test
{
    requireStops("func run(x, y: u64)->u64 { if x > 0xFFFF_FFFF or y > 0xFFFF_FFFF { return 0 }\n    return x * y }", 0)
    requireStops("func run(x, y: u64)->u64 { if x > 0x1_0000_0000 or y > 0x1_0000_0000 { return 0 }\n    return x * y }", 1)
    requireStops("func run(x: u64)->u64 { if x > 1844674407370955161 { return 0 }\n    return x * 10 }", 0)
    requireStops("func run(x: u64)->u64 { if x > 1844674407370955162 { return 0 }\n    return 10 * x }", 1)
    requireStops("func run(x, y: s64)->s64 { if x < -1000 or x > 1000 or y < -1000 or y > 1000 { return 0 }\n    return x * y }", 0)
    requireStops("func run(x: s64)->s64 { if x < -1000 or x > 1000 { return 0 }\n    return x * -7 }", 0)
    requireStops("func run(x: s64)->s64 { if x < -1000 or x > 1000 { return 0 }\n    return x * 8 }", 0)
    requireStops("func run(x, y: s64)->s64 { if x < 0 or y < 0 { return 0 }\n    return x * y }", 1)
    requireStops("func run(x, y: s64)->s64 { if x > 1000 or y > 1000 { return 0 }\n    return x * y }", 1)
}

// Conversions keep the numbers that fit, and their sign.
#test
{
    requireStops("func run(x: u32)->u8 => cast(u8, x & 0xFF)", 0)
    requireStops("func run(x: u32)->u8 => cast(u8, x % 256)", 0)
    requireStops("func run(x: s32)->u8 { if x < 0 or x > 255 { return 0 }\n    return cast(u8, x) }", 0)
    requireStops("func run(x: s8)->s8 { if x < -128 + 1 { return 0 }\n    return -x }", 0)
    requireStops("func run(x: u32)->u8 => cast(u8, x & 0x1FF)", 1)
    requireStops("func run(x: s32)->u8 { if x > 255 { return 0 }\n    return cast(u8, x) }", 1)
    expectTrap("func run(x: s32)->u8 { if x > 255 { return 0 }\n    return cast(u8, x) }\n#main { Swag.print(run(-1)) }", .Overflow, 2, 12)
    expectTrap("func run(x: u32)->u8 => cast(u8, x % 257)\n#main { Swag.print(run(256)) }", .Overflow, 1, 25)
}

// The middle of two indices is before the last one. Their sum can still overflow.
#test
{
    let search = "func run(a: [..] u32)->u64 { var lo = 0_u64\n    var hi = a.count\n    while lo < hi { let m = (lo + hi) / 2\n    if a[m] < 5 { lo = m + 1 } else { hi = m } }\n    return lo }"
    requireStops(search, 1)
    let wrong = "func run(a: [..] u32)->u64\n{ var lo = 0_u64\n    var hi = a.count\n while lo <= hi { let m = (lo + hi) / 2\n if a[m] < 5 { lo = m + 1 } else { hi = m - 1 } }\n return lo }\n#main { var a: [3] u32\n    Swag.print(run(a)) }"
    expectTrap(wrong, .Bounds, 5, 7)
}

// Counters that go to the end of their type.
#test
{
    let up = "func run(n: u8)->u32\n{ var t = 0_u32\n    var i = 250_u8\n while i <= n { t += 1\n i += 1 }\n return t }\n#main { Swag.print(run(255)) }"
    expectTrap(up, .Overflow, 5, 4)
    let down = "func run(n: s8)->u32\n{ var t = 0_u32\n    var i = -120_s8\n while i >= n { t += 1\n i -= 1 }\n return t }\n#main { Swag.print(run(-128)) }"
    expectTrap(down, .Overflow, 5, 4)
    requireStops("func run(n: u8)->u32 { var t = 0_u32\n    var i = 0_u8\n    while i < n { t ^= 1\n    i += 1 }\n    return t }", 0)
    requireStops("func run(n: s8)->u32 { var t = 0_u32\n    var i = 0_s8\n    while i > n { t ^= 1\n    i -= 1 }\n    return t }", 0)
}

// A test that follows from the one before it, and one that only looks like it.
#test
{
    requireStops("func run(a: [..] u32, i: u64)->u32 { if i + 1 < a.count { return a[i] ^ a[i + 1] }\n    return 0 }", 1)
    requireStops("func run(a: [..] u32, i: u64)->u32 => a[i] ^ a[i]", 1)
    requireStops("func run(a: [..] u32, i, j: u64)->u32 => i <= j ? a[j] ^ a[i] : 0", 1)
    requireStops("func run(a: [..] u32, i, j: u64)->u32 => i >= j ? a[j] ^ a[i] : 0", 2)
    requireStops("func run(p: maybe *u32)->u32 { if p { return deref p }\n    return 0 }", 0)
}

// Checks that the only loop of a source has a form without a test, where a turn is a single block.
private func requirePlainLoop(source: string, isPlain = true, caller = #callerlocation)
{
    let program  = optimized(source, caller)
    let function = ref program.module.functions[program.run]
    var found: bool
    for ref block, i in function.blocks
    {
        let last = ref function.code[block.first + block.count - 1]
        found = found or last.op == .Branch and (last.a == i or last.b == i)
    }

    if found != isPlain
    {
        Swag.panic("the loop does not have the form that the test wants", caller)
    }
}

// What a test needs for all the turns is tested once before the loop.
#test
{
    requirePlainLoop("func run(a: [..] u32, n: u64)->u32 { var t = 0_u32\n    for i in n { t ^= a[i] }\n    return t }")
    requirePlainLoop("func run(a: [..] u32, lo, hi: u64)->u32 { var t = 0_u32\n    for i in lo until hi { t ^= a[i] }\n    return t }")
    requirePlainLoop("func run(a: [..] u32, n: s32)->u32 { var t = 0_u32\n    for i in n { t ^= a[i] }\n    return t }")
    requirePlainLoop("func run(a, b: [..] f32, k: f32) { for i in b.count { a[i] += k * b[i] } }")
    requirePlainLoop("func run(p: maybe [*] u32, n: u64)->u32 { var t = 0_u32\n    for i in n { t ^= p![i] }\n    return t }")

    // A test that depends on what the loop reads stays, and so does its loop.
    requirePlainLoop("func run(a: [..] u32, n: u64)->u32 { var t = 0_u32\n    for i in n { t += a[i] }\n    return t }", isPlain: false)
    requirePlainLoop("func run(a: [..] u32, n: u64)->u32 { var t = 0_u32\n    for _ in n { t = a[t] }\n    return t }", isPlain: false)
}

// Reserve space for one match per turn. A large starting value can still
// succeed when only some of the elements match.
#test
{
    const Count = "func run(a: [..] u8, n: s64, seed: u64)->u64\n{ var t = seed\n for i in n { t += a[i] == 1 ? 1 : 0 }\n return t }"
    requirePlainLoop(Count)
    const Call = "%\n#main { var a: [4] u8 = [0, 1, 0, 1]\n Swag.print(run(a, %)) }"
    expectOutput(Format.toString(Call, Count, "4, 17"), "19")
    expectOutput(Format.toString(Call, Count, "4, Swag.U64.Max - 2"), "18446744073709551615")
    expectTrap(Format.toString(Call, Count, "4, Swag.U64.Max - 1"), .Overflow, 3, 17)
    expectTrap(Format.toString(Call, Count, "5, 0"), .Bounds, 3, 22)
}

// When it does not hold, the first turns run, and the program stops where it did.
#test
{
    let loop = "var g: [8] u32\nfunc run(a: [..] u32, lo, hi: u64)\n{ for i in lo until hi\n { g[i & 7] = 1\n g[i & 7] += a[i] } }\n#main { var a: [3] u32\n    run(a, 0, 3)\n    Swag.print(g[2])\n    %\n    Swag.print(9) }"
    expectTrap(Format.toString(loop, "run(a, 1, 4)"), .Bounds, 5, 16)
    expectTrap(Format.toString(loop, "run(a, 3, 4)"), .Bounds, 5, 16)
    expectTrap(Format.toString(loop, "run(a, 0, Swag.U64.Max)"), .Bounds, 5, 16)
    expectOutput(Format.toString(loop, "run(a, 9, 4)"), "19")
    let signed = "func run(a: [..] u32, lo, hi: s32)->u32\n{ var t = 0_u32\n for i in lo until hi { t ^= a[i] }\n return t }\n#main { var a: [3] u32 = [1, 2, 4]\n    Swag.print(run(a, 0, 3))\n    Swag.print(run(a, %)) }"
    expectOutput(Format.toString(signed, "1, 3"), "76")
    expectTrap(Format.toString(signed, "-1, 2"), .Bounds, 3, 32)
    expectTrap(Format.toString(signed, "0, 4"), .Bounds, 3, 32)
    let absent = "func run(p: maybe [*] u32, n: u64)->u32\n{ var t = 0_u32\n for i in n { t ^= p![i] }\n return t }\n#main { Swag.print(run(null, 0))\n    Swag.print(run(null, 1)) }"
    expectTrap(absent, .NullAddress, 3, 21)
}

// The two decrements fit on entry to the recursive case. Only the sum can overflow.
#test
{
    const Walk = """
        func run(n: s64)->s64
        {
        if n < 2 { return n }
        return run(n - 1) + run(n - 2)
        }
        """
    let program = optimized(Walk, #curlocation)
    Swag.require(countOf(ref program.module, program.run, .Call) == 8)

    const Large = """
        func run(n: s64)->s64
        {
        if n < 2 { return Swag.S64.Max }
        return run(n - 1) + run(n - 2)
        }
        #main { Swag.print(run(4)) }
        """
    expectTrap(Large, .Overflow, 4, 19)
}

// Numbering removes the second branch before the guard proof, then tail recursion changes the graph.
#test
{
    const Walk = """
        func run(n, x: u64)->u64
        {
        if n == 0 { return x }
        if n == 0 { return x ^ 1 }
        return run(n >> 1, x + 1)
        }
        """
    requireStops(Walk, 1)
    expectTrap(Format.toString("%\n#main { Swag.print(run(3, Swag.U64.Max - 1)) }", Walk), .Overflow, 5, 22)
}

// A wide index checks the addition and the bound together. A sum of 2^32
// must report overflow even though its low word is a valid index.
#test
{
    const Read = "var data: [64] u8\nfunc run(x, y: u32)->u8 => data[x + y]"
    let program = optimized(Read, #curlocation)
    let code    = ref program.module.functions[program.run]
    for ref inst in code.code where inst.op == .Add
    {
        Swag.require(inst.type == .I64)
    }

    Swag.require(countOf(ref program.module, program.run, .Trap) == 2)
    expectOutput(Format.toString("%\n#main { data[63] = 9\n Swag.print(run(32, 31)) }", Read), "9")
    expectTrap(Format.toString("%\n#main { Swag.print(run(32, 32)) }", Read), .Bounds, 2, 33)
    expectTrap(Format.toString("%\n#main { Swag.print(run(Swag.U32.Max, 1)) }", Read), .Overflow, 2, 35)
}

// An unsigned test chooses the element. On the other edge, a negative
// index still traps at the read and an index past the end returns 42.
#test
{
    const Read = "var data: [64] u8\nfunc run(x: s32)->u8 => x < 64 ? data[x] : 42"
    let program = optimized(Read, #curlocation)
    Swag.require(countOf(ref program.module, program.run, .LtU) == 1, printFunction(ref program.module, program.run).toString())
    Swag.require(countOf(ref program.module, program.run, .LeU) == 0)
    Swag.require(countOf(ref program.module, program.run, .Trap) == 1)
    expectOutput(Format.toString("%\n#main { data[63] = 9\n Swag.print(run(63), run(64), run(Swag.S32.Max)) }", Read), "94242")
    expectTrap(Format.toString("%\n#main { Swag.print(run(-1)) }", Read), .Bounds, 2, 39)
    expectTrap(Format.toString("%\n#main { Swag.print(run(Swag.S32.Min)) }", Read), .Bounds, 2, 39)

    const Different = "var data: [63] u8\nfunc run(x: s32)->u8 => x < 64 ? data[x] : 42"
    expectTrap(Format.toString("%\n#main { Swag.print(run(63)) }", Different), .Bounds, 2, 39)
}

// A checked scale and offset have a common boundary, with two distinct failure positions.
#test
{
    const Scale = "func run(x: u64)->u64 => x * 5 + 2"
    let program = optimized(Scale, #curlocation)
    Swag.require(countOf(ref program.module, program.run, .LeU) == 1)
    Swag.require(countOf(ref program.module, program.run, .Trap) == 2)
    expectOutput(Format.toString("%\n#main { Swag.print(run(Swag.U64.Max / 5 - 1)) }", Scale), "18446744073709551612")
    expectTrap(Format.toString("%\n#main { Swag.print(run(Swag.U64.Max / 5)) }", Scale), .Overflow, 1, 32)
    expectTrap(Format.toString("%\n#main { Swag.print(run(Swag.U64.Max / 5 + 1)) }", Scale), .Overflow, 1, 28)

    // The sum can fail even before the last product that fits.
    const Earlier = "func run(x: u64)->u64 => x * 5 + 6"
    expectTrap(Format.toString("%\n#main { Swag.print(run(Swag.U64.Max / 5 - 1)) }", Earlier), .Overflow, 1, 32)
}

// The scale is checked only when the bit selects it, including on the slow path.
#test
{
    const Walk = """
        func run(x, count: u64)->u64
        {
        var t = x
        for _ in count
        {
        if t & 2 == 2 { t = t * 5 + 2 }
        else { t = t >> 1 }
        }
        return t
        }
        """
    var program = optimized(Walk, #curlocation)
    Swag.require(countOf(ref program.module, program.run, .Select) != 0, printFunction(ref program.module, program.run).toString())
    let function = ref program.module.functions[program.run]
    var graph: FlowGraph
    graph.build(function)
    let defs = graph.describeValues(function)
    for inst in function.code where inst.op == .Select
    {
        Swag.require(not defs.isVariable[inst.imm])
    }

    expectOutput(Format.toString("%\n#main { Swag.print(run(Swag.U64.Max / 5 + 1, 1)) }", Walk), "1844674407370955162")
    expectTrap(Format.toString("%\n#main { Swag.print(run(Swag.U64.Max / 5, 1)) }", Walk), .Overflow, 6, 27)
    expectTrap(Format.toString("%\n#main { Swag.print(run(Swag.U64.Max / 5 + 3, 1)) }", Walk), .Overflow, 6, 23)
}

// A narrow product may share an operand, and its low bits may themselves be truncated.
#test
{
    for extension in [IrOp.ExtendU, IrOp.ExtendS]
    {
        for shared in [false, true]
        {
            var source: IrModule
            var b       = IrWriter.start(ref source, "low", .I64, [.I64, .I64, .I64, .I64])
            let x       = b.op(extension, .I64, b.op(.Truncate, .I8, 0))
            let y       = b.op(extension, .I64, b.op(.Truncate, .I16, 1))
            let product = b.op(.Mul, .I64, x, y)
            let low     = b.op(.Truncate, .I32, product)
            let part    = b.op(.Truncate, .I16, low)
            let result  = b.op(.Xor, .I64, b.op(.ExtendU, .I64, part), shared ? y : 2)
            b.ret(result)
            Swag.require(verifyModule(ref source).isValid())
            var module   = source
            let function = ref module.functions[0]
            var graph: FlowGraph
            graph.build(function)
            var products: ProductNarrower
            Swag.require(products.run(function, ref graph))
            Swag.require(verifyModule(ref module).isValid())
            Swag.require(function.values[x] == .I32)
            Swag.require(function.values[y] == (shared ? IrType.I64 : IrType.I32))
            requireSame(241, ref source, ref module)
        }
    }
}

// Only a private centered operand can shrink with the low product. Keeping a
// use of the full product also keeps the original arithmetic at full width.
#test
{
    enum Shared
    {
        None
        Offset
        Product
    }

    for shared in Shared
    {
        var source: IrModule
        var b       = IrWriter.start(ref source, "centered", .I64, [.I64, .I64, .I64, .I64])
        let pixel   = b.op(.ExtendU, .I64, b.op(.Truncate, .I8, 0))
        let center  = b.op(.Add, .I64, pixel, b.integer(.I64, -128))
        let weight  = b.op(.ExtendS, .I64, b.op(.Truncate, .I32, 1))
        let wide    = b.op(.Mul, .I64, center, weight)
        let low     = b.op(.ExtendU, .I64, b.op(.Truncate, .I32, wide))
        let other   = shared == .Offset ? center : shared == .Product ? wide : 2
        b.ret(b.op(.Xor, .I64, low, other))
        Swag.require(verifyModule(ref source).isValid())

        var module   = source
        let function = ref module.functions[0]
        var graph: FlowGraph
        graph.build(function)
        var products: ProductNarrower
        Swag.require(products.run(function, ref graph) == (shared != .Product))
        Swag.require(verifyModule(ref module).isValid())
        Swag.require(function.values[center] == (shared == .None ? IrType.I32 : IrType.I64))
        requireSame(274, ref source, ref module)
    }
}

// For x <= 10 and y <= 3 the highest common bit can be supplied by
// either side. Eleven is attainable even though neither side reaches it.
#test
{
    for op in [IrOp.Or, IrOp.Xor]
    {
        for bound in [11_s64, 12]
        {
            var source: IrModule
            var b      = IrWriter.start(ref source, "bits", .I64, [.I64, .I64, .I64, .I64])
            let done   = b.addBlock()
            let bad    = b.addBlock()
            let left   = b.op(.RemU, .I64, 0, b.integer(.I64, 11))
            let right  = b.op(.RemU, .I64, 1, b.integer(.I64, 4))
            let result = b.op(op, .I64, left, right)
            b.branch(b.op(.LeU, .I64, b.integer(.I64, bound), result), bad, done)
            b.begin(bad)
            b.trap(.Bounds)
            b.begin(done)
            b.ret(result)
            Swag.require(verifyModule(ref source).isValid())
            var module   = source
            let function = ref module.functions[0]
            var optimizer: Optimizer
            optimizer.graph.build(function)
            Swag.require(optimizer.guards.run(function, ref optimizer.graph) == (bound == 12))
            requireSame(622, ref source, ref module)
        }
    }
}

// A remainder below seven followed by one byte fits below 7 * 256.
// An initial high word of seven violates that bound on the first turn.
#test
{
    for initial in [0_s64, 7]
    {
        var source: IrModule
        var b     = IrWriter.start(ref source, "remainder", .I64, [.I64, .I64, .I64, .I64])
        let loop  = b.addBlock()
        let next  = b.addBlock()
        let done  = b.addBlock()
        let bad   = b.addBlock()
        let high  = b.value(.I64)
        let count = b.value(.I64)
        let low   = b.op(.ExtendU, .I64, b.op(.Truncate, .I8, 0))
        b.copy(high, b.integer(.I64, initial * 256))
        b.copy(count, b.integer(.I64, 0))
        b.jump(loop)
        b.begin(loop)
        let word = b.op(.Or, .I64, high, low)
        b.branch(b.op(.LeU, .I64, b.integer(.I64, 7 * 256), word), bad, next)
        b.begin(next)
        let rest = b.op(.RemU, .I64, word, b.integer(.I64, 7))
        b.copy(high, b.op(.Shl, .I64, rest, b.integer(.I64, 8)))
        b.copy(count, b.op(.Add, .I64, count, b.integer(.I64, 1)))
        b.branch(b.op(.LtU, .I64, count, b.integer(.I64, 3)), loop, done)
        b.begin(done)
        b.ret(word)
        b.begin(bad)
        b.trap(.Overflow)
        Swag.require(verifyModule(ref source).isValid())
        var module   = source
        let function = ref module.functions[0]
        var optimizer: Optimizer
        optimizer.graph.build(function)
        discard optimizer.guards.run(function, ref optimizer.graph)
        Swag.require(countOf(ref module, 0, .Branch) == (initial ? 2 : 1))
        requireSame(2412, ref source, ref module)
    }
}

// Joining fields preserves the mask only if every input fits its share.
// The high field is built a bit at a time and shifted after the last choice.
#test
{
    for op in [IrOp.Or, .Xor]
    {
        for limit in [254_s64, 255]
        {
            for shift in [4_s64, 5]
            {
                var source: IrModule
                var b      = IrWriter.start(ref source, "fields", .I64, [.I64, .I64, .I64, .I64])
                let done   = b.addBlock()
                let bad    = b.addBlock()
                let zero   = b.integer(.I64, 0)
                var high   = zero
                for bit in [8_s64, 4, 2, 1]
                {
                    let mask = b.integer(.I64, bit)
                    let test = b.op(.Ne, .I64, b.op(.And, .I64, 0, mask), zero)
                    high = b.op(.Select, .I64, b.op(op, .I64, high, mask), high, test)
                }

                let low    = b.op(.And, .I64, 1, b.integer(.I64, 15))
                let result = b.op(op, .I64, low, b.op(.Shl, .I64, high, b.integer(.I64, shift)))
                b.branch(b.op(.LtU, .I64, b.integer(.I64, limit), result), bad, done)
                b.begin(bad)
                b.trap(.Overflow)
                b.begin(done)
                b.ret(result)
                Swag.require(verifyModule(ref source).isValid())
                var module   = source
                let function = ref module.functions[0]
                var optimizer: Optimizer
                optimizer.graph.build(function)
                Swag.require(optimizer.guards.run(function, ref optimizer.graph) == (limit == 255 and shift == 4))
                requireSame(2413, ref source, ref module)
            }
        }
    }
}

// An unsigned union covers both inputs. In signed order, setting the sign
// bit can break the comparison. XOR can clear bits in either order.
#test
{
    for op in [IrOp.Or, .Xor]
    {
        for signed in [false, true]
        {
            for other in [false, true]
            {
                for swapped in [false, true]
                {
                    var source: IrModule
                    var b      = IrWriter.start(ref source, "union", .I64, [.I64, .I64, .I64, .I64])
                    let done   = b.addBlock()
                    let bad    = b.addBlock()
                    let value  = other ? b.op(.ShrU, .I64, 1, b.integer(.I64, 1)) : 1_u32
                    let result = swapped ? b.op(op, .I64, value, 0) : b.op(op, .I64, 0, value)
                    b.branch(b.op(signed ? .LtS : .LtU, .I64, result, 0), bad, done)
                    b.begin(bad)
                    b.trap(.Overflow)
                    b.begin(done)
                    b.ret(result)
                    Swag.require(verifyModule(ref source).isValid())
                    var module   = source
                    let function = ref module.functions[0]
                    var optimizer: Optimizer
                    optimizer.graph.build(function)
                    let safe = op == .Or and (not signed or other)
                    Swag.require(optimizer.guards.run(function, ref optimizer.graph) == safe)
                    requireSame(719, ref source, ref module)
                }
            }
        }
    }
}

// A digit below the base can overflow only at the last fitting product.
#test
{
    const Digit = "func run(x: u64, d: u8)->u64\n{\nif d > 9 { return 0 }\nreturn x * 10 + d\n}"
    let program = optimized(Digit, #curlocation)
    Swag.require(countOf(ref program.module, program.run, .LeU) == 1, printFunction(ref program.module, program.run).toString())
    Swag.require(countOf(ref program.module, program.run, .Trap) == 2)
    expectOutput(Format.toString("%\n#main { Swag.print(run(Swag.U64.Max / 10 - 1, 9)) }", Digit), "18446744073709551609")
    expectOutput(Format.toString("%\n#main { Swag.print(run(Swag.U64.Max / 10, 5)) }", Digit), "18446744073709551615")
    expectTrap(Format.toString("%\n#main { Swag.print(run(Swag.U64.Max / 10, 6)) }", Digit), .Overflow, 4, 15)
    expectTrap(Format.toString("%\n#main { Swag.print(run(Swag.U64.Max / 10 + 1, 0)) }", Digit), .Overflow, 4, 10)

    // Without a bound on d, even an earlier product can overflow on addition.
    const Any = "func run(x: u64, d: u8)->u64 => x * 10 + d"
    expectTrap(Format.toString("%\n#main { Swag.print(run(Swag.U64.Max / 10 - 1, 16)) }", Any), .Overflow, 1, 40)
}

// The overflow flag of a signed word product suffices even after
// a branch proves the operand nonnegative.
#test
{
    const Square = "func run(x: s32)->s32\n{\nif x < 0 { return 0 }\nreturn x * x\n}"
    let program = optimized(Square, #curlocation)
    Swag.require(countOf(ref program.module, program.run, .ExtendU) == 0, printFunction(ref program.module, program.run).toString())
    Swag.require(countOf(ref program.module, program.run, .Trap) == 1)
    expectOutput(Format.toString("%\n#main { Swag.print(run(46340)) }", Square), "2147395600")
    expectOutput(Format.toString("%\n#main { Swag.print(run(Swag.S32.Min)) }", Square), "0")
    expectTrap(Format.toString("%\n#main { Swag.print(run(46341)) }", Square), .Overflow, 4, 10)
}

// A checked comparison in a nested search can read both local records
// directly. Keep the failing read at its original source position.
#test
{
    const Search = """
        struct Span { at, size: u32 }
        var text: [32] u8
        func lower(c: u8)->u8 => c >= 'A' and c <= 'Z' ? c + 32 : c
        func compare(a, b: Span)->s32
        {
            for i in Swag.min(a.size, b.size)
            {
                let x = lower(text[a.at + i])
                let y = lower(text[b.at + i])
                let d = cast(s32, x) - cast(s32, y)
                if d != 0 { return d }
            }
            return cast(s32, a.size) - cast(s32, b.size)
        }
        var spans: [8] Span
        func run(n, pos: u32)->s32
        {
            var total = 0_s32
            for i in n
            {
                let pivot = spans[i]
                for j in n
                {
                    total += compare(spans[j], pivot)
                    total += compare(spans[j + pos], pivot)
                }
            }
            return total
        }
        """
    let program = optimized(Search, #curlocation)
    Swag.require(countOf(ref program.module, program.run, .Call) == 0, printFunction(ref program.module, program.run).toString())
    expectOutput(Format.toString("%\n#main { spans[0] = Span{31, 1}\nSwag.print(run(1, 0)) }", Search), "0")
    expectTrap(Format.toString("%\n#main { spans[0] = Span{32, 1}\nSwag.print(run(1, 0)) }", Search), .Bounds, 8, 28)
}

// A strict bound on the zero extension can justify incrementing the
// narrow index. An inclusive maximum still admits overflow.
#test
{
    for type in [IrType.I8, .I16, .I32]
    {
        for strict in [false, true]
        {
            var source: IrModule
            var b     = IrWriter.start(ref source, "next", .I64, [.I64, .I64, .I64, .I64])
            let add   = b.addBlock()
            let stop  = b.addBlock()
            let bad   = b.addBlock()
            let done  = b.addBlock()
            let index = b.op(.Truncate, type, 0)
            let wide  = b.op(.ExtendU, .I64, index)
            let limit = b.integer(.I64, maskOf(type))
            b.branch(b.op(strict ? IrOp.LtU : .LeU, .I64, wide, limit), add, stop)
            b.begin(stop)
            b.ret(1)
            b.begin(add)
            let next = b.op(.Add, type, index, b.integer(type, 1))
            b.branch(b.op(.LtU, type, next, index), bad, done)
            b.begin(bad)
            b.trap(.Overflow)
            b.begin(done)
            b.ret(b.op(.ExtendU, .I64, next))
            Swag.require(verifyModule(ref source).isValid())
            var module   = source
            let function = ref module.functions[0]
            var optimizer: Optimizer
            optimizer.graph.build(function)
            discard optimizer.guards.run(function, ref optimizer.graph)
            Swag.require(countOf(ref module, 0, .Branch) == (strict ? 1 : 2))
            requireSame(793, ref source, ref module)
        }
    }
}

// A 64-bit quotient can stay nonzero for at most 63 back edges.
// The final turn still increments the byte counter before it exits.
#test
{
    for initial in [190_u64, 191, 192]
    {
        for reverse in [false, true]
        {
            var source: IrModule
            var b     = IrWriter.start(ref source, "shiftCount", .I64, [.I64, .I64, .I64, .I64])
            let head  = b.addBlock()
            let latch = b.addBlock()
            let stop  = b.addBlock()
            let done  = b.addBlock()
            let count = b.integer(.I8, initial)
            let one   = b.integer(.I64, 1)

            // A lower bound of zero allows the loop to continue forever.
            let limit = b.integer(.I64, initial == 190 ? 0 : 1)
            b.jump(head)
            b.begin(head)
            let next = b.op(.Add, .I8, count, b.integer(.I8, 1))
            b.branch(b.op(.LtU, .I8, next, count), stop, latch)
            b.begin(stop)
            b.trap(.Overflow)
            b.begin(latch)
            b.copy(count, next)
            b.copy(0, b.op(.ShrU, .I64, 0, one))
            if reverse
            {
                b.branch(b.op(.LtU, .I64, 0, limit), done, head)
            }
            else
            {
                b.branch(b.op(.LeU, .I64, limit, 0), head, done)
            }

            b.begin(done)
            b.ret(b.op(.ExtendU, .I64, count))
            Swag.require(verifyModule(ref source).isValid())
            var module   = source
            let function = ref module.functions[0]
            var optimizer: Optimizer
            optimizer.graph.build(function)
            discard optimizer.guards.run(function, ref optimizer.graph)
            Swag.require(countOf(ref module, 0, .Branch) == (initial == 191 ? 1 : 2), printFunction(ref module, 0).toString())
            requireSame(871, ref source, ref module)
        }
    }
}

// After zero extension, negative indices start at 2^31. A larger
// exclusive limit would let some through and change the address.
#test
{
    for limit in [0x8000_0000_u64, 0x8000_0001, 0xFFFF_FFFF]
    {
        for bounded in [false, true]
        {
            var source: IrModule
            var b     = IrWriter.start(ref source, "index", .I64, [.I64, .I64, .I64, .I64])
            let bad   = b.addBlock()
            let done  = b.addBlock()
            let mask  = b.integer(.I64, limit)
            let count = bounded ? b.op(.And, .I64, 1, mask) : mask
            let index = b.op(.Truncate, .I32, 0)
            let wide  = b.op(.ExtendS, .I64, index)
            b.branch(b.op(.LeU, .I64, count, wide), bad, done)
            b.begin(bad)
            b.trap(.Bounds)
            b.begin(done)
            // The last definition in the function is not the bound at the check.
            b.emit({op: .Const, type: .I64, dst: count, imm: 4})
            b.ret(wide)
            Swag.require(verifyModule(ref source).isValid())
            var module   = source
            let function = ref module.functions[0]
            var optimizer: Optimizer
            optimizer.graph.build(function)
            discard optimizer.guards.run(function, ref optimizer.graph)
            Swag.require(countOf(ref module, 0, .ExtendU) == (limit == 0x8000_0000 ? 1 : 0))
            Swag.require(countOf(ref module, 0, .Branch) == 1)
            requireSame(237, ref source, ref module)
        }
    }
}

// A bounds check on a narrowed index can send signed underflow to the cold path
// only when the smallest wrapped result already lies outside the collection.
#test
{
    const LastBound = 0x7FFF_FFFD_s64
    for width in [10_s64, LastBound, LastBound + 1]
    {
        var source: IrModule
        var b        = IrWriter.start(ref source, "index", .I64, [.I64, .I64, .I64, .I64])
        let overflow = b.addBlock()
        let range    = b.addBlock()
        let bounds   = b.addBlock()
        let done     = b.addBlock()
        let old      = b.op(.Truncate, .I32, 0)
        let index    = b.op(.Add, .I32, old, b.integer(.I32, -3))
        b.branch(b.op(.LtS, .I32, old, index), overflow, range)
        b.begin(overflow)
        b.trap(.Overflow)
        b.begin(range)
        let wide  = b.op(.ExtendS, .I64, index)
        let count = b.integer(.I64, width)
        b.branch(b.op(.LeU, .I64, count, wide), bounds, done)
        b.begin(bounds)
        b.trap(.Bounds)
        b.begin(done)
        b.ret(wide)
        Swag.require(verifyModule(ref source).isValid())

        var module   = source
        let function = ref module.functions[0]
        var optimizer: Optimizer
        optimizer.graph.build(function)
        discard optimizer.guards.run(function, ref optimizer.graph)
        discard optimizer.cfg.run(function)
        Swag.require(verifyModule(ref module).isValid())
        var narrowed = false
        for ref inst in function.code where inst.op == .LeU and inst.type == .I32
        {
            narrowed = true
        }

        Swag.require(narrowed == (width <= LastBound))
        for value in [0_u64, 2, 3, 12, 13, 0x7FFF_FFFF, 0x8000_0000, 0x8000_0001, 0x8000_0002, 0x8000_0003, 0xFFFF_FFFF]
        {
            var before = IrInterpreter{module: ref source, steps: 100}
            var after  = IrInterpreter{module: ref module, steps: 100}
            let args = [value, 0, 0, 0]
            let expected = before.run(0, args)
            Swag.require(after.run(0, args) == expected and before.trap == after.trap)
        }
    }
}

// The next position of a bucket goes back to the counter and indexes the output.
#test
{
    var source: IrModule
    var b        = IrWriter.start(ref source, "bucket", .I64, [.I64, .I64, .I64, .I64])
    let overflow = b.addBlock()
    let store    = b.addBlock()
    let bad      = b.addBlock()
    let done     = b.addBlock()
    let slot     = b.op(.SlotAddress, .I64, b.slot(4))
    let count    = b.integer(.I64, 8192)
    let old      = b.op(.Truncate, .I32, 0)
    let index    = b.op(.Add, .I32, old, b.integer(.I32, -1))
    b.branch(b.op(.LtS, .I32, old, index), overflow, store)
    b.begin(overflow)
    b.trap(.Overflow)
    b.begin(store)
    b.store(.I32, slot, index)
    let wide = b.op(.ExtendS, .I64, index)
    b.branch(b.op(.LeU, .I64, count, wide), bad, done)
    b.begin(bad)
    b.trap(.Bounds)
    b.begin(done)
    b.ret(wide)
    Swag.require(verifyModule(ref source).isValid())
    var module   = source
    let function = ref module.functions[0]
    var optimizer: Optimizer
    optimizer.graph.build(function)
    discard optimizer.guards.run(function, ref optimizer.graph)
    Swag.require(countOf(ref module, 0, .Add) == 1)
    Swag.require(countOf(ref module, 0, .Branch) == 2)
    requireSame(238, ref source, ref module)
}

// In width - (x - 3), the first subtraction can fail even when the wrapped result would make the second fit.
#test
{
    for width in [0_s64, 60, 0x7FFF_FFFC, 0x7FFF_FFFD, -2]
    {
        checkGap(width, false)
        checkGap(width, true)
        checkGap(width, true, .Difference)
        checkGap(width, true, .Difference, usesSign: true)
        checkGap(width, true, .Sum)
        checkGap(width, true, .Sum, usesSign: true)
    }
}

// A word that fills a register can overflow in either direction.
#test
{
    for width in [0_s64, 60, Swag.S64.Max - 2, -2]
    {
        checkGap(width, true, .Difference, type: .I64)
        checkGap(width, true, .Sum, type: .I64)
    }
}

private enum GapKind
{
    WithOffset
    Difference
    Sum
}

private func checkGap(width: s64, testSign: bool, kind = GapKind.WithOffset, usesSign = false, type = IrType.I32)
{
    var source: IrModule
    var b      = IrWriter.start(ref source, "difference", .I64, [.I64, .I64, .I64, .I64])
    let limit  = b.integer(type, width)
    let zero   = b.integer(type, 0)
    let input  = type == .I64 ? 0_u32 : b.op(.Truncate, type, 0)
    var offset = input
    if kind == .WithOffset
    {
        let first = b.addBlock()
        let next  = b.addBlock()
        offset = b.op(.Add, type, input, b.integer(type, -3))
        b.branch(b.op(.LtS, type, input, offset), first, next)
        b.begin(first)
        b.trap(.Overflow)
        b.begin(next)
    }

    let second = b.addBlock()
    let done   = b.addBlock()
    let isSum  = kind == .Sum
    let gap    = b.op(isSum ? .Add : .Sub, type, limit, offset)
    let left   = b.op(.Xor, type, limit, isSum ? gap : offset)
    let right  = b.op(.Xor, type, isSum ? offset : limit, gap)
    let both   = b.op(.And, type, left, right)
    b.branch(b.op(.LtS, type, both, zero), second, done)
    b.begin(second)
    b.trap(.Bounds)
    b.begin(done)
    if testSign
    {
        let below = b.addBlock()
        let above = b.addBlock()
        let sign  = b.op(.LtS, type, gap, zero)
        b.branch(sign, below, above)
        b.begin(below)
        b.ret(usesSign ? b.op(.ExtendU, .I64, sign) : b.integer(.I64, -1))
        b.begin(above)
    }

    b.ret(type == .I64 ? gap : b.op(.ExtendS, .I64, gap))
    Swag.require(verifyModule(ref source).isValid())
    var module   = source
    let function = ref module.functions[0]
    var optimizer: Optimizer
    optimizer.graph.build(function)
    discard optimizer.guards.run(function, ref optimizer.graph)
    Swag.require(verifyModule(ref module).isValid())
    let merged = kind == .WithOffset and width >= 0 and width <= 0x7FFF_FFFC
    let folded = testSign and not usesSign and width >= 0 and not (isSum and width == 0)
    Swag.require(function.blocks.count == source.functions[0].blocks.count + (merged ? 1 : 0) + (folded ? 1 : 0))
    for x in [0x8000_0000_u64, 0x8000_0002, 0x8000_0003, 0x8000_0004, 0x8000_003F, 0x8000_0040, 0x7FFF_FFFF, 0,
              0x8000_0000_0000_0000, 0x8000_0000_0000_0001, 0x7FFF_FFFF_FFFF_FFFF, 1, 2, 3]
    {
        let args: [4] u64 = [x, 0, 0, 0]
        var before = IrInterpreter{module: ref source, steps: 100}
        var after  = IrInterpreter{module: ref module, steps: 100}
        Swag.require(before.run(0, args) == after.run(0, args))
        Swag.require(before.trap == after.trap)
    }

    requireSame(241, ref source, ref module)
}

// On recursive descent the scanner can share its checked index with its caller.
// The first byte past the end must still stop the scan at the same position.
#test
{
    const Scan = """
        var data: [64] u8
        var pos: s64
        func skip()
        {
            while data[pos] == 32 or data[pos] == 9 or data[pos] == 10 or data[pos] == 13
            {
                pos += 1
            }
        }
        func run(n: s32)->u8
        {
            skip()
            if n == 0 { return data[pos] }
            pos += 1
            let c = run(n - 1)
            skip()
            pos += 1
            skip()
            return c ^ data[pos]
        }
        """
    let program = optimized(Scan, #curlocation)
    for ref inst in program.module.functions[program.run].code where inst.op == .Call
    {
        Swag.require(inst.a == program.run, printFunction(ref program.module, program.run).toString())
    }

    expectOutput(Format.toString("%\n#main { pos = 60\n data[61] = 32\n data[62] = 1\n data[63] = 42\n Swag.print(run(1)) }", Scan), "43")
    expectTrap(Format.toString("%\n#main { pos = 62\n data[63] = 9\n Swag.print(run(1)) }", Scan), .Bounds, 5, 16)
}

// A constant product can use low bits without moving its read across an assignment.
#test
{
    for shared in [false, true]
    {
        var source: IrModule
        var b      = IrWriter.start(ref source, "low", .I64, [.I64, .I64, .I64, .I64])
        let factor = b.value(.I64)
        let amount = b.integer(.I64, 0x61C8_8646_80B5_83EB)
        b.copy(factor, 0)
        let product = b.op(.Mul, .I64, factor, amount)
        b.copy(factor, 1)
        let low    = b.op(.Truncate, .I32, product)
        let result = b.op(.Xor, .I64, b.op(.ExtendU, .I64, low), shared ? product : factor)
        b.ret(result)
        var module   = source
        let function = ref module.functions[0]
        var graph: FlowGraph
        graph.build(function)
        var products: ProductNarrower
        Swag.require(products.run(function, ref graph) != shared)
        Swag.require(verifyModule(ref module).isValid())
        requireSame(241, ref source, ref module)
    }
}

// Clearing one bit each turn bounds how many times a count can increase.
#test
{
    const Walk = """
        func run(input: %)->s32
        {
        var n = input
        var count = Swag.S32.Max - %
        while n != 0
        {
            n &= n - 1
            count += 1
        }
        return count
        }
        """
    for width in [32, 64]
    {
        let type = width == 32 ? "u32" : "u64"
        let bits = width == 32 ? "Swag.U32.Max" : "Swag.U64.Max"
        let safe = Format.toString(Walk, type, width)
        requireStops(safe, 0)
        expectOutput(Format.toString("%\n#main { Swag.print(run(%)) }", safe, bits), "2147483647")

        let overflow = Format.toString(Walk, type, width - 1)
        requireStops(overflow, 1)
        expectTrap(Format.toString("%\n#main { Swag.print(run(%)) }", overflow, bits), .Overflow, 8, 11)
    }
}

// A truncation can take a narrow sum, while an additional wide read keeps the original width.
#test
{
    for extension in [IrOp.ExtendU, IrOp.ExtendS]
    {
        for shared in [false, true]
        {
            var source: IrModule
            var b     = IrWriter.start(ref source, "low", .I64, [.I64, .I64, .I64, .I64])
            let x     = b.op(extension, .I64, b.op(.Truncate, .I16, 0))
            let y     = b.op(extension, .I64, b.op(.Truncate, .I8, 1))
            let z     = b.op(extension, .I64, b.op(.Truncate, .I16, 2))
            let first = b.op(.Add, .I64, x, y)
            let sum   = b.op(.Add, .I64, first, z)
            let low   = b.op(.Truncate, .I32, sum)
            let value = b.op(.ExtendU, .I64, low)
            b.ret(shared ? b.op(.Xor, .I64, value, first) : value)
            var module   = source
            let function = ref module.functions[0]
            var graph: FlowGraph
            graph.build(function)
            var products: ProductNarrower
            Swag.require(products.run(function, ref graph) != shared)
            Swag.require(verifyModule(ref module).isValid())
            Swag.require(function.values[sum] == (shared ? IrType.I64 : .I32))
            requireSame(241, ref source, ref module)
        }
    }
}

// A short range bounds both parts of the radix update. The original loop
// still reports the first overflowing operation on a longer range.
#test
{
    const Digits = """
        func run(data: [*] const u8, count: u64)->s64
        {
            var value = 0_s64
            var index = data[0] == '-' ? 1_u64 : 0_u64
            while index < count
            {
                value = value * 10 + (cast(s64, data[index]) - '0')
                index += 1
            }
            return value
        }
        """
    let program = optimized(Digits, #curlocation)
    let function = ref program.module.functions[program.run]
    var bounded: bool
    for ref it in function.code where it.op == .LtU and it.a == 1
    {
        for ref limit in function.code where limit.op == .Const and limit.dst == it.b and limit.imm == 17
        {
            bounded = true
        }
    }

    Swag.require(bounded, printFunction(ref program.module, program.run).toString())
    Swag.require(countOf(ref program.module, program.run, .Trap) == 2)
    expectOutput(Format.toString("%\n#main { let data = \"1234567890123456\"\nSwag.print(run(cast([*] const u8, data.buffer), data.count)) }", Digits), "1234567890123456")
    expectOutput(Format.toString("%\n#main { let data = \"-3223372036854775808\"\nSwag.print(run(cast([*] const u8, data.buffer), data.count)) }", Digits), "3223372036854775808")
    expectTrap(Format.toString("%\n#main { let data = \"9223372036854775808\"\nSwag.print(run(cast([*] const u8, data.buffer), data.count)) }", Digits), .Overflow, 7, 28)
    expectTrap(Format.toString("%\n#main { let data = \"9999999999999999999\"\nSwag.print(run(cast([*] const u8, data.buffer), data.count)) }", Digits), .Overflow, 7, 23)
}

// A smaller lane times a nonnegative quotient cannot reach the positive dividend.
#test
{
    const Access = """
        func run(data: [..] const u8, width, index: u64)->u8
        {
            if data.count == 0 or index >= width { return 7 }
            return data[index * (data.count / width)]
        }
        """
    let bounded = optimized(Access, #curlocation)
    for ref it in bounded.module.functions[bounded.run].code where it.op == .Trap
    {
        Swag.require(it.imm != cast(u64, IrTrap.Bounds), printFunction(ref bounded.module, bounded.run).toString())
    }

    expectOutput(Format.toString("%\n#main { Swag.print(run([10, 11, 12, 13, 14], 2, 1)) }", Access), "12")
    expectOutput(Format.toString("%\n#main { Swag.print(run([10, 11, 12], 4, 3)) }", Access), "10")

    const Empty = """
        func run(data: [..] const u8, width, index: u64)->u8
        {
            if index >= width { return 7 }
            return data[index * (data.count / width)]
        }
        """
    expectTrap(Format.toString("%\n#main { var data: [1] u8\n Swag.print(run(data[0 until 0], 2, 1)) }", Empty), .Bounds, 4, 17)

    const Signed = """
        func run(data: [5] u8, width, index: s64)->u8
        {
            if index >= width { return 7 }
            return data[index * (5_s64 / width)]
        }
        """
    expectTrap(Format.toString("%\n#main { Swag.print(run([1, 2, 3, 4, 5], 2, -1)) }", Signed), .Bounds, 4, 17)
}

// Widths that double below a power of two split the array into complete pairs of rows.
#test
{
    const Walk = """
        func run(data: [64] u8)->u64
        {
            var total = 0_u64
            var width = %_s64
            while width < %
            {
                var pos = %_s64
                while pos < %
                {
                    for k in %
                    {
                        let left = data[pos + k]
                        let right = data[pos + k + width]
                        total += cast(u64, left) + cast(u64, right)
                    }
                    pos += % * width
                }
                width *= 2
            }
            return total
        }
        """
    const Call = "\n#main { var data: [64] u8\n data[63] = 3\n Swag.print(run(data)) }"
    for start in [1, 4]
    {
        let source  = Format.toString(Walk, start, 64, 0, 64, "width", 2)
        let bounded = optimized(source, #curlocation)
        for ref it in bounded.module.functions[bounded.run].code where it.op == .Trap
        {
            Swag.require(it.imm != cast(u64, IrTrap.Bounds), printFunction(ref bounded.module, bounded.run).toString())
        }

        expectOutput(Format.toString("%\n%", source, Call), start == 1 ? "18" : "12")
    }

    expectTrap(Format.toString("%\n%", Format.toString(Walk, 3, 64, 0, 64, "width", 2), Call), .Bounds, 13, 34)
    expectTrap(Format.toString("%\n%", Format.toString(Walk, 1, 64, 1, 64, "width", 2), Call), .Bounds, 13, 34)
    expectTrap(Format.toString("%\n%", Format.toString(Walk, 1, 64, 0, 64, "width", 3), Call), .Bounds, 13, 34)
    expectTrap(Format.toString("%\n%", Format.toString(Walk, 1, 128, 0, 64, "width", 2), Call), .Bounds, 13, 34)
    expectTrap(Format.toString("%\n%", Format.toString(Walk, 1, 64, 0, 128, "width", 2), Call), .Bounds, 12, 33)
    expectTrap(Format.toString("%\n%", Format.toString(Walk, 1, 64, 0, 64, "width + 1", 2), Call), .Bounds, 13, 34)
}

// A wrapping shift can bring zero back into the loop below a large unsigned limit.
#test
{
    const Wrap = """
        func run()->u64
        {
            var width = 1_u64 << 62
            var count = 0_u64
            while width < 0xFFFF_FFFF_FFFF_FFFF_u64
            {
                if width == 0 { return count }
                if count == 3 { return 7 }
                count += 1
                width <<= #wrap 1
            }
            return 8
        }
        #main { Swag.print(run()) }
        """
    expectOutput(Wrap, "2")
}


// The selector restricts the signed word read from the same record. A jump
// cannot read the large or negative words that are only used by another case.
#test
{
    const Walk = """
        #global #[Swag.Safety(.BoundCheck, false)]
        #global #[Swag.Safety(.Overflow, false)]

        struct Record
        {
            kind: u8
            jump, word: s32
            pad: u32
        }

        const Records: [5] Record = [{0, 3, 0, 0}, {1, 1000, 1000, 0}, {0, 4, 0, 0}, {1, -700, -7, 0}, {2, -400, 27, 0}]

        #[Swag.NoInline]
        func run(index: u64, total: *s64)->s64
        {
            if index >= Records.count { return 45 }
            let record = Records[index]
            if record.kind == 0
            {
                deref total = deref total + record.jump
                return deref total
            }

            return record.word
        }
        """
    expectOutput(Format.toString("%\n#main { var total = 0_s64\nSwag.print(run(0, ref total), \" \", run(3, ref total), \" \", run(4, ref total), \" \", run(5, ref total)) }", Walk), "3 -7 27 45")
}


// An instruction can still leave the table even when its selector is known.
#test
{
    const Walk = """
        struct Entry { kind: u8, word: s32 }
        const Entries: [2] Entry = [{0, 3}, {1, -7}]
        func run(skip: bool)->s64
        {
            var index = skip ? 0_u64 : 1_u64
            for
            {
                let entry = Entries[index]
                if entry.kind != 0 { return entry.word }
                index += cast(u64, entry.word)
            }

            return 0
        }
        """
    expectOutput(Format.toString("%\n#main { Swag.print(run(false)) }", Walk), "-7")
    expectTrap(Format.toString("%\n#main { Swag.print(run(true)) }", Walk), .Bounds, 8, 29)
}

// Base-128 groups of lengths one to ten exercise every early exit and the residual loop.
// A shorter shift overlaps adjacent groups and must not trigger this optimization.
#test
{
    const Groups = """
        var bytes: [64] u8

        func read(at: *u64)->u64
        {
            var i = deref at
            var value = 0_u64
            var shift = 0_u32
            while bytes[i] & 128
            {
                value |= cast(u64, bytes[i] & 127) << shift
                i += 1
                shift += %
            }

            value |= cast(u64, bytes[i]) << shift
            deref at = i + 1
            return value
        }

        func run(end: u64)->u64
        {
            if end > 64 { return 0 }
            var at = 0_u64
            var sum = 0_u64
            while at < end
            {
                let n = read(ref at)
                sum = sum * #wrap 31 + #wrap n
            }

            return sum
        }
        """
    const Fill   = """
        #main
        {
            var end = 0_u64
            for length in 10
            {
                for _ in length
                {
                    bytes[end] = cast(u8, 128 + (end * 13 + 19) % 128)
                    end += 1
                }

                bytes[end] = length == 9 ? 1 : cast(u8, (end * 23 + 7) % 128)
                end += 1
            }

            Swag.print(run(end))
        }
        """
    let source  = Format.toString(Groups, 7)
    let program = optimized(source, #curlocation)
    Swag.require(countOf(ref program.module, program.run, .Shl) > 2)
    let overlaps = optimized(Format.toString(Groups, 6), #curlocation)
    Swag.require(countOf(ref overlaps.module, overlaps.run, .Shl) <= 2)
    for checked in [true, false]
    {
        expectOutput(Format.toString("%\n%", source, Fill), "885946565504097777", {safety: {bounds: checked, overflow: checked}})
    }

    expectTrap(Format.toString("%\n#main { bytes[63] = 128\n Swag.print(run(64)) }", source), .Bounds, 8, 17)
    expectTrap(Format.toString("%\n#main { for i in 10 { bytes[i] = 128 }\n Swag.print(run(11)) }", source), .BadShift, 15, 34)
}

// A selector can identify one field value when the records in its arm agree.
// A different value or an unbounded index still needs the actual load.
#test
{
    const Pick = """
        struct Entry { tag, value: s32 }
        const Entries: [4] Entry = [{1, 29}, {2, 91}, {1, %}, {3, 73}]
        func run(index: u64)->s32
        {
            if Entries[index].tag == 1
            {
                return Entries[index].value
            }

            return 17
        }
        """
    let source  = Format.toString(Pick, 29)
    let folded  = optimized(source, #curlocation, marksConstants: true)
    let varied  = optimized(Format.toString(Pick, 31), #curlocation, marksConstants: true)
    let raw     = optimized(Format.toString("#global #[Swag.Safety(.BoundCheck, false)]\n%", source), #curlocation, marksConstants: true)
    Swag.require(countOf(ref folded.module, folded.run, .Load) == 1, printFunction(ref folded.module, folded.run).toString())
    Swag.require(countOf(ref varied.module, varied.run, .Load) == 2)
    Swag.require(countOf(ref raw.module, raw.run, .Load) == 2)
    requireStops(source, 1)
    expectOutput(Format.toString("%\n#main { Swag.print(run(0), run(1), run(2), run(3)) }", source), "29172917")
    expectOutput(Format.toString("%\n#main { Swag.print(run(2)) }", Format.toString(Pick, 31)), "31")
}

// A complete rectangular fill bounds both operands of each decreasing update.
// When the fill admits a larger magnitude, overflow must still be reported.
#test
{
    const Relax = """
        const Rows = 24
        const Columns = 64
        const Far = %
        var table: [Rows][Columns] s32
        func run()->s32
        {
            for i in Rows
            {
                for j in Columns
                {
                    table[i][j] = i == j ? 0 : (i + j) & 7 == 0 ? 1 : Far
                }
            }

            for k in Rows
            {
                for i in Rows
                {
                    let distance = table[i][k]
                    for j in Columns
                    {
                        let proposed = distance + table[k][j]
                        if proposed < table[i][j]
                        {
                            table[i][j] = proposed
                        }
                    }
                }
            }

            return table[2][22]
        }
        """

    let small = Format.toString(Relax, 1000000)
    let large = Format.toString(Relax, 1500000000)
    let below = Format.toString(Relax, -1500000000)
    requireStops(small, 0)
    expectOutput(Format.toString("%\n#main { Swag.print(run()) }", small), "1")
    expectTrap(Format.toString("%\n#main { Swag.print(run()) }", large), .Overflow, 22, 41)
    expectTrap(Format.toString("%\n#main { Swag.print(run()) }", below), .Overflow, 22, 41)
}

// A prefix of nonnegative increments gives a bounded nonnegative difference.
// A prefix that can overflow must still stop before writing the failed turn.
#test
{
    const Prefix = """
        const Count = 128
        const Step = %
        var sizes: [Count] s32
        var ends:  [Count + 1] s32
        func run()->s64
        {
            for i in Count
            {
                sizes[i] = Step + cast(s32, i & 3)
                if i & 7 == 7
                {
                    sizes[i] = -sizes[i]
                }
            }

            var total = 0_s64
            ends[0] = 0
            for i in 1 to Count
            {
                ends[i] = ends[i - 1] + Swag.abs(sizes[i - 1]) + 1
                var j = i
                while j > 0
                {
                    j -= 1
                    let empty = 95 - (ends[i] - ends[j])
                    if empty < 0
                    {
                        break
                    }

                    total = total + #wrap (empty * empty)
                }
            }

            return total
        }
        """

    let small = Format.toString(Prefix, 4)
    let large = Format.toString(Prefix, 1000000000)
    requireStops(small, 1)
    expectOutput(Format.toString("%\n#main { Swag.print(run()) }", small), "4945222")
    expectTrap(Format.toString("%\n#main { Swag.print(run()) }", large), .Overflow, 20, 31)
}

// A checked relative copy can use one span test and an additional lower
// bound. The checked loop must still do the writes before a later failure.
#test
{
    var source: IrModule
    source.data.resize(64)
    source.data[0] = 23
    var read = IrWriter.start(ref source, "read", .I64, [.I64])
    let data = read.op(.GlobalAddress, .I64, imm: 0)
    read.ret(read.op(.ExtendU, .I64, read.op(.Load, .I8, read.op(.Add, .I64, data, 0))))

    var b        = IrWriter.start(ref source, "copy", .I64, [.I64, .I64, .I64])
    let header   = b.addBlock()
    let check    = b.addBlock()
    let subtract = b.addBlock()
    let lower    = b.addBlock()
    let copy     = b.addBlock()
    let done     = b.addBlock()
    let overflow = b.addBlock()
    let bounds   = b.addBlock()
    let zero     = b.integer(.I64, 0)
    let one      = b.integer(.I64, 1)
    let limit    = b.integer(.I64, 64)
    let index    = b.value(.I64)
    let bytes    = b.op(.GlobalAddress, .I64, imm: 0)
    b.copy(index, zero)
    b.jump(header)
    b.begin(header)
    let into  = b.op(.Add, .I64, 0, index)
    let left  = b.op(.Xor, .I64, 0, into)
    let right = b.op(.Xor, .I64, index, into)
    let sign  = b.op(.And, .I64, left, right)
    b.branch(b.op(.LtS, .I64, sign, zero), overflow, check)
    b.begin(check)
    b.branch(b.op(.LeU, .I64, limit, into), bounds, subtract)
    b.begin(subtract)
    let from  = b.op(.Sub, .I64, into, 1)
    let diff  = b.op(.Xor, .I64, into, 1)
    let above = b.op(.Xor, .I64, into, from)
    let lost  = b.op(.And, .I64, diff, above)
    b.branch(b.op(.LtS, .I64, lost, zero), overflow, lower)
    b.begin(lower)
    b.branch(b.op(.LeU, .I64, limit, from), bounds, copy)
    b.begin(copy)
    let item = b.op(.Load, .I8, b.op(.Add, .I64, bytes, from))
    b.store(.I8, b.op(.Add, .I64, bytes, into), item)
    let next = b.op(.Add, .I64, index, one)
    b.copy(index, next)
    b.branch(b.op(.LtS, .I64, next, 2), header, done)
    b.begin(done)
    b.ret(index)
    b.begin(overflow)
    b.trap(.Overflow)
    b.begin(bounds)
    b.trap(.Bounds)
    Swag.require(verifyModule(ref source).isValid())

    var module   = source
    let function = ref module.functions[b.index]
    var optimizer: Optimizer
    optimizer.graph.build(function)
    optimizer.graph.findLoops()
    Swag.require(optimizer.safeLoops.run(function, ref optimizer.graph))
    discard optimizer.cfg.run(function)
    Swag.require(verifyModule(ref module).isValid())
    Swag.require(countOf(ref module, b.index, .Store) == 2)

    let signedMin = 0x8000_0000_0000_0000_u64
    for start in [0_u64, 1, 62, 63, 64, Swag.U64.Max]
    {
        for distance in [0_u64, 1, 63, 64, signedMin, Swag.U64.Max]
        {
            for count in [0_u64, 1, 2, 63, 64, 65, signedMin, Swag.U64.Max]
            {
                var before = IrInterpreter{module: ref source, steps: 3000}
                var after  = IrInterpreter{module: ref module, steps: 3000}
                let args   = [start, distance, count]
                let first  = before.run(b.index, args)
                let last   = after.run(b.index, args)
                Swag.require(first == last and before.trap == after.trap and before.trap != GaveUp)
                for i in 64_u64
                {
                    Swag.require(before.run(read.index, [i]) == after.run(read.index, [i]))
                }
            }
        }
    }
}
