#global #[Swag.StrictSafety]
using Core

// Mistakes that the values of a function prove, and programs near them that are right.
//
// The checks of the program are off where one of them would answer first.

// Expects `body` to be refused by one message whose text starts with `expected`.
private func expectFinding(body, expected: string, caller = #callerlocation)
{
    var file = SourceFile.fromText("t.swg", Format.toString("#[Swag.Safety(.All, false)]\n#main\n{\n    %\n}\n", body))
    var unit: SyntaxUnit
    unit.parse(ref file)
    let program = lowerSources([LoweringSource{ref file, ref unit}])
    var count: u64
    for ref item in unit.diagnostics.items where item.severity == .Error
    {
        count += 1
        let place = file.locationOf(item.start)
        let text  = Format.toString("%:% %", place.line, place.column, item.id.name())
        Swag.require(text.toString() == expected, text.toString(), caller)
    }

    Swag.require(count == 1 and program.errorCount == 1, "one message is expected", caller)
}

#test
{
    expectFinding("var d = 0\ndiscard 10 / d", "5:12 sanity_err_division_zero")
    expectFinding("var d = 0\nlet e = d\ndiscard 10 % e", "6:12 sanity_err_division_zero")
    expectFinding("var a = -128_s8\nvar d = -1_s8\ndiscard a / d", "6:11 sanity_err_integer_overflow")
    expectFinding("var a: [4] s32\nvar i = 4\na[i] = 1\ndiscard a", "6:6 sanity_err_out_of_bounds")
    expectFinding("var p: maybe *s32\nlet q = unwrap p\nderef q = 1", "6:9 sanity_err_null_deref")
    expectFinding("var f: maybe func()\nlet g = unwrap f\ng()", "6:2 sanity_err_null_call")
    expectFinding("var x = -1.0_f64\ndiscard Swag.sqrt(x)", "5:14 sanity_err_invalid_argument")
    expectFinding("var x = 2.0_f32\ndiscard Swag.acos(x)", "5:14 sanity_err_invalid_argument")
}

// The mistake is on one path, in memory, or after two paths that agree.
#test
{
    expectFinding("var d = 0\nvar n = 3\nwhile n != 0 { n -= 1 }\ndiscard 10 / d", "7:12 sanity_err_division_zero")
    expectFinding("struct S { a: s32, b: s32 }\nvar s: S\ndiscard 10 / s.b", "6:12 sanity_err_division_zero")
}

// A check of the program answers first, but the division and the domain are judged before it.
#test
{
    let source =
        """
            #global #[Swag.Safety(.Math | .Overflow, true)]
            func quotient()->s32
            {
                var a = -2147483648_s32
                var d = -1_s32
                return a / d
            }

            func domain()->f64
            {
                var x = -4.0_f64
                return Swag.log(x)
            }

            func zero(n: s32)->s32
            {
                var none = 0
                return n / none
            }

            #main { Swag.print(quotient(), domain(), zero(1)) }
            """
    let expected =
        """
            6:14 sanity_err_integer_overflow: signed division of the minimum value by -1 overflows; [help] handle the minimum value before dividing it or taking its remainder by -1
            12:17 sanity_err_invalid_argument: argument to 'Swag.log' is outside its domain; [help] pass an argument that satisfies this domain: a nonnegative argument
            """
    expectMessages(source, expected)
}

// `Swag.Sanity` decides, for a function and for a statement.
#test
{
    let source =
        """
            #global #[Swag.Safety(.All, false)]
            #[Swag.Sanity(.Math, false)]
            func quiet(n: s32)->s32
            {
                var zero = 0
                return n / zero
            }

            #[Swag.Sanity(.Null, false)]
            func other(n: s32)->s32
            {
                var zero = 0
                return n / zero
            }

            func part(n: s32)->s32
            {
                var zero = 0
                var sum  = 0
                #[Swag.Sanity(.All, false)]
                {
                    sum += n / zero
                }

                sum += n % zero
                return sum
            }

            #assert(#sanity(.Math))
            #main { Swag.print(quiet(1) + other(1) + part(1)) }
            """
    let expected =
        """
            13:14 sanity_err_division_zero: the divisor is provably zero on this path; [help] handle the zero case before dividing or taking the remainder
            25:14 sanity_err_division_zero: the divisor is provably zero on this path; [help] handle the zero case before dividing or taking the remainder
            """
    expectMessages(source, expected)
}

// A function that always fails is not run at compile time.
#test
{
    let source =
        """
            #[Swag.Safety(.All, false)]
            func bad()->s32
            {
                var zero = 0
                return 1 / zero
            }

            const Bad = #run bad()
            #main {}
            """
    let expected =
        """5:14 sanity_err_division_zero: the divisor is provably zero on this path; [help] handle the zero case before dividing or taking the remainder"""
    expectMessages(source, expected)
}

// What a loop, a pointer, a call or a copy changes is not known.
#test
{
    let source =
        """
            #global #[Swag.Safety(.All, false)]
            struct Link { target: *s32 }
            struct Pair { a: Link, b: Link }
            func write(link: *const Link) { deref link.target = 5 }
            func touch() { let p = shared
                if p != null { deref p = 7 } }
            func half(x: s32)->s32 { return x == 0 ? 0 : 100 / x }
            var shared: maybe *s32

            #main
            {
                var turns = 0
                var sum   = 0
                for _ in 4
                {
                    if turns != 0 { sum += 100 / turns }
                    turns += 1
                }

                var direct = 0
                let link   = Link{ref direct}
                write(ref link)
                sum += 100 / direct

                var nested = 0
                let first  = Link{ref nested}
                let pair   = Pair{first, first}
                let copy   = pair
                write(ref copy.b)
                sum += 100 / nested

                var hidden = 0
                shared = ref hidden
                touch()
                shared = null
                sum += 100 / hidden

                var chosen, other = 0
                let which = half(sum) == 0 ? ref chosen : ref other
                deref which = 1
                sum += half(chosen) + half(other)

                var list: [100] s32
                for i in list.count { list[i] = cast(s32, i) }
                sum += 100 / list[1] + 100 / list[99]
                Swag.print(sum)
            }
            """
    expectOutput(source, "438")
}

// A path that a known condition excludes is not judged.
#test
{
    let source =
        """
            #global #[Swag.Safety(.All, false)]
            func area!{N: u64}(width: u64)->u64
            {
                var size = N
                return size == 0 ? 0 : width / size
            }

            func head(list: [..] const s32)->s32
            {
                if list.count == 0 { return -1 }
                return list[0]
            }

            #main
            {
                var p: maybe *s32 = null
                if p != null { deref p = 1 }
                let none: [..] const s32 = []
                Swag.print(area!{0}(5) + area!{2}(8))
                Swag.print(head(none))
            }
            """
    expectOutput(source, "4-1")
}

// The same analyzer gives the same answer whatever it judged before, and leaving it out changes no code.
#test
{
    let source =
        """
            #[Swag.Safety(.All, false)]
            #main
            {
                var zero = 0
                Swag.print(1 / zero)
            }
            """
    var file = SourceFile.fromText("t.swg", source)
    var unit: SyntaxUnit
    unit.parse(ref file)
    let program = lowerSources([LoweringSource{ref file, ref unit}], {skipsValues: true})
    Swag.require(program.errorCount == 0)
}
