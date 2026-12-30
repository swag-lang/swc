#global #[Swag.StrictSafety]
#global private

struct OtherArray!{T}
{
    values: [..] T
}

// Array metadata identifies the generic declaration and gives the immediate element type.
#test
{
    let nested = #typeof(Array!{Array!{String}})
    Swag.require(Reflection.isDynamicArray(nested))
    Swag.require(Reflection.dynamicArrayElementType(nested) == #typeof(Array!{String}))
    Swag.require(Reflection.dynamicArrayElementType(#typeof(Array!{u32})) == #typeof(u32))
}

// A null descriptor, a fixed array, and another generic struct are not dynamic arrays.
#test
{
    let fixed = [0_u32, 0]
    let types: [3] maybe typeinfo = [null, #typeof(fixed), #typeof(OtherArray!{u32})]
    for type in types
    {
        Swag.require(not Reflection.isDynamicArray(type))
        Swag.require(Reflection.dynamicArrayElementType(type) == null)
    }
}
