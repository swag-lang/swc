#global internal

using Core

// Holds the bytes of a file under test, and reads them by their places.
struct FileBytes
{
    bytes: [..] const u8
}

impl FileBytes
{
    // Reads the value at `offset`.
    mtd const read!{T}(offset: u64)->T
    {
        Swag.require(offset + #sizeof(T) <= .bytes.count)
        var value: T
        Memory.copy(ref value, ref .bytes[offset], #sizeof(T))
        return value
    }

    // Reads the text at `offset`, which ends with a zero.
    mtd const text(offset: u64)->String
    {
        var end = offset
        while .read!{u8}(end)
        {
            end += 1
        }

        return String.from(cast(string, .bytes[offset until end]))
    }
}
