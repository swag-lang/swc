#global private
using Swag

func selectTypeInfo(flag: bool)->typeinfo
{
    return flag ? #type [2] const f32 : #type func()->s32
}

#test
{
    let arrayInfo = selectTypeInfo(true)
    let funcInfo  = selectTypeInfo(false)
    #assert(#typeof(arrayInfo) == typeinfo)
    #assert(#typeof(funcInfo) == typeinfo)
    Swag.require(arrayInfo == #type [2] const f32)
    Swag.require(funcInfo == #type func()->s32)
    Swag.require(assume cast(*const TypeInfoFunc, funcInfo).returnType == s32)
}
