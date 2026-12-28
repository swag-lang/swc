using Core

// Warnings, the attribute that changes their level, and conversions that depend on their place.

#test
{
    let source =
        """
            func a()->s32 { return 1
                let b = 2
                return b }
            #[Swag.Warning("all", .Disable)]
            func c()->s32 { return 1
                let b = 2
                return b }
            #[Swag.Warning("all", .Disable), Swag.Warning("sema_warn_unreachable_code", .Error)]
            func d()->s32 { return 1
                let b = 2
                return b }
            #warning("size ", 4)
            #test { Swag.assert(a() == 1) }
            """
    let expected =
        """
            12:1 sema_warn_compiler_warning: compile-time warning: size 4
            2:5 sema_warn_unreachable_code: unreachable code; [help] remove it, or move it before the statement that stops the flow
            1:17 sema_note_flow_stops_here: the flow of the block stops here
            10:5 sema_warn_unreachable_code: unreachable code; [help] remove it, or move it before the statement that stops the flow
            9:17 sema_note_flow_stops_here: the flow of the block stops here
            13:14 sema_warn_assert_in_test: 'Swag.assert' states a program invariant, which a safety setting can remove; [help] state what the test verifies with 'Swag.require', or with 'Swag.check' to let it go on
            """
    expectMessages(source, expected)
}

// A switch or an `if` that can be passed, and a loop, are not the end of a block.
#test
{
    let source =
        """
            func a(x: s32)->s32
            {
                switch x
                {
                case 1: return 1
                case 2: return 2
                }
                return 0
            }
            func b(x: s32)->s32
            {
                if x == 1 { return 1 }
                return 0
            }
            func c()->s32
            {
                scope(Out) { for { break to Out } }
                return 3
            }
            #main { Swag.print(a(1), a(3), b(1), b(2), c()) }
            """
    expectOutput(source, "10103")
}

// A number is a condition and an initial value, not the result of a function that returns a `bool`.
#test
{
    let source =
        """
            func a(x: s32)->bool { return x }
            func b(p: *u8) { discard p }
            func c(p: maybe *u8) { Swag.assert(p != null)
                b(p)
                defer b(p) }
            func d(x: bool = "no") { discard x }
            enum E: s32 { A = 1 }
            const F = cast(E, 2_s32)
            func g(x: f32) { discard x + #prom 1 }
            """
    let expected =
        """
            8:11 sema_err_cannot_cast: cannot cast from 's32' to 'E'
            1:31 sema_err_cannot_cast: return value has type 's32', but function 'a' returns 'bool'
            1:31 sema_note_cast_explicit: consider an explicit cast if this conversion is intentional
            5:13 sema_err_cannot_cast: argument 1 for call to 'b' has type 'maybe *u8', but parameter 'p' needs '*u8'
            2:8 sema_note_parameter_declared_here: parameter 'p' of 'b' is declared here
            6:18 sema_err_cannot_cast: cannot cast from 'string' to 'bool'
            9:30 sema_err_modifier_only_integer: modifier '#prom' needs an integer type, found 'f32'
            """
    expectMessages(source, expected)
}

// Without its check, an assertion runs nothing, and still proves what follows.
#test
{
    let source =
        """
            var calls = 0
            func count(x: bool)->bool { calls += 1
                return x }
            func size(p: maybe *s32)->s32 { Swag.assert(p != null)
                return deref p }
            #main { var x = 5
                Swag.assert(count(false))
                Swag.print(calls, size(ref x)) }
            """
    expectOutput(source, "05", {safety: {asserts: false}})
}

#test
{
    let file = SourceFile.fromText("test.swg", "func f()->s32 => 1\n#test { Swag.require(f() == \"a\") }\n")
    var unit: SyntaxUnit
    unit.parse(ref file)
    let sources = [LoweringSource{ref file, ref unit}]
    let result  = lowerSources(sources, {hasTests: false})
    Swag.require(result.errorCount == 0 and result.entries.isEmpty())
}

// The private name of a source comes before what the other sources declare.
#test
{
    let first  = SourceFile.fromText("first.swg", "namespace A { const X = 1 }\n")
    let second = SourceFile.fromText("second.swg", "#global private\nconst A = 5\nfunc f()->bool => cast(bool, A)\n#main { Swag.require(f()) }\n")
    var units: [2] SyntaxUnit
    units[0].parse(ref first)
    units[1].parse(ref second)
    let sources = [LoweringSource{ref first, ref units[0]}, LoweringSource{ref second, ref units[1]}]
    let result  = lowerSources(sources)
    Swag.require(result.errorCount == 0)
}

// A function without a return type that calls itself is a cycle of one link.
#test
{
    let file = SourceFile.fromText("test.swg", "func f() => f()\n#main { f() }\n")
    var unit: SyntaxUnit
    unit.parse(ref file)
    discard lowerSources([LoweringSource{ref file, ref unit}])
    var found = false
    for ref item in unit.diagnostics.items where item.id == .SemaErrCyclicDependency
    {
        found = Utf8.contains(cast([..] const u8, item.message.toString()), "f -> f")
    }

    Swag.require(found)
}
