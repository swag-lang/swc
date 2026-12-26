#global internal

using Core

// Adds a number to a hash, and spreads the result over all its bits.
//
// The hash is turned first, so that two equal numbers do not cancel each other.
#[Swag.Inline]
func mixHash(hash, value: u64)->u64
{
    let product = ((hash << 23 | hash >> 41) ^ value) * #wrap 0x9E37_79B9_7F4A_7C15
    return product ^ (product >> 29)
}

// Returns a hash of the bytes of `items`. The padding counts, so that equal items can have another hash with a type that has
// some.
func hashItems!{T}(items: [..] const T)->u64
{
    return Hash.xxHash64(Swag.makeSlice(cast([*] const u8, items.buffer), items.count * #sizeof(T)), items.count)
}
