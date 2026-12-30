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

// Writes a text and the zero that ends it.
func addTerminated(bytes: *Array!{u8}, text: string)
{
    bytes.add(cast([..] const u8, text))
    bytes.add(0_u8)
}

// Fills with zeros up to a multiple of `size`, a power of two.
func alignBytes(bytes: *Array!{u8}, size: u64)
{
    while bytes.count & (size - 1)
    {
        bytes.add(0_u8)
    }
}

// Returns the text that starts there, which a zero ends, or the end of the bytes.
func terminatedText(bytes: [..] const u8)->string
{
    let end = Utf8.indexOf(bytes, 0_u8)
    return cast(string, bytes[until end == Swag.U64.Max ? bytes.count : end])
}

// Returns the number that the decimal digits of a field write, whatever else it holds.
func numberIn(field: string)->u64
{
    var result = 0_u64
    for digit in cast([..] const u8, field) where digit >= '0' and digit <= '9'
    {
        result = result * 10 + (digit - '0')
    }

    return result
}
