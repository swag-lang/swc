#global internal

// Adds `value` at the end of `bytes` as a little-endian integer.
#[Swag.Inline]
func appendLittleEndian!{T}(bytes: *Array!{u8}, value: T)
{
    Math.writeLittleEndian!{T}(bytes.emplaceAddress(#sizeof(T)), value)
}
