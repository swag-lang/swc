#global private

struct ChoicePair { start, end: u32 }

#[Swag.NoInline]
func choicePair(reversed: bool, a, b: u32)->u64
{
    let pair = reversed ? ChoicePair{b, a} : ChoicePair{a, b}
    return cast(u64, pair.start) * 31 + pair.end
}

#test
{
    Swag.require(choicePair(false, 2, 9) == 71)
    Swag.require(choicePair(true, 2, 9) == 281)
    Swag.require(choicePair(false, 0, Swag.U32.Max) == Swag.U32.Max)
    Swag.require(choicePair(true, 0, Swag.U32.Max) == cast(u64, Swag.U32.Max) * 31)
}
