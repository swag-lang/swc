#global private

func semaTest001()
{
    if var x: s32 = 1 where x
    {
        var y = x
        discard y
    }
}

func semaTest002()
{
    if var x = 0 where x != 0 {}
    else
    {
        var y = x
        discard y
    }
}

func semaTest003()
{
    if var x = 1 where false {}
    else
    {
        var y = x
        discard y
    }
}

func semaTest004()
{
    if var x = 0 where x == 0
    {
        var y = x
        discard y
    }
}

func semaMaybePtr(p: *s32)->maybe *s32 => p

func semaTest005()
{
    var result = 0
    var base   = 42
    if var x: maybe *s32 = semaMaybePtr(ref base) where x != null
    {
        result = 1
    }
    else
    {
        result = -1
    }
    Swag.assert(result == 1)
}

func semaTest006()
{
    var result     = 0
    var x: maybe string = null
    if x == null
    {
        result = 1
    }
    else
    {
        result = -1
    }
    Swag.assert(result == 1)
}

func semaTest007()
{
    var result       = 0
    var x: maybe [..] s32 = null
    if x == null
    {
        result = 1
    }
    else
    {
        result = -1
    }
    Swag.assert(result == 1)
}
