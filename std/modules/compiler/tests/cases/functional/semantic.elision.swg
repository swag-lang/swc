#global #[Swag.StrictSafety]
// What a conditional expression, an assignment and a last move do with the values they take.

#test
{
    let source =
        """
            struct O { v: s32, a: maybe *O }
            impl O {
              #[Swag.Implicit]
              mtd opSet(k: s32) { .v = k
                  .a = me
                  Swag.print("set ") }
              mtd opDrop() { Swag.print("~", .v, " ") }
              mtd opPostMove() { .a = me
                  Swag.print("move ") }
              mtd opPostCopy() { .a = me
                  Swag.print("copy ") }
            }
            struct H { o: O }
            func make()->O { let r: O = 7
                return r }
            func go(f: bool) { var h: H
              h.o = f ? 3 : make()
              Swag.print("| ") }
            #main { go(true)
                Swag.print("\\n")
                go(false) }
            """
    expectOutput(source, "set move ~0 move | ~3 \nset move move ~0 move | ~7 ")
}

#test
{
    let source =
        """
            struct O { v: s32, a: maybe *O }
            impl O {
              #[Swag.Implicit]
              mtd opSet(k: s32) { .v = k
                  .a = me
                  Swag.print("set ") }
              mtd opDrop() { Swag.print("~", .v, " ") }
              mtd opPostMove() { .a = me
                  Swag.print("move ") }
              mtd opPostCopy() { .a = me
                  Swag.print("copy ") }
            }
            func make()->O { let r: O = 7
                return r }
            func go(f: bool) { var h = f ? make() : make()
              Swag.print("| ")
              let q: O = f ? 3 : 4 }
            #main { go(true)
                Swag.print("\\n")
                go(false) }
            """
    expectOutput(source, "set move copy ~7 | set move ~3 ~7 \nset move copy ~7 | set move ~4 ~7 ")
}

#test
{
    let source =
        """
            struct O { v: s32 }
            impl O {
              mtd opDrop() { Swag.print("~", .v, " ") }
              mtd opPostMove() { Swag.print("move ") }
              mtd opPostCopy() { Swag.print("copy ") }
            }
            struct P { a, b: O }
            #main { var s = P{{1}, {2}}
              var t = P{{3}, {4}}
              destructure {a: t.a, b: t.b} = s
              Swag.print("| ") }
            """
    expectOutput(source, "~3 copy ~4 copy | ~2 ~1 ~2 ~1 ")
}

#test
{
    let source =
        """
            struct O { v: s32 }
            impl O {
              mtd opDrop() { Swag.print("~", .v, " ") }
              mtd opPostMove() { Swag.print("move ") }
              mtd opPostCopy() { Swag.print("copy ") }
            }
            func mk(i: s32)->O => O{i}
            #main { var s = O{1}
              var t = O{2}
              t = s
              Swag.print("| ")
              t = true ? s : t
              Swag.print("| ")
              var f = t.v == 1
              let u = f ? mk(3) : mk(4)
              Swag.print("| ")
              let w = f ? s : mk(4)
              Swag.print("| ")
              let z = f ? s : t
              Swag.print("| ") }
            """
    expectOutput(source, "~2 copy | ~1 copy | copy ~3 | copy | copy | ~1 ~1 ~3 ~1 ~1 ")
}

#test
{
    let source =
        """
            struct T { v: s32 = 5 }
            impl T {
              mtd opDrop() { Swag.print("~", .v, " ") }
              mtd opPostMove() { Swag.print("move ") }
              mtd opPostCopy() { Swag.print("copy ") }
            }
            struct H { a, b: T }
            const K = T{9}
            func mk()->T => {4}
            #main { var src = T{3}
              Swag.print("| ")
              src = T{7}
              Swag.print("| ")
              src = {8}
              Swag.print("| ")
              src = K
              Swag.print("| ")
              var s2: T
              s2 = T{src.v + 1}
              Swag.print("| ")
              var h: H
              h.a = T{1}
              Swag.print("| ")
              h = H{{1}, {2}}
              Swag.print("| ")
              h.a = mk()
              Swag.print("| ")
              var arr: [2] T
              arr[1] = T{6}
              Swag.print("| ")
              arr = [T{1}, T{2}]
              Swag.print("| ")
              src = #nodrop T{7}
              Swag.print("| ")
             }
            """
    expectOutput(source, "| ~3 move | ~7 move | ~8 copy | ~5 move | ~5 move | ~5 ~1 move move | ~1 move | ~5 move | ~5 ~6 move move | move | ~1 ~2 ~2 ~4 ~10 ~7 ")
}

#test
{
    let source =
        """
            struct T { v: s32 = 5 }
            impl T {
              mtd opDrop() { Swag.print("~", .v, " ") }
              mtd opPostMove() { .v += 20 }
            }
            #main { scope { var s = T{3}
               var d = #move s
               Swag.print(d.v, " ") }
              Swag.print("| ")
              scope { var s = T{3}
               Swag.print(s.v, " ")
               var d = #move s }
              Swag.print("| ")
              scope { var s = T{3}
               let k = s.v
               var d = #move s
               Swag.print(k, " ") }
              Swag.print("| ")
              scope { var s = T{3}
               defer Swag.print("d", s.v, " ")
               var d = #move s }
              Swag.print("| ")
              scope { var s = T{3}
               scope { var d = #move s
                 Swag.print(d.v, " ") } }
              Swag.print("| ")
              for i in 2 { var s = T{3}
               var d = #move s
               if i == 0 { continue }
               Swag.print("e ") }
              Swag.print("| ") }
            """
    expectOutput(source, "23 ~23 | 3 ~23 ~5 | 3 ~23 | ~23 d5 ~5 | 23 ~23 ~5 | ~23 e ~23 | ")
}

#test
{
    let source =
        """
            struct T { v: s32 = 5 }
            impl T {
              mtd opDrop() { Swag.print("~", .v, " ") }
              mtd opPostMove() { .v += 20 }
            }

            struct H { t: T }
            #main { var s = T{3}
              var h: H
              h.t = #move s
              Swag.print("| ")
              var q = T{4}
              var a: [2] T
              a[1] = #move q
              Swag.print("| ")
              var r = T{6}
              let z = {t: #move r}
              Swag.print("| ") }
            """
    expectOutput(source, "~5 | ~5 | | ~26 ~5 ~5 ~24 ~23 ")
}
