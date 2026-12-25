#global private

using Swag

#test
{
    let cb = func(info = #typeof([1, 2.5]))->u64
    {
        #assert(#typeof(info) == *const TypeInfoArray)
        return cast(u64, info.totalCount)
    }

    Swag.require(cb() == 2)
    Swag.require(cb(#typeof([1, 2, 3])) == 3)
}
