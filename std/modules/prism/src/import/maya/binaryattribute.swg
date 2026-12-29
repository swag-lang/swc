#global #[Swag.StrictSafety]
#global namespace Maya

using Core, Core.Math, Core.Errors

// Supplies the same attribute values as the ASCII reader, in Maya's binary representation.
struct BinaryAttribute
{
    cursor: BinaryCursor
    single: bool
}

impl BinaryAttribute
{
    private mtd readWide()->f64 fail
    {
        if .single
        {
            return cast(f64, cast #bit(f32, try .cursor.read!{u32}()))
        }

        return cast #bit(f64, try .cursor.read!{u64}())
    }

    mtd number()->f32 fail
    {
        let value  = try .readWide()
        let number = cast(f32, value)
        if not Math.isFinite(number)
        {
            fail InvalidFormatError{"Maya Binary attribute exceeds the finite floating-point range"}
        }

        return number
    }

    mtd integer()->s64 fail
    {
        let value = try .readWide()
        if not Math.isFinite(value) or value < Swag.S32.Min or value > Swag.S32.Max
        {
            fail InvalidFormatError{"Maya Binary attribute exceeds the signed integer range"}
        }

        let integer = cast(s64, value)
        if cast(f64, integer) != value
        {
            fail InvalidFormatError{"Maya Binary attribute needs an integer value"}
        }

        return integer
    }

    mtd boolean()->bool fail
    {
        let value = try .readWide()
        if value != 0 and value != 1
        {
            fail InvalidFormatError{"Maya Binary attribute needs a Boolean value"}
        }

        return value != 0
    }

    mtd stringValue()->string fail => try .cursor.cString()

    mtd vector2()->Vector2 fail => {try .number(), try .number()}

    mtd vector3()->Vector3 fail => {try .number(), try .number(), try .number()}

    mtd skipArguments() fail
    {
        try .cursor.skip(.cursor.remaining())
    }
}
