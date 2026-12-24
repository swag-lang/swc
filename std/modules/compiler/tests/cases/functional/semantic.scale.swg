#global private

using Core

// Long conditions, and names that many functions have, take a time that grows as their length does.

// Number of functions from which the ones that a call can choose are found by their first parameter.
private const ManyFunctions = 40_u32

// Returns the time that checking a program took, in microseconds.
private func timeOf(source: string)->u64
{
    var watch: Time.Stopwatch
    watch.start()
    let file = SourceFile.fromText("test.swg", source)
    var unit: SyntaxUnit
    unit.parse(ref file)
    let sources = [LoweringSource{ref file, ref unit}]
    let program = lowerSources(sources)
    Swag.require(program.errorCount == 0 and unit.diagnostics.items.isEmpty())
    return watch.elapsedMicroseconds()
}

// Checks that eight times as many items do not take much more than eight times as long. The machine can be busy with
// something else, so the shortest times of several tries are compared.
private func expectLinear(short, long: string, caller = #callerlocation)
{
    const MostTries  = 10
    const MostGrowth = 24_u64
    var first  = Swag.U64.Max
    var second = Swag.U64.Max
    for MostTries
    {
        first  = Math.min(first, timeOf(short))
        second = Math.min(second, timeOf(long))
        if second < first * MostGrowth
        {
            return
        }
    }

    Swag.panic(Format.toString("% us, then % us", first, second), caller)
}

private func makeCondition(count: u32)->String
{
    var result = String.from("struct Holder\n{\n")
    for i in count
    {
        result.appendFormat("    p%: maybe *s32\n", i)
    }

    result.append("}\n\nfunc test(holder: *Holder)->bool => ")
    for i in count
    {
        result.appendFormat("%holder.p% != null", i == 0 ? "" : " and ", i)
    }

    result.append("\n#main {}\n")
    return result
}

private func makeOverloads(count: u32)->String
{
    var result: String
    for i in count
    {
        result.appendFormat("struct T% { x: s32 }\nfunc f(v: *const T%, k: s32)->s32 => v.x + k\n", i, i)
    }

    result.append("#main\n{\n")
    for i in count
    {
        result.appendFormat("    var v%: T%\n    discard f(ref v%, 1)\n", i, i, i)
    }

    result.append("}\n")
    return result
}

#test
{
    expectLinear(makeCondition(100), makeCondition(800))
}

#test
{
    expectLinear(makeOverloads(500), makeOverloads(4000))
}

// Each value is read by its name, no two can be the same, and an array has one element for each. No time is compared:
// the machine can be busy.
private func makeEnum(count: u32)->String
{
    var result = String.from("#[Swag.NoDuplicate]\nenum Many\n{\n    v0\n")
    for i in 1 until count
    {
        result.appendFormat("    v% = cast(s32, v%) + 1\n", i, i - 1)
    }

    result.append("}\n\nvar values: [Many] u8\n\n#main {}\n")
    return result
}

#test
{
    discard timeOf(makeEnum(40000))
}

// Returns a program where `f` has many functions that no call here is for, then `rest`.
private func withMany(rest: string)->String
{
    var result: String
    for i in ManyFunctions
    {
        result.appendFormat("struct Q% { x: s32 }; func f(_: *const Q%)->s32 => 200\n", i, i)
    }

    result.append(rest)
    return result
}

// The same function is chosen in a long list as in a short one: one that a conversion reaches, one that is generic, one
// that takes a value to move, or one that another argument decides.
#test
{
    const Program = """
        struct Base { a: s32 }
        struct Derived { using base: Base; b: s32 }
        struct Same { x: s32 }
        struct Given { x: s32 }
        impl Given
        {
            #[Swag.Implicit]
            mtd opSet(value: s32) { .x = value }
        }
        struct Plain { x: f32 }
        struct Moved { x: f64 }

        func f(_: Base)->s32 => 1
        func f(_: *const Base)->s32 => 3
        func f(_: Given)->s32 => 4
        func f(_: *const void, _: bool)->s32 => 5
        func f(_: *const Plain)->s32 => 7
        func f(_: *const Plain, _: s32)->s32 => 8
        func f(_: *const Plain, _: string)->s32 => 9
        func f(_: #move Moved)->s32 => 10
        func f(_: Moved)->s32 => 11
        func f(_: [..] const s32)->s32 => 12
        func f(_: s32...)->s32 => 13
        func f!{T}(_: T, _: T)->s32 => 14

        #main
        {
            var derived: Derived
            var plain: Plain
            var other: Moved
            let fixed: Plain
            var given: Given
            var known: Q3
            Swag.print(f(ref derived), " ", f(derived.base), " ", f(ref plain), " ", f(ref fixed), " ", f(other), " ", f(#move other), "\\n")
            Swag.print(f(given), " ", f(ref fixed, 1), " ", f(ref plain, "x"), " ", f(ref plain, true), " ", f(plain, plain), "\\n")
            Swag.print(f(ref known), " ", f(1, 2, 3), " ", f([1, 2]), "\\n")
        }
        """
    expectOutput(withMany(Program), "3 1 7 7 11 10\n4 8 9 5 14\n200 13 12\n")
}

// A call that no function takes, or that two of them take as well, says the same as in a short list.
#test
{
    const Program = """
        struct Base { a: s32 }
        struct Derived { using base: Base; b: s32 }
        func f(_: Base)->s32 => 1
        func f(_: *Base)->s32 => 2
        func f(_: *const Derived, _: s32)->s32 => 3
        func f(_: *const Derived, _: f32)->s32 => 4
        #main
        {
            var base: Base
            var derived: Derived
            Swag.print(f(base))
            Swag.print(f(ref derived, 1, 2))
        }
        """
    expectMessages(withMany(Program), """
        52:12 sema_err_ambiguous_symbol: ambiguous function name 'f'
        44:6 sema_note_could_be: could refer to a function 'f'
        45:6 sema_note_could_be: could refer to a function 'f'
        53:12 sema_err_no_overload_match: no overload of 'f' accepts the supplied arguments
        53:30 sema_note_overload_candidate_too_many_arguments: candidate 'func(: *const Derived, : s32)->s32' stops here: accepts 2 arguments, found 3
        53:30 sema_note_overload_candidate_too_many_arguments: candidate 'func(: *const Derived, : f32)->s32' stops here: accepts 2 arguments, found 3
        53:27 sema_note_overload_candidate_too_many_arguments: candidate 'func(: *const Q0)->s32' stops here: accepts 1 argument, found 3
        53:27 sema_note_overload_candidate_too_many_arguments: candidate 'func(: *const Q1)->s32' stops here: accepts 1 argument, found 3
        53:27 sema_note_overload_candidate_too_many_arguments: candidate 'func(: *const Q2)->s32' stops here: accepts 1 argument, found 3
        53:12 sema_note_too_many_overloads: ... and 39 more overloads
        """)
}

// What the parts of a condition prove, and what they change, is the same however they are joined.
#test
{
    expectMessages("""
        enum Kind { A, B }
        union Value(Kind)
        {
            case .A: a: s32
            case .B: b: f32
        }

        func test(u: Value, p: maybe *s32)->bool => (u is .A and u is .A and p != null) or p == null or u.a == 1
        #main {}
        """, """
        9:99 sema_err_tagged_payload_unproven: access to payload 'a' needs a proof that its case is the active one; [help] handle the active case with 'switch' or 'is'. Assert it only when a different case would break an invariant
        """)
}

#test
{
    expectMessages("""
        func clear(p: *maybe *s32)->bool { deref p = null; return true }
        func test(a, b: maybe *s32)->s32
        {
            var p = a
            var q = b
            if p != null and q != null and clear(ref p) and deref q == 1 and q != null
            {
                return deref q + deref p
            }

            return 0
        }
        #main {}
        """, """
        9:24 sema_err_nullable_deref: cannot dereference 'maybe *s32', which can still be null; [help] test the pointer against null before dereferencing. Use '!' only when null would break an invariant
        """)
}
