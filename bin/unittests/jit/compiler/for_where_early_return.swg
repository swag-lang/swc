#global private
using Swag

func slicesEqual(lhs, rhs: maybe [..] const s32)->bool
{
    if lhs.count != rhs.count
    {
        return false
    }
    if not lhs.count or not rhs.count
    {
        return true
    }

    // A null slice has a zero count, so both slices are non-null past this point.
    if lhs == null or rhs == null
    {
        return true
    }

    for i in lhs.count where lhs[i] != rhs[i]
    {
        return false
    }
    return true
}

func matchesLoop()->bool
{
    let lhs: [3] s32 = [1, 2, 3]
    let rhs: [3] s32 = [1, 2, 3]
    return slicesEqual(lhs, rhs)
}

func differsLoop()->bool
{
    let lhs: [3] s32 = [1, 2, 3]
    let rhs: [3] s32 = [1, 9, 3]
    return not slicesEqual(lhs, rhs)
}

#test
{
    Swag.require(matchesLoop())
    Swag.require(differsLoop())
}
