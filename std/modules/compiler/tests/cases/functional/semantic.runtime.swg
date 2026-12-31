#global #[Swag.StrictSafety]
#global private

// A mixin keeps its parameters for its `defer` statements, which run after it.
#test
{
    let source =
        #raw """
            #[Swag.Mixin]
            func hold(p: *s32, by: s32)
            {
            deref p += 1
            defer deref p -= by
            }
            #[Swag.Mixin]
            func twice(p: *s32)
            {
            hold(p, 3)
            defer deref p *= 2
            }
            func early(p: *s32, isShort: bool)->s32
            {
            hold(p, 7)
            if isShort { return deref p }
            deref p += 100
            return deref p
            }
            #main
            {
            var a  = 5
            let by = 9
            scope
            {
               hold(ref a, 10)
               hold(ref a, 20)
               Swag.print(a, " ", by, " ")
            }
            Swag.print(a, " ")
            scope { twice(ref a) }
            Swag.print(a, " ", early(ref a, true), " ")
            Swag.print(early(ref a, false), " ", a, "\n")
            }
            """
    expectOutput(source, "7 9 -23 -47 -46 48 41\n")
}

// The `defer` statements of a mixin end with the `catch` or the `expect` around it, and with the block after a `try`.
#test
{
    let source =
        #raw """
            struct Wrong { code: s32 }
            #[Swag.Mixin]
            func mix(isWrong: bool) fail
            {
            defer #fail Swag.print("F")
            defer #nofail Swag.print("N")
            defer Swag.print("D")
            if isWrong { fail Wrong{} }
            }
            func a() { catch mix(false)
                Swag.print("1 ") }
            func b() { catch mix(true)
                Swag.print("2 ") }
            func c() { catch mix(false) { Swag.print("h") }
                Swag.print("3 ") }
            func d() fail { try mix(false)
                Swag.print("4 ") }
            func e() { expect mix(false)
                Swag.print("5 ") }
            #main { a()
                b()
                c()
                catch d()
                e()
                Swag.print("\n") }
            """
    expectOutput(source, "DN1 DF2 DN3 4 DNDN5 \n")
}

// A variable whose type asks for more than the alignment of the stack, on every path that names it.
#test
{
    let source =
        #raw """
            #[Swag.Align(64)]
            struct Wide { values: [8] u64 }
            #[Swag.NoInline]
            func fill(start: u64)->Wide
            {
            var result: Wide
            for i in 8_u32 { result.values[i] = start + i }
            return result
            }
            #[Swag.NoInline]
            func pick(isFirst: bool)->u64
            {
            var small: [3] u8 = [1, 2, 3]
            let chosen = isFirst ? fill(10) : fill(20)
            let other: Wide = fill(30)
            Swag.print(cast(u64, ref chosen) % 64, cast(u64, ref other) % 64, small[2], " ")
            return chosen.values[7] + other.values[1]
            }
            #main { Swag.print(pick(true), " ", pick(false), "\n") }
            """
    expectOutput(source, "003 003 48 58\n")
}

// A function that fails as the parameter does is the best one, and so is one that cannot fail.
#test
{
    let source =
        #raw """
            struct Wrong { code: u32 }
            func run(work: func||()->u64)->u64      => work() + 1000
            func run(work: func||()->u64 fail)->u64 => catch work() orelse 5
            func plain()->u64                       => 3
            func risky()->u64 fail { fail Wrong{1} }
            #main
            {
            Swag.print(run(func()->u64 => 9), " ", run(func()->u64 fail { fail Wrong{1} }), " ")
            Swag.print(run(ref plain), " ", run(ref risky), "\n")
            }
            """
    expectOutput(source, "1009 5 1003 5\n")
}

// A pattern can name its generic type through the scope that holds it.
#test
{
    let source =
        #raw """
            namespace Boxes { struct Box!{T} { value: T } }
            namespace Others { struct Box!{T} { value: T } }
            func read!{T}(box: *const Boxes.Box!{T})->T       => box.value
            func pick!{T}(box: *const Boxes.Box!{T})->u32     => 1
            func pick!{T}(box: *const Others.Box!{T})->u32    => 2
            #main
            {
            let a = Boxes.Box!{u32}{42}
            let b = Others.Box!{u32}{12}
            Swag.print(read(ref a), pick(ref a), pick(ref b), "\n")
            }
            """
    expectOutput(source, "4212\n")
}
