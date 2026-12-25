// Types and addresses that the program reads from descriptions at compile time, and values handed over.

#test
{
    let source =
        """
            #[ConstExpr]
            func pt!{F}()->typeinfo => cast(typeinfo, unwrap (#typeof(F).parameters)![0].pointedType)
            #main { alias F = func||(*s32)
             var x = 4
             let v: #decltype(pt!{F}()) = ref x
             Swag.print(deref v, #nameof(#decltype(pt!{F}()))) }
            """
    expectOutput(source, "4*s32")
}

#test
{
    let source =
        """
            #[ConstExpr]
            func pt!{F}()->typeinfo => cast(typeinfo, unwrap (#typeof(F).parameters)![0].pointedType)
            struct S!{T} { v: s32 }
            impl S { mtd call(params: ...) { let q: #decltype(pt!{T}()) = assume cast(#decltype(pt!{T}()), params[0])
             Swag.print(deref q) } }
            #main { var x = 4
             var s: S!{func||(*s32)}
             s.call(ref x) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            interface D { mtd value()->s32 }
            struct M { number: s32 }
            #[Swag.ExportType(.Methods)]
            struct B { unused: u8 }
            impl B { #[Swag.Inline]
             mtd const bind(d: *M)->D { return d } }
            #[Swag.NoInline]
            func rb()->maybe *const void { let info = cast(*const Swag.TypeInfoStruct, #typeof(B))
             return info.methods![0].value }
            impl D for M { mtd impl value()->s32 { let b: B
             discard b.bind(me)
             const p = #run rb()
             #assert(p == null)
             return .number } }
            #main { var d = M{number: 42}
             let b: B
             Swag.print(b.bind(ref d).value(), rb() != null) }
            """
    expectOutput(source, "42true")
}

#test
{
    let source =
        """
            interface D { mtd value()->s32 }
            struct M { number: s32 }
            #[Swag.ExportType(.Methods)]
            struct B { unused: u8 }
            impl B { mtd const bind(d: *M)->D { return d } }
            func rb()->maybe *const void { let info = cast(*const Swag.TypeInfoStruct, #typeof(B))
             return info.methods![0].value }
            impl D for M { mtd impl value()->s32 { const p = #run rb()
             Swag.print(p == null)
             return .number } }
            #main { var d = M{number: 42}
             let b: B
             Swag.print(b.bind(ref d).value(), rb() != null) }
            """
    expectOutput(source, "true42true")
}

#test
{
    let source =
        """
            #[ConstExpr]
            func pt!{F}()->typeinfo => #typeof(F)
            #main { let v: #decltype(pt!{s32}()) = 4
             Swag.print(v) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            #[ConstExpr]
            func pt!{F}()->typeinfo => unwrap (#typeof(F).parameters)![0].pointedType
            #main { let v: #decltype(pt!{func(s32)}()) = 4
             Swag.print(v) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            #[ConstExpr]
            func pt()->typeinfo => #typeof(s32)
            #main { let v: #decltype(pt()) = 4
             Swag.print(v) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            #[ConstExpr]
            func pt(a: s32)->typeinfo { return a == 1 ? #typeof(s32) : #typeof(string); }
            #main { let v: #decltype(pt(1)) = 4
             Swag.print(v) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            #[ConstExpr]
            func pt!{F}()->typeinfo => unwrap #typeof(F).pointedType
            #main { let v: #decltype(pt!{*s32}()) = 4
             Swag.print(v) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            #main { let t = #typeof(s32)
             var v: #decltype(t) = 4
             Swag.print(v) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            #main { let t: typeinfo = #typeof(s32)
             var v: #decltype(t) = 4
             Swag.print(v) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            #main { const t: typeinfo = #typeof(s32)
             var v: #decltype(t) = 4
             Swag.print(v) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            #main { struct V { x: s32 }
             func t(v: #move V) { discard v }
             var v: V
             t(ref v) }
            """
    let expected =
        """
            4:4 sema_err_cannot_cast: argument 1 for call to 't' has type '*V', but parameter 'v' needs '#move V'
            2:9 sema_note_parameter_declared_here: parameter 'v' of 't' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { struct V { x: s32 }
             func t(v: #move V) { discard v }
             var v: V
             let p = ref v
             t(p) }
            """
    let expected =
        """
            5:4 sema_err_cannot_cast: argument 1 for call to 't' has type '*V', but parameter 'v' needs '#move V'
            2:9 sema_note_parameter_declared_here: parameter 'v' of 't' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            #main { struct V { x: s32 }
             func t(v: #move V) { Swag.print(v.x) }
             var v: V
             t(#move v)
             t(v) }
            """
    expectOutput(source, "00")
}

#test
{
    let source =
        """
            func n(value: maybe *s32)->s32 { var p = value
             let r = func|ref p|()->s32 { if p != null { return deref p }
             return -1 }
             return r() }
            #main { Swag.print(n(null)) }
            """
    let expected =
        """2:59 sema_err_nullable_deref: cannot dereference 'maybe *s32', which can still be null; [help] test the pointer against null before dereferencing. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func n(value: maybe *s32)->s32 { var p = value
             let r = func|p|()->s32 { if p != null { return deref p }
             return -1 }
             return r() }
            #main { var a = 4
             Swag.print(n(null), n(ref a)) }
            """
    expectOutput(source, "-14")
}

#test
{
    let source =
        """
            func n(value: maybe *s32)->s32 { var p = value
             let r = func|ref p|()->s32 { if let q = p { return deref q }
             return -1 }
             p = null
             return r() }
            #main { var a = 4
             Swag.print(n(null), n(ref a)) }
            """
    expectOutput(source, "-1-1")
}

#test
{
    let source =
        """
            func g(p: maybe *s32)->s32 { scope { if p == null { return 0 } }
             return deref p }
            #main { var a = 3
             Swag.print(g(ref a)) }
            """
    let expected =
        """2:15 sema_err_nullable_deref: cannot dereference 'maybe *s32', which can still be null; [help] test the pointer against null before dereferencing. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            interface I { mtd const a()->s32 }
            struct M { v: s32 }
            impl I for M { mtd const impl a()->s32 => .v }
            #[Swag.Strict]
            alias A = I
            #main { var m = M{42}
             var value = cast(maybe A, cast(maybe I, cast(I, ref m)))
             let boxed = Swag.makeAny(ref value, #typeof(value))
             let ex = assume cast (A, boxed)
             Swag.print(cast(I, ex).a()) }
            """
    expectOutput(source, "42")
}

#test
{
    let source =
        """
            interface I { mtd const a()->s32 }
            struct M { v: s32 }
            impl I for M { mtd const impl a()->s32 => 4 }
            #[Swag.Strict]
            alias A = I
            #main { let i: maybe I = Swag.makeInterface(null, M, I)
             var v = cast(maybe A, i)
             let boxed = Swag.makeAny(ref v, #typeof(v))
             let ex = assume cast (A, boxed)
             let b = cast(I, ex)
             Swag.print(b.a()) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias A = s32
            #main { var v = cast(A, 4)
             let boxed = Swag.makeAny(ref v, #typeof(v))
             Swag.print(cast(s32, assume cast (A, boxed))) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            #[Swag.Strict]
            alias A = *s32
            #main { var x = 4
             var v: maybe A = cast(A, ref x)
             let boxed = Swag.makeAny(ref v, #typeof(v))
             Swag.print(deref cast(*s32, assume cast (A, boxed))) }
            """
    expectOutput(source, "4")
}

#test
{
    let source =
        """
            #[Swag.ConstExpr] func ok(t: typeinfo)->bool => t.kind != .Lambda
            #[Swag.ExportType(.Methods)] struct B!{T} { v: s32 }
            impl B
            {
                mtd a()->s32 => 1
                mtd c(l, r: T)->s32 where ok(T) { return l <=> r }
            }
            #main { let i = cast(*const Swag.TypeInfoStruct, #typeof(B!{func||()->s32}))
             for ref m in i.methods { Swag.print(m.name, m.value == null, " ") } }
            """
    expectOutput(source, "afalse ctrue ")
}

// An evaluation at compile time reads what is far behind a type as well as what is near.
#test
{
    let source =
        """
            struct Leaf
            {
                deep: s32
            }
            struct Branch
            {
                leaf: *Leaf
            }
            struct Tree
            {
                left: *Branch
            }
            #[Swag.ConstExpr]
            {
                func fieldType(type: typeinfo)->typeinfo
                {
                    let info  = cast(*const Swag.TypeInfoStruct, cast(*const void, type))
                    let field = unwrap info.fields![0].pointedType()
                    return cast(*const Swag.TypeInfoPointer, cast(*const void, field)).pointedType
                }
                func leafType(type: typeinfo)->typeinfo => fieldType(fieldType(type))
                func leafName(type: typeinfo)->string => leafType(type).name orelse ""
                func leafSize(type: typeinfo)->u32 => leafType(type).sizeof
            }
            #main
            {
                const Name = leafName(#typeof(Tree))
                const Size = leafSize(#typeof(Tree))
                let leaf: #decltype(leafType(#typeof(Tree))) = Leaf{7}
                Swag.print(Name, Size, leaf.deep, "\\n")
            }
            """
    expectOutput(source, "Leaf47\n")
}

// A function that uses what was refused elsewhere does not prevent the types that hold it from being read.
#test
{
    let source =
        """
            var g_Bad: Swag.Missing
            struct Owner
            {
                n: s32
            }
            impl Owner
            {
                mtd run() { g_Bad.start() }
                mtd other() { .run() }
            }
            #[Swag.ConstExpr]
            func isWide(type: typeinfo)->bool => type.sizeof > 2
            #[Swag.ConstExpr]
            func fieldOf(type: typeinfo)->typeinfo => unwrap cast(*const Swag.TypeInfoStruct, cast(*const void, type)).fields![0].pointedType()
            #main
            {
                let value: #decltype(fieldOf(#typeof(Owner))) = 5_s32
                #assert(isWide(#typeof(Owner)))
                Swag.print(value)
            }
            """
    let expected =
        """1:17 sema_err_unknown_symbol: namespace 'Swag' has no member 'Missing'"""
    expectMessages(source, expected)
}
