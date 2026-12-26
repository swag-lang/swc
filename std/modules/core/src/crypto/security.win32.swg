#global if WINDOWS
#global public
#global namespace Crypto
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Win32

// Fills `buffer`, whose count fits in 32 bits, with random bytes of the system.
internal func randomFillNative(buffer: [..] u8)->bool
{
    let size = cast(u32, buffer.count)
    #[Swag.Trusted("The system writes no more than the count of bytes of the slice")]
    {
        return RtlGenRandom(buffer.buffer, size) != 0
    }
}

// Overwrites every byte occupied by `buffer` with zero.
//
// The type of its elements holds only numbers, booleans, runes, enumerations, and structs, arrays or vectors of them, and has a zero value.
//
// The platform routine it calls cannot be removed as a dead store, so the bytes are cleared even
// when `buffer` is never read again.
func secureClear!{T}(buffer: [..] T)
    where Slice.holdsOnlyNumbers(T) and Slice.canBeZero(T)
{
    const elementSize = #sizeof(T)
    let byteCount = buffer.count * elementSize
    if byteCount
    {
        #[Swag.Trusted("The slice has this count of bytes, and zero is valid for its values")]
        {
            RtlZeroMemory(buffer.buffer, byteCount)
        }
    }
}
