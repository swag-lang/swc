#global #[Swag.StrictSafety]
using Core

// Cases of a `switch` that compare types or declare a variable.

#test
{
    let source =
        """
            func f(value: const any)->s32 { switch value { case s64: return -1
             case s32 as number: return deref number
             default: return 0 } }
            #main { Swag.print(f(42_s32), f(false)) }
            """
    expectOutput(source, "420")
}

#test
{
    let source =
        """
            #main { var result = 0
                let value: const any = 42_s32
                switch value
                {
                default:
                    result = 1
                    fallthrough
                case s64:
                    result = -1
                case s32 as number:
                    result += deref number
                }
                Swag.print(result) }
            """
    expectOutput(source, "43")
}

#test
{
    let source =
        """
            func f(value: const any)->s32
            {
                switch #complete value
                {
                case s64 as number where true:
                    return cast(s32, deref number)
                case s32 as number where true:
                    return deref number
                }
            }
            #main { Swag.print(f(42_s32), f(17_s64)) }
            """
    expectOutput(source, "4217")
}

#test
{
    let source =
        """
            #main { var r = 0
             let value: const any = 5_s32
             switch value { case s32 as n: r += deref n
              fallthrough
              case s32 as n where deref n > 6: r += 100
              case s64: r += 1000
              default: r += 10 }
             Swag.print(r) }
            """
    expectOutput(source, "15")
}

#test
{
    let source =
        """
            func f(t: typeinfo)->s32 { switch t { case s32: return 1
             case Swag.TypeInfoStruct: return 2
             case string: return 3
             default: return 4 } }
            struct S { a: s32 }
            #main { Swag.print(f(s32), f(S), f(string), f(u8)) }
            """
    expectOutput(source, "1434")
}

#test
{
    let source =
        """
            func f(t: typeinfo)->s32 { switch t { case s32: return 1
             case Swag.TypeInfoStruct as i: return cast(s32, i.fields.count)
             case string: return 3
             default: return 4 } }
            struct S { a, b: s32 }
            #main { Swag.print(f(s32), f(S), f(string), f(u8)) }
            """
    expectOutput(source, "1234")
}

#test
{
    let source =
        """
            struct R { v: s32 }
            impl R { mtd opDrop() { Swag.print("d", .v, " ") } }
            func mk(v: s32)->R { return R{v} }
            #main { for i in 5 {
             switch { case let r = mk(1) where i == 0: Swag.print("a", r.v)
              fallthrough
             case let r = mk(2) where i < 2: Swag.print("b", r.v)
             case let r = mk(3) where i < 3: Swag.print("c", r.v)
              break
             case i == 3: Swag.print("e")
              fallthrough
             case let r = mk(4) where true: Swag.print("f", r.v)
             default: Swag.print("g") }
             Swag.print(";") } }
            """
    expectOutput(source, "a1d1 b2d2 ;d1 b2d2 ;d1 d2 c3d3 ;d1 d2 d3 ef4d4 ;d1 d2 d3 f4d4 ;")
}

#test
{
    let source =
        """
            func r(a: bool)->maybe string => a ? "" : null
            #main { switch { case let t = r(false) where t == null: Swag.print("no")
             case var t = r(true) where t.count == 0: t = "empty"
              Swag.print(t)
             default: Swag.print("d") }
             switch { case const c = 0 where c == 0: Swag.print(c)
             default: Swag.print("d") } }
            """
    expectOutput(source, "empty0")
}

#test
{
    let source =
        """
            #main { switch { case let c = 5: Swag.print(c)
             default: Swag.print("d") } }
            """
    let expected =
        """1:27 sema_err_conditional_binding_requires_where: a conditional binding of type 's32' needs an explicit condition; [help] add 'where <condition>' after the declaration"""
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            func r(a: bool)->maybe string => a ? "x" : null
            #main { switch { case let t = r(false): Swag.print(t)
             case let t = r(true): Swag.print(t.count, t) } }
            """
    expectOutput(source, "1x")
}

#test
{
    let source =
        """
            func f(a: maybe string)->s32 { switch { case let t = a: return cast(s32, t.count)
             default: return -1 } }
            #main { Swag.print(f(null), f("abc")) }
            """
    expectOutput(source, "-13")
}

#test
{
    let source =
        """
            func r(a: s32)->s32 => a
            #main { switch { case let t = r(1) where t == 1: Swag.print(t)
             default: Swag.print("d") } }
            """
    expectOutput(source, "1")
}

// `is` accepts a choice between two types.
#test
{
    let source =
        """
            struct A { x: s32 }
            struct B { y: s32 }
            #[Swag.NoInline]
            func test(value: any, isA: bool)->bool => value is (isA ? A : B)
            #main
            {
                let a = A{1}
                Swag.print(test(a, true), test(a, false), "\\n")
            }
            """
    expectOutput(source, "truefalse\n")
}

// A dynamic value that holds an interface gives the object behind it, and what this one implements. A read-only
// interface only gives them to a test that writes nothing.
#test
{
    let source =
        """
            interface IShape { mtd const area()->s32, }
            interface INamed { mtd const name()->string, }
            struct Square { side: s32 }
            struct Circle { radius: s32 }
            impl IShape for Square { mtd const area()->s32 => .side * .side }
            impl INamed for Square { mtd const name()->string => "square" }
            impl IShape for Circle { mtd const area()->s32 => 3 * .radius * .radius }

            #[Swag.NoInline]
            func read(value: maybe const any)
            {
                if value is Square as s { Swag.print("square ", s.side, " ") }
                if value is Circle as c { Swag.print("circle ", c.radius, " ") }
                if value is INamed as n { Swag.print("named ", n.name(), " ") }
                if value is IShape as s { Swag.print("area ", s.area(), " ") }
                Swag.print("\\n")
            }

            #[Swag.NoInline]
            func tell(value: maybe any)
            {
                if value is Square as s { Swag.print("square ", s.side, " ") }
                if value is Circle as c { Swag.print("circle ", c.radius, " ") }
                if value is INamed as n { Swag.print("named ", n.name(), " ") }
                if value is IShape as s { Swag.print("area ", s.area(), " ") }
                Swag.print("\\n")
            }

            #main
            {
                var square = Square{3}
                var circle = Circle{2}
                let shape: IShape = square
                let named: INamed = square
                let round: const IShape = circle
                let none: maybe IShape = null
                tell(square)
                tell(shape)
                tell(named)
                tell(none)
                tell(circle)
                tell(5)
                tell(null)
                read(square)
                read(shape)
                read(named)
                read(round)
                read(none)
                read(ref circle)
                read(5)
                read(null)
            }
            """
    const Object = "square 3 named square area 9 \n"
    const Round  = "circle 2 area 12 \n"
    let expected = String.join("", Object, Object, Object, "\n", Round, "\n", "\n", Object, Object, Object, Round, "\n", Round, "\n", "\n")
    expectOutput(source, expected.toString())
}
