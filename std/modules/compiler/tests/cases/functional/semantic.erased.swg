// Checks the parameters of a function whose code its instances share, and what a signal, an enum and a 'with' need.

#test
{
    let source =
        """
            struct P { x: s32 }
            impl P { mtd set(v: s32) { .x = v } }
            struct Q { p: maybe *P }
            #main { var p: P
             var q: Q
             with q.p = ref p { .set(5)
              .x += 1 }
             Swag.print(p.x) }
            """
    expectOutput(source, "6")
}

#test
{
    let source =
        """
            #main { let context = 4
             let f = func(a: *const s32)->s32 { let v = deref cast(*const #decltype(context), a)
              return v }
             var z = 6
             Swag.print(f(ref z), context) }
            """
    expectOutput(source, "64")
}

#test
{
    let source =
        """
            #[Swag.EnumFlags] enum F: u32 { Name, X, Category }
            func has!{T}(flags: T, value: T)->bool => cast(bool, flags & value)
            func add!{T}(flags: *T, value: T) { deref flags = deref flags | value }
            struct Ow { f: F }
            impl Ow { attr Name(text: string)
             attr Category()
             mtd g() { .f = .X
              .f.add(.Category | .Name)
              let f = .f
              Swag.print(f.has(.Name), f.has(.Category), .f.has(.X)) } }
            #main { var o: Ow
             o.g() }
            """
    expectOutput(source, "truetruetrue")
}

#test
{
    let source =
        """
            struct A { x: s32 }
            impl A { mtd go(v: s32) { mtd inner(q: s32) { .x = q }
              .inner(v)
              me.inner(v + 1) } }
            #main { var a: A
             a.go(5)
             Swag.print(a.x) }
            """
    expectOutput(source, "6")
}

#test
{
    let source =
        """
            struct A { x: s32 }
            impl A { mtd go(v: s32)->s32 { mtd const inner!{T}(q: T)->T => .x + q
              return .inner(v) } }
            #main { var a: A
             a.x = 2
             Swag.print(a.go(5)) }
            """
    expectOutput(source, "7")
}

#test
{
    let source =
        """
            struct Arr!{T} { x: T }
            struct Brr!{T} { x: T }
            func f!{T}(v: T)->bool { let i = assume cast(*const Swag.TypeInfoStruct, #typeof(v))
             return i.fromGeneric == Arr }
            func g(t: typeinfo)->bool { switch { case t == Arr: return true
             default: return false } }
            #main { var a: Arr!{s32}
             var b: Brr!{s32}
             Swag.print(f(a), f(b), g(#typeof(a)), #nameof(#typeof(Arr))) }
            """
    expectOutput(source, "truefalsefalseArr")
}

#test
{
    let source =
        """
            struct R { k: s32 }
            func f(v: s32, r: maybe *const R)->s32 { switch v { case 1 where r and r.k == 1: return (unwrap r).k
             default: return 0 } }
            #main { let r = R{1}
             Swag.print(f(1, ref r)) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            struct R { k: s32 }
            func f(v: s32, r: maybe *const R)->s32 { switch v { case 1 where r and r.k == 1: return r.k
             default: return 0 } }
            #main { let r = R{1}
             Swag.print(f(1, ref r)) }
            """
    let expected =
        """2:89 sema_err_nullable_member_access: member access through 'maybe *const R' dereferences a value that can still be null; [help] test the receiver against null, or use '?.' to skip the access. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct R { k: s32 }
            func f(v: s32, r: maybe *const R)->s32 { switch { case r and r.k == 1: return r!.k
             default: return 0 } }
            #main { let r = R{1}
             Swag.print(f(1, ref r)) }
            """
    let expected =
        """2:8 sema_err_unused_parameter: unused parameter 'v'; [help] name it '_', or keep the name with 'discard v'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct R { k: s32 }
            func f(v: s32, r: maybe *const R)->s32 { switch { case r and r.k == 1: return r.k
             default: return 0 } }
            #main { let r = R{1}
             Swag.print(f(1, ref r)) }
            """
    let expected =
        """2:79 sema_err_nullable_member_access: member access through 'maybe *const R' dereferences a value that can still be null; [help] test the receiver against null, or use '?.' to skip the access. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            enum F: u32 { Name, X }
            func has!{T}(flags: T, value: T)->bool => flags == value
            struct Ow { f: F
             Name: F }
            impl Ow { mtd g() { .Name = .X
             Swag.print(.f.has(.Name)) } }
            #main { var o: Ow
             o.g() }
            """
    expectOutput(source, "true")
}

#test
{
    let source =
        """
            #main { let context = 4
             func f()->u64 => #sizeof(context) + #sizeof(#typeof(context))
             Swag.print(f(), context) }
            """
    expectOutput(source, "84")
}

#test
{
    let source =
        """
            #main { let context = 4
             func f()->string => #nameof(context)
             Swag.print(f(), context) }
            """
    let expected =
        """
            2:30 sema_err_local_function_outer_scope_variable: local function cannot reference outer-scope variable 'context'; [help] use a closure expression if you need to capture outer locals
            2:7 sema_note_function_declared_here: function 'f' is declared here
            1:13 sema_note_capture_source_declared_here: outer-scope variable 'context' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct A { x: s32 }
            impl A { func go(v: s32)->s32 { mtd const inner(q: s32)->s32 { return .x + q }
              var a = A{4}
              return a.inner(v) } }
            #main { Swag.print(A.go(5)) }
            """
    expectOutput(source, "9")
}

#test
{
    let source =
        """
            struct A { x: s32 }
            impl A { mtd go(v: s32)->s32 { func f(k: A)->s32 { mtd const inner(q: s32)->s32 { return .x + q }
               return k.inner(4) }
              return f(deref me) + v } }
            #main { let a = A{2}
             Swag.print(a.go(5)) }
            """
    expectOutput(source, "11")
}

#test
{
    let source =
        """
            struct D { s: maybe [*] const u8
             z: u32 }
            func f(d: *D, v: [..] const u8)->u8 { d.s = v.buffer
             d.z = 4
             let p = unwrap d.s
             return p[0] }
            #main { var d: D
             Swag.print(f(ref d, "abc")) }
            """
    expectOutput(source, "97")
}

#test
{
    let source =
        """
            struct D { s: maybe [*] const u8
             z: u32 }
            func f(d: *D, v: [..] const u8)->u8 { d.s = v.buffer
             let p = d.s
             return p[0] }
            #main { var d: D
             Swag.print(f(ref d, "abc")) }
            """
    let expected =
        """5:9 sema_err_nullable_index: cannot index a 'maybe [*] const u8' value that can still be null; [help] test the indexed value against null before indexing. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct D { s: maybe *s32
             z: u32 }
            func f(d: *D, v: *s32)->s32 { d.s = v
             let p = unwrap d.s
             return deref p }
            #main { var d: D
             var k = 3
             Swag.print(f(ref d, ref k)) }
            """
    let expected =
        """4:17 sema_err_notnull_already_proven: 'unwrap' asserts a value of type '*s32' that cannot be null here; [help] remove 'unwrap'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { var k = 3
             var q: maybe *s32 = ref k
             if let d = q { let f = func|d|() => deref d
              Swag.print(f()) } }
            """
    let expected =
        """3:44 sema_err_nullable_deref: cannot dereference 'maybe *s32', which can still be null; [help] test the pointer against null before dereferencing. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { var k = 3
             var q: maybe *s32 = ref k
             if q { let d = q
              let f = func|d|() => deref d
              Swag.print(f()) } }
            """
    let expected =
        """4:30 sema_err_nullable_deref: cannot dereference 'maybe *s32', which can still be null; [help] test the pointer against null before dereferencing. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(v: [..] const u8)->u8 { let p = v.buffer
             let q = unwrap p
             return q[0] }
            #main { Swag.print(f("abc")) }
            """
    let expected =
        """2:17 sema_err_notnull_already_proven: 'unwrap' asserts a value of type '[*] const u8' that cannot be null here; [help] remove 'unwrap'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(v: [..] const u8)->u8 { let p = v.buffer
             return p[0] }
            #main { Swag.print(f("abc"), #typeof(#type [..] u8).name)
             let v: [..] const u8 = "abc"
             var q: maybe [*] const u8 = v.buffer
             q = null
             discard q
             Swag.print(#typeof(v.buffer).name) }
            """
    expectOutput(source, "97[..] u8[*] const u8")
}

#test
{
    let source =
        """
            #main { var k = 3
             var q: maybe *s32 = ref k
             if let d = q { Swag.print(#typeof(d).name)
              var e = d
              Swag.print(#typeof(e).name) }
             q = null }
            """
    expectOutput(source, "maybe *s32maybe *s32")
}

#test
{
    let source =
        """
            struct D { s: maybe string }
            #main { let v = "abc"
             var d: D
             d.s = v
             let p = d.s
             Swag.print(p.count, #typeof(p).name) }
            """
    expectOutput(source, "3maybe string")
}

#test
{
    let source =
        """
            struct D { s: maybe [..] const u8 }
            func g(v: [..] const u8)->u64 { var d: D
             d.s = v
             let p = d.s
             return p.count }
            #main { Swag.print(g("abc")) }
            """
    expectOutput(source, "3")
}

#test
{
    let source =
        """
            struct D { s: maybe [*] const u8 }
            func g(v: [*] const u8)->u8 { var d: D
             d.s = v
             return d.s[0] }
            #main { Swag.print(g("abc".buffer)) }
            """
    expectOutput(source, "97")
}

#test
{
    let source =
        """
            func g(v: [..] const u8)->u8 { var d: maybe [*] const u8 = null
             if v.count != 0 { d = v.buffer
              return d[0] }
             return 0 }
            #main { Swag.print(g("abc")) }
            """
    let expected =
        """3:10 sema_err_nullable_index: cannot index a 'maybe [*] const u8' value that can still be null; [help] test the indexed value against null before indexing. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct A { b: [..] const u8 }
            #main { let a = A{"abc"}
             Swag.print(a.b.buffer[1]) }
            """
    expectOutput(source, "98")
}

#test
{
    let source =
        """
            func f(v: [..] const u8)->u8 { let p = v.buffer
             let q = unwrap p
             return q[0] }
            #main { Swag.print(f("abc")) }
            """
    let expected =
        """2:17 sema_err_notnull_already_proven: 'unwrap' asserts a value of type '[*] const u8' that cannot be null here; [help] remove 'unwrap'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct D { s: maybe [*] s32 }
            #main { var a: [3] s32
             let q: [*] s32 = ref a
             var d: D
             d.s = q
             let p = d.s
             Swag.print(p[0]) }
            """
    expectOutput(source, "0")
}

#test
{
    let source =
        """
            func f(v: [..] const u8)->u8 { let p = v.buffer
             return p[0] }
            #main { Swag.print(f("abc")) }
            """
    expectOutput(source, "97")
}

#test
{
    let source =
        """
            func f(v: [..] const u8)->[*] const u8 => v.buffer
            #main { Swag.print(f("abc")[0]) }
            """
    expectOutput(source, "97")
}

#test
{
    let source =
        """
            func f(v: [..] const u8) { let p = v.buffer
             Swag.print(#typeof(p).name) }
            #main { f("abc") }
            """
    expectOutput(source, "[*] const u8")
}

#test
{
    let source =
        """
            #main { let v = "abc"
             let p = v.buffer
             Swag.print(#typeof(p).name) }
            """
    expectOutput(source, "[*] const u8")
}

#test
{
    let source =
        """
            #main { var a: [3] u64
             var q: maybe [*] u64 = null
             q = a.buffer
             Swag.print(q[0])
             q = null }
            """
    let expected =
        """4:13 sema_err_nullable_index: cannot index a 'maybe [*] u64' value that can still be null; [help] test the indexed value against null before indexing. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main {
             var q: maybe [*] const u8 = null
             let s: cstring = "abc"
             q = s.buffer
             Swag.print(q[0])
             q = null }
            """
    let expected =
        """3:19 sema_err_cannot_cast: 's' needs 'cstring', but its initial value has type 'string'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main {
             var q: maybe *s32 = null
             var k = 3
             let s = {ref k}
             q = s.item0
             Swag.print(deref q)
             q = null }
            """
    let expected =
        """4:11 sema_err_record_needs_field_name: record construction needs a field name; [help] write 'field: value', give the destination a struct type, or use '(...)' for a positional tuple"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main {
             var q: maybe *s32 = null
             var k = 3
             func f(x: *s32)->*s32 => x
             q = f(ref k)
             Swag.print(deref q)
             q = null }
            """
    expectOutput(source, "3")
}

#test
{
    let source =
        """
            struct S { p: *s32 }
            #main {
             var q: maybe *s32 = null
             var k = 3
             let s = S{ref k}
             q = s.p
             Swag.print(deref q)
             q = null }
            """
    expectOutput(source, "3")
}

#test
{
    let source =
        """
            #main {
             var q: maybe *s32 = null
             var k = 3
             let s: [1] *s32 = [ref k]
             q = s[0]
             Swag.print(deref q)
             q = null }
            """
    expectOutput(source, "3")
}

#test
{
    let source =
        """
            #main {
             var q: maybe *s32 = null
             var k = 3
             let s = ref k
             q = s
             Swag.print(deref q)
             q = null }
            """
    expectOutput(source, "3")
}

#test
{
    let source =
        """
            #main {
             var q: maybe *s32 = null
             var k = 3
             let s = ref k
             q = cast(*s32, s)
             Swag.print(deref q)
             q = null }
            """
    expectOutput(source, "3")
}

#test
{
    let source =
        """
            func f(q: maybe *s32) { if let d = q { let f = func|d|() => deref (unwrap d)
              Swag.print(f()) } }
            #main { var k = 3
             f(ref k) }
            """
    expectOutput(source, "3")
}

#test
{
    let source =
        """
            func f(q: maybe *s32) { if let d = q { let e = d
              let f = func|e|() => deref e
              Swag.print(f()) } }
            #main { var k = 3
             f(ref k) }
            """
    let expected =
        """2:30 sema_err_nullable_deref: cannot dereference 'maybe *s32', which can still be null; [help] test the pointer against null before dereferencing. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Arr!{T} { x: T }
            #main { var t: maybe typeinfo = Arr
             let u = Arr
             const V: typeinfo = Arr
             Swag.print(u == V, t == u, u.name, #typeof(u).name, V.kind) }
            """
    expectOutput(source, "truetrueArr*const TypeInfoStruct?")
}

#test
{
    let source =
        """
            struct Arr!{T} { x: T }
            func f(t: typeinfo)->bool => t == Arr
            #main { let t = assume cast(*const Swag.TypeInfoStruct, #typeof(Arr!{s32}))
             Swag.print(f(Arr), f(t), t.fromGeneric == Arr, Arr == t.fromGeneric)
             switch t.fromGeneric { case Arr: Swag.print("yes")
             default: Swag.print("no") } }
            """
    expectOutput(source, "truefalsetruetrueyes")
}

#test
{
    let source =
        """
            struct Arr!{T} { x: T }
            #main { var a: Arr
             a = Arr }
            """
    let expected =
        """2:16 sema_err_generic_struct_needs_args: generic struct 'Arr' needs generic arguments to be the type of a value; [help] specialize it with its generic arguments"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(q: maybe *s32) { if q { let f = func|q|() => deref (unwrap q)
              Swag.print(f()) } }
            #main { var k = 3
             f(ref k) }
            """
    expectOutput(source, "3")
}

#test
{
    let source =
        """
            func f(q: maybe *s32) { if q { let f = func|q|() => deref q
              Swag.print(f()) } }
            #main { var k = 3
             f(ref k) }
            """
    let expected =
        """1:59 sema_err_nullable_deref: cannot dereference 'maybe *s32', which can still be null; [help] test the pointer against null before dereferencing. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func f(q: maybe *s32) { if let d = q { let f = func|d|() => deref d
              Swag.print(f()) } }
            #main { var k = 3
             f(ref k) }
            """
    let expected =
        """1:67 sema_err_nullable_deref: cannot dereference 'maybe *s32', which can still be null; [help] test the pointer against null before dereferencing. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #[Swag.EnumFlags]
            enum F: u32 { Name
             Other }
            func add!{T}(flags: *T, value: T) { deref flags |= value }
            #main { var f = F.Name
             f.add(F.Other)
             Swag.print(cast(u32, f)) }
            """
    expectOutput(source, "3")
}

#test
{
    let source =
        """
            #[Swag.EnumFlags]
            enum F: u32 { Name
             Other }
            func has!{T}(flags, value: T)->bool { return flags & value != 0 }
            #main { var f = F.Name | F.Other
             Swag.print(f.has(F.Other), f.has(F.Name)) }
            """
    expectOutput(source, "truetrue")
}

#test
{
    let source =
        """
            #[Swag.EnumFlags]
            enum F: u32 { Name
             Other }
            func has!{T}(flags, value: T)->bool { return flags & value != 0 }
            #main { var f = F.Name | F.Other
             Swag.print(f.has(.Other), f.has(.Name)) }
            """
    expectOutput(source, "truetrue")
}

#test
{
    let source =
        """
            func add!{T}(flags: *T, value: T) { deref flags += value }
            #main { var f = 1
             f.add(3)
             Swag.print(f) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            func add(flags: *s32, value: s32) { deref flags += value }
            #main { var f = 1
             f.add(3)
             Swag.print(f) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            func add!{T}(flags: *T, value: T) { deref flags += value }
            #main { var f = 1
             add(ref f, 3)
             Swag.print(f) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            enum F: u32 { A
             B }
            func add(flags: *F, value: F) { deref flags = value }
            #main { var f = F.A
             f.add(.B)
             Swag.print(cast(u32, f)) }
            """
    expectOutput(source, "1")
}

#test
{
    let source =
        """
            #main { var f = 1
             func add(flags: *s32, value: s32) { deref flags += value }
             f.add(3)
             Swag.print(f) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            struct S { k: s32
             n: maybe *S }
            impl S { mtd p() { Swag.print("p") } }
            #main { var s: S
             var t: S
             s.n = ref t
             func g(s: *S) { with s.n { .k = 4
              .p()
              if .n { Swag.print("n") } } }
             g(ref s)
             Swag.print(t.k) }
            """
    expectOutput(source, "p4")
}

#test
{
    let source =
        """
            struct S { k: s32
             n: maybe *S }
            func f(s: *S) { with unwrap s.n { .k = 4; } }
            #main { var s: S
             s.n = ref s
             f(ref s)
             Swag.print(s.k) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            struct S { k: s32
             n: maybe *S }
            func f(s: *S) { with cast(*S, s) { .k = 4; } }
            #main { var s: S
             f(ref s)
             Swag.print(s.k) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            struct S { k: s32
             n: maybe *S }
            func f(s: *S) { with deref s { .k = 4; } }
            #main { var s: S
             f(ref s)
             Swag.print(s.k) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            struct B { k: s32 }
            impl B { mtd set(v: s32) { .k = v; } }
            struct S { using b: B
             z: s32 }
            impl S { func mk()->S { with var s = S{} { .set(4)
               .z = 3
               .k += 1 }
              return s } }
            #main { let s = S.mk()
             Swag.print(s.k) }
            """
    expectOutput(source, "5")
}

#test
{
    let source =
        """
            struct S { a: s32 }
            impl S { mtd opAssign!{op: Swag.Operator}(v: s32) { #assert(op == .AddAssign)
             .a += v } }
            #main { var s: S
             s += "a" }
            """
    let expected =
        """
            5:4 sema_err_binary_operand_type: binary operator '+=' cannot be applied to types 'S' and 'string'
            5:2 sema_note_operand_has_type: operand has type 'S'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct S { a: s32 }
            impl S { mtd opAssign!{op: Swag.Operator}(v: func(s32)) where op == .AddAssign { .a += 1
               v(2) } }
            #main { var s: S
             s += func(b: bool) { discard b } }
            """
    let expected =
        """
            5:4 sema_err_binary_operand_type: binary operator '+=' cannot be applied to types 'S' and 'func(b: bool)'
            5:2 sema_note_operand_has_type: operand has type 'S'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Wnd { id: s32 }
            struct Slider { using wnd: Wnd
             v: f32 }
            func name!{T is Wnd}(_: *T)->string => #typeof(T).name orelse ""
            func id!{T is Wnd}(target: *T)->s32 => target.id
            #main { var s: Slider
             s.id = 4
             Swag.print(name(ref s), id(ref s), id!{Slider}(ref s)) }
            """
    expectOutput(source, "T44")
}

#test
{
    let source =
        """
            struct Wnd { id: s32 }
            var g: Wnd
            func id!{T is Wnd}(target: *T, f: func||(*T)) { discard target
             f(ref g) }
            #main { var s: Wnd
             id(ref s, func(p) { p.id = 2 }) }
            """
    let expected =
        """4:4 sema_err_erased_param_forged: cannot convert '*Wnd' to '*T', because an erased parameter can only hold an object its caller passed; [help] use a value the function received with that type, or write an explicit 'cast' if this object is the caller's"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Wnd { id: s32 }
            struct Slider { using wnd: Wnd
             v: f32 }
            func animate!{T is Wnd}(target: *T, update: func||(*T, f32)) { update(target, 0.5)
             target.id += 1 }
            #main { var s: Slider
             var n = 0
             animate(ref s, func|ref n|(t, v) { t.v = v
              n += 1 })
             Swag.print(s.v, s.id, n) }
            """
    expectOutput(source, "0.5000000011")
}

#test
{
    let source =
        """
            struct Wnd { id: s32 }
            struct Slider { using wnd: Wnd
             v: f32 }
            func name!{T is Wnd}(_: *T)->string => #typeof(T).name orelse ""
            func id!{T is Wnd}(target: *T)->s32 => target.id
            #main { var s: Slider
             s.id = 4
             Swag.print(name(ref s), id(ref s), id!{Slider}(ref s)) }
            """
    expectOutput(source, "T44")
}

#test
{
    let source =
        """
            struct Wnd { id: s32 }
            struct Other { id: s32 }
            func id!{T is Wnd}(target: *T)->s32 => target.id
            #main { var s: Other
             Swag.print(id(ref s)) }
            """
    let expected =
        """5:13 sema_err_erased_param_not_bound: erased generic parameter 'T' needs a struct that starts with 'Wnd', found 'Other'; [help] embed 'Wnd' as the first field of 'Other' with 'using'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Wnd { id: s32 }
            struct Box!{T is Wnd} { x: *T }
            """
    let expected =
        """2:13 sema_err_erased_param_in_struct: erased generic parameter 'T' can only be declared by a function; [help] declare 'T' without 'is', or move the erasure to the functions that use the struct"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct Wnd { id: s32 }
            var g: Wnd
            func id!{T is Wnd}(target: *T, f: func||(*T)) { discard target
             f(ref g) }
            #main { var s: Wnd
             id(ref s, func(p) { p.id = 2 }) }
            """
    let expected =
        """4:4 sema_err_erased_param_forged: cannot convert '*Wnd' to '*T', because an erased parameter can only hold an object its caller passed; [help] use a value the function received with that type, or write an explicit 'cast' if this object is the caller's"""
    expectMessages(source, expected)
}
