#global #[Swag.StrictSafety]
#global private

// A strict source that releases an object by its description. What the checkers find in such a source changes nothing in the end of an
// `Own`, which releases its object the same way: 'slice/copy.swg' names an 'Own' that the compiler judges too.

#test
{
    let type: typeinfo = u32
    let storage        = Memory.new(type)
    defer Memory.delete(storage, type)
    Swag.require(storage != null)
}
