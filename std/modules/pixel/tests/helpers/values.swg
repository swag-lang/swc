#global #[Swag.StrictSafety]
#global internal

using Swag, Core

// The values of type `T` that `bytes` hold, in the byte order of the target.
func pixelValues!{T}(bytes: [..] u8)->[..] T
    when Reflection.isInteger(T) or Reflection.isFloat(T)
    where result from bytes
    where never writes
{
    Swag.assert(cast(u64, bytes.buffer) % #sizeof(T) == 0, "the bytes must start at a multiple of the size of 'T'")
    #[Swag.Trusted("The address is a multiple of the size of 'T', and the count keeps every value inside the slice")]
    {
        return Swag.makeSlice(cast([*] T, bytes.buffer), bytes.count / #sizeof(T))
    }
}

func pixelValues!{T}(bytes: [..] const u8)->[..] const T
    when Reflection.isInteger(T) or Reflection.isFloat(T)
    where result from bytes
    where never writes
{
    Swag.assert(cast(u64, bytes.buffer) % #sizeof(T) == 0, "the bytes must start at a multiple of the size of 'T'")
    #[Swag.Trusted("The address is a multiple of the size of 'T', and the count keeps every value inside the slice")]
    {
        return Swag.makeSlice(cast([*] const T, bytes.buffer), bytes.count / #sizeof(T))
    }
}
