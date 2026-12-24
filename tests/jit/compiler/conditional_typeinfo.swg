#global private
using Swag

func selectArrayInfo(flag: bool)->*const TypeInfoArray
{
    let info = flag ? #type [2] const f32 : #type [2] const s32
    #assert(#typeof(info) == *const TypeInfoArray)
    return cast(*const TypeInfoArray, info)
}

#test
{
    let trueInfo  = selectArrayInfo(true)
    let falseInfo = selectArrayInfo(false)
    Swag.require(trueInfo.count == 2)
    Swag.require(trueInfo.finalType == f32)
    Swag.require(falseInfo.count == 2)
    Swag.require(falseInfo.finalType == s32)
}
