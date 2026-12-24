#global private

union ValueOrPtr!{T}
{
    value: T
    ptr:   *T
}

impl ValueOrPtr
{
    mtd sameType(other: T)->bool
    {
        return #typeof(other) == T
    }

    mtd pair!{U}(other: U)->bool
    {
        return #typeof(.value) == T and #typeof(other) == U
    }
}

func semaTest001()
{
    var boxed = ValueOrPtr!{s32}{value: 10}
    Swag.assert(boxed.sameType(12))
    Swag.assert(boxed.pair!{bool}(true))
}
