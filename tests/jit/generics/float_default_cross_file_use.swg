#global namespace FloatDefaultCrossFile

// The generics live in 'float_default_cross_file_decl.swg'.

#test
{
    let fromDefault = half()
    #assert(#typeof(fromDefault) == f32)
    Swag.require(fromDefault == 1.5)

    let fromArgument = half(2.5)
    #assert(#typeof(fromArgument) == f32)
    Swag.require(fromArgument == 2.5)

    let fromBoth = scaled(3.0)
    #assert(#typeof(fromBoth) == f32)
    Swag.require(fromBoth == 1.5)
}
