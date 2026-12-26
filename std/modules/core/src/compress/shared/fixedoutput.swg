#global namespace Compress
#global #[Swag.StrictSafety, Swag.NeverLocks]
#global internal

// Output of a fixed size, for a decoder or an encoder that also writes at the end of an array.
//
// It has the methods of [[Core.Array]] that they call. The bytes are written from the start, and never past the end.
struct FixedOutput
{
    bytes: [..] u8
    count: u64
}

impl FixedOutput
{
    // Checks that `size` bytes fit, since the storage never grows.
    #[Swag.Inline]
    mtd const grow(size: u64)
    {
        Swag.assert(size <= .bytes.count)
    }

    // Returns the bytes that are already written.
    #[Swag.Inline]
    mtd const toSlice()->[..] u8 => .bytes[until .count]

    // Appends `size` bytes, which the caller writes, and returns them.
    #[Swag.Inline]
    mtd emplaceSlice(size: u64)->[..] u8
    {
        Swag.assert(size <= .bytes.count - .count)
        let first = .count
        .count += size
        return .bytes[first until first + size]
    }

    // Appends `values`.
    #[Swag.Inline]
    mtd add(values: [..] const u8)
    {
        Slice.copy(.emplaceSlice(values.count), values)
    }

    // Keeps the first `count` bytes.
    #[Swag.Inline]
    mtd truncate(count: u64)
    {
        Swag.assert(count <= .count)
        .count = count
    }
}
