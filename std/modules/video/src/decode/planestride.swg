//! Format: Format-neutral reference-picture geometry.
//! Supported: The row stride of a padded plane that motion compensation reads blocks from.
//! Not supported: This file does not decode or encode a concrete picture format.
//! Role: This file owns the stride rule the decoders with padded reference planes share.
//
#global #[Swag.StrictSafety]
#global internal

using Core

// The distance between two rows of a padded plane that needs at least `bytes` a row.
//
// It is an odd number of cache lines. A block read for motion compensation takes a few bytes
// from each of its rows, and under a stride that is a power of two, which a picture 1920 wide
// gives a chrominance plane padded by 32 samples a side, those rows share so few cache sets
// that they evict one another. An odd count walks every set before it meets one again.
func spreadStride(bytes: u64)->u64
{
    const Line = 64_u64
    return (((bytes + Line - 1) / Line) | 1) * Line
}
