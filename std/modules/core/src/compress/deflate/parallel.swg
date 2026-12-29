#global #[Swag.StrictSafety]
#global internal
#global namespace Compress

const MaxDeflateFragments = 8_u64

// Returns how many fragments to encode `size` bytes in, or one to keep a single stream.
func deflateFragmentCount(size: u64, level: Deflate.CompressionLevel)->u64
{
    const FragmentBytes = 512_u64 * 1024
    if size <= 2 * FragmentBytes or
       size > Swag.U32.Max or
       level == .NoCompression or
       not canUseWorkers()
    {
        return 1
    }

    return Math.min(MaxDeflateFragments, (size - 1) / FragmentBytes + 1)
}

// Encodes `buffer` as `count` consecutive fragments of one Deflate stream, appended to `parts`.
func encodeDeflateFragments(parts: *[MaxDeflateFragments] Array!{u8}, buffer: [..] const u8, level: Deflate.CompressionLevel, strategy: Deflate.CompressionStrategy, count: u64) fail
    where ends parts
    where lends parts
{
    try encodeWithAllocator(parts, buffer, level, strategy, count, unwrap Swag.getContext().allocator)
}

// The allocator is a parameter, so that it is known to be apart from the fragments that the tasks fill.
private func encodeWithAllocator(parts: *[MaxDeflateFragments] Array!{u8}, buffer: [..] const u8, level: Deflate.CompressionLevel, strategy: Deflate.CompressionStrategy, count: u64, allocator: Swag.IAllocator) fail
{
    let chunk = (buffer.count - 1) / count + 1
    try parallel for |parts, buffer, level, strategy, count, chunk, allocator| index in count
    {
        let start = index * chunk
        let size  = Math.min(chunk, buffer.count - start)
        Memory.withAllocator(allocator)
        {
            var encoder: Deflate
            encoder.init(level, strategy, flags: .Zero)
            try encoder.compressFragment(ref (deref parts)[index], buffer[start until start + size], continued: index + 1 < count)
        }
    }
}
