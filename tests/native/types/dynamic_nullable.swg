#global private

// The box itself can be present while its stored pointer is null.
func unboxPresentPointer(value: any)->maybe *s32
{
    return assume cast (maybe *s32, value)
}

#[Swag.Safety(.Assume, true)]
func unboxNullablePointer(value: maybe any)->maybe *s32
{
    return assume cast (maybe *s32, value)
}

#test
{
    let absent: maybe *s32 = null
    Swag.require(unboxNullablePointer(absent) == null)
    Swag.require(unboxNullablePointer(null) == null)
    var value: s32 = 42
    Swag.require(unboxNullablePointer(ref value) == ref value)
    Swag.require(unboxPresentPointer(ref value) == ref value)
}
