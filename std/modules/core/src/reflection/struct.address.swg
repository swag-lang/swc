// The operations on a field of a value that only its address shows: the caller answers for what is there, so that their
// bodies are trusted. What only reads the description of a struct type is in struct.swg.
#global public
#global namespace Reflection
#global #[Swag.StrictSafety]

using Swag

// Copies the value of `field` from the struct at `source` into `destination`.
//
// The copy follows [[Core.Reflection.assign]]. Nothing happens when a pointer or the field type is null.
#[ConstExpr, NeedsTrust("nothing says that the addresses show values of the types that the field states"), Swag.Trusted("The caller answers for the two values, which 'NeedsTrust' makes it say: the field gives the offset and the type")]
func readFieldValue(destination: maybe *void, field: maybe *const TypeField, source: maybe *void)
{
    if field and source
    {
        Reflection.assign(destination, cast([*] u8, source) + field.offset, field.pointedType())
    }
}

// Copies the field described by a standalone value from `source` to `destination`.
#[ConstExpr, NeedsTrust("nothing says that the addresses show values of the types that the field states"), Swag.Trusted("The caller answers for the two values, which 'NeedsTrust' makes it say: the field gives the offset and the type")]
func readFieldValue(destination: maybe *void, field: maybe *const TypeValue, source: maybe *void)
{
    if field and source
    {
        Reflection.assign(destination, cast([*] u8, source) + field.offset, field.pointedType)
    }
}

// Copies the value at `source` into `field` of the struct at `destination`.
//
// The copy follows [[Core.Reflection.assign]]. Nothing happens when a pointer or the field type is null.
#[ConstExpr, NeedsTrust("nothing says that the addresses show values of the types that the field states"), Swag.Trusted("The caller answers for the two values, which 'NeedsTrust' makes it say: the field gives the offset and the type")]
func writeFieldValue(destination: maybe *void, field: maybe *const TypeField, source: maybe *const void)
{
    if destination and field
    {
        Reflection.assign(cast([*] u8, destination) + field.offset, source, field.pointedType())
    }
}

// Copies `source` to the field described by a standalone value in `destination`.
#[ConstExpr, NeedsTrust("nothing says that the addresses show values of the types that the field states"), Swag.Trusted("The caller answers for the two values, which 'NeedsTrust' makes it say: the field gives the offset and the type")]
func writeFieldValue(destination: maybe *void, field: maybe *const TypeValue, source: maybe *const void)
{
    if destination and field
    {
        Reflection.assign(cast([*] u8, destination) + field.offset, source, field.pointedType)
    }
}
