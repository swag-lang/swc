using Swag

#test
{
    let items = [#typeof([1, 2.5]), #typeof([4, 5])]

    #assert(#typeof(items) == #type [2] *const TypeInfoArray)
    Swag.require(items[0] == #type [2] const f32)
    Swag.require(items[1] == #type [2] const s32)
    Swag.require(items[0].totalCount == 2)
    Swag.require(items[1].finalType == s32)
}
