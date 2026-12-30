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

#test
{
    let source = Shown{address: 42}
    let copied = givesBackAgain(source)
    Swag.require(copied.address == 42)
}
