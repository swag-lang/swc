#global private
#global #[Swag.Safety(.Overflow, true)]

var result: u64

#[Swag.NoInline]
func exact(size, index: u64)
{
    if size - index >= 4
    {
        result = index + 4
    }
}

#[Swag.NoInline]
func wrapping(size, index: u64)
{
    if size - #wrap index >= 4
    {
        result = index + 4
    }
}

#[Swag.NoInline]
func shortBound(size, index: u64)
{
    if size - index >= 3
    {
        result = index + 4
    }
}

#test
{
    result = 0
    exact(Swag.U64.Max, Swag.U64.Max - 4)
    Swag.require(result == Swag.U64.Max)
    exact(Swag.U64.Max, Swag.U64.Max - 3)
    Swag.require(result == Swag.U64.Max)
    let underflow = Swag.catchPanic(func() { exact(0, 1) })
    Swag.require(underflow.raised)
    Swag.require(result == Swag.U64.Max)

    let wrapped = Swag.catchPanic(func() { wrapping(1, Swag.U64.Max - 2) })
    Swag.require(wrapped.raised)
    Swag.require(result == Swag.U64.Max)
    let short = Swag.catchPanic(func() { shortBound(Swag.U64.Max, Swag.U64.Max - 3) })
    Swag.require(short.raised)
    Swag.require(result == Swag.U64.Max)
}
