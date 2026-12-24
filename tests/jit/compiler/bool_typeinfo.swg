#global private
using Swag

// A type value converts to bool under the logical operators and in a ternary. The values are
// bound as '? typeinfo' variables: a type that can never be null refuses the question,
// because the answer could only be true.

#test
{
    var arrayType:  maybe typeinfo = #type [2] const f32
    var funcType:   maybe typeinfo = #type func()->void
    var scalarType: maybe typeinfo = #type s32

    let both     = arrayType and true
    let either   = false or funcType
    let selected = scalarType ? 10 : 20

    Swag.require(both)
    Swag.require(either)
    Swag.require(selected == 10)

    arrayType = null
    Swag.require(not arrayType)
}
