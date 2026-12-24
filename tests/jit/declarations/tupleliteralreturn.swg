#global private

#[Swag.NoInline]
func returnConstantFirst(value: u32)->(u32, u32) => (1, value)

#[Swag.NoInline]
func returnConstantLast(value: u32)->(u32, u32)
{
    return ((value + 1, 2))
}

#[Swag.NoInline]
func returnPaddedTuple(value: u64)->(u8, u64, u64) => (3, value, 5)

#test
{
    let (constant, value) = returnConstantFirst(7)
    Swag.require(constant == 1 and value == 7)
}

#test
{
    let (value, constant) = returnConstantLast(7)
    Swag.require(value == 8 and constant == 2)
}

#test
{
    let (first, value, last) = returnPaddedTuple(7)
    Swag.require(first == 3 and value == 7 and last == 5)
}

#test
{
    let (_, value) = returnConstantFirst(7)
    let (constant, widened) = cast((u8, u64), (3, value))
    Swag.require(constant == 3 and widened == 7)
}
