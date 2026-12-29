using Core

// Functions that give a meaning to the operators, the indices and the loops.

#test
{
    let source =
        """
            struct V { items: [5] s32, n: u64 }
            impl V {
                mtd const opCount()->u64 => .n
                mtd opData()->[*] s32 => ref .items[0]
            }
            #main {
                var v: V
                v.n = 3
                Swag.print(" ", v.count, "\\n")
                v.buffer[1] = 4
                Swag.print(v.items[1], "\\n")
                let p = ref v
                Swag.print(p.count, "\\n")
                for _ in v { Swag.print("x") }
            }
            """
    expectOutput(source, " 3\n4\n3\nxxx")
}

#test
{
    let source =
        """
            struct V { items: [5] s32 }
            impl V {
                mtd const opIndex(i: u64)->s32 => .items[i]
            }
            #main {
                var v: V
                v.items[2] = 7
                let i = 2
                Swag.print(v[2], v[0], v[i], "\\n")
                let p = ref v
                Swag.print(p[2], "\\n")
            }
            """
    expectOutput(source, "707\n7\n")
}

#test
{
    let source =
        """
            struct P { x, y: s32 }
            struct V { items: [5] P }
            impl V {
                mtd const opIndex(i: u64)->P { Swag.print("r")
                    return .items[i] }
                mtd opIndexPtr(i: u64)->*P { Swag.print("p")
                    return ref .items[i] }
            }
            #main {
                var v: V
                v[1] = {3, 4}
                v[1].x += 10
                v[2].y = 5
                let q = v[1]
                Swag.print(q.x, " ", q.y, " ", v[2].y, "\\n")
                let r = ref v[2]
                r.x = 9
                Swag.print(v[2].x, "\\n")
                let w = v
                Swag.print(w[2].x, "\\n")
            }
            """
    expectOutput(source, "ppprp13 4 5\npp9\nr9\n")
}

// The index is computed once, also for the address of what is only read.
#test
{
    let source =
        """
            struct V { items: [4] s32 }
            impl V {
                mtd opIndexPtr(i: u64)->*s32 => ref .items[i]
                mtd const opIndexPtr(i: u64)->*const s32 => ref .items[i]
            }
            var turns: u64
            func next()->u64 { turns += 1
                return turns }
            func see(v: *const V) {
                let item = ref v[next()]
                Swag.print(deref item, " ", turns, "\\n")
            }
            #main {
                var v: V
                v.items = [10, 20, 30, 40]
                see(ref v)
                see(ref v)
            }
            """
    expectOutput(source, "20 1\n30 2\n")
}

// A loop over the result of a call rather reads it, and one over a part of that result can write there.
#test
{
    let source =
        """
            struct V { items: [2] s32 }
            struct W { part: V }
            impl V {
                #[Swag.Macro]
                mtd opVisit!{ptr: bool}(stmt: #code(item)) {
                    Swag.print("w")
                    #inject(stmt, item = .items[0])
                }
                #[Swag.Macro]
                mtd const opVisit!{ptr: bool}(stmt: #code(item)) {
                    Swag.print("r")
                    #inject(stmt, item = .items[1])
                }
            }
            func make()->V => V{[1, 2]}
            func whole()->W => W{V{[3, 4]}}
            #main {
                var v = make()
                let l = make()
                for x in v { Swag.print(x, " ") }
                for x in l { Swag.print(x, " ") }
                for x in make() { Swag.print(x, " ") }
                for x in whole().part { Swag.print(x, " ") }
            }
            """
    expectOutput(source, "w1 r2 r2 w3 ")
}

#test
{
    let source =
        """
            struct V { items: [5] s32 }
            impl V {
                mtd const opIndex(i: u64)->s32 => .items[i]
                mtd opIndexSet(i: u64, value: s32) { Swag.print("set", i, "\\n")
                    .items[i] = value }
                mtd opIndexAssign!{op: Swag.Operator}(i: u64, value: s32) {
                    #static if op == .AddAssign {
                        .items[i] += value
                    } else {
                        #static if op == .MulAssign {
                            .items[i] *= value
                        } else {
                            .items[i] = -1
                        }
                    }
                }
            }
            #main {
                var v: V
                v[1] = 3
                v[1] += 4
                v[1] *= 2
                v[2] -= 2
                Swag.print(v[1], " ", v[2], "\\n")
            }
            """
    expectOutput(source, "set1\n14 -1\n")
}

#test
{
    let source =
        """
            struct M { a: [2, 3] s32 }
            impl M {
                mtd const opIndex(i, j: u64)->s32 => .a[i, j]
                mtd opIndexSet(i, j: u64, value: s32) { .a[i, j] = value }
            }
            #main {
                var m: M
                m[1, 2] = 5
                Swag.print(m[1, 2], m[0, 0], "\\n")
            }
            """
    expectOutput(source, "50\n")
}

#test
{
    let source =
        """
            struct V { items: [6] s32 }
            impl V {
                mtd const opCount()->u64 => 6
                mtd const opSlice(low, up: u64)->[..] const s32 { Swag.print(low, "-", up, " ")
                    return .items[low to up] }
            }
            #main {
                var v: V
                v.items = [1, 2, 3, 4, 5, 6]
                let a = v[1 to 3]
                let c = v[1 until 3]
                let d = v[2 to]
                var n = 4_u64
                n += 0
                let e = v[to n]
                Swag.print(a.count, c.count, d.count, e.count, "\\n")
            }
            """
    expectOutput(source, "1-3 1-2 2-5 0-4 3245\n")
}

#test
{
    let source =
        """
            struct V { items: [4] s32 }
            impl V {
                #[Swag.Macro]
                mtd opVisit!{ptr: bool}(stmt: #code(item, index: u64)) {
                    for i in 4 {
                        #static if ptr {
                            #inject(stmt, item = ref .items[i], index = i)
                        } else {
                            #inject(stmt, item = .items[i], index = i)
                        }
                    }
                }
            }
            #main {
                var v: V
                v.items = [1, 2, 3, 4]
                for ref x in v { deref x *= 2 }
                for x in v { Swag.print(x, ",") }
                for x, i in v { Swag.print(x, ":", i, ",") }
                for x in v where x > 4 { Swag.print("[", x, "]") }
                for x in v {
                    if x == 4 { continue }
                    if x == 8 { break }
                    Swag.print("<", x, ">")
                }
            }
            """
    expectOutput(source, "2,4,6,8,2:0,4:1,6:2,8:3,[6][8]<2><6>")
}

#test
{
    let source =
        """
            struct V { items: [4] s32 }
            impl V {
                #[Swag.Macro]
                mtd const opVisit!{ptr: bool}(stmt: #code(item, index: u64)) {
                    for i in 4 { #inject(stmt, item = .items[i], index = i) }
                }
            }
            func find(v: V, n: s32)->u64 {
                for x, i in v where x == n { return i }
                return 99
            }
            #main {
                var v: V
                v.items = [1, 2, 3, 4]
                Swag.print(find(v, 3), " ", find(v, 9), "\\n")
                var sum = 0
                for x in v {
                    for y in v { sum += x * y }
                }
                Swag.print(sum, "\\n")
            }
            """
    expectOutput(source, "2 99\n100\n")
}

#test
{
    let source =
        """
            struct V { x: s32 }
            impl V {
                mtd const opCount()->s32 => 1
                mtd const opIndex(i: u64) {}
                mtd const opSlice(low: u64)->string => "a"
                mtd opIndexPtr(i: u64)->[*] s32 => ref .x
            }
            #main { let v: V }
            """
    let expected =
        """
            3:15 sema_err_spec_op_signature: signature of operator overload 'opCount' does not match its contract
            3:15 sema_note_expected_signature: expected signature: 'mtd opCount() -> u64'
            4:15 sema_err_spec_op_signature: signature of operator overload 'opIndex' does not match its contract
            4:15 sema_note_expected_signature: expected signature: 'mtd opIndex(index: <type>[, index: <same type>...]) -> <type>'
            5:15 sema_err_spec_op_signature: signature of operator overload 'opSlice' does not match its contract
            5:15 sema_note_expected_signature: expected signature: 'mtd opSlice(low: u64, up: u64) -> <string or slice>'
            6:9 sema_err_spec_op_signature: signature of operator overload 'opIndexPtr' does not match its contract
            6:9 sema_note_expected_signature: expected signature: 'mtd opIndexPtr(index: <type>[, index: <same type>...]) -> *<type>'
            4:23 sema_err_unused_parameter: unused parameter 'i'; [help] name it '_', or keep the name with 'discard i'
            5:23 sema_err_unused_parameter: unused parameter 'low'; [help] name it '_', or keep the name with 'discard low'
            6:20 sema_err_unused_parameter: unused parameter 'i'; [help] name it '_', or keep the name with 'discard i'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct V { x: s32 }
            impl V {
                mtd const opFoo()->s32 => 1
            }
            #main { let v: V }
            """
    let expected =
        """
            3:15 sema_err_spec_op_unknown: unknown operator overload 'opFoo'
            3:15 sema_note_spec_op_reserved: function names starting with 'op' followed by an uppercase letter are reserved for operator overloading
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct A { items: [3] s32 }
            impl A {
                mtd const opCount()->u64 => 3
                mtd opIndex(i: u64)->s32 => .items[i]
            }
            struct B {
                using a: A
                z: s32
            }
            #main {
                var b: B
                b.items[1] = 6
                Swag.print(b[1], b.count, "\\n")
            }
            """
    expectOutput(source, "63\n")
}

#test
{
    let source =
        """
            struct V { items: [6] s32 }
            impl V {
                mtd const opSlice(low, up: u64)->[..] const s32 => .items[low to up]
            }
            #main {
                var v: V
                let a = v[1 until 1]
                let c = v[3 to 1]
            }
            """
    let expected =
        """
            7:15 sema_err_range_empty_op_slice: 'opSlice' receives an inclusive upper bound and cannot represent the empty range 1 until 1; [help] guard the empty case before slicing
            8:15 sema_err_range_invalid_bounds: range lower bound 3 is greater than upper bound 1; [help] swap or adjust the bounds
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct V { x: s32 }
            impl V { mtd const opIndex(i: u64)->s32 => .x }
            #main {
                var v: V
                let a = v["a"]
                v[1] = 2
            }
            """
    let expected =
        """
            5:15 sema_err_index_not_int: index needs an integer, found 'string'
            6:5 sema_err_assign_not_lvalue: cannot assign to this expression because it is not assignable; [help] assign to a variable, field, or index expression instead
            2:28 sema_err_unused_parameter: unused parameter 'i'; [help] name it '_', or keep the name with 'discard i'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct V { x: s32 }
            #main {
                var v: V
                let a = v[0]
                for x in v {}
                for x in v where true {}
            }
            """
    let expected =
        """
            4:13 sema_err_type_not_indexable: type 'V' is not indexable; [help] use an array or slice, or define 'opIndex' or 'opIndexPtr' for this type
            5:14 sema_err_type_not_visitable: type 'V' cannot be iterated with 'for'; [help] use an iterable type, or define 'opVisit' for this type
            6:14 sema_err_type_not_visitable: type 'V' cannot be iterated with 'for'; [help] use an iterable type, or define 'opVisit' for this type
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct V { x: s32 }
            impl V {
                mtd const opIndex(i: u64)->s32 => cast(s32, i) + 1
                mtd const opIndex(name: string)->s32 => cast(s32, name.count) + 10 + .x
            }
            #main {
                var v: V
                Swag.print(v[4], " ", v["abc"], "\\n")
            }
            """
    expectOutput(source, "5 13\n")
}

#test
{
    let source =
        """
            struct V { x: s32 }
            impl V {
                mtd const opIndex(i: u64)->s32 => cast(s32, i) + .x
                mtd opIndexSet(i: u64, value: s32) { .x = value + cast(s32, i) }
            }
            #main {
                var v: V
                var i = 3_s32
                v[i] = 5
                Swag.print(v[i], "\\n")
                let u = 2_u8
                Swag.print(v[u], "\\n")
            }
            """
    expectOutput(source, "11\n10\n")
}

#test
{
    let source =
        """
            struct L { items: [3] s32 }
            impl L {
                mtd const opIndex(i: u64)->s32 => .items[i]
                mtd opIndexPtr(i: u64)->*s32 => ref .items[i]
            }
            struct G { rows: [2] L }
            impl G {
                mtd opIndexPtr(i: u64)->*L => ref .rows[i]
                mtd const opCount()->u64 => 2
            }
            #main {
                var g: G
                g[1][2] = 5
                g[1][2] += 5
                g.rows[0][1] = 3
                Swag.print(g[1][2], g[0][1], g.count, "\\n")
                var arr: [2] G
                arr[1][0][0] = 4
                Swag.print(arr[1][0][0], arr[0][0][0], "\\n")
                let q = ref g[0]
                q[2] = 8
                Swag.print(g[0][2], "\\n")
                g[0].items[2] -= 1
                Swag.print(g[0][2], "\\n")
            }
            """
    expectOutput(source, "1032\n40\n8\n7\n")
}

#test
{
    let source =
        """
            struct R { n: s32 }
            impl R { mtd opDrop() { Swag.print("d", .n, " ") }
             mtd opPostCopy() { .n += 100 } }
            struct L { items: [2] R }
            impl L {
                mtd const opIndex(i: u64)->R => .items[i]
                mtd opIndexSet(i: u64, value: R) { .items[i] = value }
            }
            #main {
                var l: L
                l.items[0].n = 1
                l.items[1].n = 2
                let a = l[0]
                Swag.print(a.n, " ", l[1].n, " ")
                l[1] = R{5}
                Swag.print("e ")
            }
            """
    expectOutput(source, "101 102 d102 d2 e d101 d1 d105 ")
}

#test
{
    let source =
        """
            struct Box!{T} { items: [3] T }
            impl Box {
                mtd const opIndex(i: u64)->T => .items[i]
                mtd opIndexPtr(i: u64)->*T => ref .items[i]
                mtd const opCount()->u64 => 3
                mtd opSlice(low, up: u64)->[..] T => .items[low to up]
                mtd const opSlice(low, up: u64)->[..] const T => .items[low to up]
                #[Swag.Macro]
                mtd opVisit!{ptr: bool}(stmt: #code(item, index: u64)) {
                    for i in 3 {
                        #static if ptr
            {
            #inject(stmt, item = ref .items[i], index = i)
            }
                        else
            {
            #inject(stmt, item = .items[i], index = i)
            }
                    }
                }
            }
            #main {
                var b: Box!{f32}
                b[1] = 2.5
                b[2] += 1
                for ref x, i in b { deref x += cast(f32, i) }
                for x in b { Swag.print(x, " ") }
                var s = b[0 to 1]
                s[0] = 9
                Swag.print(b[0], " ", b[to 0].count, " ", b[1 to].count, "\\n")
                let p = ref b
                for x in p where x > 3 { Swag.print("[", x, "]") }
            }
            """
    expectOutput(source, "0.0 3.50000000 3.0 9.0 1 2\n[9.0][3.50000000]")
}

#test
{
    let source =
        """
            struct Row { base: [*] s32 }
            impl Row {
                mtd const opIndex(i: u64)->s32 => .base[i]
                mtd const opIndexSet(i: u64, value: s32) { .base[i] = value }
            }
            func row(b: [*] s32)->Row => {b}
            #main {
                var a: [3] s32
                row(ref a[0])[1] = 5
                Swag.print(a[1], "\\n")
            }
            """
    let expected =
        """
            9:5 sema_err_assign_to_temporary: cannot assign into the temporary copy returned by 'row'; [help] write through a pointer to the original, or store the copy in a 'var' first
            9:5 sema_note_temporary_copy_here: temporary copy of type 'Row' originates here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Row { base: [*] s32 }
            impl Row {
                mtd const opIndexPtr(i: u64)->*s32 => ref .base[i]
            }
            func row(b: [*] s32)->Row => {b}
            #main {
                var a: [3] s32
                row(ref a[0])[1] = 5
                row(ref a[0])[2] += 5
                Swag.print(a[1], a[2], "\\n")
            }
            """
    let expected =
        """
            8:5 sema_err_assign_to_temporary: cannot assign into the temporary copy returned by 'row'; [help] write through a pointer to the original, or store the copy in a 'var' first
            8:5 sema_note_temporary_copy_here: temporary copy of type 'Row' originates here
            9:5 sema_err_assign_to_temporary: cannot assign into the temporary copy returned by 'row'; [help] write through a pointer to the original, or store the copy in a 'var' first
            9:5 sema_note_temporary_copy_here: temporary copy of type 'Row' originates here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Row { base: [3] s32 }
            impl Row {
                mtd opIndexPtr(i: u64)->*s32 => ref .base[i]
            }
            func row()->Row => {[1, 2, 3]}
            #main {
                row()[1] = 5
                Swag.print(row()[2], "\\n")
            }
            """
    let expected =
        """
            7:5 sema_err_assign_to_temporary: cannot assign into the temporary copy returned by 'row'; [help] write through a pointer to the original, or store the copy in a 'var' first
            7:5 sema_note_temporary_copy_here: temporary copy of type 'Row' originates here
            8:16 sema_err_cannot_cast_const: 'opIndexPtr' needs a receiver of type '*Row', but it is called on 'Row'; [help] call it on a mutable value, or declare it with 'mtd const' if it does not change its receiver
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct V { x: s32 }
            impl V { mtd const opIndex(i: u64)->s32 => .x + cast(s32, i) }
            #main {
                var v: V
                v[1] = 2
                v[1] += 2
                Swag.print(v[1])
            }
            """
    let expected =
        """
            5:5 sema_err_assign_not_lvalue: cannot assign to this expression because it is not assignable; [help] assign to a variable, field, or index expression instead
            6:5 sema_err_assign_not_lvalue: cannot assign to this expression because it is not assignable; [help] assign to a variable, field, or index expression instead
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct C { hits: s32 }
            impl C { mtd bump()->s32 { .hits += 1
                return .hits } }
            func make()->C => {4}
            #main { Swag.print(make().bump()) }
            """
    let expected =
        """5:20 sema_err_cannot_cast_const: 'bump' needs a receiver of type '*C', but it is called on 'C'; [help] call it on a mutable value, or declare it with 'mtd const' if it does not change its receiver"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct C { hits: s32 }
            impl C { mtd bump()->s32 { .hits += 1
                return .hits } }
            #main { Swag.print(C{5}.bump()) }
            """
    let expected =
        """4:20 sema_err_cannot_cast_const: 'bump' needs a receiver of type '*C', but it is called on '*const C'; [help] call it on a mutable value, or declare it with 'mtd const' if it does not change its receiver"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct C { hits: s32 }
            impl C { mtd bump()->s32 { .hits += 1
                return .hits }
             mtd opDrop() {} }
            func make()->C => {4}
            #main { Swag.print(make().bump()) }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            struct C { hits: s32 }
            struct D { c: C }
            impl C { mtd bump()->s32 { .hits += 1
                return .hits } }
            func make()->D => {{4}}
            #main { Swag.print(make().c.bump()) }
            """
    let expected =
        """6:20 sema_err_cannot_cast_const: 'bump' needs a receiver of type '*C', but it is called on 'C'; [help] call it on a mutable value, or declare it with 'mtd const' if it does not change its receiver"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct C { hits: s32 }
            impl C { func bump(c: *C)->s32 { c.hits += 1
                return c.hits } }
            func make()->C => {4}
            #main { Swag.print(make().bump()) }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            struct C { hits: s32 }
            impl C { #[Swag.Inline] mtd bump()->s32 { .hits += 1
                return .hits } }
            func make()->C => {4}
            #main { Swag.print(make().bump()) }
            """
    let expected =
        """5:20 sema_err_cannot_cast_const: 'bump' needs a receiver of type '*C', but it is called on 'C'; [help] call it on a mutable value, or declare it with 'mtd const' if it does not change its receiver"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct V { x: s32 }
            impl V {
                mtd opIndexAssign!{op: s32}(i: u64, value: s32) { .x = value + cast(s32, i) }
                mtd opVisit(stmt: #code) {}
                mtd opCount!{T}()->u64 => 0
            }
            enum E { A }
            impl E { mtd opCount()->u64 => 1 }
            #main {}
            """
    let expected =
        """
            8:14 sema_err_spec_op_outside_impl: operator overload 'opCount' is outside a struct implementation block; [help] declare it inside the struct's 'impl' block
            3:9 sema_err_spec_op_signature: signature of operator overload 'opIndexAssign' does not match its contract
            3:9 sema_note_expected_signature: expected signature: 'mtd opIndexAssign!{op: Swag.Operator}(index: <type>[, index: <same type>...], value: <type>) -> void'
            4:23 sema_err_code_type_restricted: type '#code' can only be used as a parameter of a #[Swag.Macro] or #[Swag.Mixin] function; [help] move it to a macro or mixin parameter
            5:9 sema_err_spec_op_signature: signature of operator overload 'opCount' does not match its contract
            5:9 sema_note_expected_signature: expected signature: 'mtd opCount() -> u64'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct V { x: s32 }
            impl V { mtd const opIndex(i: u64)->s32 => .x + cast(s32, i) }
            #main {
                var v: V
                let p: maybe *V = v.x == 0 ? ref v : null
                let a = p[0]
                if p { Swag.print(p[4], a) }
            }
            """
    let expected =
        """6:13 sema_err_nullable_index: cannot index a 'maybe *V' value that can still be null; [help] test the indexed value against null before indexing. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct V { n: u64 }
            impl V {
                #[Swag.Macro]
                mtd const opVisit!{ptr: bool}(stmt: #code(item, index: u64)) {
                    for i in .n { #inject(stmt, item = i * 10, index = i) }
                }
            }
            func total(v: V)->u64 {
                var sum = 0_u64
                for x in v where x != 10 {
                    for y, j in v {
                        if j == 2 { continue }
                        if x == 30 { break }
                        sum += x + y
                    }
                }
                return sum
            }
            #main { Swag.print(total(V{5})) }
            """
    expectOutput(source, "480")
}

#test
{
    let source =
        """
            struct V { items: [3] s32 }
            impl V {
                mtd const opIndex(i: u64)->s32 => .items[i]
                mtd const opCount()->u64 => 3
            }
            const Table = V{[4, 5, 6]}
            const Second = Table[1]
            #main { Swag.print(Second, Table.count, Table[2]) }
            """
    expectOutput(source, "536")
}

#test
{
    let source =
        """
            struct V { n: u64 }
            impl V { mtd const opCount()->u64 => .n }
            #main {
                let v = V{3}
                for i in v { Swag.print(i, ",") }
            }
            """
    let expected =
        """5:14 sema_err_type_not_visitable: type 'V' cannot be iterated with 'for'; [help] use an iterable type, or define 'opVisit' for this type"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct V { x, y: s32 }
            impl V {
                mtd const opBinary!{op: Swag.Operator}(o: V)->V
                {
                    #static if op == .Add {
                        return {.x + o.x, .y + o.y}
                    } else {
                        return {.x - o.x, .y - o.y}
                    }
                }
                mtd const opBinary!{op: Swag.Operator}(k: s32)->V => {.x * k, .y * k}
            }
            #main {
                let a = V{1, 2}
                let b = V{10, 20}
                let c = a + b
                Swag.print(c.x, " ", c.y, "\\n")
                let d = b - a - a
                Swag.print(d.x, " ", d.y, "\\n")
                let e = a * 5
                Swag.print(e.x, " ", e.y, "\\n")
                let p = ref a
                let q = ref b
                let f = p + q
                Swag.print(f.x, " ", f.y, "\\n")
            }
            """
    expectOutput(source, "11 22\n8 16\n5 10\n11 22\n")
}

#test
{
    let source =
        """
            struct V { x: s32 }
            impl V {
                mtd const opBinaryRight!{op: Swag.Operator}(k: s32)->V => {k * 100 + .x}
            }
            #main {
                let v = V{7}
                let w = 3 - v
                Swag.print(w.x, "\\n")
            }
            """
    expectOutput(source, "307\n")
}

#test
{
    let source =
        """
            struct V { x: s32 }
            impl V {
                #[Swag.Commutative]
                mtd const opBinary!{op: Swag.Operator}(k: s32)->V => {.x * k}
            }
            #main {
                let v = V{7}
                let w = 3 * v
                Swag.print(w.x, " ", (v * 4).x, "\\n")
            }
            """
    expectOutput(source, "21 28\n")
}

#test
{
    let source =
        """
            struct V { x: s32 }
            impl V {
                mtd const opBinary!{op: Swag.Operator}(k: s32)->V => {.x * k}
            }
            #main {
                let v = V{7}
                let w = 3 * v
                Swag.print(w.x, "\\n")
            }
            """
    let expected =
        """
            7:15 sema_err_binary_operand_type: binary operator '*' cannot be applied to types 'integer' and 'V'
            7:17 sema_note_operand_has_type: operand has type 'V'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct V { x: s32 }
            impl V {
                mtd const opUnary!{op: Swag.Operator}()->V
                {
                    #static if op == .Neg {
                        return {-.x}
                    }
                    #static if op == .BitNot {
                        return {~.x}
                    }
                    #static if op == .Not {
                        return {.x + 1000}
                    }
                    return {.x}
                }
            }
            #main {
                let v = V{7}
                Swag.print((-v).x, " ", (~v).x, " ", (not v).x, " ", (+v).x, "\\n")
            }
            """
    expectOutput(source, "-7 -8 1007 7\n")
}

#test
{
    let source =
        """
            struct V { x: s32 }
            impl V {
                mtd opAssign!{op: Swag.Operator}(k: s32)
                {
                    #static if op == .AddAssign {
                        .x += k
                    } else {
                        .x = .x * 10 + k
                    }
                }
            }
            #main {
                var v = V{7}
                v += 3
                Swag.print(v.x, "\\n")
                v -= 4
                Swag.print(v.x, "\\n")
                let p = ref v
                (deref p) += 1
                Swag.print(v.x, "\\n")
            }
            """
    expectOutput(source, "10\n104\n105\n")
}

#test
{
    let source =
        """
            struct V { x: s32 }
            impl V {
                mtd const opBinary!{op: Swag.Operator}(o: V)->V => {.x + o.x}
            }
            #main {
                var v = V{7}
                v += V{5}
                Swag.print(v.x, "\\n")
            }
            """
    let expected =
        """
            7:7 sema_err_binary_operand_type: binary operator '+=' cannot be applied to types 'V' and 'V'
            7:5 sema_note_operand_has_type: operand has type 'V'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct V { x, y: s32 }
            impl V {
                mtd const opEquals(o: V)->bool => .x == o.x
                mtd const opEquals(k: s32)->bool => .x == k
            }
            #main {
                let a = V{1, 2}
                let b = V{1, 3}
                Swag.print(a == b, " ", a != b, " ", a == 1, " ", a == 2, " ", 1 == a, " ", 2 != a, "\\n")
            }
            """
    expectOutput(source, "true false true false true true\n")
}

#test
{
    let source =
        """
            struct V { x: s32 }
            impl V {
                mtd const opCompare(o: V)->s32 => .x <=> o.x
                mtd const opCompare(k: s32)->s32 => .x <=> k
            }
            #main {
                let a = V{1}
                let b = V{2}
                Swag.print(a < b, a <= b, a > b, a >= b, " ", a <=> b, " ", b <=> a, "\\n")
                Swag.print(a < 1, a <= 1, a > 0, " ", 5 < a, 0 < a, 1 <= a, " ", 5 <=> a, "\\n")
            }
            """
    expectOutput(source, "truetruefalsefalse -1 1\nfalsetruetrue falsetruetrue 1\n")
}

#test
{
    let source =
        """
            struct V { x, y: s32 }
            impl V { mtd const opEquals(o: V)->bool => .x == o.x }
            struct W { v: V, k: s32 }
            #main {
                let a = W{{1, 2}, 5}
                let b = W{{1, 3}, 5}
                Swag.print(a == b, "\\n")
                let u: [2] V = [{1, 2}, {3, 4}]
                let w: [2] V = [{1, 5}, {3, 6}]
                Swag.print(u == w, "\\n")
            }
            """
    expectOutput(source, "true\ntrue\n")
}

#test
{
    let source =
        """
            struct V { x: s32 }
            impl V {
                mtd opSet(k: s32) { .x = k * 2 }
                mtd opSet(b: bool) { .x = b ? 100 : 200 }
            }
            #main {
                var a: V = 5
                Swag.print(a.x, " ")
                a = 6
                Swag.print(a.x, " ")
                a = true
                Swag.print(a.x, " ")
                let c = cast(V, 9)
                Swag.print(c.x, "\\n")
            }
            """
    expectOutput(source, "10 12 100 18\n")
}

#test
{
    let source =
        """
            struct V { x: s32 }
            impl V {
                #[Swag.Implicit]
                mtd opSet(k: s32) { .x = k * 2 }
            }
            func f(v: V)->s32 => v.x
            func g()->V => 4
            #main {
                Swag.print(f(5), " ", g().x, "\\n")
            }
            """
    expectOutput(source, "10 8\n")
}

#test
{
    let source =
        """
            struct V { x: s32, y: s32 }
            impl V {
                mtd opSet(k: s32) { .x = k * 2 }
            }
            func f(v: V)->s32 => v.x
            #main {
                Swag.print(f(5), "\\n")
            }
            """
    let expected =
        """
            7:18 sema_err_cannot_cast: argument 1 for call to 'f' has type 'integer', but parameter 'v' needs 'V'
            5:8 sema_note_parameter_declared_here: parameter 'v' of 'f' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct V { x: s32 }
            impl V {
                mtd opSet(k: s32) { .x = k * 2 }
                mtd opDrop() { Swag.print("~", .x, " ") }
            }
            #main {
                var a: V = 5
                a = 6
                discard cast(V, 7)
                Swag.print("|")
            }
            """
    expectOutput(source, "~14 |~12 ")
}

#test
{
    let source =
        """
            struct V { n: u64 }
            impl V {
                mtd opSet(s: string) { .n = s.count }
            }
            struct H { w: V }
            #main {
                let a: V = "hello"
                let h = H{w: "ab"}
                let t: [2] V = ["a", "bcd"]
                Swag.print(a.n, " ", h.w.n, " ", t[0].n, t[1].n, "\\n")
            }
            """
    expectOutput(source, "5 2 13\n")
}

#test
{
    let source =
        """
            struct V { x: s32 }
            impl V {
                mtd const opCast()->s32 => .x
                #[Swag.Implicit]
                mtd const opCast()->string => "text"
            }
            func f(s: string)->u64 => s.count
            #main {
                let v = V{7}
                Swag.print(cast(s32, v), " ", cast(string, v), " ", f(v), "\\n")
                let s: string = v
                Swag.print(s, "\\n")
            }
            """
    expectOutput(source, "7 text 4\ntext\n")
}

#test
{
    let source =
        """
            struct V { x: s32 }
            impl V {
                mtd const opCast()->bool => .x != 0
            }
            #main {
                let v = V{7}
                let b: bool = v
                Swag.print(b, "\\n")
            }
            """
    let expected =
        """
            7:19 sema_err_cannot_cast: 'b' needs 'bool', but its initial value has type 'V'
            7:19 sema_note_cast_explicit: consider an explicit cast if this conversion is intentional
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct V { x: s32 }
            impl V {
                #[Swag.Implicit]
                mtd const opCast()->bool => .x != 0
            }
            #main {
                let v = V{7}
                let w = V{0}
                if v { Swag.print("yes ") }
                if not w { Swag.print("no ") }
                Swag.print(v and w, " ", v or w, "\\n")
            }
            """
    expectOutput(source, "yes no false true\n")
}

#test
{
    let source =
        """
            struct D { ms: s64 }
            impl D {
                mtd opSetLiteral!{suffix: string}(value: s64)
                {
                    #static if suffix == "s" {
                        .ms = value * 1000
                    } else {
                        .ms = value
                    }
                }
            }
            #main {
                let a: D = 5_s
                let b: D = 7_ms
                var c: D
                c = -2_s
                Swag.print(a.ms, " ", b.ms, " ", c.ms, "\\n")
            }
            """
    expectOutput(source, "5000 7 -2000\n")
}

#test
{
    let source =
        """
            struct V { x: s32 }
            #main {
                let a = V{1}
                let b = a + a
                Swag.print(b.x, "\\n")
            }
            """
    let expected =
        """
            4:15 sema_err_binary_operand_type: binary operator '+' cannot be applied to types 'V' and 'V'
            4:13 sema_note_operand_has_type: operand has type 'V'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct V { x: s32 }
            impl V {
                mtd const opBinary!{op: Swag.Operator}(o: V)->V => {.x + o.x}
            }
            #main {
                let a = V{1}
                let b = a + "x"
                Swag.print(b.x, "\\n")
            }
            """
    let expected =
        """
            7:17 sema_err_cannot_cast: argument 1 for call to 'opBinary' has type 'string', but parameter 'o' needs 'V'
            3:44 sema_note_parameter_declared_here: parameter 'o' of 'opBinary' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct V { x: s32 }
            impl V {
                mtd const opBinary!{op: Swag.Operator}(o: V)->V when op == .Add => {.x + o.x}
            }
            #main {
                let a = V{1}
                Swag.print((a + a).x, "\\n")
                let b = a - a
                Swag.print(b.x, "\\n")
            }
            """
    let expected =
        """
            8:15 sema_err_binary_operand_type: binary operator '-' cannot be applied to types 'V' and 'V'
            8:13 sema_note_operand_has_type: operand has type 'V'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct V!{T} { x: T }
            impl V {
                mtd const opBinary!{op: Swag.Operator}(o: V)->V => {.x + o.x}
                mtd const opEquals(o: V)->bool => .x == o.x
                mtd opSet(k: T) { .x = k }
            }
            #main {
                let a = V!{s32}{1}
                let b = V!{f64}{1.5}
                var c: V!{s32} = 40
                Swag.print((a + a).x, " ", (b + b).x, " ", a == a, " ", (c + a).x, "\\n")
            }
            """
    expectOutput(source, "2 3.0 true 41\n")
}

#test
{
    let source =
        """
            struct V { x: s32 }
            impl V {
                mtd const opBinary!{op: Swag.Operator}(o: V)->V => {.x + o.x}
                mtd opDrop() { Swag.print("~", .x, " ") }
            }
            #main {
                let a = V{1}
                let b = V{10}
                let c = a + b + b
                Swag.print("|", c.x, " ")
            }
            """
    expectOutput(source, "~11 |21 ~21 ~10 ~1 ")
}

#test
{
    let source =
        """
            struct V { x: s32 }
            impl V { mtd opSet(k: s32) { .x = k } }
            #main {
                var v: V
                v = "abc"
            }
            """
    let expected =
        """
            5:9 sema_err_cannot_cast: argument 1 for call to 'opSet' has type 'string', but parameter 'k' needs 's32'
            2:20 sema_note_parameter_declared_here: parameter 'k' of 'opSet' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct V { x: s32 }
            #main {
                let a = V{1}
                Swag.print(a < a, "\\n")
            }
            """
    let expected =
        """
            4:18 sema_err_compare_operand_type: cannot compare 'V' with 'V' using '<'
            1:8 sema_help_missing_spec_op: operator overload 'opCompare' is not implemented for current-module type 'V'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct V { x: s32 }
            #main {
                let a: V = 5_zz
                discard a
            }
            """
    let expected =
        """3:18 sema_err_literal_suffix_needs_type: literal suffix 'zz' needs a target type; [help] declare the type that handles this suffix"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct V { n: u64 }
            impl V {
                #[Swag.Implicit]
                mtd opSet(s: string) { .n = s.count }
            }
            #main {
                let t: [2] V = ["a", "bcd"]
                let s: [..] const V = ["ab", "cde", "f"]
                Swag.print(t[0].n, t[1].n, s[0].n, s[1].n, s[2].n, "\\n")
            }
            """
    expectOutput(source, "13231\n")
}

#test
{
    let source =
        """
            struct V { x, n: s32 }
            impl V {
                #[Swag.Implicit]
                mtd opSet(k: s32) { .x = k
                    .n += 1 }
                #[Swag.Implicit]
                mtd const opCast()->s32 => .x + 100
            }
            #main {
                var a = V{1, 0}
                let b = V{2, 0}
                a = b
                Swag.print(a.x, " ", a.n, "\\n")
            }
            """
    expectOutput(source, "102 1\n")
}

#test
{
    let source =
        """
            struct V { x, n: s32 }
            impl V { mtd opSet(k: s32) { .x = k
                .n += 1 } }
            #main {
                var a = V{1, 0}
                let b = V{2, 5}
                a = b
                Swag.print(a.x, " ", a.n, "\\n")
            }
            """
    expectOutput(source, "2 5\n")
}

#test
{
    let source =
        """
            struct V { x: s32 }
            impl V { mtd opSet(k: s32) { .x += k } }
            #main {
                var a, b: V
                a, b = 5
                a, b = 6
                Swag.print(a.x, " ", b.x, "\\n")
            }
            """
    expectOutput(source, "6 6\n")
}

#test
{
    let source =
        """
            struct A { x: s32 }
            struct B { x: s32 }
            impl A { mtd const opBinary!{op: Swag.Operator}(o: B)->A => {.x * 10 + o.x} }
            impl B { mtd const opBinaryRight!{op: Swag.Operator}(o: A)->B => {.x * 100 + o.x} }
            #main {
                let a = A{1}
                let b = B{2}
                Swag.print((a + b).x, "\\n")
            }
            """
    let expected =
        """
            8:17 sema_err_ambiguous_symbol: ambiguous function name 'opBinary'
            3:20 sema_note_could_be: could refer to a function 'opBinary'
            4:20 sema_note_could_be: could refer to a function 'opBinaryRight'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct V { x: s32 }
            impl V { mtd const opCast()->s32 => .x }
            #main {
                let v = V{1}
                let f = cast(f32, v)
                let s = cast(string, v)
            }
            """
    let expected =
        """
            5:13 sema_err_cannot_cast: cannot cast from 'V' to 'f32'
            6:13 sema_err_cannot_cast: cannot cast from 'V' to 'string'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct V { x: s32 }
            impl V { mtd const opBinary!{op: Swag.Operator}(o: V)->V fail { return {.x + o.x} } }
            #main { }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct V { x: s32 }
            impl V {
                mtd const opBinary!{op: Swag.Operator}(k: s32)->V when op == .Shl or op == .Shr
                {
                    #static if op == .Shl {
                        return {.x << cast(u32, k)}
                    } else {
                        return {.x >> cast(u32, k)}
                    }
                }
            }
            #main {
                let v = V{8}
                Swag.print((v << 2).x, " ", (v >> 1).x, "\\n")
            }
            """
    expectOutput(source, "32 4\n")
}

#test
{
    let source =
        """
            struct V { x: s32 }
            impl V { mtd opSet(k: s32) { .x = k } }
            #main {
                var v: V
                let p = ref v
                (deref p) = 6
                Swag.print(v.x, "\\n")
            }
            """
    expectOutput(source, "6\n")
}

#test
{
    let source =
        """
            struct V { x, y: s32 = 9 }
            impl V { mtd opSet(k: s32) { .x = k } }
            #main {
                let v: V = 4
                Swag.print(v.x, v.y, "\\n")
            }
            """
    expectOutput(source, "49\n")
}

#test
{
    let source =
        """
            struct V { x: s32 }
            impl V { #[Swag.Implicit]
             mtd opSet(k: s32) { .x = k * 2 } }
            #main {
                var f = true
                let w = V{7}
                let v: V = f ? 4 : 5
                let u: V = f ? w : 5
                Swag.print(v.x, u.x, "\\n")
            }
            """
    expectOutput(source, "87\n")
}

#test
{
    let source =
        """
            struct V { x: s32 }
            impl V { mtd const opEquals(k: s32)->bool => .x == k }
            #main {
                let v = V{7}
                switch v
                {
                case 7: Swag.print("seven\\n")
                default: Swag.print("no\\n")
                }
            }
            """
    let expected =
        """5:12 sema_err_switch_invalid_type: cannot switch on values of type 'V'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct V { x: string }
            impl V { mtd const opEquals(k: string)->bool => .x == k }
            #main {
                let v = V{"ab"}
                Swag.print(v == "ab", " ", "ab" == v, " ", v != "c", "\\n")
            }
            """
    expectOutput(source, "true true true\n")
}

#test
{
    let source =
        """
            struct B { x: s32 }
            impl B { mtd const opEquals(k: s32)->bool => .x == k
             mtd const opBinary!{op: Swag.Operator}(k: s32)->B => {.x + k} }
            struct D {
                using b: B
                z: s32
            }
            #main {
                let d = D{{7}, 1}
                Swag.print(d == 7, "\\n")
            }
            """
    expectOutput(source, "true\n")
}

#test
{
    let source =
        """
            struct B { x: s32 }
            impl B { mtd const opBinary!{op: Swag.Operator}(k: s32)->B => {.x + k} }
            struct D {
                using b: B
                z: s32
            }
            #main {
                let d = D{{7}, 1}
                Swag.print((d + 7).x, "\\n")
            }
            """
    expectOutput(source, "14\n")
}

// The value of `opIndexSet` takes the type of its parameter.
#test
{
    let source =
        """
            struct Arr!{T} { b: [4] T }
            impl Arr { mtd opIndex(i: u64)->T => .b[i]
             mtd opIndexSet(i: u64, v: T) { .b[i] = v }
             mtd opIndexPtr(i: u64)->*T => ref .b[i] }
            struct D { a: Arr!{u8}, n: u32 }
            #main { var d: D
                let b = d.n == 0
                let i = 1_u64
                let j = -1_s32
             d.a[i] = b ? 7 : 0
             d.a[0] = j >= 0 and not b ? 1 : 2
             Swag.print(d.a[0], d.a[1], d.a[2]) }
            """
    expectOutput(source, "270")
}

// A literal with a suffix of its own waits for the overload that takes it.
#test
{
    let source =
        """
            struct Angle
            {
                radians: f32
            }
            impl Angle
            {
                #[Swag.ConstExpr, Swag.Implicit, Swag.Inline]
                mtd opSetLiteral!{suffix: string}(value: f32)
                {
                    #static if suffix == "half"
                    {
                        .radians = value / 2
                    }
                    else
                    {
                        #error("unknown unit")
                    }
                }
            }
            func sweep(size: s32, first, last: Angle, rest = 1)->f32 => (first.radians + last.radians) * cast(f32, size * rest)
            func sweep(size: s32, rest = 1)->f32 => sweep(size, -1.0_half, 5.0_half, rest)
            #main { Swag.print(sweep(3), "\\n") }
            """
    expectOutput(source, "6.0\n")
}

// The result of a call is a receiver for a method that is not proven to write it.
#test
{
    const Types = """
        struct C { hits: s32 }
        struct D { part: C }
        impl C { mtd look()->s32 => .hits
            mtd bump()->s32 { .hits += 1
            return .hits } }
        impl D { mtd copy()->C => {.part.hits}
            func start()->C => {5} }
        func make()->C => {4}

        """
    let accepted = Format.toString("%#main { var d = D{{6}}\n    Swag.print(d.copy().look(), (d.copy()).look(), make().look(), D.start().look()) }", Types)
    expectOutput(accepted.toString(), "6645")
    const Refused = "% sema_err_cannot_cast_const: '%' needs a receiver of type '*C', but it is called on 'C'; [help] call it on a mutable value, or declare it with 'mtd const' if it does not change its receiver"
    let written  = Format.toString("%#main { var d = D{{6}}\n                       discard d.copy().bump() }", Types)
    let function = Format.toString("%#main {                    discard make().bump() }", Types)
    expectMessages(written.toString(), Format.toString(Refused, "10:32", "bump").toString())
    expectMessages(function.toString(), Format.toString(Refused, "9:36", "bump").toString())
}

// An assignment through a pointer to a struct uses the operator of the struct.
#test
{
    let source =
        #raw """
            struct T { s: string = "", n: s32 }
            impl T
            {
            mtd opAssign!{op: Swag.Operator}(v: string) { .s = v
                .n += 1 }
            }
            #main
            {
            var u: T
            var p = ref u
            p += "more"
            Swag.print(u.s, u.n, "\n")
            }
            """
    expectOutput(source, "more1\n")
}

// A decimal literal beside an integer of 32 bits or less makes an `f32`, and an `f64` beside a wider one.
#test
{
    let source =
        #raw """
            struct G { w: s32 = 32, b: u8 = 1, q: s64 = 1 }
            #main
            {
            var g: G
            Swag.print(#stringof(#typeof(g.w * 0.6)), #stringof(#typeof(0.6 * g.b)), #stringof(#typeof(g.q * 0.6)), "\n")
            }
            """
    expectOutput(source, "f32f32f64\n")
}

// A literal shifted by a constant takes the type of what is around.
#test
{
    let source =
        #raw """
            #main
            {
            let wide: u64 = 1 << 63
            Swag.print(wide, "\n")
            }
            """
    expectOutput(source, "9223372036854775808\n")
}

// An operator takes an array literal whose elements suit it.
#test
{
    let source =
        """
            struct S { n: s32 }
            impl S
            {
                mtd opAssign!{op: Swag.Operator}(v: [..] const string) when op == .AddAssign { discard v
                    .n = 1 }
                mtd opAssign!{op: Swag.Operator}(v: [..] const u8) when op == .AddAssign { discard v
                    .n = 3 }
            }
            #main { var s: S
                s += [1, 2]
                Swag.print(s.n)
                s += ["a"]
                Swag.print(s.n) }
            """
    expectOutput(source, "31")
}

// An array can be compared with a slice of the same elements, but not with a string, and not in order.
#test
{
    let source =
        """
            #main {
             let r = cast([..] const u8, "abc")
             let m: maybe [..] const u8 = r
             var a: [3] u8 = [97, 98, 99]
             var z: [2] [2] s32
             let q: [..] [2] s32 = z
             let t: [..] const string = ["a", "b"]
             var u: [2] string = ["a", "b"]
             Swag.print(a == r, r == a, a != r, a == r[0 until 2], a == m, z == q, u == t)
             a[2] = 0
             Swag.print(a == r) }
            """
    expectOutput(source, "truetruefalsefalsetruetruetruefalse")
    expectMessages("#main { var a: [3] u8 = [97, 98, 99]\n    let s = \"abc\"\n    Swag.print(a == s) }",
                   "3:18 sema_err_compare_operand_type: cannot compare '[3] u8' with 'string' using '=='\n3:16 sema_note_operand_has_type: operand has type '[3] u8'")
}

// Braces around the only expression of a `catch` whose result is ignored change nothing.
#test
{
    let source =
        #raw """
            struct MyErr { n: s32 }
            func f(k: s32) fail { if k == 1 { fail MyErr{k} }
                Swag.print("f", k, " ") }
            func g(k: s32)->s32 fail { if k == 1 { fail MyErr{k} }
                return 7 }
            #main
            {
            var failure: Swag.Error
            discard catch {try f(1)} into failure
            Swag.print(failure.value() is MyErr, "\n")
            discard catch {try f(2)} into failure
            discard catch {try g(2)} into failure
            }
            """
    expectOutput(source, "true\nf2 ")
}

// A struct becomes an unnamed one with the same names, in any order.
#test
{
    let source =
        #raw """
            struct W { x, y: s32 }
            struct V { y, x: s32 }
            struct U { x: s32, y: s16 }
            struct N { a, b: s32 }
            struct Long { x, y, z: s32 }
            struct Def { x: s32 = 3, y: s32 = 4 }
            struct Txt { s: string, n: u8 }
            func one(p: struct {x, y: s32})->s32 => p.x * 10 + p.y
            func pos(p: (s32, s32))->s32 => p.item0 * 10 + p.item1
            func txt(p: struct {s: string, n: u8})->string => p.s
            #main
            {
            let w = W{1, 2}
            Swag.print(one(w), " ")
            Swag.print(one(Def{}), " ")
            Swag.print(txt(Txt{"ab", 3}), " ")
            var r: struct {x, y: s32} = w
            r = Def{}
            Swag.print(r.x, r.y, "\n")
            }
            """
    expectOutput(source, "12 34 ab 34\n")
    let wrong =
        """
            struct A { x, z: s32 }
            struct B { x, y, z: s32 }
            func f(p: struct {x, y: s32})->s32 => p.x
            #main { Swag.print(f(A{1, 2}), f(B{1, 2, 3})) }
            """
    expectMessages(wrong,
                   """
                       4:22 sema_err_cannot_cast: argument 1 for call to 'f' has type 'A', but parameter 'p' needs '{x: s32, y: s32}'
                       3:8 sema_note_parameter_declared_here: parameter 'p' of 'f' is declared here
                       4:34 sema_err_struct_cast_field_count: argument 1 for call to 'f' cannot cast from 'B' to '{x: s32, y: s32}'; source provides 3 fields, destination needs 2
                       """)
}

// A value that moves into an element is given to the function that sets it, and reaches the overload that takes it.
#test
{
    let source =
        #raw """
            struct Res { n: s32 }
            impl Res { mtd opDrop() { if .n != 0 { Swag.print("d", .n, " ") } }
                mtd opPostCopy() { Swag.print("c ") } }
            struct Tab { v: Res, k: s32 }
            impl Tab
            {
            mtd opIndexPtr(k: s32)->*Res { Swag.print("ptr", k, " ")
                return ref .v }
            mtd opIndexSet(k: s32, val: Res) { Swag.print("set", k, " ")
                .v = val
                .k = k }
            }
            struct Box { t: Tab }
            #main
            {
            var a = Res{1}
            var b: Box
            b.t[5] = #move a
            Swag.print(b.t.v.n, "| ")
            var c = Res{2}
            b.t[6] = c
            b.t[7] = Res{3}
            Swag.print("\n")
            }
            """
    expectOutput(source, "set5 c d1 1| set6 d1 c set7 d2 c \nd2 d3 ")
    let taken =
        """
            struct Res { n: s32 }
            impl Res { mtd opDrop() { if .n != 0 { Swag.print("d", .n, " ") } }
                mtd opPostCopy() { Swag.print("c ") } }
            struct Tab { v: Res, k: s32 }
            impl Tab
            {
                mtd opIndexSet(k: s32, val: Res) { Swag.print("set", k, " ")
                    .v = val
                    .k = k }
            }
            struct Rab { v: Res, k: s32 }
            impl Rab
            {
                mtd opIndexSet(k: s32, val: Res) { Swag.print("copy", k, " ")
                    .v = val
                    .k = k }
                mtd opIndexSet(k: s32, val: #move Res) { Swag.print("move", k, " ")
                    .v = #move val
                    .k = k }
            }
            #main
            {
                var a = Res{1}
                var b: Rab
                b[5] = #move a
                Swag.print(b.v.n, a.n, "| ")
                b.opIndexSet(6, #move a)
                Swag.print(b.v.n, a.n, "| ")
            }
            """
    expectOutput(taken, "move5 10| move6 d1 00| ")
}

// A `...` receives what an address refers to when it can only be read and is never null. The receiver of a
// method and an address that can be written stay addresses. What has no type stays without one.
#test
{
    let source =
        #raw """
            struct Str { n: s32 }
            impl Str { mtd opDrop() {}
                mtd opPostCopy() {} }
            struct Pod { n: s32 }
            #[Swag.NoInline] func show(v: ...) { for x in v { Swag.print(x is *const Str or x is *Str or x is *Pod ? "P" : "v", " ") } }
            #[Swag.NoInline] func param(p: *const Str, m: *Str) { show(p, m) }
            struct Own { s: Str }
            #[Swag.NoInline] func value(s: Str, o: *const Own) { show(s, o.s, ref o.s) }
            #main
            {
            var list = [Str{1}, Str{2}]
            var pods = [Pod{1}]
            let p = ref list[0]
            var q = ref list[0]
            let n = ref pods[0]
            show(p, q, n)
            param(p, p)
            Swag.print("|")
            for i in list { show(i)
                break }
            for ref i in list { show(i)
                break }
            for ref i in pods { show(i)
                break }
            for ref i in pods { show(i, deref i, ref i)
                break }
            for i in list { let j = i
                show(j)
                break }
            let o = Own{list[0]}
            value(list[0], ref o)
            with o { show(.s) }
            Swag.print("\n")
            }
            """
    expectOutput(source, "P P P v P |v P P P v P v v v v v \n")
    let other =
        #raw """
            struct Str { n: s32 }
            impl Str { mtd const own() { show(me) } }
            #[Swag.NoInline] func show(v: ...) { for x in v { Swag.print(x is *const void ? "V" : x is *const s32 ? "S" : x is [*] const Str ? "B" : x is *const Str ? "P" : x is Str ? "v" : x is s32 ? "s" : "?") }
                Swag.print(" ") }
            #[Swag.NoInline] func pick(s: *const Str)->maybe *const Str => s
            #main
            {
            let s = Str{1}
            let n = 4
            let p: *const void = ref n
            let q = pick(ref s)
            s.own()
            show(p, ref n, ref s, q, cast([*] const Str, ref s))
            if q { show(q) }
            let a = [ref s]
            show(a[0])
            Swag.print("\n")
            }
            """
    expectOutput(other, "P ?svPB v v \n")
}

#test
{
    // The receiver of a generic operator is only checked once an operator asks for it.
    let source =
        """
            struct Point { x: s32 }
            impl Point { mtd opUnary!{op: Swag.Operator}()->Point => {-me.x} }
            #main { let a = Point{4}
             Swag.print(a.x) }
            """
    expectOutput(source, "4")
}

// Two declared structs with the same fields are two types, and only a cast turns one into the other. A record has no name of its
// own, and goes both ways.
#test
{
    let types = "struct A { x, y: f32 }\nstruct B { x, y: f32 }\nstruct C { x, y: f32 }\nimpl C { mtd opSet(v: f32) { .x = v\n    .y = v } }\nfunc f(b: B)->f32 => b.y\n"
    expectOutput(String.join(types,
                             """
                    #main
                    {
                        let a = A{1, 2}
                        let c = cast(C, a)
                        let r: struct {x, y: f32} = a
                        let b: B = r
                        Swag.print(f(cast(B, a)), " ", c.y, " ", b.x, " ", f({3, 4}), "\\n")
                    }
                    """).toString(),
                 "2.0 2.0 1.0 4.0\n")
    let start = String.join(types, "#main\n{\nlet a = A{1, 2}\nvar b: B\nvar c: C\ndiscard (b, c)\n")
    let wrong = ["b = a", "c = a", "let d: B = a\ndiscard d", "discard f(a)", "let e: [2] B = [a, b]\ndiscard e"]
    let texts = ["cannot cast from 'A' to 'B'",
                 "cannot cast from 'A' to 'C'",
                 "'d' needs 'B', but its initial value has type 'A'",
                 "argument 1 for call to 'f' has type 'A', but parameter 'b' needs 'B'",
                 "cannot cast from 'A' to 'B'"]
    let columns = [5, 5, 12, 11, 17]
    for line, i in wrong
    {
        let note = i == 3 ? "\n6:8 sema_note_parameter_declared_here: parameter 'b' of 'f' is declared here" : ""
        expectMessages(String.join(start, line, "\n}\n").toString(),
                       Format.toString("13:% sema_err_cannot_cast: %\n13:% sema_note_cast_explicit: consider an explicit cast if this conversion is intentional%\n", columns[i], texts[i], columns[i], note).toString())
    }
}
