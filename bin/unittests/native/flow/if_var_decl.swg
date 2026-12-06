#global private

#test
{
    var result = 0
    if var x = 1 where x != 0
    {
        var y = x
        result = y
    }
    else
    {
        var z = x
        result = z
    }
    Swag.require(result == 1)
}

#test
{
    var result = 0
    if var x: s32 = 1 where x
    {
        var y = x
        result = y
    }
    Swag.require(result == 1)
}

#test
{
    var result = 0
    if var x = 0 where x != 0
    {
        result = -1
    }
    else
    {
        result = x + 2
    }
    Swag.require(result == 2)
}

#test
{
    var result = 0
    if var x = 0 where x == 0
    {
        result = x + 3
    }
    else
    {
        result = -1
    }
    Swag.require(result == 3)
}

#test
{
    var result = 0
    if var x = 1 where false
    {
        result = -1
    }
    else
    {
        result = x + 1
    }
    Swag.require(result == 2)
}

func ifDeclMaybePtr(p: *s32)->maybe *s32 => p

#test
{
    var result = 0
    var base   = 42
    if var x: maybe *s32 = ifDeclMaybePtr(ref base) where x != null
    {
        result = 1
    }
    else
    {
        result = -1
    }
    Swag.require(result == 1)
}

#test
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
    Swag.require(result == 1)
}

#test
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
    Swag.require(result == 1)
}
