// Migrated from the former native/legit suite.
#global private
using Swag

// _compiler1382.swg
namespace compiler1382
{
    //
    func toto()->bool { return true }

    #test
    {
        Swag.require(toto())
    }
}

// _compiler150.swg
namespace compiler150
{
    //
    #test
    {
        Swag.require(main())
    }

    func main()->bool
    {
        return true
    }
}

// _compiler1647.swg
namespace compiler1647
{
    //
    #test
    {
        var arr: [12] u8
        let cpt   = 3_u32
        let slice = cast([..] u8, Swag.makeSlice(ref arr[0], cast(u64, cpt)))
        Swag.require(slice.count == 3)
    }
}

// _compiler165.swg
namespace compiler165
{
    //
    func main()->bool
    {
        Swag.assert(true)
        return true
    }

    #test
    {
        Swag.require(main())
    }
}

// _compiler1675.swg
namespace compiler1675
{
    //
    #test
    {
        let s   = 1
        var res = false
        switch s
        {
        case 1:
            fallthrough
        case 2:
            res = true
        }
        Swag.require(res)
    }
}

// _compiler1676.swg
namespace compiler1676
{
    //
    #test
    {
        let s   = 1
        var res = false
        switch s
        {
        case 1:
            fallthrough
        case 2:
            fallthrough
        case 3:
            res = true
        }
        Swag.require(res)
    }
}

// _compiler168.swg
namespace compiler168
{
    //
    #test
    {
        Swag.require(((2_s64 + 4) * 2) == 12)
    }
}

// _compiler210.swg
namespace compiler210
{
    //
    func main(a: s32)->s32
    {
        return a + 1
    }

    #test
    {
        Swag.require(main(6) == 7)
        Swag.require(main(4 + 6) == 11)
    }
}

// _compiler211.swg
namespace compiler211
{
    //
    func main(a: s32)->s32
    {
        return a + 1
    }

    #test
    {
        Swag.require(main(main(6)) == 8)
        Swag.require(main(main(main(6))) == 9)
    }
}

// _compiler217.swg
namespace compiler217
{
    //
    func main(a: s32)->s32
    {
        return a + 1
    }

    func main1()
    {
        Swag.assert(main(6) == 7)
        Swag.assert(main(4 + 6) == 11)
    }

    #test
    {
        main1()
        Swag.require(main(6) == 7)
    }
}

// _compiler226.swg
namespace compiler226
{
    //
    func main()->bool
    {
        var a: s32
        discard a
        scope
        {
            var b: s64
            discard b
            var c: s64
            discard c
        }
        scope
        {
            var b: s64
            discard b
        }
        return true
    }

    func main1()->bool
    {
        return main()
    }

    #test
    {
        Swag.require(main1())
    }
}

// _compiler257.swg
namespace compiler257
{
    //
    func test1()->s32 { return 666; }

    #test
    {
        Swag.require(test1() == 666)
    }
}

// _compiler258.swg
namespace compiler258
{
    //
    func test1(a: s32, b: s32)->s32
    {
        return a - b
    }

    #test
    {
        Swag.require(test1(60, 40) == 20)
        Swag.require(test1(50, 50) == 0)
        Swag.require(test1(50, 60) == -10)
    }
}

// _compiler259.swg
namespace compiler259
{
    //
    func test1(a: f32, b: f32)->f32
    {
        return a - b
    }

    #test
    {
        Swag.require(test1(60.0, 40.0) == 20)
        Swag.require(test1(50.0, 50.0) == 0)
        Swag.require(test1(50.0, 60.0) == -10)
    }
}

// _compiler284.swg
namespace compiler284
{
    //
    func main()->bool
    {
        var v:  bool = false
        var p1: *s32 = cast(*s32, ref v)
        return p1 == cast(*s32, ref v)
    }

    #test
    {
        Swag.require(main())
    }
}

// _compiler307.swg
namespace compiler307
{
    //
    func toto()->bool { return true; }
    func toto1()->bool { return true; }

    #test
    {
        Swag.require(toto() == toto1())
    }
}
