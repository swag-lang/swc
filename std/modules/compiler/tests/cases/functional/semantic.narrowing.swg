#global #[Swag.StrictSafety]
// What the code before proves about the pointers that can be null.

#test
{
    let source =
        """
            struct B { d: s32 }
            func go(b: maybe *B) {
              if not b
              {
                  return
              }
              var p = b
              if p.d == 0 { p = null }
              Swag.print("x\\n") }
            #main { var b: B
             go(ref b) }
            """
    expectOutput(source, "x\n")
}

#test
{
    let source =
        """
            struct B { d: s32 }
            struct C { f: maybe *B }
            func go(c: *C, q: maybe *B) {
              if not c.f
              {
                  return
              }
              var p = c.f
              p = q
              Swag.print("x\\n") }
            #main { var b: B
             var c = C{ref b}
             go(ref c, null) }
            """
    expectOutput(source, "x\n")
}

#test
{
    let source =
        """
            func go(b: maybe [*] const u8)->s32 {
              if b == null { return 0 }
              var p = b
              var n = 0
              while deref p { n += 1
                  p += 1 }
              return n }
            #main { let v = [1_u8, 2, 0]
             Swag.print(go(ref v[0]), "\\n") }
            """
    expectOutput(source, "2\n")
}

#test
{
    let source =
        """
            struct B { d: s32 }
            func go(b: maybe *B) {
              if not b
              {
                  return
              }
              let r = {b, 1}
              Swag.print(#stringof(#typeof(r)), #stringof(#typeof(b)), "\\n") }
            #main { var b: B
             go(ref b) }
            """
    let expected =
        """7:15 sema_err_record_needs_field_name: record construction needs a field name; [help] write 'field: value', give the destination a struct type, or use '(...)' for a positional tuple"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct B { d: s32 }
            func id!{T}(x: T)->T => x
            func go(b: maybe *B) {
              if not b
              {
                  return
              }
              let r = id(b)
              let a = [b, b]
              Swag.print(r.d, a[0].d, "\\n") }
            #main { var b: B
             go(ref b) }
            """
    expectOutput(source, "00\n")
}

#test
{
    let source =
        """
            func go(s: maybe string)->u64 {
              if s == null { return 0 }
              let t = s
              let c = true ? s : "a"
              return t.count + c.count }
            #main { Swag.print(go("abc"), "\\n") }
            """
    expectOutput(source, "6\n")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func call(c: #code->s64)->s64
            {
                for _ in 3
                {
                    let result = #inject(c)
                    if result >= 0 { return result }
                }
                return 0
            }
            #main { let x = call(5_s64)
             Swag.print(x, "ok\\n") }
            """
    expectOutput(source, "5ok\n")
}

#test
{
    let source =
        """
            struct B { d: s32 }
            func go(b: maybe *B) {
              if not b
              {
                  return
              }
              var p = b
              p = null
              Swag.print(#stringof(#typeof(p)), #stringof(#typeof(b)), "\\n") }
            #main { var b: B
             go(ref b) }
            """
    expectOutput(source, "maybe *Bmaybe *B\n")
}

#test
{
    let source =
        """
            struct B { d: s32 }
            func go(b: maybe *B) {
              if not b
              {
                  return
              }
              let r = {b, 1}
              var q = r
              q = {null, 1}
              Swag.print(#stringof(#typeof(r.item0)), "\\n") }
            #main { var b: B
             go(ref b) }
            """
    let expected =
        """7:15 sema_err_record_needs_field_name: record construction needs a field name; [help] write 'field: value', give the destination a struct type, or use '(...)' for a positional tuple"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct B { d: s32 }
            func go(b: maybe *B) {
              if not b
              {
                  return
              }
              var q = b
              for _ in 3 { q = null }
              Swag.print(q.d, "\\n") }
            #main { var b: B
             go(ref b) }
            """
    let expected =
        """9:14 sema_err_nullable_member_access: member access through 'maybe *B' dereferences a value that can still be null; [help] test the receiver against null, or use '?.' to skip the access. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct B { d: s32, n: maybe *B }
            func go(b: maybe *B) {
              if not b
              {
                  return
              }
              var q = b
              while q { Swag.print(q.d)
               q = q.n }
              Swag.print("\\n") }
            #main { var b: B
             go(ref b) }
            """
    expectOutput(source, "0\n")
}

#test
{
    let source =
        """
            #[Swag.Macro]
            func call()->s64 { return 5 }
            #main { Swag.print("a")
             discard call()
             Swag.print("ok\\n") }
            """
    expectOutput(source, "aok\n")
}

#test
{
    let source =
        """
            #[Swag.Inline]
            func call()->s64 { return 5 }
            #main { Swag.print("a")
             discard call()
             Swag.print("ok\\n") }
            """
    expectOutput(source, "aok\n")
}

#test
{
    let source =
        """
            #[Swag.Macro, Swag.Discardable]
            func call()->s64 { return 5 }
            #main { Swag.print("a")
             call()
             Swag.print("ok\\n") }
            """
    expectOutput(source, "aok\n")
}

#test
{
    let source =
        """
            struct B { d: s32 }
            func id!{T}(x: T)->T => x
            func go(b: maybe *B) {
              if not b
              {
                  return
              }
              let r = id(b)
              let s = b
              Swag.print(#stringof(#typeof(r)), " ", #stringof(#typeof(b)), " ", #stringof(#typeof(s)), "\\n") }
            #main { var b: B
             go(ref b) }
            """
    expectOutput(source, "*B maybe *B maybe *B\n")
}

#test
{
    let source =
        """
            struct B { d: s32 }
            func id!{T}(x: T)->T => x
            func go(b: maybe *B) {
              if not b
              {
                  return
              }
              Swag.print(id(b).d, "\\n") }
            #main { var b: B
             go(ref b) }
            """
    expectOutput(source, "0\n")
}

#test
{
    let source =
        """
            struct B { d: s32 }
            func go(b: maybe *B) {
              if not b
              {
                  return
              }
              let a = [b, b]
              Swag.print(a[0].d, #stringof(#typeof(a)), "\\n") }
            #main { var b: B
             go(ref b) }
            """
    expectOutput(source, "0[2] *B\n")
}

#test
{
    let source =
        """
            struct B { d: s32 }
            struct W!{T} { x: T }
            func mk!{T}(x: T)->W!{T} => {x}
            func go(b: maybe *B) {
              if not b
              {
                  return
              }
              let a = mk(b)
              Swag.print(a.x.d, "\\n") }
            #main { var b: B
             go(ref b) }
            """
    expectOutput(source, "0\n")
}

#test
{
    let source =
        """
            struct B { d: s32 }
            func pick!{T}(x: T, y: T)->T => x.d == 0 ? x : y
            func go(b: maybe *B, c: *B) {
              if not b
              {
                  return
              }
              let a = pick(b, c)
              Swag.print(a.d, "\\n") }
            #main { var b: B
             go(ref b, ref b) }
            """
    expectOutput(source, "0\n")
}

#test
{
    let source =
        """
            struct B { d: s32 }
            func go(b: maybe *B, c: *B) {
              if not b
              {
                  return
              }
              let a = c.d == 0 ? b : c
              Swag.print(a.d, #stringof(#typeof(a)), "\\n") }
            #main { var b: B
             go(ref b, ref b) }
            """
    expectOutput(source, "0*B\n")
}

#test
{
    let source =
        """
            struct B { d: s32 }
            func go(b: maybe *B) {
              if not b
              {
                  return
              }
              var q = b
              q = b
              let e = #typeof(b) == #type maybe *B
              let g = #typeof(q) == #type maybe *B
              Swag.print(e, g, "\\n") }
            #main { var b: B
             go(ref b) }
            """
    expectOutput(source, "truetrue\n")
}

#test
{
    let source =
        """
            func go(b: maybe [*] const u8, n: u64)->s32 {
              if b == null { return 0 }
              var p = b
              var k = 0
              for _ in n { p += 1
                  k += cast(s32, deref p) }
              p -= 1
              return k + cast(s32, deref p) }
            #main { let v = [1_u8, 2, 0]
             Swag.print(go(ref v[0], 2), "\\n") }
            """
    expectOutput(source, "4\n")
}

#test
{
    let source =
        """
            struct B { d: s32 }
            struct C { f: maybe *B }
            func use!{T}(c: *C)->s32 {
              if not c.f { return 0 }
              return (unwrap c.f).d }
            #main { var b: B
             var c = C{ref b}
             Swag.print(use!{s32}(ref c), "\\n") }
            """
    expectOutput(source, "0\n")
}

#test
{
    let source =
        """
            struct B { d: s32 }
            struct C { f: maybe *B }
            func act() { }
            func go(c: *C)->s32 {
              if not c.f { return 0 }
              act()
              return c.f.d }
            #main { var b: B
             var c = C{ref b}
             Swag.print(go(ref c), "\\n") }
            """
    expectOutput(source, "0\n")
}

#test
{
    let source =
        """
            struct B { d: s32 }
            struct C { f: maybe *B }
            func act() { }
            #main { var b: B
             var c = C{ref b}
             if c.f { act()
              Swag.print(c.f.d, "\\n") } }
            """
    expectOutput(source, "0\n")
}

#test
{
    let source =
        """
            struct B { d: s32 }
            var G: maybe *B
            func act() { G = null }
            func go()->s32 {
              if not G { return 0 }
              act()
              return G.d }
            #main { Swag.print(go(), "\\n") }
            """
    let expected =
        """7:10 sema_err_nullable_member_access: member access through 'maybe *B' dereferences a value that can still be null; [help] test the receiver against null, or use '?.' to skip the access. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct B { d: s32 }
            func go(c: maybe *B)->s32 {
              var q = c
              if not q { return 0 }
              let r = ref q
              deref r = null
              return q.d }
            #main { Swag.print(go(null), "\\n") }
            """
    let expected =
        """7:10 sema_err_nullable_member_access: member access through 'maybe *B' dereferences a value that can still be null; [help] test the receiver against null, or use '?.' to skip the access. Use '!' only when null would break an invariant"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct B { d: s32 }
            struct C { f: maybe *B }
            func go(c: *C)->s32 {
              if not c.f { return 0 }
              let n = Swag.max(1, 2)
              return c.f.d + n }
            #main { var b: B
             var c = C{ref b}
             Swag.print(go(ref c), "\\n") }
            """
    expectOutput(source, "2\n")
}

#test
{
    let source =
        """
            struct B { d: s32 }
            struct C { f: maybe *B }
            impl C { mtd go()->s32 {
              if not .f { return 0 }
              return .f.d } }
            #main { var b: B
             var c = C{ref b}
             Swag.print(c.go(), "\\n") }
            """
    expectOutput(source, "0\n")
}

#test
{
    let source =
        """
            struct B { d: s32 }
            struct C { f: maybe *B }
            impl C { mtd const act() { }
             mtd go()->s32 {
              if not .f { return 0 }
              .act()
              return .f.d } }
            #main { var b: B
             var c = C{ref b}
             Swag.print(c.go(), "\\n") }
            """
    expectOutput(source, "0\n")
}

#test
{
    let source =
        """
            struct B { d: s32 }
            struct C { f: maybe *B }
            impl C { mtd act() { } }
            #main { var b: B
             var c = C{ref b}
             if c.f { c.act()
              Swag.print(c.f.d, "\\n") } }
            """
    expectOutput(source, "0\n")
}

#test
{
    let source =
        """
            struct B { d: s32 }
            struct C { f: maybe *B }
            impl C { mtd act() { }
             mtd go()->s32 {
              if not .f { return 0 }
              me.act()
              return .f.d } }
            #main { var b: B
             var c = C{ref b}
             Swag.print(c.go(), "\\n") }
            """
    expectOutput(source, "0\n")
}

#test
{
    let source =
        """
            struct B { d: s32 }
            struct C { f: maybe *B }
            struct D { c: C }
            impl C { mtd act() { } }
            impl D { mtd go()->s32 {
              if not .c.f { return 0 }
              .c.act()
              return .c.f.d } }
            #main { var b: B
             var c = D{{ref b}}
             Swag.print(c.go(), "\\n") }
            """
    expectOutput(source, "0\n")
}

#test
{
    let source =
        """
            struct B { d: s32 }
            struct C { f: maybe *B }
            struct D { c: C, g: maybe *B }
            impl C { mtd act() { } }
            impl D { mtd go()->s32 {
              if not .g { return 0 }
              .c.act()
              return .g.d } }
            #main { var b: B
             var c = D{{ref b}, ref b}
             Swag.print(c.go(), "\\n") }
            """
    expectOutput(source, "0\n")
}

#test
{
    let source =
        """
            struct B { d: s32 }
            struct C { f: maybe *B }
            impl C { mtd act()->s32 { return 0 }
             mtd go()->s32 {
              if not .f { return 0 }
              let k = .act()
              return .f.d + k } }
            #main { var b: B
             var c = C{ref b}
             Swag.print(c.go(), "\\n") }
            """
    expectOutput(source, "0\n")
}

#test
{
    let source =
        """
            struct B { d: s32 }
            struct C { f: maybe *B }
            impl C { mtd act() { }
             mtd go()->s32 {
              let m = me
              if not m.f { return 0 }
              m.act()
              .act()
              return m.f.d } }
            #main { var b: B
             var c = C{ref b}
             Swag.print(c.go(), "\\n") }
            """
    expectOutput(source, "0\n")
}

#test
{
    let source =
        """
            struct B { d: s32 }
            struct C { f: maybe *B }
            impl C { mtd act() { }
             mtd go()->s32 {
              let l = unwrap .f
              .act()
              let m = unwrap .f
              return m.d + l.d } }
            #main { var b: B
             var c = C{ref b}
             Swag.print(c.go(), "\\n") }
            """
    let expected =
        """7:18 sema_err_notnull_already_proven: 'unwrap' asserts a value of type '*B' that cannot be null here; [help] remove 'unwrap'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct C { f: maybe [*] u8, n: s32 }
            func go(d: *C, start: [*] u8)->u8 {
              d.f = start
              let bs = d.f
              let q = unwrap d.f
              return deref q + deref bs }
            #main { var b: [2] u8
             var c = C{null, 1}
             Swag.print(go(ref c, ref b[0]), "\\n") }
            """
    let expected =
        """5:18 sema_err_notnull_already_proven: 'unwrap' asserts a value of type '[*] u8' that cannot be null here; [help] remove 'unwrap'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct C { f: maybe [*] u8, n: s32 }
            func go(d: *C, start: [*] u8)->u8 {
              d.f = start
              let bs = d.f
              let q = unwrap bs
              return deref q }
            #main { var b: [2] u8
             var c = C{null, 1}
             Swag.print(go(ref c, ref b[0]), "\\n") }
            """
    let expected =
        """5:18 sema_err_notnull_already_proven: 'unwrap' asserts a value of type '[*] u8' that cannot be null here; [help] remove 'unwrap'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct C { f: maybe [*] u8, n: s32 }
            func go(d: *C, start: [*] u8)->u8 {
              d.f = start
              let bs = d.f
              #[Swag.Mixin]
              func rw() { d.f = bs }
              if d.n { rw()
               let q = unwrap d.f
               return deref q }
              return 0 }
            #main { var b: [2] u8
             var c = C{null, 1}
             Swag.print(go(ref c, ref b[0]), "\\n") }
            """
    expectOutput(source, "0\n")
}

#test
{
    let source =
        """
            struct C { f: maybe [*] u8, n: s32 }
            func go(d: *C, start: [*] u8)->u8 {
              d.f = start
              d.n -= d.n == 8 ? 1 : 0
              if d.n {
               let q = unwrap d.f
               return deref q }
              return 0 }
            #main { var b: [2] u8
             var c = C{null, 1}
             Swag.print(go(ref c, ref b[0]), "\\n") }
            """
    let expected =
        """6:19 sema_err_notnull_already_proven: 'unwrap' asserts a value of type '[*] u8' that cannot be null here; [help] remove 'unwrap'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct C { f: maybe [*] u8, n: s32 }
            struct D { s: maybe *C }
            impl D { mtd go(start: [*] u8)->u8 {
              let d = unwrap .s
              d.f = start
              let q = unwrap d.f
              return deref q } }
            #main { var b: [2] u8
             var c = C{null, 1}
             var e = D{ref c}
             Swag.print(e.go(ref b[0]), "\\n") }
            """
    let expected =
        """6:18 sema_err_notnull_already_proven: 'unwrap' asserts a value of type '[*] u8' that cannot be null here; [help] remove 'unwrap'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct C { f: maybe [*] u8, n: s32 }
            func go(d: *C, start: [*] u8)->u8 {
              d.f = start + 5
              let q = unwrap d.f
              return deref q }
            #main { var b: [12] u8
             var c = C{null, 1}
             Swag.print(go(ref c, ref b[0]), "\\n") }
            """
    let expected =
        """4:18 sema_err_notnull_already_proven: 'unwrap' asserts a value of type '[*] u8' that cannot be null here; [help] remove 'unwrap'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct C { f: maybe [*] u8, n: s32 }
            func go(d: *C, start: [*] u8)->u8 {
              let st = d.n == 1 ? cast([*] u8, ref start[0]) : start + 1
              d.f = st
              let q = unwrap d.f
              return deref q }
            #main { var b: [12] u8
             var c = C{null, 1}
             Swag.print(go(ref c, ref b[0]), "\\n") }
            """
    let expected =
        """5:18 sema_err_notnull_already_proven: 'unwrap' asserts a value of type '[*] u8' that cannot be null here; [help] remove 'unwrap'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct C { f: maybe [*] u8, n: s32 }
            func go(d: *C, start: [*] u8)->u8 {
              d.f = start
              #[Swag.Mixin]
              func rw() { d.n = 5 }
              if d.n { rw()
               let q = unwrap d.f
               return deref q }
              return 0 }
            #main { var b: [2] u8
             var c = C{null, 1}
             Swag.print(go(ref c, ref b[0]), "\\n") }
            """
    let expected =
        """7:19 sema_err_notnull_already_proven: 'unwrap' asserts a value of type '[*] u8' that cannot be null here; [help] remove 'unwrap'"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct V { n: s32 }
            impl V { #[Swag.Macro]
             mtd const opVisit!{ptr: bool}(stmt: #code(item: s32, index: u64)) {
              for i in .n { #inject(stmt, item = cast(s32, i), index = i) } } }
            struct B { v: V, w: V }
            func go(b: maybe *B)->s32 {
              if not b { return 0 }
              var s = 0
              for x in b.v { s += x }
              for x in b.w { s += x }
              return s }
            #main { var b: B
             b.v.n = 4
             b.w.n = 3
             Swag.print(go(ref b), "\\n") }
            """
    expectOutput(source, "9\n")
}

#test
{
    let source =
        """
            struct C { f: maybe func(s32)->s32 }
            func dbl(x: s32)->s32 => x * 2
            func go(c: C)->s32 {
              if c.f and c.f(2) == 4 { return c.f(5) }
              return 0 }
            #main { Swag.print(go({ref dbl}), "\\n") }
            """
    expectOutput(source, "10\n")
}

#test
{
    let source =
        """
            struct C { f: maybe func(s32)->s32, k: s32 }
            func dbl(x: s32)->s32 => x * 2
            func go(c: *const C)->s32 {
              if not c.f { return 0 }
              return c.f(5) }
            #main { let c = C{ref dbl, 1}
             Swag.print(go(ref c), "\\n") }
            """
    expectOutput(source, "10\n")
}

#test
{
    let source =
        """
            struct V { n: s32 }
            impl V { #[Swag.Macro]
             mtd const opVisit!{ptr: bool}(stmt: #code(item: s32, index: u64)) {
              for i in .n { #inject(stmt, item = cast(s32, i), index = i) } } }
            struct B { v: V, w: V }
            struct C { b: s32 }
            impl C { mtd go(b: maybe *B)->s32 {
              if not b { return 0 }
              .b += 1
              for x in b.v where x == 7 { return 9 }
              for x in b.w { .b += x
               let q = ref .b
               deref q += 1 }
              for ref y in b.w { discard y }
              return .b + b.v.n } }
            #main { var b: B
             var c: C
             b.v.n = 4
             b.w.n = 3
             Swag.print(c.go(ref b), "\\n") }
            """
    expectOutput(source, "11\n")
}

#test
{
    let source =
        """
            func c(slot: *maybe *s32)->bool { deref slot = null
             return false }
            func f(p: maybe *s32)->s32 {
             if var b = p { let x = deref b
              b = null
              return b == null ? x : 0 } else { return b == null ? -1 : 9 } }
            func g(p: maybe *s32)->s32 {
             switch { case var q = p: let k = deref q
               q = null
               return q == null ? k : 0
             default: return 5 } }
            func h(p: maybe *s32)->s32 { if var b = p where c(ref b) { return 1 } else { return b == null ? 2 : 3 } }
            #main { var n = 42
             Swag.print(f(ref n), " ", f(null), " ", g(ref n), " ", g(null), " ", h(ref n)) }
            """
    expectOutput(source, "42 -1 42 5 2")
}

#test
{
    let source =
        """
            func c(slot: *maybe *s32)->bool { deref slot = null
             return true }
            #main { var n = 42
             if var b: maybe *s32 = ref n where c(ref b) {
              let v: *s32 = b
              discard v }
             switch { case var d: maybe *s32 = ref n where c(ref d):
              let w: *s32 = d
              discard w } }
            """
    let expected =
        """
            5:17 sema_err_cannot_cast: 'v' needs '*s32', but its initial value has type 'maybe *s32'
            8:17 sema_err_cannot_cast: 'w' needs '*s32', but its initial value has type 'maybe *s32'
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func r(i: *s32)->s32 => deref i
            func f(p: maybe *s32)->s32 { if not p { return 1 }
             var s = {k: 1, image: p}
             return r(s.image) + s.k }
            #main { var n = 5
             Swag.print(f(null), f(ref n)) }
            """
    expectOutput(source, "16")
}
