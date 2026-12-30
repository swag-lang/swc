#global #[Swag.StrictSafety]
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
    mtd align(size: u64)
        where ends .bytes
    {
        .zeros((0 - #wrap .size()) & (size - 1))
    }

    mtd zeros(count: u64)
        where ends .bytes
    {
        .bytes.resize(.bytes.count + count)
    }

    mtd append(source: [..] const u8)
        where ends .bytes
    {
        .bytes.add(source)
    }
}

// Writes a text and the zero that ends it.
func addTerminated(bytes: *Array!{u8}, text: string)
    where ends bytes.buffer
{
    bytes.add(cast([..] const u8, text))
    bytes.add(0_u8)
}

// Fills with zeros up to a multiple of `size`, a power of two.
func alignBytes(bytes: *Array!{u8}, size: u64)
    where ends bytes.buffer
{
    while bytes.count & (size - 1)
    {
        bytes.add(0_u8)
    }
}

// Returns the text that starts there, which a zero ends, or the end of the bytes.
func terminatedText(bytes: [..] const u8)->string
    where result from bytes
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
