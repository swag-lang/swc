#global private

using Swag

const ForRangeUpperBound = 5

func semaTest001()
{
    for _ in 3
    {
        var x = 0
        discard x
    }
}

func semaTest002()
{
    for i in 3
    {
        var x = i
        discard x
    }
}

func semaTest003()
{
    for _ in (5).reversed()
    {
        var x = 0
        discard x
    }
}

func semaTest004()
{
    for i in (5).reversed()
    {
        var x = i
        discard x
    }
}

func semaTest005()
{
    for
    {
        break
    }
}

func semaTest006()
{
    for
    {
        break
    }
}

func semaTest007()
{
    for i in 1 to 5
    {
        var x = i
        discard x
    }
}

func semaTest008()
{
    for i in 1 until 5
    {
        var x = i
        discard x
    }
}

func semaTest009()
{
    for i in rangeTo(1, 5).reversed()
    {
        var x = i
        discard x
    }
}

func semaTest010()
{
    for i in range(1, 5).reversed()
    {
        var x = i
        discard x
    }
}

func semaTest011()
{
    for i in 10 where i > 3
    {
        var x = i
        discard x
    }
}

func semaTest012()
{
    for i in 0 to 10 where i % 2 == 0
    {
        var x = i
        discard x
    }
}

func semaTest013()
{
    for i in 0 until 10 where i > 5
    {
        var x = i
        discard x
    }
}

func semaTest014()
{
    for i in (10).reversed() where i < 5
    {
        var x = i
        discard x
    }
}

func semaTest015()
{
    for i in 3
    {
        for j in 3
        {
            var x = i
            discard x
            var y = j
            discard y
        }
    }
}

func semaTest016()
{
    for _ in 10
    {
        var x = 0
        discard x
        break
    }
}

#[Swag.Warning("sema_warn_unreachable_code", .Disable)]
func semaTest017()
{
    for i in 10
    {
        var x = i
        discard x
        continue
        var y = 0     // Unreachable code is allowed
        discard y
    }
}

func semaTest018()
{
    for _ in 2
    {
        for _ in 2
        {
            break
        }
        var x = 0
        discard x
    }
}

func semaTest019()
{
    var arr: [5]s32 = [1, 2, 3, 4, 5]
    for _ in arr
    {
        var x = 0
        discard x
    }
}

func semaTest020()
{
    var arr: [3]s32 = [1, 2, 3]
    for i in arr.count
    {
        var x = i
        discard x
    }
}

func semaTest021()
{
    for _ in 3 {}
}

func semaTest022()
{
    for i in 0 to 3 { discard i }
}

func semaTest023()
{
    for _ in 3
    {
        var x = 0
        discard x
    }
}

func semaTest024()
{
    for i in 3
    {
        var x = i
        discard x
    }
}

func semaTest025()
{
    for i in 1 { discard i }

    for i in 1 { discard i }
}

func semaTest026()
{
    var i = 5
    discard i
    for i in 3
    {
        var x = i     // shadows outer i
        discard x
    }
}

func semaTest027()
{
    for i in 5 where i > 0
    {
        var x = i
        discard x
    }
}

func semaTest028()
{
    var str: maybe string
    for it in str.count { discard it }
    var v: u32
    for it in v { discard it }
    var v1: s32 = 4
    for it in v1
    {
        #assert(#typeof(it) == s32)
    }
}

func semaTest029()
{
    #[Swag.EnumFlags]
    enum Bits: u32 { A, B, C }

    for idx in Bits.count
    {
        #assert(#typeof(idx) == s32)
        var x = idx
        discard x
    }
}

func semaTest030()
{
    switch
    {
    case true:
        for x in 1
        {
            var y = x
            discard y
        }

    case false:
        let x = 0
        var y = x
        discard y
    }
}

func semaTest031()
{
    for i in 1 to ForRangeUpperBound
    {
        var x = i
        discard x
    }

    const LocalUpperBound = 7
    for i in 2 until LocalUpperBound
    {
        var x = i
        discard x
    }
}
