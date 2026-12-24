#global private

using Core

// Removes the tests of random functions that can be proven, and compares what stops them, or what they return.
#test
{
    const Inputs = 24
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
        var dice = IrDice{seed}
        for Inputs
        {
            let args   = IrGuardRandomizer.arguments(ref dice)
            var first  = IrInterpreter{module: ref source, steps: 20000}
            var last   = IrInterpreter{module: ref module, steps: 20000}
            let wanted = first.run(0, args)
            let found  = last.run(0, args)
            if wanted != found or first.trap != last.trap
            {
                Console.println("seed ", seed, " (", args[0], ", ", args[1], ", ", args[2], ", ", args[3], "): trap ", first.trap, " became ", last.trap)
                Swag.require(false)
            }
        }
    }

    Swag.require(removed > 1000)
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

// Returns how many tests the function `run` of a source keeps.
private func stopsOf(source: string, caller: Swag.SourceCodeLocation)->u32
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

    for ref function in program.module.functions where function.name == "run"
    {
        function.isKept = true
    }

    optimizeModule(ref program.module, .Full)
    for ref function, i in program.module.functions where function.name == "run"
    {
        return countOf(ref program.module, cast(u32, i), .Trap)
    }

    Swag.require(false)
    return 0
}

private func requireStops(source: string, count: u32, caller = #callerlocation)
{
    let found = stopsOf(source, caller)
    if found != count
    {
        Swag.panic(Format.toString("% tests stay instead of %", found, count), caller)
    }
}

// The test of a loop is the one of its index.
#test
{
    requireStops("func run(a: [..] u32)->u32 { var t = 0_u32; for i in a.count { t ^= a[i] }; return t }", 0)
    requireStops("func run(a: [..] u32)->u32 { var t = 0_u32; var i = 0_u64; while i < a.count { t ^= a[i]; i += 1 }; return t }", 0)
    requireStops("func run(a: [..] u32)->u32 { var t = 0_u32; var i = a.count; while i > 0 { i -= 1; t ^= a[i] }; return t }", 0)
    requireStops("func run(a: [..] u32)->u32 { var t = 0_u32; for i in 1 until a.count { t ^= a[i] ^ a[i - 1] }; return t }", 0)
    requireStops("func run(a: [..] u32)->u32 { var t = 0_u32; for i in a.count / 2 { t ^= a[i] }; return t }", 0)

    // One turn too many, or a first index before the collection.
    let one = "func run(a: [..] u32)->u32\n{ var t = 0_u32\n for i in 0 to a.count { t ^= a[i] }\n return t }\n#main { var a: [3] u32; Swag.print(run(a)) }"
    requireStops(one, 1)
    expectTrap(one, .Bounds, 3, 33)
    let last = "func run(a: [..] u32)->u32\n{ var t = 0_u32\n for i in a.count { t ^= a[i + 1] }\n return t }\n#main { var a: [3] u32; Swag.print(run(a)) }"
    requireStops(last, 1)
    expectTrap(last, .Bounds, 3, 28)
    let below = "func run(a: [..] u32)->u32\n{ var t = 0_u32\n for i in a.count { t ^= a[i - 1] }\n return t }\n#main { var a: [3] u32; Swag.print(run(a)) }"
    expectTrap(below, .Overflow, 3, 30)
}

// Two equal counts share their proof, and one that is at least as large does too.
#test
{
    requireStops("func run(a, b: [..] f32)->f32 { if a.count != b.count { return 0 }; var t = 0.0; for i in a.count { t += a[i] * b[i] }; return t }", 0)
    requireStops("func run(a, b: [..] f32)->f32 { if a.count > b.count { return 0 }; var t = 0.0; for i in a.count { t += a[i] * b[i] }; return t }", 0)
    requireStops("func run(a, b: [..] f32)->f32 { var t = 0.0; for i in Swag.min(a.count, b.count) { t += a[i] * b[i] }; return t }", 0)

    // The test is the wrong way.
    let source = "func run(a, b: [..] f32)->f32\n{ if a.count < b.count { return 0 }\n var t = 0.0\n for i in a.count { t += a[i] * b[i] }\n return t }\n#main { var a: [3] f32; var b: [2] f32; Swag.print(run(a, b)) }"
    expectTrap(source, .Bounds, 4, 35)
}

// A counter that its loop bounds does not overflow, and neither does what is computed from it.
#test
{
    requireStops("var g: [4096] u32\nfunc run()->u32 { var t = 0_u32; for i in 64 { for j in 64 { t ^= g[i * 64 + j] } }; return t }", 0)
    requireStops("func run(n: u8)->u32 { var t = 0_u32; for i in n { t += cast(u32, i) * 300 }; return t }", 1)
    requireStops("func run(a: [..] u32)->u32 { var t = 0_u32; for i in a.count { let k = cast(s32, i & 0xFF); t ^= a[i] ^ cast(u32, k * 3 + 1) }; return t }", 0)

    // One more line goes out of the array, then one more bit out of the type.
    let line = "var g: [4096] u32\nfunc run()->u32\n{ var t = 0_u32\n for i in 65 { for j in 64 { t ^= g[i * 64 + j] } }\n return t }\n#main { Swag.print(run()) }"
    requireStops(line, 1)
    expectTrap(line, .Bounds, 4, 37)
    let wide = "func run(n: s32)->s32\n{ var t = 0\n for i in n { t = i * 65536 }\n return t }\n#main { Swag.print(run(32769)) }"
    requireStops(wide, 2)     // The number of turns is tested too
    expectTrap(wide, .Overflow, 3, 21)
}

// Conversions keep the numbers that fit, and their sign.
#test
{
    requireStops("func run(x: u32)->u8 => cast(u8, x & 0xFF)", 0)
    requireStops("func run(x: u32)->u8 => cast(u8, x % 256)", 0)
    requireStops("func run(x: s32)->u8 { if x < 0 or x > 255 { return 0 }; return cast(u8, x) }", 0)
    requireStops("func run(x: s8)->s8 { if x < -128 + 1 { return 0 }; return -x }", 0)
    requireStops("func run(x: u32)->u8 => cast(u8, x & 0x1FF)", 1)
    requireStops("func run(x: s32)->u8 { if x > 255 { return 0 }; return cast(u8, x) }", 1)
    expectTrap("func run(x: s32)->u8 { if x > 255 { return 0 }; return cast(u8, x) }\n#main { Swag.print(run(-1)) }", .Overflow, 1, 56)
    expectTrap("func run(x: u32)->u8 => cast(u8, x % 257)\n#main { Swag.print(run(256)) }", .Overflow, 1, 25)
}

// The middle of two indices is before the last one. Their sum can still overflow.
#test
{
    let search = "func run(a: [..] u32)->u64 { var lo = 0_u64; var hi = a.count; while lo < hi { let m = (lo + hi) / 2; if a[m] < 5 { lo = m + 1 } else { hi = m } }; return lo }"
    requireStops(search, 1)
    let wrong = "func run(a: [..] u32)->u64\n{ var lo = 0_u64; var hi = a.count\n while lo <= hi { let m = (lo + hi) / 2\n if a[m] < 5 { lo = m + 1 } else { hi = m - 1 } }\n return lo }\n#main { var a: [3] u32; Swag.print(run(a)) }"
    expectTrap(wrong, .Bounds, 4, 7)
}

// Counters that go to the end of their type.
#test
{
    let up = "func run(n: u8)->u32\n{ var t = 0_u32; var i = 250_u8\n while i <= n { t += 1\n i += 1 }\n return t }\n#main { Swag.print(run(255)) }"
    expectTrap(up, .Overflow, 4, 4)
    let down = "func run(n: s8)->u32\n{ var t = 0_u32; var i = -120_s8\n while i >= n { t += 1\n i -= 1 }\n return t }\n#main { Swag.print(run(-128)) }"
    expectTrap(down, .Overflow, 4, 4)
    requireStops("func run(n: u8)->u32 { var t = 0_u32; var i = 0_u8; while i < n { t ^= 1; i += 1 }; return t }", 0)
    requireStops("func run(n: s8)->u32 { var t = 0_u32; var i = 0_s8; while i > n { t ^= 1; i -= 1 }; return t }", 0)
}

// A test that follows from the one before it, and one that only looks like it.
#test
{
    requireStops("func run(a: [..] u32, i: u64)->u32 { if i + 1 < a.count { return a[i] ^ a[i + 1] }; return 0 }", 1)
    requireStops("func run(a: [..] u32, i: u64)->u32 => a[i] ^ a[i]", 1)
    requireStops("func run(a: [..] u32, i, j: u64)->u32 => i <= j ? a[j] ^ a[i] : 0", 1)
    requireStops("func run(a: [..] u32, i, j: u64)->u32 => i >= j ? a[j] ^ a[i] : 0", 2)
    requireStops("func run(p: maybe *u32)->u32 { if p { return deref p }; return 0 }", 0)
}
