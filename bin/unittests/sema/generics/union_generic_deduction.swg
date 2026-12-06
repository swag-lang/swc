#global private

union ValueOrPtr!{T}
{
    value: T
    ptr:   *T
}

func takeValue!{T}(boxed: ValueOrPtr!{T})->T
{
    return boxed.value
}

func semaTest001()
{
    let value = takeValue({value: 10_s32})
    #assert(#typeof(value) == s32)
    Swag.assert(value == 10)
}
