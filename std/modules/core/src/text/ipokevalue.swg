#global public
#global #[Swag.StrictSafety, Swag.NeverLocks]

namespace StrConv
{
    // Lets a type parse its own value from text when [[Core.StrConv.parseValue]] reads it.
    interface IPokeValue
    {
        // Parses the value from the start of `buf` into the receiver and returns the rest of `buf`.
        // When parsing array elements, implementations must consume input on each call.
        mtd poke(buf: string)->string fail
            where result from buf
    }
}
