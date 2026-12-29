// Checks how values are copied, moved and ended by the functions of their types.

#test
{
    let source =
        """
            struct R { id: s32 }
            impl R {
             mtd opDrop() { Swag.print("~", .id, " ") }
             mtd opPostMove() { Swag.print("m", .id, " ") }
             mtd ok()->bool => .id > 0
             mtd view()->*R => me
            }
            #[Swag.NoInline] func make(id: s32)->R { Swag.print("+", id, " ")
             return {id: id} }
            #[Swag.NoInline] func take(r: R) { Swag.print("t", r.id, " ") }
            #main {
             Swag.print("if:")
             if make(1).ok() { Swag.print("body ") }
             Swag.print("\\nifelse:")
             if make(0).ok() { Swag.print("body ") } else { Swag.print("else ") }
             Swag.print("\\nwhile:")
             var n = 2
             while make(n).ok() { Swag.print("body ")
              n -= 1 }
             Swag.print("\\nand:")
             if make(1).ok() and make(2).ok() and make(0).ok() { Swag.print("body ") } else { Swag.print("else ") }
             Swag.print("\\nswitch:")
             switch make(3).id { case 3: Swag.print("three ")
              default: Swag.print("d ") }
             Swag.print("\\ntake:")
             take(make(4))
             Swag.print("\\ntake lit:")
             take(R{5})
             take({6})
             Swag.print("\\ndiscard:")
             discard make(7)
             Swag.print("\\nvar:")
             let v = make(8).id
             Swag.print("after ", v, " ")
             Swag.print("\\ncond:")
             let c = n == 0 ? make(9).id : make(10).id
             Swag.print("after ", c, " ")
             Swag.print("\\nand value:")
             let d = n == 0 and make(9).ok() and make(0).ok()
             Swag.print("after ", d, " ")
             Swag.print("\\nassign:")
             var r = make(11)
             r = make(12)
             r = R{13}
             r = {14}
             Swag.print("\\nend:")
            }
            """
    expectOutput(source, "if:+1 body ~1 \nifelse:+0 else ~0 \nwhile:+2 ~2 body +1 ~1 body +0 ~0 \nand:+1 ~1 +2 ~2 +0 ~0 else \nswitch:+3 three ~3 \ntake:+4 t4 ~4 \ntake lit:t5 t6 \ndiscard:+7 ~7 \nvar:+8 ~8 after 8 \ncond:+9 ~9 after 9 \nand value:+9 ~9 +0 ~0 after false \nassign:+11 +12 ~11 m12 ~12 m13 ~13 m14 \nend:~14 ")
}

#test
{
    let source =
        """
            struct R { id: s32 }
            impl R {
             mtd opDrop() { Swag.print("~", .id, " ") }
             mtd opPostCopy() { Swag.print("c", .id, " ") }
             mtd opPostMove() { Swag.print("m", .id, " ") }
             mtd ok()->bool => .id > 0
            }
            #[Swag.NoInline] func make(id: s32)->R { Swag.print("+", id, " ")
             return {id: id} }
            #[Swag.NoInline] func take(r: R) { Swag.print("t", r.id, " ") }
            #[Swag.NoInline] func takeM(r: #move R) { Swag.print("t", r.id, " ") }
            #[Swag.NoInline] func takeM2(r: #move R) { let q = #move r
             Swag.print("t", q.id, " ") }
            struct P { a, b: R }
            #[Swag.NoInline] func named(id: s32)->R { let r = make(id)
             Swag.print("in ")
             return r }
            #[Swag.NoInline] func named2(id: s32)->R { let r = make(id)
             var q = make(id + 1)
             if id == 0 { return r }
             return q }
            #[Swag.NoInline] func deferd(id: s32)->R { var r = make(id)
             defer Swag.print("defer", r.id, " ")
             return r }
            #main {
             var a = make(1)
             Swag.print("\\ncopy:")
             var b = a
             Swag.print("\\nmove:")
             var c = #move a
             Swag.print(a.id)
             Swag.print("\\nassign copy:")
             b = c
             Swag.print("\\nassign move:")
             b = #move c
             Swag.print(c.id)
             Swag.print("\\nself:")
             b = b
             Swag.print("\\ntake:")
             take(b)
             take(#move b)
             Swag.print("\\ntakeM:")
             b = R{2}
             takeM(b)
             Swag.print("| ")
             takeM(#move b)
             Swag.print("| ")
             takeM(make(3))
             Swag.print("| ")
             takeM(R{4})
             Swag.print("\\ntakeM2:")
             b = R{2}
             takeM2(b)
             Swag.print("| ")
             takeM2(#move b)
             Swag.print("| ")
             takeM2(make(3))
             Swag.print("\\nfields:")
             var p = P{make(5), #copy a}
             Swag.print("| ")
             var q: P = {a: b, b: make(6)}
             Swag.print("| ")
             p = q
             Swag.print("| ")
             p.a = make(7)
             Swag.print("\\narray:")
             scope { var z = [make(8), #copy b]
               Swag.print("| ")
               var y = z
             }
             Swag.print("\\nnamed:")
             discard named(1)
             Swag.print("| ")
             let nn = named(2)
             Swag.print("| ")
             let n2 = named2(0)
             Swag.print("| ")
             let n3 = named2(1)
             Swag.print("| ")
             let n4 = deferd(1)
             Swag.print("\\ncond:")
             let k = b.ok() ? a : make(20)
             Swag.print("| ")
             let k2 = b.ok() ? #move a : #move b
             Swag.print("\\n#copy:")
             take(#copy a)
             Swag.print("| ")
             let k3 = #copy a
             Swag.print("\\nend:")
            }
            """
    expectOutput(source, "+1 \ncopy:c1 \nmove:m1 0\nassign copy:~1 c1 \nassign move:~1 m1 0\nself:\ntake:t1 m1 t1 ~1 \ntakeM:~0 m2 c2 t2 ~2 | t2 | +3 t3 ~3 | t4 ~4 \ntakeM2:~2 m2 c2 m2 t2 ~2 ~0 | m2 t2 ~2 | +3 m3 t3 ~3 ~0 \nfields:+5 m5 c0 m0 | c0 +6 m6 | ~0 ~5 c0 c6 | +7 ~0 m7 \narray:+8 m8 c0 m0 | c8 c0 ~8 ~0 ~8 ~0 \nnamed:+1 in ~1 | +2 in | +0 +1 m0 ~1 | +1 +2 m2 ~1 | +1 c1 defer1 ~1 \ncond:+20 c20 ~20 | m0 \n#copy:c0 t0 ~0 | c0 \nend:~0 ~0 ~20 ~1 ~2 ~0 ~2 ~6 ~0 ~6 ~7 ~0 ~0 ~0 ")
}

#test
{
    let source =
        """
            struct R { id: s32 }
            impl R {
             mtd opDrop() { Swag.print("~", .id, " ") }
             mtd opPostCopy() { Swag.print("c", .id, " ") }
             mtd opPostMove() { Swag.print("m", .id, " ") }
             mtd ok()->bool => .id > 0
            }
            struct P { a, b: R }
            #[Swag.NoInline] func make(id: s32)->R { Swag.print("+", id, " ")
             return {id: id} }
            #[Swag.NoInline] func take(r: R) { Swag.print("t", r.id, " ") }
            #[Swag.NoInline] func takeA(r: [2] R) { Swag.print("t", r[0].id, " ") }
            #[Swag.NoInline] func pass(r: R)->R { return r }
            #[Swag.NoInline] func two()->struct {a: R, b: R} { return {a: make(1), b: make(2)} }
            #[Swag.NoInline] func early(b: bool) { var x = make(1)
             defer Swag.print("D ")
             var y = make(2)
             if b
             {
                 return
             }
             var z = make(3)
             Swag.print("e ") }
            var G = R{99}
            #main {
             var n = 5
             Swag.print("lit nonconst:")
             take(R{n})
             Swag.print("\\nlit in expr:")
             let v = R{n}.id
             Swag.print(v, "| ")
             Swag.print("\\narray:")
             takeA([make(1), make(2)])
             Swag.print("\\npass:")
             var a = pass(make(3))
             Swag.print("| ")
             a = pass(a)
             Swag.print("\\nrecord:")
             let {a: x, b: y} = two()
             Swag.print("| ")
             let w = two()
             Swag.print("| ")
             let t = two().a
             Swag.print("\\nearly:")
             early(true)
             Swag.print("| ")
             early(false)
             Swag.print("\\nloop:")
             for i in 3 { var q = make(i)
              if i == 1 { continue }
              if i == 2 { break }
              Swag.print("b ") }
             Swag.print("\\nfor ref:")
             var arr = [make(1), make(2)]
             for e in arr { Swag.print(e.id, " ") }
             Swag.print("\\nptr:")
             let p = ref arr[0]
             let c = deref p
             Swag.print("| ")
             var u: R
             u = deref p
             Swag.print("\\nparen:")
             let k = (a)
             let k1 = (make(4))
             Swag.print("\\nfield lit:")
             var pp: P = {a: {id: 7}, b: R{8}}
             Swag.print("| ")
             pp.a = {n}
             Swag.print("| ")
             pp = {a: {id: 9}, b: R{10}}
             Swag.print("\\ndefault struct:")
             var ppp: P
             ppp.a.id = 55
             discard [x.id, y.id, w.a.id, t.id, a.id, c.id, u.id, k.id, k1.id]
             Swag.print("\\nend:")
            }
            """
    expectOutput(source, "lit nonconst:t5 ~5 \nlit in expr:~5 5| \narray:+1 m1 +2 m2 t1 ~1 ~2 \npass:+3 c3 ~3 | c3 ~3 m3 \nrecord:+1 m1 +2 m2 m1 m2 | +1 m1 +2 m2 | +1 m1 +2 m2 c1 ~2 ~1 \nearly:+1 +2 ~2 D ~1 | +1 +2 +3 e ~3 ~2 D ~1 \nloop:+0 b ~0 +1 ~1 +2 ~2 \nfor ref:+1 m1 +2 m2 1 2 \nptr:c1 | ~0 c1 \nparen:c3 +4 \nfield lit:| ~7 m5 | ~8 ~5 m9 m10 \ndefault struct:\nend:~0 ~55 ~10 ~9 ~4 ~3 ~1 ~1 ~1 ~2 ~1 ~2 ~1 ~2 ~1 ~3 ")
}

#test
{
    let source =
        """
            struct R { id: s32 }
            impl R {
             mtd opPostCopy() { Swag.print("c", .id, " ") }
             mtd opPostMove() { Swag.print("m", .id, " ") }
            }
            struct P { a: R
             b = 3 }
            const K = R{1}
            const KP = P{a: R{2}}
            var G = R{3}
            var GP: P
            #main {
             var x = K
             var y = KP.a
             let z = R{4}
             var w = z
             var q = G
             var qq = KP
             let t = KP
             let k = (z)
             discard [x.id, y.id, w.id, q.id, qq.b, t.b, k.id]
             Swag.print("|")
             var arr: [2] R = [K, G]
             Swag.print("|")
             var a2 = arr
             Swag.print("|")
             var p = P{a: z}
             p = {a: K}
             Swag.print("|")
             var fill: [2] R = z
             discard [a2[0].id, fill[0].id]
            }
            """
    expectOutput(source, "c4 c3 |c3 |c1 c3 |c4 m1 |c4 c4 ")
}

#test
{
    let source =
        """
            struct R { id: s32 }
            impl R { mtd opDrop() { Swag.print("~", .id, " ") } }
            var G = R{3}
            var H = R{4}
            var A: [2] R = [R{5}, R{6}]
            #drop { Swag.print("#drop ") }
            #main { Swag.print("main ")
             G = R{7} }
            """
    expectOutput(source, "main ~3 ")
}

#test
{
    let source =
        """
            struct A { id: s32 }
            impl A { mtd opDrop() { Swag.print("~A", .id, " ") }
             mtd opPostCopy() { Swag.print("cA", .id, " ") }
             mtd opPostMove() { Swag.print("mA", .id, " ") } }
            struct B { x, y: A
             n = 1 }
            impl B { mtd opDrop() { Swag.print("~B ") }
             mtd opPostCopy() { Swag.print("cB ") }
             mtd opPostMove() { Swag.print("mB ") } }
            #main { var b = B{x: {1}, y: {2}}
             var c = b
             Swag.print("| ")
             var d = #move b
             Swag.print("| ")
             var e: [2] B = [c, d]
             Swag.print("| ")
             discard [c.n, d.n, e[0].n] }
            """
    expectOutput(source, "cA1 cA2 cB | mA1 mA2 mB | cA1 cA2 cB cA1 cA2 cB | ~B ~A2 ~A1 ~B ~A2 ~A1 ~B ~A2 ~A1 ~B ~A2 ~A1 ")
}

#test
{
    let source =
        """
            struct A { id: s32 }
            impl A { mtd opDrop() {} }
            #main { var b = A{1}
             var c = b
             discard c }
            """
    let expected =
        """4:10 sema_err_cannot_copy_owning: cannot copy a value of type 'A', because it owns what its 'opDrop' releases; [help] transfer ownership with '#move', or define 'opPostCopy' to state what a copy owns"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.NoCopy]
            struct A { id: s32 }
            struct B { a: A }
            #main { var b = B{{1}}
             var c = b
             var d = b.a
             var e = [b, b]
             c = b
             discard [d.id, e[0].a.id, c.a.id] }
            """
    let expected =
        """
            5:10 sema_err_cannot_copy_nocopy: cannot copy a value of type 'B', because its member type 'A' is marked '#[Swag.NoCopy]'; [help] transfer ownership with '#move'
            6:10 sema_err_cannot_copy_nocopy: cannot copy a value of non-copyable type 'A'; [help] transfer ownership with '#move', or remove '#[Swag.NoCopy]' from the type
            7:11 sema_err_cannot_copy_nocopy: cannot copy a value of type 'B', because its member type 'A' is marked '#[Swag.NoCopy]'; [help] transfer ownership with '#move'
            8:6 sema_err_cannot_copy_nocopy: cannot copy a value of type 'B', because its member type 'A' is marked '#[Swag.NoCopy]'; [help] transfer ownership with '#move'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.NoCopy]
            struct A { id: s32 }
            func f(a: A)->s32 => a.id
            func g(a: #move A)->s32 => a.id
            func h(a: #fwd A)->s32 => a.id
            func r(a: A)->A => a
            #main { var b = A{1}
             discard f(b)
             discard g(b)
             discard h(b)
             discard h(#move b)
             discard r(b) }
            """
    let expected =
        """
            6:20 sema_err_cannot_copy_nocopy: cannot copy a value of non-copyable type 'A'; [help] transfer ownership with '#move', or remove '#[Swag.NoCopy]' from the type
            9:12 sema_err_move_arg_not_copyable: cannot copy a value of non-copyable type 'A' into a '#move' parameter; [help] pass the value with '#move'
            10:10 sema_err_no_overload_match: no overload of 'h' accepts the supplied arguments
            10:12 sema_note_overload_candidate_failed: candidate 'func(a: A)->s32' stops here: its '#fwd' parameter 'a' cannot take a copy of non-copyable type 'A' unless the value is passed with '#move'
            10:12 sema_note_overload_candidate_failed: candidate 'h' stops here: its '#move' parameter 'a' cannot take a copy of non-copyable type 'A' unless the value is passed with '#move'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct A { id: s32 }
            impl A { mtd opDrop() {} }
            func f(a: A) { var x = #move a
             discard x }
            #main { let b = A{1}
             var c = #move b
             discard c }
            """
    let expected =
        """3:30 sema_err_not_supported: moving a value that the caller keeps is not supported yet by this compiler"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct A { id: s32 }
            impl A { mtd opDrop() { Swag.print("~", .id) } }
            func f()->A => {5}
            #main {
             var c = #move f()
             discard c }
            """
    expectOutput(source, "~5")
}

#test
{
    let source =
        """
            func f(a: #move s32)->s32 => a + 1
            func g(p: #move string)->u64 => p.count
            #main { var a = 4
             let b = #move a
             Swag.print(f(a), f(#move a), b, g("abc"), a) }
            """
    expectOutput(source, "55434")
}

#test
{
    let source =
        """
            struct A { id: s32 }
            func f(a: *A) { a.id = 1 }
            #main { var a = A{3}
             f(#move a) }
            """
    let expected =
        """4:4 sema_err_move_arg_param_not_move: cannot pass a '#move' argument to a pointer parameter; [help] remove '#move' from the argument, or declare the parameter type with '#move'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct A { p: *s32 }
            impl A { mtd opDrop() { Swag.print("~", deref .p) } }
            #main { var x = 5
             var a: A
             a = {p: ref x}
             Swag.print("|")
             var b = #move a
             discard b }
            """
    let expected =
        """7:8 sema_err_move_source_no_default: cannot consume a value of type 'A' with '#move' because its moved-from source has 'opDrop' and needs explicit initialization; [help] give every required field a valid default, or avoid this ownership transfer"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct A { p: *s32 }
            impl A { mtd opDrop() { Swag.print("~", deref .p) } }
            #main { var x = 5
             var a: A
             if x == 5 { a = {p: ref x} } else { a = {p: ref x} }
             Swag.print("|")
             var c: A
             discard a }
            """
    let expected =
        """7:6 sema_err_definite_init_drop: 'c' may be dropped before it is definitely initialized; [help] initialize it on every path before this assignment or exit"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct A { id: s32 }
            impl A { mtd opDrop(x: s32) { discard x }
             mtd opPostCopy()->s32 { return .id }
             mtd const opPostMove() { }
             func opPostZorg() {} }
            struct B { id: s32 }
            impl B { mtd opDrop() fail { }
             func opPostCopy() {}
             mtd opPostMove() {}
             mtd opPostMove() {} }
            #main { }
            """
    let expected =
        """
            5:7 sema_err_spec_op_unknown: unknown operator overload 'opPostZorg'
            5:7 sema_note_spec_op_reserved: function names starting with 'op' followed by an uppercase letter are reserved for operator overloading
            2:14 sema_err_spec_op_signature: signature of operator overload 'opDrop' does not match its contract
            2:14 sema_note_expected_signature: expected signature: 'mtd opDrop()'
            3:6 sema_err_spec_op_signature: signature of operator overload 'opPostCopy' does not match its contract
            3:6 sema_note_expected_signature: expected signature: 'mtd opPostCopy()'
            7:14 sema_err_spec_op_signature: signature of operator overload 'opDrop' does not match its contract
            7:14 sema_note_expected_signature: expected signature: 'mtd opDrop()'
            8:7 sema_err_spec_op_signature: signature of operator overload 'opPostCopy' does not match its contract
            8:7 sema_note_expected_signature: expected signature: 'mtd opPostCopy()'
            10:6 sema_err_already_defined: 'opPostMove' is already defined in this scope
            9:6 sema_note_other_definition: previous definition of 'opPostMove' is here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct A { id: s32 }
            impl A { mtd opDrop() { Swag.print("~", .id, " ") }
             mtd get()->s32 => .id }
            #main { var a = A{3}
             Swag.print((#move a).get(), "|")
             a = A{4}
             discard #move a
             Swag.print("|")
             var i = 0
             a = A{5}
             while i < 2 { let q = #move a
               i += 1
               Swag.print(q.id) } }
            """
    expectOutput(source, "3|~3 ~0 ~4 |~0 5~5 0~0 ~0 ")
}

#test
{
    let source =
        """
            struct A { id: s32 }
            impl A { mtd opDrop() { Swag.print("~", .id, " ") }
             mtd opPostCopy() { Swag.print("c", .id, " ") } }
            func make(i: s32)->A => {id: i}
            #main { var a, b = make(3)
             Swag.print("|")
             a, b = make(4)
             discard [a.id, b.id]
             Swag.print("|") }
            """
    expectOutput(source, "c3 c3 ~3 |~3 c4 ~3 c4 ~4 |~4 ~4 ")
}

#test
{
    let source =
        """
            struct RGB { r, g, b: s32 }
            struct T { id: s32 = 3 }
            impl T { mtd opDrop() { Swag.print("~", .id, " ") }
             mtd opPostCopy() { Swag.print("c", .id, " ") }
             mtd opPostMove() { Swag.print("m", .id, " ") } }
            #main {
             var x = 666
             Swag.init(x)
             Swag.print(x, " ")
             Swag.init(x)(5)
             Swag.print(x, " ")
             var a = [1, 2, 3]
             Swag.init(ref a, 2)
             Swag.print(a[0], a[1], a[2], " ")
             Swag.init(ref a[0], 2)(55)
             Swag.print(a[0], a[1], a[2], " ")
             Swag.init(a)(7)
             Swag.print(a[0], a[1], a[2], " ")
             Swag.init(a)
             Swag.print(a[0], a[1], a[2], " ")
             var c: RGB
             Swag.init(c)(5, 6, 7)
             Swag.print(c.r, c.g, c.b, " ")
             Swag.init(c)(1)
             Swag.print(c.r, c.g, c.b, " ")
             Swag.init(ref c)
             Swag.print(c.r, c.g, c.b, " ")
             var cs: [4] RGB
             var n = 3
             Swag.init(ref cs, n)(1, 2, 3)
             Swag.print(cs[0].b, cs[2].b, cs[3].b, " ")
             var t: [3] T
             Swag.drop(t)
             Swag.print("|")
             Swag.init(ref t, 2)
             t[0].id = 8
             Swag.postCopy(ref t, 2)
             Swag.postMove(ref t[1], 2)
             Swag.drop(ref t[0])
             Swag.print("|")
             let one = T{9}
             Swag.init(ref t, 2)(one)
             Swag.print("|")
             Swag.init(t[0])(t[1])
             Swag.print("|") }
            """
    expectOutput(source, "0 5 003 55553 777 000 567 100 000 330 ~3 ~3 ~3 |c8 c3 m3 m3 ~8 |c9 c9 |c9 |~9 ~9 ~9 ~3 ")
}

#test
{
    let source =
        """
            struct T { id: s32 = 3 }
            impl T { mtd opDrop() { Swag.print("~", .id, " ") }
             mtd opPostCopy() { Swag.print("c", .id, " ") }
             mtd opPostMove() { Swag.print("m", .id, " ") } }
            struct W { a: T
             b: [2] T }
            #main {
             var w: W
             w.b[1].id = 4
             var v = w
             Swag.print("|")
             v.b = w.b
             Swag.print("|")
             v = #move w
             Swag.print("|")
             v.a = #nodrop T{5}
             Swag.print("|")
             v.a = #relocate w.a
             Swag.print("|") }
            """
    expectOutput(source, "c3 c3 c4 |~3 ~4 c3 c4 |~3 ~4 ~3 m3 m3 m4 |m5 |m3 |~3 ~4 ~3 ~3 ~3 ~3 ")
}

#test
{
    let source =
        """
            struct T { id: s32 }
            impl T { mtd opDrop() { Swag.print("~", .id, " ") }
             mtd opPostCopy() { Swag.print("c", .id, " ") } }
            struct P { a, b: T }
            #[Swag.NoInline] func mk(i: s32)->T fail { if i > 5 { fail Swag.BaseError{"no"} }
             return {i} }
            func two(i: s32)->P fail { let a = try mk(i)
             return P{a, try mk(i + 1)} }
            func arg(t: T, i: s32)->s32 fail { if i > 1 { fail Swag.BaseError{"x"} }
             return t.id }
            #main {
             let a = catch mk(1) orelse T{50}
             let b = catch mk(7) orelse T{51}
             Swag.print("|")
             let c = catch two(5) orelse P{{60}, {61}}
             Swag.print(c.a.id, "|")
             let d = catch two(3) orelse P{{60}, {61}}
             Swag.print(d.a.id, "|")
             let e = catch arg(assume mk(2), 1) orelse 5
             Swag.print(e, "|")
             let f = catch arg(assume mk(3), 2) orelse 5
             Swag.print(f, "|")
             catch { let q = try mk(3)
              discard try arg(q, 3) } as err { Swag.print("h ") }
             Swag.print("|")
             for i in 3 { let z = catch mk(i + 4) { Swag.print("s ")
               continue }
              Swag.print(z.id, " ") }
             discard [a.id, b.id] }
            """
    let expected =
        """24:30 sema_err_unused_variable: unused variable 'err'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct R { id: s32 }
            impl R { mtd opDrop() { Swag.print("~", .id, " ") } }
            var G = R{3}
            var A: [2] R = [R{5}, R{6}]
            #main { Swag.print("main ")
             G = R{7} }
            """
    expectOutput(source, "main ~3 ")
}

#test
{
    let source =
        """
            struct A { id: s32 }
            func f(a: *A) { a.id = 1 }
            #main { var a = A{3}
             f(#move a) }
            """
    let expected =
        """4:4 sema_err_move_arg_param_not_move: cannot pass a '#move' argument to a pointer parameter; [help] remove '#move' from the argument, or declare the parameter type with '#move'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct A { id: s32 }
            #main { var a: #move A = A{3}
             discard a }
            """
    let expected =
        """2:16 sema_err_move_ref_type_context: move type '#move A' is only allowed as a function parameter type; [help] declare the parameter type with '#move', and pass the value with '#move' at the call site"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct A { id: s32 }
            struct B { a: #move A }
            #main { var b: B
             discard b }
            """
    let expected =
        """2:15 sema_err_move_ref_type_context: move type '#move A' is only allowed as a function parameter type; [help] declare the parameter type with '#move', and pass the value with '#move' at the call site"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct A { id: s32 }
            func f()->#move A => A{2}
            #main { discard f() }
            """
    let expected =
        """2:11 sema_err_move_ref_type_context: move type '#move A' is only allowed as a function parameter type; [help] declare the parameter type with '#move', and pass the value with '#move' at the call site"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct A { id: s32 }
            impl A { mtd opPostCopy() { Swag.print("c") }
             mtd opPostMove() { Swag.print("m") } }
            func f(a: A) { Swag.print("copy", a.id, " ") }
            func f(a: #move A) { Swag.print("move", a.id, " ") }
            func mk()->A => {4}
            #main { var a = A{3}
             f(a)
             f(#move a)
             f(mk())
             f({5})
             let k = A{6}
             f(k) }
            """
    expectOutput(source, "copy3 move3 copy4 copy5 copy6 ")
}

#test
{
    let source =
        """
            struct A { id: s32 }
            #main { var a, b: A
             a = #relocate #move b
             a = #nodrop #relocate b }
            """
    let expected =
        """
            3:6 sema_err_relocate_modifier_conflict: '#relocate' cannot be combined with '#move' or '#nodrop'; [help] '#relocate' already implies an uninitialized target and an abandoned source
            4:14 sema_err_relocate_modifier_conflict: '#relocate' cannot be combined with '#move' or '#nodrop'; [help] '#relocate' already implies an uninitialized target and an abandoned source
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct A { id: s32 }
            impl A { mtd opDrop() {} }
            const K = A{3}
            #main { var a = #move K
             discard a.id }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct A { id: s32 }
            impl A { mtd opDrop() { Swag.print("~", .id, " ") }
             mtd opPostCopy() {} }
            struct B { x, y: A }
            #main { var b = B{{1}, {2}}
             var c = #move b.x
             Swag.print(c.id, b.x.id, b.y.id, " ")
             var p = ref b
             var d = #move p.y
             Swag.print(d.id, b.y.id, " ")
             var arr = [A{7}, A{8}]
             var e = #move arr[1]
             Swag.print(e.id, arr[1].id, " ") }
            """
    expectOutput(source, "102 20 80 ~8 ~7 ~0 ~2 ~1 ~0 ~0 ")
}

#test
{
    let source =
        """
            #[Swag.NoCopy] struct A { id: s32 }
            func f(a: *A)->A => deref a
            func g(a: A)->A => a
            #main { var a = A{3}
             discard [f(ref a).id, g(a).id] }
            """
    let expected =
        """
            2:21 sema_err_cannot_copy_nocopy: cannot copy a value of non-copyable type 'A'; [help] transfer ownership with '#move', or remove '#[Swag.NoCopy]' from the type
            3:20 sema_err_cannot_copy_nocopy: cannot copy a value of non-copyable type 'A'; [help] transfer ownership with '#move', or remove '#[Swag.NoCopy]' from the type
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct A { id: s32 }
            impl A { mtd opDrop() { Swag.print("~", .id, " ") } }
            func mk(i: s32)->A { let a = A{i}
             return a }
            func pick(b: bool)->A { var x = A{1}
             var y = A{2}
             if b { return x }
             return y }
            #main { var a = mk(3)
             a = mk(4)
             let b = #move a
             let c = pick(true)
             let d = [mk(5), pick(false)]
             for e in d { Swag.print(e.id, "") }
             let f = b.id > 2 ? mk(8) : mk(9)
             discard [c.id, f.id]
             Swag.print("|") }
            """
    expectOutput(source, "~3 ~2 ~1 52|~8 ~5 ~2 ~1 ~4 ")
}

#test
{
    let source =
        """
            var N: s32
            struct R { id: s32 }
            impl R { mtd opDrop() { if .id != 0 { N -= 1 } }
             mtd opPostCopy() { if .id != 0 { N += 1 } }
             mtd const ok()->bool => .id > 0
             mtd self()->*R => me }
            func mk(i: s32)->R { N += i != 0 ? 1 : 0
             return {i} }
            func may(i: s32)->R fail { if i > 3 { fail Swag.BaseError{"no"} }
             return mk(i) }
            func sum(a, b: R)->s32 => a.id + b.id
            func loops(n: s32)->s32 { var t = 0
             for i in n { let a = mk(i)
              if a.id == 2 { continue }
              for j in 3 { let b = [mk(j), a]
               if j == 1 and mk(1).ok() { break }
               t += b[0].id + b[1].id }
              if a.id == 5 { return t } }
             return t }
            func sw(i: s32)->R { switch mk(i).id {
             case 1: return mk(7)
             case 2: let q = mk(8)
              return q
             case 3:
              let q = mk(9)
              if q.ok() or mk(3).ok() { fallthrough }
             case 4: return i == 3 ? mk(1) : mk(2)
             default: break }
             return R{} }
            func tr(i: s32)->s32 fail { let a = mk(1)
             let b = sum(try may(i), try may(i + 1))
             return a.id + b }
            func un(i: s32)->R { var r: R
             if i == 1 { r = mk(4) } else if i == 2 { r = mk(5)
              return r }
             return r }
            #main {
             Swag.print(loops(7), " ", N, "|")
             for i in 6 { let r = sw(cast(s32, i))
              Swag.print(r.id, " ") }
             Swag.print(N, "|")
             for i in 5 { Swag.print(catch tr(cast(s32, i)) orelse -1, " ") }
             Swag.print(N, "|")
             for i in 3 { Swag.print(un(cast(s32, i)).id, " ") }
             Swag.print(N, "|")
             var i = 3
             while mk(i).ok() and mk(i).self().id > 0 { i -= 1 }
             Swag.print(N, "|")
             var a = mk(1)
             a = i == 0 ? a : mk(2)
             a = #move a
             a = a
             a = sum(a, mk(3)) > 0 ? mk(4) : a
             Swag.print(a.id, " ", N, "|")
             for { let z = catch may(i) { break }
              i += z.id == 0 ? 1 : 1 }
             Swag.print(N, " ", i) }
            """
    expectOutput(source, "13 0|0 7 8 1 2 0 0|2 4 6 -1 -1 0|0 4 5 0|0|4 1|1 4")
}

#test
{
    let source =
        """
            var N: s32
            struct Box!{T} { v: T
             on: bool }
            impl Box { mtd opDrop() { N += 1 }
             mtd set(v: #move T) { .v = #move v
              .on = true }
             mtd get()->T => .v }
            struct R { id: s32 = 1 }
            impl R { mtd opDrop() { Swag.print("~", .id, " ") }
             mtd opPostCopy() { Swag.print("c", .id, " ") } }
            #main { scope { var b: Box!{R}
              b.set(R{3})
              var r = R{4}
              b.set(#move r)
              Swag.print("|")
              b.set(r)
              Swag.print("|") }
             Swag.print(N) }
            """
    expectOutput(source, "~1 ~1 ~3 |c1 ~4 ~1 |~1 ~1 1")
}

#test
{
    let source =
        """
            struct R { id: s32 }
            impl R { mtd opDrop() { Swag.print("~", .id, " ") } }
            func f(e: bool)->s32 { var a = R{1}
             defer { var t = R{10}
              Swag.print("d", t.id, a.id, " ") }
             var b = R{2}
             defer Swag.print("e", b.id, " ")
             if e { let c = R{3}
              defer Swag.print("i ")
              return a.id + c.id }
             return 0 }
            #main { Swag.print(f(true), "|", f(false)) }
            """
    expectOutput(source, "i ~3 e2 ~2 d101 ~10 ~1 e2 ~2 d101 ~10 ~1 4|0")
}

#test
{
    let source =
        """
            struct R { id: s32 }
            impl R { mtd opDrop() { Swag.print("~", .id, " ") }
             mtd opPostCopy() { Swag.print("c", .id, " ") } }
            struct Q { a: [2, 2] R
             t: struct {x: R, y: s32} }
            #main { var q: Q
             for i in 2 { for j in 2 { q.a[i, j].id = cast(s32, i * 2 + j) } }
             q.t = {x: R{9}, y: 3}
             Swag.print("|")
             var w = q
             Swag.print("|")
             let z = w.a[1]
             Swag.print("|")
             w.a[0] = z
             Swag.print("|")
             let (m, n) = (R{20}, R{21})
             discard [m.id, n.id]
             Swag.print("|") }
            """
    expectOutput(source, "~0 |c0 c1 c2 c3 c9 |c2 c3 |~0 ~1 c2 c3 ||~21 ~20 ~2 ~3 ~9 ~2 ~3 ~2 ~3 ~9 ~0 ~1 ~2 ~3 ")
}

#test
{
    let source =
        """
            struct R { id: s32 }
            impl R { mtd opDrop() { Swag.print("~", .id, " ") }
             mtd opPostCopy() { Swag.print("c", .id, " ") } }
            struct E { }
            impl E { mtd opDrop() { Swag.print("E ") } }
            func g(a: R...)->u64 => a.count
            #main { var e: E
             discard e
             var r = R{1}
             Swag.print(g(r, R{2}), "|")
             let p = ref r
             let s = deref p
             Swag.print("|")
             with r { .id = 3 }
             let u = true ? r : s
             discard u
             Swag.print("|") }
            """
    expectOutput(source, "2|c1 |c3 |~3 ~1 ~3 E ")
}

// What a path builds ends with the statement when its value can refer to it, on this path only.
#test
{
    let source =
        """
            struct R { id: s32 }
            impl R {
             mtd opDrop() { Swag.print("~", .id, " ")
              .id = -.id }
             mtd const view()->*const s32 => ref .id
             mtd const mine(isThere: bool)->maybe *const R => isThere ? me : null
             mtd const beside(other: *const s32, isThere: bool)->maybe *const R => isThere and deref other != 0 ? me : null
            }
            func make(id: s32)->R { return {id: id} }
            func show(p: *const s32)->s32 { Swag.print("=", deref p, " ")
             return deref p }
            func pick(p: maybe *const s32, isThere: bool)->maybe *const s32 => isThere ? p : null
            func choose(b: bool)->R => b ? make(50) : make(show(make(51).view()) + 1)
            #main {
             for i in 2 {
              let b = i == 0
              discard show(b ? make(1).view() : make(2).view())
              discard show(pick(make(10).view(), b) orelse make(11).view())
              discard show(make(30).mine(true)?.beside(make(31).view(), b)?.view() orelse make(32).view())
              let n = make(40).mine(b)?.beside(make(41).view(), true)?.id orelse 7
              Swag.print("n", n, " ")
              let c = choose(b)
              Swag.print("c", c.id, " ")
             }
            }
            """
    expectOutput(source, "=1 ~1 =10 ~10 =30 ~31 ~30 ~41 ~40 n40 c50 ~50 =2 ~2 =11 ~11 ~10 =32 ~32 ~31 ~30 ~40 n7 =51 ~51 c52 ~52 ")
}

// What a call that can fail gives can be moved into a variable.
#test
{
    let source =
        """
            struct Part
            {
                n: s32
            }
            impl Part
            {
                mtd opDrop()
                {
                    Swag.print("drop", .n, " ")
                }
            }
            struct Refused {}
            func make(n: s32)->Part fail
            {
                if n > 5
                {
                    fail Refused{}
                }

                return Part{n}
            }
            #main
            {
                var part = #move expect make(3)
                part = #move expect make(4)
                Swag.print(part.n, "\\n")
            }
            """
    expectOutput(source, "drop3 4\ndrop4 ")
}

// `#move` replaces a value whose type can also be set from what it converts to.
#test
{
    let source =
        """
            struct Text { p: maybe *s32 }
            impl Text
            {
                #[Swag.Implicit]
                mtd const opCast()->bool { Swag.print("cast ")
                    return .p != null }
                mtd opSet(v: bool) { discard v
                    Swag.print("set ") }
                mtd opDrop() { Swag.print("drop ") }
                mtd opPostCopy() { Swag.print("copy ") }
                mtd opPostMove() { Swag.print("move ") }
            }
            struct Holder { text: Text }
            #main
            {
                var a, b, c: Text
                var r: Holder
                a = b
                Swag.print("| ")
                a = #move b
                Swag.print("| ")
                r.text = #move c
                Swag.print("| ")
                a =#move r.text
                Swag.print("| ")
            }
            """
    expectOutput(source, "cast set | drop move | drop move | drop move | drop drop ")
}
