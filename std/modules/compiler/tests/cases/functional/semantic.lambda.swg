#global #[Swag.StrictSafety]
// Checks the function values: their types, what they infer, and how they are called.

// The parameters and the result of a function value come from what is expected, or from what it states.
#test
{
    let source =
        """
            func go(v: s32, f: func(s32)->s32)->s32 => f(v)
            func make()->(func(s32)->s32) => func(x) => x + 2
            struct Holder { f: func(s32)->s32
             g: maybe func(s32)->s32 }
            #main {
             const K = 3
             func twice(x: s32)->s32 => x * 2
             Swag.print(go(4, func(x) => x * x), " ", go(4, func(x: s32) => x + x), " ", go(4, func(x)->s32 { return x - x }))
             Swag.print(" ", go(4, func(x) => x * K + twice(x)), " ", (make())(5))
             let add = func(x, y: s32) => x + y
             let f: func(s32)->s32 = (func(x) => x * 3)
             Swag.print(" ", add(1, 2), " ", f(2), " ", #typeof(add).name)
             let h = Holder{func(x) => x + 1, func(x) => x + 7}
             Swag.print(" ", h.f(4), " ", h.g!(5))
             let t: [2] func(s32)->s32 = [f, func(y) => y]
             Swag.print(" ", t[0](1), " ", t[1](9), " ", f == t[0], " ", f != t[1])
             let text = func(s: string)->string => s
             let copy = func(h: Holder)->Holder { var r = h
              r.f = func(x) => x * 100
              return r }
             Swag.print(" ", text("ab"), " ", copy(h).f(2), " ", #run (func(x: s32)->s32 => x * 3)(4))
            }
            """
    expectOutput(source, "16 8 0 20 7 3 6 func(x: s32, y: s32)->s32 5 12 3 9 true true ab 200 12")
}

// The parameters of a function type can have names and default values, which a call uses.
#test
{
    let source =
        """
            func each(f: func(value: s32, index: u64 = 5), times = 2) { for i in times { f(i) }
             f(index: 1, value: 40) }
            alias Count = func(args: s32...)->u64
            #main {
             each(func(v, i) { Swag.print(v, ":", i, " ") })
             each(times: 1, f: func(v, i) { Swag.print(v, "/", i, " ") })
             let x = func(val = true, name = "n") { Swag.print(val, name, " ") }
             x()
             x(false)
             x(name: "m")
             var y: maybe func(val: bool = true)
             Swag.print(y == null, " ")
             y = func(val) { Swag.print(val, " ") }
             y()
             y(false)
             let f: func(a: s32, b: s32)->s32 = func(x, y) => x - y
             let g: func(s32, s32)->s32 = f
             Swag.print(f(b: 1, a: 5), g(5, 1), " ")
             let c: Count = func(args: s32...)->u64 => args.count
             let all = func(args: ...)->u64 => args.count
             Swag.print(c(), c(1, 2, 3), all(1, "a"), " ")
             Swag.print(#type func(a: s32) == #type func(b: s32), #type func(a: s32, b = 2)->bool, " ", #typeof(f).name)
            }
            """
    expectOutput(source, "0:5 1:5 40:1 0/5 40/1 truen falsen truem true true false 44 032 truefunc(a: s32, b: s32)->bool func(a: s32, b: s32)->s32")
}

// A function type can fail, and accepts a function that cannot.
#test
{
    let source =
        """
            func run(step: func(s32)->s32 fail, v: s32)->s32 fail => try step(v)
            func dbl(v: s32)->s32 => v * 2
            func bad(v: s32)->s32 fail { if v > 2 { fail "no" }
             return v }
            func which(f: func()->s32)->s32 => f()
            func which(f: func()->s32 fail)->s32 => (catch f() orelse 8) * 10
            func wrap(f: func()->s32 fail)->s32 fail { return try f() + 1 }
            #main {
             Swag.print(expect run(ref dbl, 21), " ", expect run(func(x) => -x, 5), " ", catch run(ref bad, 3) orelse 9, " ", expect run(ref bad, 1))
             Swag.print(" ", which(func() => 1), " ", which(func()->s32 fail { fail "x" }), " ", expect wrap(func()->s32 fail { return expect wrap(func() => 3) }))
             let plain: func(s32)->s32 = ref dbl
             var h: func(s32)->s32 fail = plain
             Swag.print(" ", expect h(4), " ", #typeof(h).name)
             h = ref bad
             Swag.print(" ", catch h(4) orelse 77, " ", assume h(1))
             let many: func(s64, s64, s64, s64, f64, string, string)->string fail = func(a: s64, b: s64, c: s64, d: s64, e: f64, f: string, g: string)->string fail
             {
              if a + b + c + d + cast(s64, e) == 15 { return g }
              fail f
             }
             Swag.print(" ", expect many(1, 2, 3, 4, 5, "f", "gg"), " ", catch many(1, 2, 3, 4, 6, "f", "gg") orelse "none")
             let known: func()->s32 fail = func() => 5
             Swag.print(" ", expect known(), catch known() orelse 6)
            }
            """
    expectOutput(source, "42 -5 9 1 1 80 5 8 func(s32)->s32 fail 77 1 gg none 55")
}

// Generic functions find their parameters in the types of a function value, or in what it returns.
#test
{
    let source =
        """
            func apply!{T}(v: T, f: func(T)->T)->T => f(v)
            func map!{T, R}(v: T, f: func(T)->R)->R => f(v)
            func call!{R}(f: func()->R)->R => f()
            func next!{T}(v: T)->T { let f = func(x: T)->T => x + 1
             return f(v) }
            #main {
             Swag.print(apply(4_s32, func(x) => x * 2), " ", apply!{f32}(1.5, func(x) => x + 1), " ", apply(v: 4_s32, f: (func(x: s32) => x)))
             Swag.print(" ", map(4_s32, func(x) => x + 0.5), " ", map(4_s32, func(x)->string { return x == 4 ? "four" : "" }), " ", map("abc", func(x) => x.count))
             Swag.print(" ", call(func() => 3), " ", call(func()->f32 => 2))
             Swag.print(" ", next(4_u8), " ", next(4.5), " ", next(41_s64))
            }
            """
    expectOutput(source, "8 2.50000000 4 4.50000000 four 3 3 2.0 5 5.50000000 42")
}

// What a function value must agree with.
#test
{
    expectMessages("#main { let f = func(x) => x\n discard f }",
                   "1:22 sema_err_lambda_parameter_type_not_inferred: cannot infer the type of this lambda parameter; [help] write its type or give the lambda a function type")
    expectMessages("#main { let f: func(s32)->s32 = func(x, y) => x + y\n discard f }",
                   "1:33 sema_err_lambda_parameter_count: lambda parameter count is 2, but its expected function type requires 1; [help] make the parameter lists agree")
    expectMessages("#main { let f: func(s32)->s32 = func(x: s64) => cast(s32, x)\n discard f }",
                   "1:33 sema_err_cannot_cast: 'f' needs 'func(s32)->s32', but its initial value has type 'func(x: s64)->s32'")
    expectMessages("#main { let f: func(s32)->s32 = func(x)->s64 => x\n discard f }",
                   "1:33 sema_err_cannot_cast: 'f' needs 'func(s32)->s32', but its initial value has type 'func(x: s32)->s64'")
    expectMessages("#main { let f: func(s32)->s32 = func(_) => \"a\"\n discard f }",
                   "1:44 sema_err_cannot_cast: cannot cast from 'string' to 's32'")
    expectMessages("#main { let f: func(s32)->s32 = func(_) { }\n discard f }",
                   "1:41 sema_err_missing_return: the function can reach its end without returning a 's32'; [help] return a 's32' value on the path shown\n1:41 sema_note_function_continues: the function can reach its end from here")
    expectMessages("#main { let f: func(s32) = func(x) => x\n f(1) }",
                   "1:39 sema_err_return_value_in_void: cannot return a value from a void function; [help] remove the value, or give the function a return type")
    expectMessages("#main { let f = func(x: s32) { }\n f(1) }",
                   "1:22 sema_err_unused_parameter: unused parameter 'x'; [help] name it '_', or keep the name with 'discard x'")
    expectMessages("#main { let f = func() { return 5 }\n f() }",
                   "1:33 sema_err_return_value_in_void: cannot return a value from a void function; [help] remove the value, or give the function a return type")
    expectMessages("func go(v: s32, f: func(s32)->s32)->s32 => f(v)\n#main { var k = 3\n k += 1\n Swag.print(go(4, func(x) => x * k)) }",
                   "4:34 sema_err_local_function_outer_scope_variable: local function cannot reference outer-scope variable 'k'; [help] use a closure expression if you need to capture outer locals\n2:13 sema_note_capture_source_declared_here: outer-scope variable 'k' is declared here")
    expectMessages("func go(v: s32, f: func(s32)->s32)->s32 => f(v)\nfunc bad(v: s32)->s32 fail { if v == 1 { fail \"no\" }\n return v }\n#main { Swag.print(go(1, ref bad)) }",
                   "4:26 sema_err_cannot_cast: argument 2 for call to 'go' has type 'func(v: s32)->s32 fail', but parameter 'f' needs 'func(s32)->s32'\n1:17 sema_note_parameter_declared_here: parameter 'f' of 'go' is declared here")
    expectMessages("#main { let f: func(s32)->s32 fail = func(x) { if x > 3 { fail \"a\" }\n return x }\n Swag.print(expect f(1)) }",
                   "1:59 sema_err_fail_outside_fallible_context: 'fail' can only be used in a context that can propagate errors; [help] declare the enclosing function with 'fail', or handle the error here")
}

// What the call of a function value needs.
#test
{
    expectMessages("func run(step: func(s32)->s32 fail)->s32 => step(3)\n#main { Swag.print(run(func(x) => x)) }",
                   "1:45 sema_err_fallible_call_requires_handler: call to fallible function 'step' needs 'try', 'catch', 'expect', or 'assume'; [help] use 'try' to propagate from a 'fail' function, 'catch' to recover locally, or 'expect' to stop on error\n1:10 sema_note_function_declared_here: function 'step' is declared here")
    expectMessages("#main { let f: func(s32)->s32 = func(a = 5) => a\n Swag.print(f()) }",
                   "2:13 sema_err_too_few_arguments: call to 'f' needs 1 argument, found 0")
    expectMessages("#main { let f = func(a: s32, b: s32) => a + b\n Swag.print(f(1), f(1, 2, 3), f(a: 1, c: 2), f(\"a\", 1)) }",
                   "2:13 sema_err_too_few_arguments: call to 'f' is missing required parameter 'b'; it needs 2 arguments, found 1\n2:27 sema_err_too_many_arguments: call to 'f' accepts 2 arguments, found 3\n2:39 sema_err_named_argument_unknown: unknown named argument 'c' in call to 'f'\n2:39 sema_note_available_named_arguments: available named arguments: 'a', 'b'\n2:48 sema_err_cannot_cast: argument 1 for call to 'f' has type 'string', but parameter 'a' needs 's32'")
    expectMessages("#main { var f: maybe func()->s32\n f = null\n Swag.print(f()) }",
                   "3:13 sema_err_nullable_call: cannot call a 'maybe func()->s32' value that can still be null; [help] test the function value against null before calling. Use '!' only when null would break an invariant")
}

// A function literal takes the types that the function of `+=` gives.
#test
{
    let source =
        """
            struct Sig!{T} { v: maybe T }
            impl Sig { mtd opAssign!{op: Swag.Operator}(fn: T) { .v = fn } }
            struct W { sig: Sig!{func||(*s32, string)} }
            #main { var w: W
                var n = 1
                w.sig += func|v = 3|(k, t) { deref k += v
                Swag.print(t) }
                w.sig.v!(ref n, "a")
                Swag.print(n) }
            """
    expectOutput(source, "a4")
}

// A callback connected to a signal receives the owner of the signal with its own type, or any struct it starts with.
#test
{
    let source =
        """
            #[Swag.Signal]
            struct Sig!{T} { first, second, third: maybe T }
            impl Sig
            {
                mtd opAssign!{op: Swag.Operator}(fn: T) { .add(fn) }
                mtd add(fn: T) { if not .first { .first = fn }
             else if not .second { .second = fn }
             else { .third = fn } }
            }
            struct Wnd { id: s32, sig: Sig!{func||(*Wnd)} }
            impl Wnd { mtd press() { if .first() { .first()!(me) }
             if .sig.second { .sig.second(me) }
             if .sig.third { .sig.third(me) } }
             mtd first()->maybe (func||(*Wnd)) => .sig.first }
            struct Button { using wnd: Wnd, size: s32 = 3 }
            struct Icon { using button: Button, icon: s32 = 9 }
            func every(w: *Wnd) { Swag.print("w", w.id) }
            func mid(b: *Button) { Swag.print("b", b.size) }
            impl Icon { mtd init() { .sig += func(i) { Swag.print("i", i.icon) } } }
            #main { var a: Icon
                a.id = 1
                a.init()
                a.sig += ref every
                a.sig.add(ref mid)
                a.press()
             var b: Icon
             var n = 0
             with b { .sig += func|ref n|(i) { n += i.icon + i.size } }
             let p = ref b
             p.sig += func(x: *Button) { Swag.print("x", x.size) }
             p.sig.add(func(x) { Swag.print("y", x.icon) })
             p.press()
             Swag.print(n) }
            """
    expectOutput(source, "i9w1b3x3y912")
}

// A signal refuses the callback of another owner, and stays with its own.
#test
{
    let source =
        """
            #[Swag.Signal]
            struct Sig { first: maybe func||(*Wnd) }
            impl Sig { mtd opAssign!{op: Swag.Operator}(fn: func||(*Wnd)) { .first = fn } }
            struct Wnd { id: s32, sig: Sig }
            struct Button { using wnd: Wnd, size: s32 = 3 }
            struct Icon { using wnd: Wnd, icon: s32 = 9 }
            func mid(b: *Button) { discard b }
            #main
            {
                var a: Icon
                a.sig += ref mid
                let c = a.sig
                let d = a
                discard c
                discard d
            }
            """
    let expected =
        """
            11:11 sema_err_binary_operand_type: binary operator '+=' cannot be applied to types 'Sig' and 'func(b: *Button)'
            11:5 sema_note_operand_has_type: operand has type 'Sig'
            12:13 sema_err_cannot_copy_signal: cannot copy signal 'Sig', because its callbacks belong to the object that owns it; [help] connect the callbacks again on the new owner
            13:13 sema_err_cannot_copy_signal: cannot copy a value of type 'Icon', because its signal 'Sig' keeps its callbacks with this object; [help] transfer ownership with '#move', or connect the callbacks again on the new owner
            """
    expectMessages(source, expected)
}
