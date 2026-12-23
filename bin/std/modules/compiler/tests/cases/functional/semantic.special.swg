// Functions that give a meaning to the operators, the indices and the loops.

#test
{
    let source =
        """struct V { items: [5] s32, n: u64 }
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
               for v { Swag.print("x") }
           }"""
    expectOutput(source, " 3\n4\n3\nxxx")
}

#test
{
    let source =
        """struct V { items: [5] s32 }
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
           }"""
    expectOutput(source, "707\n7\n")
}

#test
{
    let source =
        """struct P { x, y: s32 }
           struct V { items: [5] P }
           impl V {
               mtd const opIndex(i: u64)->P { Swag.print("r"); return .items[i]; }
               mtd opIndexPtr(i: u64)->*P { Swag.print("p"); return ref .items[i]; }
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
           }"""
    expectOutput(source, "ppprp13 4 5\npp9\nr9\n")
}

#test
{
    let source =
        """struct V { items: [5] s32 }
           impl V {
               mtd const opIndex(i: u64)->s32 => .items[i]
               mtd opIndexSet(i: u64, value: s32) { Swag.print("set", i, "\\n"); .items[i] = value; }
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
           }"""
    expectOutput(source, "set1\n14 -1\n")
}

#test
{
    let source =
        """struct M { a: [2, 3] s32 }
           impl M {
               mtd const opIndex(i, j: u64)->s32 => .a[i, j]
               mtd opIndexSet(i, j: u64, value: s32) { .a[i, j] = value }
           }
           #main {
               var m: M
               m[1, 2] = 5
               Swag.print(m[1, 2], m[0, 0], "\\n")
           }"""
    expectOutput(source, "50\n")
}

#test
{
    let source =
        """struct V { items: [6] s32 }
           impl V {
               mtd const opCount()->u64 => 6
               mtd const opSlice(low, up: u64)->[..] const s32 { Swag.print(low, "-", up, " "); return .items[low to up]; }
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
           }"""
    expectOutput(source, "1-3 1-2 2-5 0-4 3245\n")
}

#test
{
    let source =
        """struct V { items: [4] s32 }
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
               for ref x in v { deref x *= 2; }
               for x in v { Swag.print(x, ","); }
               for x, i in v { Swag.print(x, ":", i, ","); }
               for x in v where x > 4 { Swag.print("[", x, "]"); }
               for x in v {
                   if x == 4 { continue; }
                   if x == 8 { break; }
                   Swag.print("<", x, ">")
               }
           }"""
    expectOutput(source, "2,4,6,8,2:0,4:1,6:2,8:3,[6][8]<2><6>")
}

#test
{
    let source =
        """struct V { items: [4] s32 }
           impl V {
               #[Swag.Macro]
               mtd const opVisit!{ptr: bool}(stmt: #code(item, index: u64)) {
                   for i in 4 { #inject(stmt, item = .items[i], index = i); }
               }
           }
           func find(v: V, n: s32)->u64 {
               for x, i in v where x == n { return i; }
               return 99
           }
           #main {
               var v: V
               v.items = [1, 2, 3, 4]
               Swag.print(find(v, 3), " ", find(v, 9), "\\n")
               var sum = 0
               for x in v {
                   for y in v { sum += x * y; }
               }
               Swag.print(sum, "\\n")
           }"""
    expectOutput(source, "2 99\n100\n")
}

#test
{
    let source =
        """struct V { x: s32 }
           impl V {
               mtd const opCount()->s32 => 1
               mtd const opIndex(i: u64) {}
               mtd const opSlice(low: u64)->string => "a"
               mtd opIndexPtr(i: u64)->[*] s32 => ref .x
           }
           #main { let v: V }"""
    let expected =
        """3:15 sema_err_spec_op_signature: signature of operator overload 'opCount' does not match its contract
           3:15 sema_note_expected_signature: expected signature: 'mtd opCount() -> u64'
           4:15 sema_err_spec_op_signature: signature of operator overload 'opIndex' does not match its contract
           4:15 sema_note_expected_signature: expected signature: 'mtd opIndex(index: <type>[, index: <same type>...]) -> <type>'
           5:15 sema_err_spec_op_signature: signature of operator overload 'opSlice' does not match its contract
           5:15 sema_note_expected_signature: expected signature: 'mtd opSlice(low: u64, up: u64) -> <string or slice>'
           6:9 sema_err_spec_op_signature: signature of operator overload 'opIndexPtr' does not match its contract
           6:9 sema_note_expected_signature: expected signature: 'mtd opIndexPtr(index: <type>[, index: <same type>...]) -> *<type>'
           4:23 sema_err_unused_parameter: unused parameter 'i'; [help] name it '_', or keep the name with 'discard i'
           5:23 sema_err_unused_parameter: unused parameter 'low'; [help] name it '_', or keep the name with 'discard low'
           6:20 sema_err_unused_parameter: unused parameter 'i'; [help] name it '_', or keep the name with 'discard i'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """struct V { x: s32 }
           impl V {
               mtd const opFoo()->s32 => 1
           }
           #main { let v: V }"""
    let expected =
        """3:15 sema_err_spec_op_unknown: unknown operator overload 'opFoo'
           3:15 sema_note_spec_op_reserved: function names starting with 'op' followed by an uppercase letter are reserved for operator overloading"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """struct A { items: [3] s32 }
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
           }"""
    expectOutput(source, "63\n")
}

#test
{
    let source =
        """struct V { items: [6] s32 }
           impl V {
               mtd const opSlice(low, up: u64)->[..] const s32 => .items[low to up]
           }
           #main {
               var v: V
               let a = v[1 until 1]
               let c = v[3 to 1]
           }"""
    let expected =
        """7:15 sema_err_range_empty_op_slice: 'opSlice' receives an inclusive upper bound and cannot represent the empty range 1 until 1; [help] guard the empty case before slicing
           8:15 sema_err_range_invalid_bounds: range lower bound 3 is greater than upper bound 1; [help] swap or adjust the bounds"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """struct V { x: s32 }
           impl V { mtd const opIndex(i: u64)->s32 => .x }
           #main {
               var v: V
               let a = v["a"]
               v[1] = 2
           }"""
    let expected =
        """5:15 sema_err_index_not_int: index needs an integer, found 'string'
           6:5 sema_err_assign_not_lvalue: cannot assign to this expression because it is not assignable; [help] assign to a variable, field, or index expression instead
           2:28 sema_err_unused_parameter: unused parameter 'i'; [help] name it '_', or keep the name with 'discard i'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """struct V { x: s32 }
           #main {
               var v: V
               let a = v[0]
               for x in v {}
               for x in v where true {}
           }"""
    let expected =
        """4:13 sema_err_type_not_indexable: type 'V' is not indexable; [help] use an array or slice, or define 'opIndex' or 'opIndexPtr' for this type
           5:14 sema_err_type_not_visitable: type 'V' cannot be iterated with 'for'; [help] use an iterable type, or define 'opVisit' for this type
           6:14 sema_err_type_not_visitable: type 'V' cannot be iterated with 'for'; [help] use an iterable type, or define 'opVisit' for this type"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """struct V { x: s32 }
           impl V {
               mtd const opIndex(i: u64)->s32 => cast(s32, i) + 1
               mtd const opIndex(name: string)->s32 => cast(s32, name.count) + 10 + .x
           }
           #main {
               var v: V
               Swag.print(v[4], " ", v["abc"], "\\n")
           }"""
    expectOutput(source, "5 13\n")
}

#test
{
    let source =
        """struct V { x: s32 }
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
           }"""
    expectOutput(source, "11\n10\n")
}

#test
{
    let source =
        """struct L { items: [3] s32 }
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
           }"""
    expectOutput(source, "1032\n40\n8\n7\n")
}

#test
{
    let source =
        """struct R { n: s32 }
           impl R { mtd opDrop() { Swag.print("d", .n, " "); }
            mtd opPostCopy() { .n += 100; } }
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
           }"""
    expectOutput(source, "101 102 d102 d2 e d101 d1 d105 ")
}

#test
{
    let source =
        """struct Box!{T} { items: [3] T }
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
           }"""
    expectOutput(source, "0.0 3.50000000 3.0 9.0 1 2\n[9.0][3.50000000]")
}

#test
{
    let source =
        """struct Row { base: [*] s32 }
           impl Row {
               mtd const opIndex(i: u64)->s32 => .base[i]
               mtd const opIndexSet(i: u64, value: s32) { .base[i] = value }
           }
           func row(b: [*] s32)->Row => {b}
           #main {
               var a: [3] s32
               row(ref a[0])[1] = 5
               Swag.print(a[1], "\\n")
           }"""
    let expected =
        """9:5 sema_err_assign_to_temporary: cannot assign into the temporary copy returned by a call; [help] write through a pointer to the original, or store the copy in a 'var' first"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """struct Row { base: [*] s32 }
           impl Row {
               mtd const opIndexPtr(i: u64)->*s32 => ref .base[i]
           }
           func row(b: [*] s32)->Row => {b}
           #main {
               var a: [3] s32
               row(ref a[0])[1] = 5
               row(ref a[0])[2] += 5
               Swag.print(a[1], a[2], "\\n")
           }"""
    let expected =
        """8:5 sema_err_assign_to_temporary: cannot assign into the temporary copy returned by a call; [help] write through a pointer to the original, or store the copy in a 'var' first
           9:5 sema_err_assign_to_temporary: cannot assign into the temporary copy returned by a call; [help] write through a pointer to the original, or store the copy in a 'var' first"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """struct Row { base: [3] s32 }
           impl Row {
               mtd opIndexPtr(i: u64)->*s32 => ref .base[i]
           }
           func row()->Row => {[1, 2, 3]}
           #main {
               row()[1] = 5
               Swag.print(row()[2], "\\n")
           }"""
    let expected =
        """7:5 sema_err_assign_to_temporary: cannot assign into the temporary copy returned by a call; [help] write through a pointer to the original, or store the copy in a 'var' first
           8:16 sema_err_no_overload_match: no overload of 'opIndexPtr' accepts the supplied arguments"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """struct V { x: s32 }
           impl V { mtd const opIndex(i: u64)->s32 => .x + cast(s32, i) }
           #main {
               var v: V
               v[1] = 2
               v[1] += 2
               Swag.print(v[1])
           }"""
    let expected =
        """5:5 sema_err_assign_not_lvalue: cannot assign to this expression because it is not assignable; [help] assign to a variable, field, or index expression instead
           6:5 sema_err_assign_not_lvalue: cannot assign to this expression because it is not assignable; [help] assign to a variable, field, or index expression instead"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """struct C { hits: s32 }
           impl C { mtd bump()->s32 { .hits += 1; return .hits; } }
           func make()->C => {4}
           #main { Swag.print(make().bump()) }"""
    let expected =
        """4:20 sema_err_cannot_cast_const: 'bump' needs a receiver of type '*C', but it is called on 'C'; [help] call it on a mutable value, or declare it with 'mtd const' if it does not change its receiver"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """struct C { hits: s32 }
           impl C { mtd bump()->s32 { .hits += 1; return .hits; } }
           #main { Swag.print(C{5}.bump()) }"""
    let expected =
        """3:20 sema_err_cannot_cast_const: 'bump' needs a receiver of type '*C', but it is called on '*const C'; [help] call it on a mutable value, or declare it with 'mtd const' if it does not change its receiver"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """struct C { hits: s32 }
           impl C { mtd bump()->s32 { .hits += 1; return .hits; }
            mtd opDrop() {} }
           func make()->C => {4}
           #main { Swag.print(make().bump()) }"""
    expectOutput(source, "5")
}

#test
{
    let source =
        """struct C { hits: s32 }
           struct D { c: C }
           impl C { mtd bump()->s32 { .hits += 1; return .hits; } }
           func make()->D => {{4}}
           #main { Swag.print(make().c.bump()) }"""
    let expected =
        """5:20 sema_err_cannot_cast_const: 'bump' needs a receiver of type '*C', but it is called on 'C'; [help] call it on a mutable value, or declare it with 'mtd const' if it does not change its receiver"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """struct C { hits: s32 }
           impl C { func bump(c: *C)->s32 { c.hits += 1; return c.hits; } }
           func make()->C => {4}
           #main { Swag.print(make().bump()) }"""
    expectOutput(source, "5")
}

#test
{
    let source =
        """struct C { hits: s32 }
           impl C { #[Swag.Inline] mtd bump()->s32 { .hits += 1; return .hits; } }
           func make()->C => {4}
           #main { Swag.print(make().bump()) }"""
    let expected =
        """4:20 sema_err_cannot_cast_const: 'bump' needs a receiver of type '*C', but it is called on 'C'; [help] call it on a mutable value, or declare it with 'mtd const' if it does not change its receiver"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """struct V { x: s32 }
           impl V {
               mtd opIndexAssign!{op: s32}(i: u64, value: s32) { .x = value + cast(s32, i) }
               mtd opVisit(stmt: #code) {}
               mtd opCount!{T}()->u64 => 0
           }
           enum E { A }
           impl E { mtd opCount()->u64 => 1 }
           #main {}"""
    let expected =
        """8:14 sema_err_spec_op_outside_impl: operator overload 'opCount' is outside a struct implementation block; [help] declare it inside the struct's 'impl' block
           3:9 sema_err_spec_op_signature: signature of operator overload 'opIndexAssign' does not match its contract
           3:9 sema_note_expected_signature: expected signature: 'mtd opIndexAssign!{op: Swag.Operator}(index: <type>[, index: <same type>...], value: <type>) -> void'
           4:23 sema_err_code_type_restricted: type '#code' can only be used as a parameter of a #[Swag.Macro] or #[Swag.Mixin] function; [help] move it to a macro or mixin parameter
           5:9 sema_err_spec_op_signature: signature of operator overload 'opCount' does not match its contract
           5:9 sema_note_expected_signature: expected signature: 'mtd opCount() -> u64'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """struct V { x: s32 }
           impl V { mtd const opIndex(i: u64)->s32 => .x + cast(s32, i) }
           #main {
               var v: V
               let p: maybe *V = v.x == 0 ? ref v : null
               let a = p[0]
               if p { Swag.print(p[4], a) }
           }"""
    let expected =
        """6:13 sema_err_nullable_index: cannot index a 'maybe *V' value that can still be null; [help] test the indexed value against null before indexing. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """struct V { n: u64 }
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
                       if j == 2 { continue; }
                       if x == 30 { break; }
                       sum += x + y
                   }
               }
               return sum
           }
           #main { Swag.print(total(V{5})) }"""
    expectOutput(source, "480")
}

#test
{
    let source =
        """struct V { items: [3] s32 }
           impl V {
               mtd const opIndex(i: u64)->s32 => .items[i]
               mtd const opCount()->u64 => 3
           }
           const Table = V{[4, 5, 6]}
           const Second = Table[1]
           #main { Swag.print(Second, Table.count, Table[2]) }"""
    expectOutput(source, "536")
}

#test
{
    let source =
        """struct V { n: u64 }
           impl V { mtd const opCount()->u64 => .n }
           #main {
               let v = V{3}
               for i in v { Swag.print(i, ","); }
           }"""
    let expected =
        """5:14 sema_err_type_not_visitable: type 'V' cannot be iterated with 'for'; [help] use an iterable type, or define 'opVisit' for this type"""
    expectMessages(source, expected)
}
