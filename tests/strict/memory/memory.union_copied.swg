#global #[Swag.StrictSafety]
#global private

union Shown
{
    address: u64
    #[Swag.View]
    shown: *const s32
}

// A whole copy carries the union without selecting a field.
func givesBack(value: Shown)->Shown => value
func givesBackAgain(value: Shown)->Shown => givesBack(value)

func copiesEither(first, second: Shown, chooseFirst: bool)->Shown
{
    if chooseFirst
    {
        return givesBack(first)
    }

    return givesBack(second)
}

#test
{
    let source = Shown{address: 42}
    let other  = Shown{address: 13}
    let copied = givesBackAgain(source)
    Swag.require(copied.address == 42)
    Swag.require(copiesEither(source, other, true).address == 42)
    Swag.require(copiesEither(source, other, false).address == 13)
}
