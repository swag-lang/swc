#global internal
#global namespace Native

using Core

// Holds the bytes of a file, written from the first to the last.
struct FileBytes
{
    bytes: Array!{u8}
}

impl FileBytes
{
    mtd const size()->u64
        where never writes => .bytes.count

    // Fills with zeros up to a multiple of `size`, a power of two.
    mtd align(size: u64) { .zeros((0 - #wrap .size()) & (size - 1)) }

    mtd zeros(count: u64)
    {
        Memory.clear(.bytes.emplaceAddress(cast(u32, count)), count)
    }

    mtd copy(source: *const void, count: u64)
    {
        Memory.copy(.bytes.emplaceAddress(cast(u32, count)), source, count)
    }
}
