#global #[Swag.StrictSafety]
#global internal
#global namespace Compress

// Returns how many fragments to encode `size` bytes, or one to keep a single stream. The count
// depends on input size alone so identical input has the same fragment boundaries on every host.
func deflateFragmentCount(size: u64)->u64
{
    const FragmentBytes = 512_u64 * 1024
    if size <= 2 * FragmentBytes
    {
        return 1
    }

    return (size - 1) / FragmentBytes + 1
}

// Encodes `buffer` as `count` consecutive fragments of one Deflate stream, appended to `parts`.
func encodeDeflateFragments(parts: *Array!{Array!{u8}}, buffer: [..] const u8, level: Deflate.CompressionLevel, strategy: Deflate.CompressionStrategy, count: u64) fail
    where ends parts
    where lends parts
{
    (deref parts).resize(count)
    try encodeWithAllocator(parts, buffer, level, strategy, count)
}

// Each worker uses its own task allocator while it fills the fragment slot assigned to its index.
private func encodeWithAllocator(parts: *Array!{Array!{u8}}, buffer: [..] const u8, level: Deflate.CompressionLevel, strategy: Deflate.CompressionStrategy, count: u64) fail
{
    let chunk = (buffer.count - 1) / count + 1
    let partSlots = (deref parts).toSlice()
    try parallel for |partSlots, buffer, level, strategy, count, chunk| index in count
    {
        let start = index * chunk
        let size  = Math.min(chunk, buffer.count - start)
        try encodeOneFragment(ref partSlots[index], buffer[start until start + size], level, strategy, index + 1 < count)
    }
}

private func encodeOneFragment(destination: *Array!{u8}, buffer: [..] const u8, level: Deflate.CompressionLevel, strategy: Deflate.CompressionStrategy, continued: bool) fail
    where ends destination
{
    Memory.withAllocator(unwrap Swag.getContext().allocator)
    {
        var encoder: Deflate
        encoder.init(level, strategy, flags: .Zero)
        try encoder.compressFragment(destination, buffer, continued)
    }
}
