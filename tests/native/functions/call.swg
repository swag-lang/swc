// Migrated from the former native/legit suite.
#global private
using Swag

// _compiler115.swg
namespace compiler115
{
    //
    #test
    {
        var v = 10_s8 + 2.0_f64
        Swag.require(v == 12.0)
    }
}

// _compiler1580.swg
namespace compiler1580
{
    //
    #test
    {
        enum Color
        {
            Red
            Green
            Blue
        }

        let a = Color.Green
        Swag.require(a == 1)
    }

    func toto()->bool { return true }

    #test
    {
        Swag.require(toto())
    }
}

// _compiler1629.swg
namespace compiler1629
{
    //
    #test
    {
        var arr: [64] u8
        var ptr = cast([*] maybe [*] void, ref arr[0])
        ptr[0] = null
        Swag.require(ptr[0] == null)
    }
}

// _compiler1633.swg
namespace compiler1633
{
    //
    struct A
    {
        x: u32
        y: u32
    }

    #test
    {
        var st: A
        // st.y = 0
        Swag.require(st.x == 0)
        Swag.require(st.y == 0)
    }
}

// _compiler1637.swg
namespace compiler1637
{
    //
    struct A
    {
        x: u32
        y: u32
    }

    #test
    {
        var st: A
        st.y = 0
        Swag.require(st.y == 0)
    }
}

// _compiler1638.swg
namespace compiler1638
{
    //

    struct A
    {
        x: u32
        y: u32
    }

    #test
    {
        var st: A
        st.y = 0
        Swag.require(st.y == 0)
    }
}

// _compiler1640.swg
namespace compiler1640
{
    //
    #test
    {
        var c: maybe [*] u8 = null
        c += 0xFF00
        var usedBuckets: u32
        usedBuckets = c ? 1 : 0
        Swag.require(usedBuckets == 1)
    }
}

// _compiler1648.swg
namespace compiler1648
{
    //
    #test
    {
        var x = 0xFFFFFFFF_u64
        x %= 16_u32

        let m: u32 = 16
        x %= cast(u64, m)
        Swag.require(x == 15)
    }
}

// _compiler1651.swg
namespace compiler1651
{
    //
    func toto1(x: any)->s32
    {
        let v = assume cast(s32, x)
        Swag.assert(v == 100)
        return v
    }

    #test
    {
        Swag.require(toto1(100) == 100)
    }
}

// _compiler1653.swg
namespace compiler1653
{
    //
    func toto(x: ...)->u64 { return x.count }

    func toto1(x: u32...)->u64 { return x.count }

    #test
    {
        Swag.require(toto() == 0)
        Swag.require(toto1() == 0)
    }
}

// _compiler1659.swg
namespace compiler1659
{
    //
    #test
    {
        let precision: u32 = 5
        let roundValue     = 0.5 / (10 * precision)
        Swag.require(roundValue == 0.01)
    }
}

// _compiler1661.swg
namespace compiler1661
{
    //
    struct TT
    {
        value: s64 = 456
    }

    #test
    {
        var addr1: maybe *TT      = null
        var addr:  [1] *maybe *TT = [ref addr1]
        var value: TT
        discard value

        // addr1[0] = &value

        // Swag.print(addr[0].value)
        Swag.require(addr[0] == ref addr1)
    }
}

// _compiler1662.swg
namespace compiler1662
{
    //
    struct TT
    {
        value: s64 = 456
    }

    #test
    {
        var value: s64             = 666
        var addr1: [*] s64         = cast([*] s64, ref value)
        var addr:  [1] [*] [*] s64 = [cast([*] [*] s64, ref addr1)]

        Swag.require(addr[0][0][0] == 666)
    }
}

// _compiler1663.swg
namespace compiler1663
{
    //
    struct TT
    {
        value: s64 = 456
    }

    #test
    {
        var value: TT
        var addr1: [*] TT         = cast([*] TT, ref value)
        var addr:  [1] [*] [*] TT = [cast([*] [*] TT, ref addr1)]

        // Swag.print(addr1.value)
        Swag.require(addr[0][0].value == 456)
    }
}

// _compiler1664.swg
namespace compiler1664
{
    //
    struct TT
    {
        value: s64 = 456
    }

    #test
    {
        var value: TT
        var addr:  [2, 2] maybe *TT = cast(maybe *TT, null)

        addr[0, 0] = ref value

        // Swag.print(addr[0,0].value)
        Swag.require(addr[0, 0]!.value == 456)
    }
}

// _compiler1666.swg
namespace compiler1666
{
    //
    struct TT
    {
        value:  s64 = 456
        value1: s64 = 456
        value2: s64 = 456
    }

    func C(x: ...)
    {
        let ptr1 = assume cast(TT, x[0])
        // Swag.print(cast(s64, ptr1.value))
        Swag.assert(ptr1.value == 456)
    }

    #test
    {
        var x: TT
        C(x)
        Swag.require(x.value == 456)
    }
}

// _compiler1668.swg
namespace compiler1668
{
    //
    func function(x: s32, y: s32 = 100)->s32
    {
        Swag.assert(x == 50)
        Swag.assert(y == 100)
        return y
    }

    #test
    {
        let ptr = ref function
        Swag.require(ptr(50) == 100)
    }
}

// _compiler1669.swg
namespace compiler1669
{
    //
    func function(x: s32, y: ...)->u64
    {
        Swag.assert(x == 50)
        return y.count
    }

    #test
    {
        let ptr = ref function
        Swag.require(ptr(50) == 0)
    }
}

// _compiler167.swg
namespace compiler167
{
    //
    #test
    {
        Swag.require(1 == 1)
    }

    #test
    {
        Swag.require(2 > 1)
    }

    #test
    {
        Swag.require(not false)
    }
}

// _compiler1671.swg
namespace compiler1671
{
    //
    //

    func toto(x: ...)->typeinfo
    {
        Swag.assert(Swag.kindOf(x[0]) == s32)
        return Swag.kindOf(x[0])
    }

    #test
    {
        Swag.require(toto(5) == s32)
    }
}

// _compiler1677.swg
namespace compiler1677
{
    //
    struct TT
    {
        value:  s64 = 456
        value1: s64 = 456
        value2: s64 = 456
    }

    func C(x: TT)->s64
    {
        Swag.assert(x.value == 456)
        return x.value
    }

    #test
    {
        var x: TT
        Swag.require(C(x) == 456)
    }
}

// _compiler1678.swg
namespace compiler1678
{
    //
    struct TT
    {
        value:  s64 = 456
        value1: s64 = 456
        value2: s64 = 456
    }

    func D(x: TT)->s64
    {
        // Swag.print(cast(s64, x.value))
        Swag.assert(x.value == 456)
        return x.value
    }

    func C(x: any)->s64
    {
        return D(assume cast(TT, x))
    }

    #test
    {
        var x: TT
        Swag.require(C(x) == 456)
    }
}

// _compiler1679.swg
namespace compiler1679
{
    //
    struct TT
    {
        value:  s64 = 456
        value1: s64 = 456
        value2: s64 = 456
        value3: s64 = 456
        value4: s64 = 456
    }

    func D(x: ...)->s64
    {
        return E(x[0])
    }

    func E(x: any)->s64
    {
        let ptr = assume cast(TT, x)
        // C(cast(TT, x))
        return C(ptr)
    }

    func C(x: TT)->s64
    {
        // Swag.print(cast(s64, x.value))
        Swag.assert(x.value == 456)
        return x.value
    }

    #test
    {
        var x: TT
        Swag.require(D(x) == 456)
    }
}

// _compiler1680.swg
namespace compiler1680
{
    //
    struct TT
    {
        value:  s64 = 456
        value1: s64 = 456
        value2: s64 = 456
        value3: s64 = 456
        value4: s64 = 456
    }

    func D(x: ...)->s64
    {
        return E(x[0])
    }

    func E(x: any)->s64
    {
        return C(assume cast(TT, x))
    }

    func C(x: TT)->s64
    {
        // Swag.print(cast(s64, x.value))
        Swag.assert(x.value == 456)
        return x.value
    }

    #test
    {
        var x: TT
        Swag.require(D(x) == 456)
    }
}

// _compiler1681.swg
namespace compiler1681
{
    //
    struct TT
    {
        value:  s64 = 456
        value1: s64 = 456
        value2: s64 = 456
        value3: s64 = 456
        value4: s64 = 456
    }

    alias myStruct = TT

    func C(x: myStruct)->s64
    {
        // Swag.print(cast(s64, x.value))
        Swag.assert(x.value == 456)
        return x.value
    }

    #test
    {
        var x: myStruct
        Swag.require(C(x) == 456)
    }
}

// _compiler1682.swg
namespace compiler1682
{
    //
    struct TT
    {
        value:  s64 = 456
        value1: s64 = 456
        value2: s64 = 456
        value3: s64 = 456
        value4: s64 = 456
    }

    alias myStruct = TT

    func C(x: any)->s64
    {
        // Swag.print(cast(s64, x.value))
        let val = assume cast(myStruct, x)
        Swag.assert(val.value == 456)
        return val.value
    }

    #test
    {
        var x: myStruct
        Swag.require(C(x) == 456)
    }
}

// _compiler1788.swg
namespace compiler1788
{
    //
    #test
    {
        G += 1
        Swag.require(G == 1)
    }

    #init
    {}

    var G: s64
}

// _compiler206.swg
namespace compiler206
{
    //
    #test
    {
        Swag.require(1 == 1)
        Swag.require(2 == 2)
    }
}

// _compiler208.swg
namespace compiler208
{
    //
    func main(a: s64)->s64
    {
        Swag.assert(a == 666)
        return a
    }

    #test
    {
        Swag.require(main(666_s64) == 666)
    }
}

// _compiler209.swg
namespace compiler209
{
    //
    func main(a: f64, b: f64)->f64
    {
        Swag.assert(a == 666)
        Swag.assert(b == 555)
        return a + b
    }

    #test
    {
        Swag.require(main(666_f64, 555_f64) == 1221.0)
    }
}

// _compiler218.swg
namespace compiler218
{
    //
    const g: s64 = 5
    const h      = 5555
    const i      = 1.5

    #test
    {
        Swag.require(g == 5)
        Swag.require(h == 5555)
        Swag.require(i == 1.5)
    }
}

// _compiler219.swg
namespace compiler219
{
    //
    #[ConstExpr]
    func main()->s32 { return 555 }

    const v = main()

    #test
    {
        Swag.require(v == 555)
    }
}

// _compiler221.swg
namespace compiler221
{
    //
    var v = 50

    #test
    {
        v = 6
        v = (5 * 3) + 11
        Swag.require(v == 26)
    }
}

// _compiler223.swg
namespace compiler223
{
    //
    var v = 50

    func main()
    {
        Swag.assert(v == 50)
        v = 666
        Swag.assert(v == 666)
    }

    #test
    {
        main()
        Swag.require(v == 666)
    }
}

// _compiler224.swg
namespace compiler224
{
    //
    var b0: bool = true
    var b1: u8   = 1
    var b2: u16  = 2
    var b3: u32  = 3
    var b4: u64  = 4

    func main()
    {
        Swag.assert(b0 == true)
        Swag.assert(b1 == 1)
        Swag.assert(b2 == 2)
        Swag.assert(b3 == 3)
        Swag.assert(b4 == 4)
    }

    #test
    {
        main()
        Swag.require(b0 == true)
        Swag.require(b4 == 4)
    }
}

// _compiler225.swg
namespace compiler225
{
    //
    var b0: bool = true
    var b1: u64  = 666
    var b2: f32  = 1.5

    func main()
    {
        Swag.assert(b0 == true)
        b0 = false
        Swag.assert(b0 == false)

        Swag.assert(b1 == 666)
        b1 = 50
        Swag.assert(b1 == 50)

        Swag.assert(b2 == 1.5)
        b2 = 1 + 3
        Swag.assert(b2 == 4.0)
    }

    #test
    {
        main()
        Swag.require(b0 == false)
        Swag.require(b1 == 50)
        Swag.require(b2 == 4.0)
    }
}

// _compiler227.swg
namespace compiler227
{
    //
    func main()->s32
    {
        var a: s32
        var b: s32
        a = 666
        b = 100
        Swag.assert(a == 666)
        Swag.assert(b == 100)
        a = 500
        Swag.assert(a == 500)
        Swag.assert(b == 100)
        return a + b
    }

    func main1()->s32
    {
        return main()
    }

    #test
    {
        Swag.require(main1() == 600)
    }
}

// _compiler228.swg
namespace compiler228
{
    //
    func main()->s32
    {
        var a: s32
        scope
        {
            var b: s32
            a = 666
            b = 100
        }
        Swag.assert(a == 666)
        return a
    }

    #test
    {
        Swag.require(main() == 666)
    }
}

// _compiler229.swg
namespace compiler229
{
    //
    func main()->s64
    {
        let a: s32 = 666
        Swag.assert(a == 666)
        let b: s64 = 555
        Swag.assert(b == 555)
        return a + b
    }

    #test
    {
        Swag.require(main() == 1221)
    }
}

// _compiler231.swg
namespace compiler231
{
    //
    func main()->f64
    {
        var a = 10
        a += 1
        Swag.assert(a == 11)

        var b = 1.0_f64
        b += 1.5_f64
        Swag.assert(b == 2.5)
        return cast(f64, a) + b
    }

    #test
    {
        Swag.require(main() == 13.5)
    }
}

// _compiler234.swg
namespace compiler234
{
    //
    #test
    {
        var a = 1
        a *= 2
        Swag.require(a == 2)
        a *= 2
        Swag.require(a == 4)

        var b = 1.0_f32
        b /= 2
        Swag.require(b == 0.5)
    }
}

// _compiler235.swg
namespace compiler235
{
    //
    func main()->s32
    {
        var a = 0xFFFFFF45_u32
        a &= 0xFF
        Swag.assert(a == 0x45)
        a |= 0x100
        Swag.assert(a == 0x145)

        var b = 0b1001_u32
        b ^= 0b1111
        Swag.assert(b == 0b0110)
        return cast(s32, a + b)
    }

    #test
    {
        Swag.require(main() == 331)
    }
}

// _compiler236.swg
namespace compiler236
{
    //
    func main()->s32
    {
        var a = 0b10101010
        a >>= 1
        Swag.assert(a == 0b1010101)
        a <<= 2
        Swag.assert(a == 0b101010100)
        return a
    }

    #test
    {
        Swag.require(main() == 0b101010100)
    }
}

// _compiler238.swg
namespace compiler238
{
    //
    func main()->s32
    {
        var a = 1
        var b = 666
        a = b
        Swag.assert(a == 666)
        b = 10
        a += b
        Swag.assert(a == 676)
        return a
    }

    #test
    {
        Swag.require(main() == 676)
    }
}

// _compiler246.swg
namespace compiler246
{
    //
    func main(a: s32 = 6)->s32
    {
        Swag.assert(a == 6)
        return a
    }

    func main1()->s32
    {
        return main()
    }

    #test
    {
        Swag.require(main1() == 6)
    }
}

// _compiler249.swg
namespace compiler249
{
    //
    #[ConstExpr]
    func value()->s32 { return 55 }

    func main(a: s32 = value())->s32
    {
        return a
    }

    func main1()
    {
        Swag.assert(main() == 55)
    }

    #test
    {
        main1()
        Swag.require(main() == 55)
    }
}

// _compiler287.swg
namespace compiler287
{
    //
    #test
    {
        var a: bool = true
        let b       = ref a
        let c       = deref b
        Swag.require(c == true)
    }

    #test
    {
        var a: s32 = 666
        let b      = ref a
        let c      = deref b
        Swag.require(c == 666)
    }
}

// _compiler310.swg
namespace compiler310
{
    //
    var g = false

    #test
    {
        g = false
        Swag.require(g == false)
        g = true
        Swag.require(g == true)
        // Swag.print(g);
    }
}

// _compiler322.swg
namespace compiler322
{
    //
    #test
    {
        var a: s32  = 666
        let b       = ref a
        var c: *s32 = b
        c = b
        Swag.require(deref b == 666)
        Swag.require(deref c == 666)
        /*Swag.assert(a == 1);
    	b[0] = 666;
	Swag.assert(a == 666);*/
    }
}

// _compiler323.swg
namespace compiler323
{
    //
    #test
    {
        var a: s32 = 1
        var b      = ref a
        deref b = 666
        Swag.require(a == 666)
        Swag.require(deref b == a)
    }
}

// _compiler324.swg
namespace compiler324
{
    //
    //#[Swag.PrintMicro]
    #test
    {
        var a: [4] s32
        a[0] = 1
        a[1] = 2
        a[2] = 20
        a[3] = 30
        Swag.require(a[0] == 1)
        Swag.require(a[1] == 2)
        Swag.require(a[2] == 20)
        Swag.require(a[3] == 30)
    }
}

// _compiler332.swg
namespace compiler332
{
    //
    #test
    {
        var a: [2] s32 = [50, 60]
        let b = 666
        Swag.require(a[0] == 50)
        Swag.require(a[1] == 60)
        Swag.require(b == 666)
    }
}

// _compiler333.swg
namespace compiler333
{
    //
    var a: [2] s32 = [50, 60]

    #test
    {
        Swag.require(a[0] == 50)
        Swag.require(a[1] == 60)
    }
}

// _compiler335.swg
namespace compiler335
{
    //
    #test
    {
        Swag.require(16 == 4 * 2 * 2)
        Swag.require(16 == 16)
    }
}

// _compiler339.swg
namespace compiler339
{
    //
    #test
    {
        var a: [2, 2] s32
        a[0, 0] = 1
        a[0, 1] = 2
        a[1, 0] = 3
        a[1, 1] = 4
        Swag.require(a[0, 0] + a[0, 1] + a[1, 0] + a[1, 1] == 10)
    }
}

// _compiler340.swg
namespace compiler340
{
    //
    #test
    {
        var a: [2, 2] s32 = [[1, 2], [3, 4]]
        Swag.require(a[0, 0] == 1)
        Swag.require(a[0, 1] == 2)
        Swag.require(a[1, 0] == 3)
        Swag.require(a[1, 1] == 4)
        Swag.require(a[0, 0] + a[0, 1] + a[1, 0] + a[1, 1] == 10)
    }
}

// _compiler342.swg
namespace compiler342
{
    //
    #test
    {
        var a   = 0
        var b   = 0
        let pa1 = ref a
        let pa2 = ref a
        let pb  = ref b
        Swag.require(pa1 == pa2)
        Swag.require(pb > pa1)
        Swag.require(pa1 < pb)
        Swag.require(pb >= pa1)
        Swag.require(pa1 <= pb)
        Swag.require(pa1 != pb)
    }
}

// _compiler343.swg
namespace compiler343
{
    //
    #test
    {
        let a: maybe *s32 = null
        Swag.require(a == null)
    }
}

// _compiler344.swg
namespace compiler344
{
    //
    #test
    {
        var a: s32
        Swag.require(a == 0)
        var b: maybe *s32 = null
        Swag.require(b == null)
    }
}
