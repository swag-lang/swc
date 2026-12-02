#global internal
#global namespace Compress

const MaxDeflateFragments = 8_u64

func deflateFragmentCount(size: u64, level: Deflate.CompressionLevel, allocator: Swag.IAllocator?)->u64
{
    const FragmentBytes = 2_u64 * 1024 * 1024
    let allocatorType: typeinfo = Swag.Allocator
    if size <= 2 * FragmentBytes or size > Swag.U32.Max or level == .NoCompression or
       not allocator or Swag.kindOf(allocator) != allocatorType or Swag.workerCount() <= 1
    {
        return 1
    }

    return Math.min(MaxDeflateFragments, (size - 1) / FragmentBytes + 1)
}

func encodeDeflateFragments(parts: *[MaxDeflateFragments] Array!{u8}, buffer: const [..] u8,
                            level: Deflate.CompressionLevel, strategy: Deflate.CompressionStrategy,
                            count: u64, allocator: Swag.IAllocator) fail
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
            try encoder.compressFragment(&parts[][index], buffer[start until start + size], continued: index + 1 < count)
        }
    }
}
