#global #[Swag.StrictSafety]
// Checks macros, mixins, and the code they receive.

#test
{
    let source =
        """
            var n = 0
            func i()->s32 { n += 1
             return n }
            #[Swag.Macro]
            func mm(v: s32) { Swag.print(v)
             Swag.print(v) }
            #main { mm(i()) }
            """
    expectOutput(source, "11")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(v: s32, s: #code) { #inject(s)
             Swag.print(v) }
            #main { var x = 1
             mm(x)
             { x = 5 } }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            struct P { x: s32 }
            #[Swag.Macro]
            func mm(v: P, s: #code) { #inject(s)
             Swag.print(v.x) }
            #main { var x = P{1}
             mm(x)
             { x.x = 5 } }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm() { Swag.print(zork) }
            #main { var zork = 1
             mm() }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            #main { var zork = 1
             #[Swag.Macro]
             func mm() { Swag.print(zork) }
             mm() }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(s: #code) { for i in 3 { #inject(s)
             Swag.print(i) } }
            #main { for j in 2 { mm()
             { break }
             Swag.print("j") } }
            """
    let expected =
        """4:13 sema_err_unused_variable: unused variable 'j'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(s: #code) { #inject(s)
             Swag.print("no") }
            #main { for j in 2 { mm()
             { break }
             Swag.print("j") } }
            """
    let expected =
        """
            6:7 sema_warn_unreachable_code: unreachable code; [help] remove it, or move it before the statement that stops the flow
            4:22 sema_note_flow_stops_here: the flow of the block stops here
            4:13 sema_err_unused_variable: unused variable 'j'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm() { break }
            #main { for j in 2 { mm()
             Swag.print("j") } }
            """
    let expected =
        """
            4:7 sema_warn_unreachable_code: unreachable code; [help] remove it, or move it before the statement that stops the flow
            3:22 sema_note_flow_stops_here: the flow of the block stops here
            3:13 sema_err_unused_variable: unused variable 'j'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Mixin]
            func mm() { break }
            #main { for j in 2 { mm()
             Swag.print("j") } }
            """
    let expected =
        """
            4:7 sema_warn_unreachable_code: unreachable code; [help] remove it, or move it before the statement that stops the flow
            3:22 sema_note_flow_stops_here: the flow of the block stops here
            3:13 sema_err_unused_variable: unused variable 'j'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Mixin]
            func mm() { var q = 5 }
            #main { mm()
             Swag.print(q) }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            #[Swag.Mixin]
            func mm(q: s32) { Swag.print(q) }
            #main { mm(3)
             Swag.print(q) }
            """
    let expected =
        """4:13 sema_err_unknown_symbol: unknown name 'q'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Mixin]
            func mm() { a += 1 }
            #main { var a = 1
             mm()
             mm()
             Swag.print(a) }
            """
    expectOutput(source, "3")
}

#test
{
    let source =
        """
            #[Swag.Mixin]
            func mm(q: s32) { let p = ref a
             deref p += q }
            #main { var a = 1
             mm(4)
             Swag.print(a) }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            #[Swag.Mixin]
            func mm(q: s32) { q += 1 }
            #main { var a = 1
             mm(a)
             Swag.print(a) }
            """
    let expected =
        """
            2:19 sema_err_assign_to_const: cannot modify read-only parameter 'q' through this expression; [help] copy it to a local 'var', or accept a pointer to mutate the caller's value
            4:2 sema_note_expansion_invoked_here: mixin 'mm' was expanded from this call
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Mixin]
            func mm(q: s32) { var #uniq0 = q
             #uniq0 += 1
             Swag.print(#uniq0) }
            #main { mm(1)
             mm(2) }
            """
    expectOutput(source, "23")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(a: s32)->s32 { if a == 1 { return 7 }
             defer Swag.print("d")
             return a }
            #main { Swag.print(mm(1), mm(2)) }
            """
    expectOutput(source, "d72")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(s: #code)->s32 { #inject(s)
             return 3 }
            func f()->s32 { let x = mm(#code { return 9 })
             return x }
            #main { Swag.print(f()) }
            """
    expectOutput(source, "9")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(a: s32) { var b = 1 }
            #main { mm(1) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(a: s32) { zork() }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(a: s32) { if a > 0 { mm(a - 1) }
             Swag.print(a) }
            #main { mm(2) }
            """
    let expected =
        """
            2:30 sema_err_not_supported: the macro 'mm', which expands itself, is not supported yet by this compiler
            4:9 sema_note_expansion_invoked_here: macro 'mm' was expanded from this call
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(s: #code(v: s32)) { var z = 1
             #inject(s, v = z)
             Swag.print(z) }
            #main { mm()
             { Swag.print(v) } }
            """
    expectOutput(source, "11")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(s: #code(var v: s32)) { var z = 1
             #inject(s, v = z)
             Swag.print(z) }
            #main { mm()
             { v += 1
             Swag.print(v) } }
            """
    expectOutput(source, "21")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(s: #code(v: s32)) { var z = 1
             #inject(s, v = z) }
            #main { mm()
             { v += 1 } }
            """
    let expected =
        """
            5:4 sema_err_assign_to_let: cannot assign to 'let' variable 'v'; [help] declare it with 'var' if reassignment is needed
            3:13 sema_note_let_variable_declared_here: 'let' variable 'v' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(s: #code(v: s32, w: s32)) { #inject(s, v = 1) }
            #main { mm()
             { Swag.print(v) } }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(s: #code(v: s32, w: s32)) { #inject(s, v = 1) }
            #main { mm()
             { Swag.print(w) } }
            """
    let expected =
        """4:15 sema_err_unknown_symbol: unknown name 'w'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(v: s32) { #static if v == 1 { Swag.print("one") } else { Swag.print("other") } }
            #main { mm(1)
             mm(2) }
            """
    expectOutput(source, "oneother")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(v: s32)->s32 { return v + 1 }
            const A = mm(1)
            #main { const B = mm(4)
             Swag.print(A, B) }
            """
    expectOutput(source, "25")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(v: s32) => v + 1
            #main { Swag.print(mm(4)) }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            var n = 0
            func i()->bool { n += 1
             return n > 2 }
            #[Swag.Macro]
            func mm(c: #code->bool) { while not #inject(c) { Swag.print("x") } }
            #main { mm(i()) }
            """
    expectOutput(source, "xx")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(c: #code) { #inject(c) }
            #main { mm(Swag.print("a")) }
            """
    expectOutput(source, "a")
}

#test
{
    let source =
        """
            struct S { n: s32 }
            impl S { mtd opDrop() { Swag.print("D", .n) }
             mtd opPostCopy() { Swag.print("C", .n) } }
            #[Swag.Macro]
            func mm(s: S, c: #code(v)) { Swag.print("in", s.n)
             #inject(c, v = s)
             Swag.print("out") }
            #main { var s = S{1}
             mm(s)
             { Swag.print("b", v.n) }
             Swag.print("e") }
            """
    expectOutput(source, "in1C1b1D1outeD1")
}

#test
{
    let source =
        """
            struct S { n: s32 }
            impl S { mtd opDrop() { Swag.print("D", .n) }
             mtd opPostCopy() { Swag.print("C", .n) } }
            #[Swag.Macro]
            func mm()->S { var s = S{1}
             return s }
            #main { var s = mm()
             Swag.print("b", s.n) }
            """
    expectOutput(source, "b1D1")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(s: #code(i: s32)) { for i in 4 { defer Swag.print("d")
             #inject(s, i = i, continue = break)
             Swag.print(i) } }
            #main { mm()
             { if i == 2 { continue }
             Swag.print("b") } }
            """
    expectOutput(source, "b0db1dd")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(s: #code(i: s32)) { for i in 4 { #inject(s, i = i, break = continue)
             Swag.print(i) } }
            #main { mm()
             { for k in 3 { if k == i { break }
             Swag.print("k") }
             if i == 1 { break }
             Swag.print("b") } }
            """
    expectOutput(source, "b0kkkb2kkkb3")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(s: #code) { switch 1 { case 1: #inject(s)
             Swag.print("after")
             default: break } }
            #main { for j in 2 { mm()
             { break }
             Swag.print(j) } }
            """
    expectOutput(source, "01")
}

#test
{
    let source =
        #raw """
            #[Swag.Macro]
            func withValue(expr: #code(value: s32)->s32)
            {
                #inject(expr, value = 5)
            }

            func show(value: s32)->s32
            {
                Swag.print(value)
                return value
            }

            #main
            {
                withValue(#code(renamed) => show(renamed * 3))
            }
            """
    expectOutput(source, "15")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(s: #code(v: s32)) { #inject(s, v = 1) }
            #main { mm() #code(q)
             { Swag.print("a") }
            }
            """
    let expected =
        """3:20 sema_err_unused_variable: unused variable 'q'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(s: #code(v: s32)) { #inject(s, v = 1) }
            #main { mm() #code(_)
             { Swag.print("a") }
             mm()
             { Swag.print("a") }
            }
            """
    expectOutput(source, "aa")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(s: #code(v: s32)) { #inject(s, v = 1) }
            #main { mm() #code(q, r)
             { Swag.print(q) }
            }
            """
    let expected =
        """
            3:23 sema_err_too_many_aliases: too many call-site aliases: expected at most 1, found 2; [help] remove the extra aliases, or declare more alias slots
            3:9 sema_note_expansion_invoked_here: macro 'mm' was expanded from this call
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(s: #code(v: s32)) { #inject(s, w = 1) }
            #main { mm()
             { Swag.print("a") }
            }
            """
    let expected =
        """
            2:40 sema_err_inject_binding_unknown: unknown '#inject' binding 'w': the injected code declares no matching '#code' parameter; [help] declare the parameter in the '#code(...)' signature, or fix the binding name
            3:9 sema_note_expansion_invoked_here: macro 'mm' was expanded from this call
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func mm(s: s32) { Swag.print(s) }
            #main { mm(1)
             { Swag.print("a") }
            }
            """
    let expected =
        """3:2 sema_err_block_after_call_not_code: cannot pass this block to the preceding call, because the call takes no trailing code block; [help] write 'scope { ... }' to open a scope"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(s: s32) { #inject(s) }
            #main { mm(1) }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            func mm(s: #code) { #inject(s) }
            #main { mm()
             { Swag.print("a") }
            }
            """
    let expected =
        """1:12 sema_err_code_type_restricted: type '#code' can only be used as a parameter of a #[Swag.Macro] or #[Swag.Mixin] function; [help] move it to a macro or mixin parameter"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(s: string) { Swag.print(s) }
            #main { var s = "a"
             mm(#move s) }
            """
    expectOutput(source, "a")
}

#test
{
    let source =
        """
            #[Swag.Macro, Swag.Inline]
            func mm(s: string) { Swag.print(s) }
            #main { mm("a") }
            """
    let expected =
        """1:15 sema_err_attribute_inline_macro_mixin_conflict: 'Swag.Inline', 'Swag.Macro', and 'Swag.Mixin' are mutually exclusive"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(c: #code->bool) { if #inject(c) { Swag.print("x") } }
            #main { mm(1.5)
             mm(#code => "a") }
            """
    let expected =
        """4:14 sema_err_cannot_cast: cannot cast from 'string' to 'bool'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Macro, Swag.CalleeReturn]
            func mm(c: #code->bool) { if #inject(c) { return 5 } }
            func f(a: s32)->s32 { mm(a == 1)
             return 2 }
            #main { Swag.print(f(1), f(2)) }
            """
    expectOutput(source, "52")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(a: s32)->s32 { func g(x: s32)->s32 => x * 2
             return g(a) }
            #main { Swag.print(mm(3), mm(4)) }
            """
    expectOutput(source, "68")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(a: s32)->s32 { func g()->s32 => a * 2
             return g() }
            #main { Swag.print(mm(3)) }
            """
    expectOutput(source, "6")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm!{T}(a: T, c: #code(v: T))  { var x: T = a
             #inject(c, v = x) }
            #main { mm(3_u8)
             { Swag.print(#sizeof(v)) }
            }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm!{T}(c: #code->T)->T { return #inject(c) }
            #main { let x = mm(#code => 5_u8)
             let y = mm("abc")
             Swag.print(x, y) }
            """
    expectOutput(source, "5abc")
}

#test
{
    let source =
        """
            struct S { n: s32 }
            impl S { #[Swag.Macro]
             mtd mm(c: #code) { .n += 1
             #inject(c)
             Swag.print(.n, me.n) }
             mtd go() { .mm()
             { .n += 10 }
             }
            }
            #main { var s: S
             s.go()
             s.mm()
             { s.n = 4 }
            }
            """
    expectOutput(source, "111144")
}

#test
{
    let source =
        """
            struct S { n: s32 }
            struct T { k: s32 }
            #[Swag.Macro]
            func mm(c: #code) { var t: T
             with t { .k = 4
             #inject(c)
             Swag.print(.k) } }
            #main { var s: S
             with s { mm()
             { .n = 8 }
             }
             Swag.print(s.n) }
            """
    expectOutput(source, "48")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(x: s32) { var y = x
             y += 1
             Swag.print(y) }
            #main { var y = 4
             mm(y)
             Swag.print(y) }
            """
    expectOutput(source, "54")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func each(count: s32, stmt: #code(index: s32))
            {
                func visit(n: s32)
                {
                    for i in n
                    {
                        #inject(stmt, index = i)
                    }
                }

                visit(count)
            }
            #main
            {
                each(3) #code(k)
                {
                    Swag.print(k)
                }
            }
            """
    expectOutput(source, "012")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(count: s32)
            {
                func visit()->s32 => count
                Swag.print(visit())
            }
            #main
            {
                var n = 3
                n += 1
                mm(n)
            }
            """
    let expected =
        """
            4:26 sema_err_local_function_expansion_parameter: local function cannot reference parameter 'count' of the function being expanded; [help] pass the value as an argument of the local function
            11:5 sema_note_expansion_invoked_here: macro 'mm' was expanded from this call
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main
            {
                var n = 3
                n += 1
                func visit()->s32 { return n }
                Swag.print(visit())
            }
            """
    let expected =
        """
            5:32 sema_err_local_function_outer_scope_variable: local function cannot reference outer-scope variable 'n'; [help] use a closure expression if you need to capture outer locals
            5:10 sema_note_function_declared_here: function 'visit' is declared here
            3:9 sema_note_capture_source_declared_here: outer-scope variable 'n' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(stmt: #code)
            {
                func visit()
                {
                    #inject(stmt)
                }
                visit()
            }
            func bad(a: s32)
            {
                var r = 0
                mm()
                {
                    r = a
                }
            }
            #main { bad(1) }
            """
    let expected =
        """
            15:9 sema_err_local_function_outer_scope_variable: local function cannot reference outer-scope variable 'r'; [help] use a closure expression if you need to capture outer locals
            13:5 sema_note_expansion_invoked_here: macro 'mm' was expanded from this call
            4:10 sema_note_function_declared_here: function 'visit' is declared here
            12:9 sema_note_capture_source_declared_here: outer-scope variable 'r' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(v: s32)->s32 => #inject(v)
            #main { Swag.print(mm(5)) }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(v: s32)->s32
            {
                let a = #inject(1)
                return a + v
            }
            #main { Swag.print(mm(5)) }
            """
    let expected =
        """
            4:21 sema_err_inject_requires_code: '#inject' needs a value of type '#code', found 'integer'; [help] pass a '#code' value or captured code fragment
            7:20 sema_note_expansion_invoked_here: macro 'mm' was expanded from this call
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct P { x: s32 }
            #[Swag.Macro]
            func mm(v: #move P) {}
            #main { var p = P{1}
             mm(p) }
            """
    let expected =
        """5:5 sema_err_move_arg_macro: a '#move' parameter of a macro or mixin needs an explicit '#move' argument; [help] pass the value with '#move'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct P { x: s32 }
            #[Swag.Macro]
            func mm(v: P) {}
            #main { var p = P{1}
             mm(#move p) }
            """
    let expected =
        """5:5 sema_err_move_arg_macro_value: a '#move' argument to a macro or mixin needs a '#move' parameter; [help] remove '#move' from the argument, or declare the parameter type with '#move'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm!{T}(v: #code->T)->T
            {
                let a = #inject(v)
                return a + #inject(v)
            }
            #main
            {
                let x = 5_u8
                let r: u8 = mm(x)
                Swag.print(r)
            }
            """
    expectOutput(source, "10")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func inner(stmt: #code(i: s32))
            {
                #inject(stmt, i = 1)
                #inject(stmt, i = 2)
            }
            #[Swag.Macro]
            func outer(stmt: #code(j: s32))
            {
                inner(stmt)
                #inject(stmt, j = 3)
            }
            #main
            {
                outer() #code(k)
                {
                    Swag.print(k)
                }
            }
            """
    expectOutput(source, "123")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func inner(stmt: #code(i: s32))
            {
                #inject(stmt, i = 1)
            }
            #[Swag.Macro]
            func outer(stmt: #code(j: s32))
            {
                inner()
                {
                    #inject(stmt, j = i + 10)
                }
            }
            #main
            {
                outer() #code(k)
                {
                    Swag.print(k)
                }
            }
            """
    expectOutput(source, "11")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(v: s32)->s32
            {
                return v + zork
            }
            #main { Swag.print(mm(5)) }
            """
    let expected =
        """
            4:16 sema_err_unknown_symbol: unknown name 'zork'
            6:20 sema_note_expansion_invoked_here: macro 'mm' was expanded from this call
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Macro,
              Swag.Propagate]
            func mm() fail {}
            #main { }
            """
    let expected =
        """2:3 sema_err_attribute_propagate_macro_mixin_conflict: 'Swag.Propagate' conflicts with 'Swag.Macro' and 'Swag.Mixin'; [help] remove 'Swag.Propagate': a macro or mixin body follows the error handling of the code it expands into"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(a: s32, b = 2, stmt: #code)
            {
                Swag.print(a + b)
                #inject(stmt)
            }
            #main
            {
                mm(a: 5)
                {
                    Swag.print("x")
                }
            }
            """
    expectOutput(source, "7x")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(v: s32)->s32
            {
                var r = 0
                for _ in v { r += 2 }
                return r
            }
            const A = #run mm(4)
            #main { Swag.print(A) }
            """
    expectOutput(source, "8")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(v: s32)->s32
            {
                var r = v
                r += 1
                return r
            }
            #main
            {
                var r = 5
                r = mm(r) + mm(r)
                Swag.print(r)
            }
            """
    expectOutput(source, "12")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(stmt: #code)
            {
                defer Swag.print("d")
                Swag.print("a")
                #inject(stmt)
                Swag.print("b")
            }
            #main
            {
                for i in 2
                {
                    mm()
                    {
                        if i == 0 { continue }
                        Swag.print("c")
                    }
                }
            }
            """
    expectOutput(source, "adacbd")
}

#test
{
    let source =
        """
            struct P { x: s32 }
            impl P
            {
                #[Swag.Macro]
                mtd get()->s32 => .x
            }
            #main
            {
                var p = P{4}
                var q: maybe *P = ref p
                if p.x == 9 { q = null }
                Swag.print(p.get())
                if q { Swag.print(q.get()) }
            }
            """
    expectOutput(source, "44")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(a: s32)->s32 fail
            {
                if a == 1 { fail 4_s32 }
                return a
            }
            func f(a: s32)->s32 fail
            {
                return try mm(a) + 1
            }
            #main
            {
                let x = catch f(1) orelse 9
                let y = catch f(2) orelse 9
                let z = catch mm(1) orelse 8
                Swag.print(x, y, z)
            }
            """
    expectOutput(source, "938")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func mm(stmt: #code)
            {
                #inject(stmt)
                Swag.print("n")
            }
            func g(a: s32) fail { if a == 1 { fail 4_s32 } }
            func f(a: s32) fail
            {
                mm()
                {
                    try g(a)
                }
            }
            #main
            {
                catch f(0)
                catch f(1) { Swag.print("H") }
            }
            """
    expectOutput(source, "nH")
}

// The arguments of a mixin come before the names of the runtime, such as the attribute `Swag.Offset`.
#test
{
    let source =
        """
            #[Swag.Mixin]
            func pick!{V, Offset: u64}(target: *V, list: *const ([4] V)) { deref target += (deref list)[Offset + 1] }
            #[Swag.Macro]
            func guarded!{what: Swag.SafetyWhat}()->bool => #safety(what)
            #[Swag.Safety(.Math, false)]
            func none()->bool => guarded!{Swag.SafetyWhat.Math}()
            #main
            {
                var sum = 0
                let list: [4] s32 = [1, 2, 3, 4]
                pick!{s32, 0}(ref sum, ref list)
                pick!{s32, 2}(ref sum, ref list)
                Swag.print(sum, " ", guarded!{Swag.SafetyWhat.Math}(), " ", none())
            }
            """
    expectOutput(source, "6 true false")
}

// A macro that receives code can name it as the macro that it is written in does.
#test
{
    let source =
        """
            struct R { n: u64 }
            impl R
            {
                #[Swag.Macro]
                mtd const opVisit!{ptr: bool}(stmt: #code(item: u64))
                {
                    for i in .n { #inject(stmt, item = i) }
                }
            }
            struct M { r: R }
            impl M
            {
                #[Swag.Macro]
                mtd const opVisit!{ptr: bool}(stmt: #code(item: u64))
                {
                    for k in .r { #inject(stmt, item = k * 2) }
                }
            }
            struct H { v: maybe *u64 }
            #main
            {
                let m = M{R{4}}
                var x = 5_u64
                var h: H
                h.v = ref x
                var s = 0_u64
                if h.v != null { for q in m { s += q + deref h.v } }
                Swag.print(s,)
            }
            """
    expectOutput(source, "32")
}

// The constant of a generic macro hides the variable of that name where it is called.
#test
{
    let source =
        """
            struct A { n: s32 }
            impl A
            {
                #[Swag.Macro]
                mtd opVisit!{ptr: bool}(stmt: #code(item, index: u64))
                {
                    for i in 2_u64
                    {
                        #static if ptr { #inject(stmt, item = i, index = i) }
                        else { #inject(stmt, item = i + 10, index = i) }
                    }
                }
            }
            func g(n: u32)->u32
            {
                let ptr = n
                var a: A
                var t = ptr
                for x in a { t += cast(u32, x) }
                return t
            }
            #main { Swag.print(g(3)) }
            """
    expectOutput(source, "24")
}

// A macro that a body declares counts in this body alone: a method of the same name changes nothing of what a loop knows elsewhere.
#test
{
    let source =
        """
            func other()
            {
                var x = 1_u64
                #[Swag.Macro]
                func move(value: u64) { x += value }
                move(1)
            }
            struct A { p: maybe *u64, n: u64 }
            impl A
            {
                mtd move(by: u64) { .n += by }
                mtd run()
                {
                    let first = unwrap .p
                    for i in 2_u64 { .move(i + deref (unwrap .p)) }
                    .move(deref first)
                }
            }
            #main { other()
                var x = 1_u64
                var a = A{p: ref x}
                a.run() }
            """
    let expected =
        """15:50 sema_err_notnull_already_proven: 'unwrap' asserts a value of type '*u64' that cannot be null here; [help] remove 'unwrap'"""
    expectMessages(source, expected)
}

// It counts in the functions of this body too, which can call it.
#test
{
    let source =
        """
            #main
            {
                var x = 1_u64
                var p: maybe *u64 = ref x
                #[Swag.Macro]
                func move() { p = null }
                if p == null
                {
                    return
                }
                for i in 2
                {
                    if p == null
                    {
                        Swag.print("null", i)
                        break
                    }
                    move()
                }
            }
            """
    expectOutput(source, "null1")
}
