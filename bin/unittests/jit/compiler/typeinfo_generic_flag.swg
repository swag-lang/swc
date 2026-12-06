#global private
using Swag

struct GenericFlagPlain
{
    value: s32
}

struct GenericFlagBox!{T, N: s32}
{
    values: [N] T
}

func genericFlagRepeat!{T, N: s32}(value: T)->[N] T
{
    var result: [N] T
    for i in N
    {
        result[i] = value
    }
    return result
}

const PLAIN_TYPE  = #typeof(GenericFlagPlain)
const STRUCT_TYPE = #typeof(GenericFlagBox!{u16, 3})
const FUNC_TYPE   = #typeof(genericFlagRepeat!{u16, 3})

#assert(not (PLAIN_TYPE.flags & TypeInfoFlags.Generic))
#assert(STRUCT_TYPE.flags & TypeInfoFlags.Generic)
#assert(FUNC_TYPE.flags & TypeInfoFlags.Generic)

#test
{
    Swag.require(not (PLAIN_TYPE.flags & TypeInfoFlags.Generic))
    Swag.require(STRUCT_TYPE.flags & TypeInfoFlags.Generic)
    Swag.require(FUNC_TYPE.flags & TypeInfoFlags.Generic)
}
