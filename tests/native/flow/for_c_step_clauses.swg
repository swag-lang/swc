// 

#global private

#test
{
    var acc: s32 = 0
    for var i = 0; i < 6; if i == 1
    {
        i += 2
    }
    else
    {
        i += 1
    }
    {
        if i == 0
        {
            continue
        }
        acc = acc * 10 + i
    }

    Swag.require(acc == 1345)
}

#test
{
    var acc: s32 = 0
    for var i = 0; i < 10; {
        i += 1
        if i == 4
        {
            break
        }
    }
    {
        acc += i
    }

    Swag.require(acc == 6)
}
