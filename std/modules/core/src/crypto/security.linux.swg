#global if #os == Swag.TargetOs.Linux
#global public
#global namespace Crypto
#global #[Swag.StrictSafety, Swag.NeverLocks]

// Asks the system to fill `bytes`, which holds at most 256 bytes.
private func fillEntropy(bytes: [..] u8)->bool
{
    #[Swag.Trusted("The system writes no more than the count of bytes of the slice")]
    {
        return Linux.getentropy(bytes.buffer, bytes.count) == 0
    }
}

internal func randomFillNative(buffer: [..] u8)->bool
{
    var done = 0_u64
    while done < buffer.count
    {
        // getentropy fills the whole request, retries interruptions internally, and accepts
        // at most 256 bytes. It waits for the kernel random source to become initialized.
        let count = Math.min(buffer.count - done, 256_u64)
        if not fillEntropy(buffer[done until done + count])
        {
            return false
        }

        done += count
    }

    return true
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
            Linux.explicit_bzero(buffer.buffer, byteCount)
        }
    }
}
