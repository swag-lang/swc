// Migrated from the former native/legit suite.
#global private
using Swag

// _compiler1064.swg
namespace compiler1064
{
    //#[Swag.ConstExpr]
    func fibonacci(num: s32)->s32
    {
        if num < 2
        {
            return num
        }
        else
        {
            return fibonacci(num - 1) + fibonacci(num - 2)
        }
    }

    var fibonacciOfAge: s32 = #run fibonacci(16)

    // #run fibonacci result persists at runtime
    #test
    {
        Swag.require(fibonacciOfAge == 987)
    }
}

// _compiler1386.swg
namespace compiler1386
{
    //
    enum A
    {
        AA
    }

    enum B
    {
        BB
    }

    // Distinct enums have distinct types
    #test
    {
        using A, B
        Swag.require(#typeof(A.AA) != #typeof(B.BB))
    }
}

// _compiler1504.swg
namespace compiler1504
{
    //
    var X: u32

    #[Swag.Compiler]
    func set()
    {
        X = 6
    }

    #test
    {
        #run set()
        Swag.require(X == 6)
    }
}

// _compiler1505.swg
namespace compiler1505
{
    #[Swag.Compiler]
    func set(x: string)
    {
        Swag.assert(x == "inside function set")
        // Swag.print(x)
    }

    #test
    {
        #run
        {
            let x = "inside function set"
            set(x)
        }
    }
}

// _compiler1506.swg
namespace compiler1506
{
    #[Swag.Compiler]
    func set(x: string)
    {
        Swag.assert(x == "inside function set")
        // Swag.print(x)
    }

    #test
    {
        #run
        {
            let x = "inside function set"
            set(x)
        }
    }
}

// _compiler1599.swg
namespace compiler1599
{
    #[Swag.Compiler]
    func toto()->bool
    {
        return true
    }

    // #run returning bool inside #assert
    #test
    {
        #assert(#run toto()
                )
    }
}

// _compiler1665.swg
namespace compiler1665
{
    //
    //

    struct TT
    {
        x, y, z: s64 = 456
    }

    func C(x: ...)
    {
        var ptr1 = assume cast(* const TT, x[0])
        var ptr2 = assume cast(TT, x[0])
        Swag.assert(ptr1.x == 456)
        Swag.assert(ptr2.y == 456)
        ptr2.x = 100
        Swag.assert(ptr1.x == 456)

        /*Swag.print(Swag.kindOf(x[0]).name); Swag.print("\n")
        Swag.print(#typeof(ptr1).name); Swag.print("\n")
        Swag.print(#typeof(ptr2).name); Swag.print("\n")*/
        // ptr1.value = 0
    }

    // Variadic cast preserves original struct values
    #test
    {
        var x: TT
        C(x)
        Swag.require(x.x == 456)
    }
}

// _compiler1667.swg
namespace compiler1667
{
    //
    //

    struct TT
    {
        value: s64 = 456
    }

    func C(_: ...)
    {
        // Swag.print(#typeof(x[0]).name)
        // var ptr1 = cast(const TT, x[0])
        // ptr1.value = 456
    }

    // Variadic with struct keeps default value
    #test
    {
        var x: TT
        C(x)
        Swag.require(x.value == 456)
    }
}

// _compiler1672.swg
namespace compiler1672
{
    //
    //

    func toto(x: ...)->typeinfo
    {
        return #typeof(x[0])
    }

    // #typeof on variadic element returns any
    #test
    {
        Swag.require(toto(5) == any)
    }
}

// _compiler1888.swg
namespace compiler1888
{
    func toto(x: s64)
    {
        Swag.assert(x == 666)
    }

    func titi()
    {
        const x = 666_s64
        #run toto(x)
    }
}

// _compiler1893.swg
namespace compiler1893
{
    func toto(x: s64)
    {
        Swag.assert(x == 666)
    }

    func titi(_: bool)
    {
        #run
        {
            let x = 666_s64
            toto(x)
        }
    }
}

// _compiler239.swg
namespace compiler239
{
    //
    func main1()->s32 { return 77 }

    #[ConstExpr]
    func main2()->s32 { return 666 }

    func main()
    {
        let a = #run main1()
        let b = main1()
        let c = main2()
        Swag.assert(a == 77)
        Swag.assert(b == 77)
        Swag.assert(c == 666)
    }

    // #run and direct call return same value
    #test
    {
        main()
        Swag.require(main1() == 77)
    }
}

// _compiler2407.swg
namespace compiler2407
{
    #[Swag.Inline]
    public func toto2407()
    {
        #run
        {
            var x = 4
            discard x
        }
    }
}

// _compiler2447.swg
namespace compiler2447
{
    func N() => 10

    #assert(#typeof(N()) == #typeof(10))
    #assert(#typeof(#run N()) == #typeof(10))

    const ArrCount = cast(s32, #run N())
    var arr: [ArrCount] s32

    // #run result used as array size
    #test
    {
        Swag.require(arr.count == 10)
    }
}

// _compiler250.swg
namespace compiler250
{
    //
    func value()->s32 { return 55 }

    func main(a: s32 = #run value()
              )->s32
    {
        return a
    }

    func main1()
    {
        Swag.assert(main() == 55)
    }

    // #run as default parameter value
    #test
    {
        main1()
        Swag.require(main() == 55)
    }
}

// _compiler2634.swg
namespace compiler2634
{
    //
    #[Compiler]
    var G = 0

    #[Compiler]
    func toto()->s32
    {
        for _ in 10
        {
            G += 1
        }

        return G
    }

    #assert(#run toto() == 10)
}

// _compiler295.swg
namespace compiler295
{
    //
    #test
    {
        Swag.require(#sizeof(bool) == 1)
        Swag.require(#sizeof(s8) == 1)
        Swag.require(#sizeof(s16) == 2)
        Swag.require(#sizeof(s32) == 4)
        Swag.require(#sizeof(s64) == 8)
        Swag.require(#sizeof(u8) == 1)
        Swag.require(#sizeof(u16) == 2)
        Swag.require(#sizeof(u32) == 4)
        Swag.require(#sizeof(u64) == 8)
        Swag.require(#sizeof(f32) == 4)
        Swag.require(#sizeof(f64) == 8)
        Swag.require(#sizeof(rune) == 4)
        Swag.require(#sizeof(string) == 8 + 8)
    }
}

// _compiler2957.swg
namespace compiler2957
{
    #[Swag.ConstExpr]
    struct V { x, y, z: f32 = 666 }

    func toto()->V
    {
        return V{1, 2, 3}
    }

    const C = #run toto()
    #assert(C.x == 1)
    #assert(C.y == 2)
    #assert(C.z == 3)
}

// _compiler2959.swg
namespace compiler2959
{
    #[Swag.ConstExpr]
    struct V { x, y: f32 = 0 }

    func toto(x, y: V)->V
    {
        return V{x.x + y.x, x.y + y.y}
    }

    const C = #run toto(V{1, 2}, V{10, 20})
    #assert(C.x == 11)
    #assert(C.y == 22)
}

// _compiler296.swg
namespace compiler296
{
    //
    #test
    {
        Swag.require(#sizeof(*bool) == 8)
        Swag.require(#sizeof(1_s32) == 4)
        Swag.require(#sizeof(1_u64) == 8)
        Swag.require(#sizeof(1.0_f32) == 4)
        Swag.require(#sizeof(1.0_f64) == 8)
        Swag.require(#sizeof(5 * 4_s32) == 4)
    }
}

// _compiler2979.swg
namespace compiler2979
{
    //
    #[Swag.Compiler]
    const X: [2] s32 = [10, 20]

    #[Swag.Optimize(false), Swag.Compiler]
    func test()->bool
    {
        let val = X[1]
        return val == 20 and X[1] == 20
    }

    #assert(#run test())
}

// _compiler3029.swg
namespace compiler3029
{
    func toto(x, y: s32)->struct { x: s32, y: s32 }
    {
        var result: #returntype
        result.x = x * x
        result.y = y * y * y
        return result
    }

    #test
    {
        let {x: x1, y: y1} = #run toto(2, 2)
        Swag.require(x1 == 4)
        Swag.require(y1 == 8)
    }
}

// _compiler3100.swg
namespace compiler3100
{
    func msg() => "msg"

    // #static if false skips #error with #run
    #test
    {
        var x = 1
        discard x
        #static if false
        {
            #error(#run msg())
        }
    }
}

// _compiler3120.swg
namespace compiler3120
{
    #[Swag.Compiler]
    func mySillyFunction()->string
    {
        return "666"
    }

    // #run returns string from compiler function
    #test
    {
        const Msg = #run mySillyFunction()
        Swag.require(Msg == "666")
    }
}

// _compiler3121.swg
namespace compiler3121
{
    //
    #[Swag.Compiler]
    func titi()->bool { return true }

    #assert(#run titi())
}

// _compiler3324.swg
namespace compiler3324
{
    #test
    {
        let a = #run
        {
            var ret = 0_s32
            for _ in 10
            {
                ret += 66
            }
            return ret
        }

        Swag.require(a == 660)
    }
}

// _compiler3325.swg
namespace compiler3325
{
    #test
    {
        #[Swag.Compiler]
        func init()->u64
        {
            var sum = 0_u64
            for i in 3
            {
                var T: typeinfo
                switch i
                {
                case 0:
                    T = f32
                case 1:
                    T = s8
                default:
                    T = bool
                }

                sum += T.name.count
            }

            return sum
        }

        const A = #run init()
        #assert(A == 9)
    }
}

// _compiler334.swg
namespace compiler334
{
    //
    #test
    {
        var a: [2, 2] s32
        Swag.require(#sizeof(a) == 16)
        var b: [5, 5] bool
        Swag.require(#sizeof(b) == 25)
    }
}

// _compiler3374.swg
namespace compiler3374
{
    struct A {}
    impl A
    {
        #run
        {}
    }
}

// _compiler345.swg
namespace compiler345
{
    //
    #test
    {
        var a: s32
        var b: *s32
        Swag.require(#typeof(a) == s32)
        Swag.require(#typeof(b) == *s32)
    }
}

// _compiler350.swg
namespace compiler350
{
    #test
    {
        const a = 666
        let b = #run a
        Swag.require(b == 666)
    }
}

// _compiler4101.swg
namespace compiler4101
{
    const C = #run Swag.compiler().getBuildCfg()!.backendKind
}

// _compiler4102.swg
namespace compiler4102
{
    //#[Swag.ConstExpr]
    struct A { x: s32 }
    func toto()->A { return A{1} }

    const C = #run toto()
    #assert(C.x == 1)
}

// _compiler4104.swg
namespace compiler4104
{
    const CFG: Swag.Build.Config = #run deref unwrap Swag.compiler().getBuildCfg()
}

// _compiler4266.swg
namespace compiler4266
{
    func isThisRelease()->bool
    {
        return true
    }

    #static if #run isThisRelease() == false
    {
        #warning("this should not be called !")
    }
}

// _compiler4844.swg
namespace compiler4844
{
    // #run builds a typed array at compile time
    #test
    {
        const N = 4
        const PowerOfTwo: [N] s32 = #run
        {
            var arr: [N] s32
            for i in arr.count
            {
                arr[i] = 1 << cast(u32, i)
            }
            return arr
        }

        #assert(PowerOfTwo[0] == 1)
        #assert(PowerOfTwo[1] == 2)
        #assert(PowerOfTwo[2] == 4)
        #assert(PowerOfTwo[3] == 8)
    }
}

// _compiler4845.swg
namespace compiler4845
{
    // #run deduces array type from return value
    #test
    {
        const PowerOfTwo = #run
        {
            return [1, 2, 3, 4]
        }
        #assert(PowerOfTwo[0] == 1)
        #assert(PowerOfTwo[3] == 4)
    }
}

// _compiler4847.swg
namespace compiler4847
{
    #test
    {
        const PowerOfTwo: [4] s32 = #run
        {
            let a = 1
            let b = a + 1
            return [a, b, 3, 4]
        }
        #assert(PowerOfTwo[0] == 1)
        #assert(PowerOfTwo[1] == 2)
        #assert(PowerOfTwo[3] == 4)
    }
}

// _compiler4848.swg
namespace compiler4848
{
    struct RGB { a, b, c: s32 }

    // #run returns a struct literal
    #test
    {
        const X: RGB = #run
        {
            return RGB{1, 2, 3}
        }
        #assert(X.a == 1)
        #assert(X.b == 2)
        #assert(X.c == 3)
    }
}

// _compiler4849.swg
namespace compiler4849
{
    const MyString: string = #run
    {
        var str: [3] u8
        str[0] = 'a'
        str[1] = 'b'
        str[2] = str[1] + 1
        return cast(string, str)
    }

    #assert(MyString == "abc")

    struct Carrier
    {
        item:  any
        other: any
    }

    // #run with any and struct payloads at runtime
    #test
    {
        let value = #run
        {
            var payload: Carrier
            payload.item  = "abc"
            payload.other = "def"
            return payload
        }

        let values = #run
        {
            return [cast(any, "first"), cast(any, "second")]
        }

        Swag.require(assume cast(string, value.item) == "abc")
        Swag.require(assume cast(string, value.other) == "def")
        Swag.require(assume cast(string, values[0]) == "first")
        Swag.require(assume cast (string, values[1]) == "second")
    }
}
