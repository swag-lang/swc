#global internal
#global namespace Slice
#global #[Swag.StrictSafety, Swag.NeverLocks]

// Returns all the bytes that `buffer` has room for: the ones that it holds, then the ones that nothing gave a value to.
//
// Fill the bytes after the count first, and then raise the count of `buffer`.
func reservedBytes(buffer: *Array!{u8})->[..] u8
    where result from buffer
{
    #[Swag.Trusted("The array has storage for its capacity")]
    {
        return Swag.makeSlice(buffer.storage(), buffer.capacity)
    }
}

// Returns all the bytes that `text` has room for: its length, a zero after it, and the ones that nothing gave a value to.
//
// Fill the bytes after the length first, put a zero after them, and then raise the length of `text`.
func reservedBytes(text: *String)->[..] u8
    where result from text
{
    #[Swag.Trusted("The text has storage for its capacity")]
    {
        return Swag.makeSlice(text.storage(), text.capacity)
    }
}
