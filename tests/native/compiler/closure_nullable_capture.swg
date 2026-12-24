#global private

func readNullableCapture(value: maybe *s32)->s32
{
    let read = func|value|()->s32
    {
        if value != null
        {
            return deref value
        }
        return -1
    }
    return read()
}

func readNullableAliasCapture(value: maybe *s32)->s32
{
    let read = func|pointer = value|()->s32
    {
        if pointer == null
        {
            return -1
        }
        return deref pointer
    }
    return read()
}

#test
{
    var value: s32 = 42
    Swag.require(readNullableCapture(ref value) == 42)
    Swag.require(readNullableCapture(null) == -1)
    Swag.require(readNullableAliasCapture(ref value) == 42)
    Swag.require(readNullableAliasCapture(null) == -1)
}
