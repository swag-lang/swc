#global private

using Swag

#[Swag.Strict]
alias ForStrictS32 = s32

#[Swag.Strict]
alias ForStrictU8  = u8

struct CountedLoop
{
    count: u64
}

struct FixedCountedLoop {}

struct StringRefIndexBox
{
    rows: [2] string
}

impl CountedLoop
{
    mtd opCount() => me.count
}

impl FixedCountedLoop
{
    mtd opCount() => 4_u64
}

impl StringRefIndexBox
{
    mtd opIndexPtr(index: s32)->*string
    {
        return ref .rows[index]
    }

    mtd const opIndexPtr(index: s32)->*const string
    {
        return ref .rows[index]
    }
}

func forStrictU8RefValue(value: ForStrictU8)->ForStrictU8
{
    return value
}

#test
{
    var count = 0
    for _ in 3
    {
        var x = 0
        discard x
        count += 1
    }
    Swag.require(count == 3)
}

#test
{
    var sum = 0
    for i in 3
    {
        var x = i
        discard x
        sum += cast(s32, i)
    }
    Swag.require(sum == 3)
}

#test
{
    const Count = 3
    var sum: s32
    for index in Count
    {
        #assert(#typeof(index) == s32)
        sum += index
    }
    Swag.require(sum == 3)

    let values = [10, 20, 30]
    const ValueCount = values.count
    var total = 0
    for index in values.count
    {
        #assert(#typeof(index) == s32)
        total += values[index]
    }
    Swag.require(total == 60)

    for index in ValueCount
    {
        #assert(#typeof(index) == s32)
        total -= values[index]
    }
    Swag.require(total == 0)
}

#test
{
    var visits = 0
    for index in 2_147_483_647
    {
        #assert(#typeof(index) == s32)
        Swag.require(index == 0)
        visits += 1
        break
    }

    for index in 2_147_483_648
    {
        #assert(#typeof(index) == s64)
        Swag.require(index == 0)
        visits += 1
        break
    }

    for index in 9_223_372_036_854_775_808
    {
        #assert(#typeof(index) == u64)
        Swag.require(index == 0)
        visits += 1
        break
    }
    Swag.require(visits == 3)
}

#test
{
    var first = -1
    var last  = -1
    var sum   = 0
    for i in (3).reversed()
    {
        var x = i
        discard x
        if first == -1
        {
            first = cast(s32, i)
        }
        last = cast(s32, i)
        sum  += cast(s32, i)
    }
    Swag.require(first == 2)
    Swag.require(last == 0)
    Swag.require(sum == 3)
}

#test
{
    var count = 0
    for _ in (5).reversed()
    {
        var x = 0
        discard x
        count += 1
    }
    Swag.require(count == 5)
}

#test
{
    var sum = 0
    for i in (5).reversed()
    {
        var x = i
        discard x
        sum += cast(s32, i)
    }
    Swag.require(sum == 10)
}

#test
{
    var count = 0
    for
    {
        count += 1
        break
    }
    Swag.require(count == 1)
}

#test
{
    var count = 0
    for
    {
        count += 1
        break
    }
    Swag.require(count == 1)
}

#test
{
    var sum = 0
    for i in 1 to 5
    {
        var x = i
        discard x
        sum += cast(s32, i)
    }
    Swag.require(sum == 15)
}

#test
{
    var sum = 0
    for i in cast(ForStrictS32, 1) to cast(ForStrictS32, 5)
    {
        #assert(#typeof(i) == ForStrictS32)
        sum += cast(s32, i)
    }
    Swag.require(sum == 15)
}

#test
{
    var count = 0
    var sum   = 0
    for i in cast(ForStrictU8, 0) to cast(ForStrictU8, 255)
    {
        #assert(#typeof(i) == ForStrictU8)
        count += 1
        sum   += cast(s32, i)
    }
    Swag.require(count == 256)
    Swag.require(sum == 32640)
}

#test
{
    var count = 0
    var sum   = 0
    for i in cast(ForStrictU8, 0) to cast(ForStrictU8, 255)
    {
        let value = forStrictU8RefValue(i)
        count += 1
        sum   += cast(s32, value)
    }
    Swag.require(count == 256)
    Swag.require(sum == 32640)
}

#test
{
    var count = 0
    var sum   = 0
    for i in rangeTo(cast(ForStrictU8, 0), cast(ForStrictU8, 255)).reversed()
    {
        let value = forStrictU8RefValue(i)
        count += 1
        sum   += cast(s32, value)
    }
    Swag.require(count == 256)
    Swag.require(sum == 32640)
}

#test
{
    var count = 0
    var sum   = 0
    for i in (cast(ForStrictU8, 4)).reversed()
    {
        #assert(#typeof(i) == ForStrictU8)
        count += 1
        sum   += cast(s32, i)
    }
    Swag.require(count == 4)
    Swag.require(sum == 6)
}

#test
{
    var count       = 0
    var first:  u64 = 0
    var second: u64 = 0
    for i in 0xFFFF_FFFF_FFFF_FFFF_u64 to 0xFFFF_FFFF_FFFF_FFFF_u64
    {
        if count == 0
        {
            first = i
        }
        else
        {
            if count == 1
            {
                second = i
            }
        }
        count += 1
        if count > 1
        {
            break
        }
    }

    Swag.require(count == 1)
    Swag.require(first == 0xFFFF_FFFF_FFFF_FFFF_u64)
    Swag.require(second == 0)
}

#test
{
    var count      = 0
    var first: u64 = 42
    for i in 0xFFFF_FFFF_FFFF_FFFF_u64
    {
        first = i
        count += 1
        break
    }

    Swag.require(count == 1)
    Swag.require(first == 0)
}

#test
{
    var sum = 0
    for i in 1 until 5
    {
        var x = i
        discard x
        sum += cast(s32, i)
    }
    Swag.require(sum == 10)
}

#test
{
    var first = -1
    var last  = -1
    var sum   = 0
    for i in rangeTo(1, 5).reversed()
    {
        var x = i
        discard x
        if first == -1
        {
            first = cast(s32, i)
        }
        last = cast(s32, i)
        sum  += cast(s32, i)
    }
    Swag.require(first == 5)
    Swag.require(last == 1)
    Swag.require(sum == 15)
}

#test
{
    var first = -1
    var last  = -1
    var sum   = 0
    for i in range(1, 5).reversed()
    {
        var x = i
        discard x
        if first == -1
        {
            first = cast(s32, i)
        }
        last = cast(s32, i)
        sum  += cast(s32, i)
    }
    Swag.require(first == 4)
    Swag.require(last == 1)
    Swag.require(sum == 10)
}

#test
{
    var count = 0
    var sum   = 0
    for i in 10 where i > 3
    {
        var x = i
        discard x
        count += 1
        sum   += cast(s32, i)
    }
    Swag.require(count == 6)
    Swag.require(sum == 39)
}

#test
{
    let value0 = CountedLoop{count: 4}
    let value1 = CountedLoop{count: 0}
    var count0 = 0
    var count1 = 0

    for _ in value0
    {
        count0 += 1
    }

    for _ in value1
    {
        count1 += 1
    }

    Swag.require(count0 == 4)
    Swag.require(count1 == 0)
}

#test
{
    let value = FixedCountedLoop{}
    var count = 0
    var sum   = 0

    for _ in value
    {
        count += 1
    }

    for i in value.count
    {
        sum += cast(s32, i)
    }

    Swag.require(count == 4)
    Swag.require(sum == 6)
}

#test
{
    var count = 0
    var sum   = 0
    for i in 0 to 10 where i % 2 == 0
    {
        var x = i
        discard x
        count += 1
        sum   += cast(s32, i)
    }
    Swag.require(count == 6)
    Swag.require(sum == 30)
}

#test
{
    var count = 0
    var sum   = 0
    for i in 0 until 10 where i > 5
    {
        var x = i
        discard x
        count += 1
        sum   += cast(s32, i)
    }
    Swag.require(count == 4)
    Swag.require(sum == 30)
}

#test
{
    var first = -1
    var last  = -1
    var count = 0
    for i in (10).reversed() where i < 5
    {
        var x = i
        discard x
        if first == -1
        {
            first = cast(s32, i)
        }
        last  = cast(s32, i)
        count += 1
    }
    Swag.require(first == 4)
    Swag.require(last == 0)
    Swag.require(count == 5)
}

#test
{
    var count = 0
    for i in 3
    {
        for j in 3
        {
            var x = i
            discard x
            var y = j
            discard y
            count += 1
        }
    }
    Swag.require(count == 9)
}

#test
{
    var count = 0
    var last  = -1
    for _ in 1
    {
        for j in 1
        {
            var x = j
            last  = cast(s32, x)
            count += 1
        }
    }
    Swag.require(count == 1)
    Swag.require(last == 0)
}

#test
{
    var count = 0
    for _ in 10
    {
        var x = 0
        discard x
        count += 1
        break
    }
    Swag.require(count == 1)
}

#[Swag.Warning("sema_warn_unreachable_code", .Disable)]
#test
{
    var sum = 0
    for i in 10
    {
        var x = i
        discard x
        sum += cast(s32, i)
        continue
        var y = 0     // Unreachable code is allowed
        discard y
    }
    Swag.require(sum == 45)
}

#test
{
    var outerCount = 0
    var innerCount = 0
    for _ in 2
    {
        for _ in 2
        {
            innerCount += 1
            break
        }
        var x = 0
        discard x
        outerCount += 1
    }
    Swag.require(outerCount == 2)
    Swag.require(innerCount == 2)
}

#test
{
    var arr: [5]s32 = [1, 2, 3, 4, 5]
    var count       = 0
    for _ in arr
    {
        var x = 0
        discard x
        count += 1
    }
    Swag.require(count == 5)
}

#test
{
    var arr: [3]s32 = [1, 2, 3]
    var sum         = 0
    for i in arr.count
    {
        var x = i
        sum += cast(s32, x)
    }
    Swag.require(sum == 3)
}

#test
{
    var count = 0
    for _ in 3
    {
        count += 1
    }
    Swag.require(count == 3)
}

#test
{
    var sum = 0
    for i in 0 to 3
    {
        sum += cast(s32, i)
    }
    Swag.require(sum == 6)
}

#test
{
    var count = 0
    for _ in 3
    {
        count += 1
    }
    Swag.require(count == 3)
}

#test
{
    var sum = 0
    for i in 3
    {
        sum += cast(s32, i)
    }
    Swag.require(sum == 3)
}

#test
{
    var count = 0
    for _ in 1
    {
        count += 1
    }

    for _ in 1
    {
        count += 1
    }
    Swag.require(count == 2)
}

#test
{
    var i     = 5
    var count = 0
    for i in 3
    {
        var x = i     // shadows outer i
        discard x
        count += 1
    }
    Swag.require(i == 5)
    Swag.require(count == 3)
}

#test
{
    var sum = 0
    for i in 5 where i > 0
    {
        var x = i
        discard x
        sum += cast(s32, i)
    }
    Swag.require(sum == 10)
}

#test
{
    var str: maybe string
    var count0 = 0
    for _ in str.count { count0 += 1 }
    var v: u32
    var count1 = 0
    for _ in v { count1 += 1 }
    var v1: s32
    Swag.require(count0 == 0)
    Swag.require(count1 == 0)
    Swag.require(v1 == 0)
}

#test
{
    var sum = 0
    for i in 1 to 3
    {
        switch i
        {
        case 1:
            sum += cast(s32, i)
        default:
            sum += cast(s32, i)
        }
    }

    Swag.require(sum == 6)
}

#test
{
    #[Swag.EnumFlags]
    enum Bits: u32 { A, B, C }

    var count = 0
    var sum   = 0
    for idx in Bits.count
    {
        #assert(#typeof(idx) == s32)
        count += 1
        sum   += idx
    }

    Swag.require(count == 3)
    Swag.require(sum == 3)
}

#test
{
    var box = StringRefIndexBox{rows: ["10110", "00100"]}
    var sum = 0
    for i in box[0].count
    {
        sum += cast(s32, i)
    }

    Swag.require(sum == 10)
}

#test
{
    var total: s32 = 0
    for i in 1 to 5
    {
        switch i
        {
        case 2, 4:
            continue
        }
        total += cast(s32, i)
    }

    Swag.require(total == 9)
}
