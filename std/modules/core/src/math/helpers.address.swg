// The forms of the numbers of a stored format that take an address: the caller answers for the bytes that are there, so
// that their bodies are trusted. The forms that take a slice are in helpers.swg.
#global public
#global namespace Math
#global #[Swag.StrictSafety]

using Swag

// Reads the big-endian integer of type `T` stored at `source`, which needs no alignment.
#[ConstExpr, Inline, NeedsTrust("nothing says how many bytes the address has"), Swag.Trusted("The caller answers for the bytes at the address, which 'NeedsTrust' makes it say")]
func readBigEndian!{T}(source: [*] const u8)->T => bigEndianToNative(cast([*] const T, source)[0])

// Reads the little-endian integer of type `T` stored at `source`, which needs no alignment.
#[ConstExpr, Inline, NeedsTrust("nothing says how many bytes the address has"), Swag.Trusted("The caller answers for the bytes at the address, which 'NeedsTrust' makes it say")]
func readLittleEndian!{T}(source: [*] const u8)->T
    where never writes => littleEndianToNative(cast([*] const T, source)[0])

// Stores `value` at `target` as a big-endian integer. `target` needs no alignment.
#[ConstExpr, Inline, NeedsTrust("nothing says how many bytes the address has"), Swag.Trusted("The caller answers for the bytes at the address, which 'NeedsTrust' makes it say")]
func writeBigEndian!{T}(target: [*] u8, value: T)
{
    cast([*] T, target)[0] = nativeToBigEndian(value)
}

// Stores `value` at `target` as a little-endian integer. `target` needs no alignment.
#[ConstExpr, Inline, NeedsTrust("nothing says how many bytes the address has"), Swag.Trusted("The caller answers for the bytes at the address, which 'NeedsTrust' makes it say")]
func writeLittleEndian!{T}(target: [*] u8, value: T)
{
    cast([*] T, target)[0] = nativeToLittleEndian(value)
}
