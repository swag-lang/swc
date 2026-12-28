#global internal

using Core

func ktx2BcFixture(vkFormat: u32, blocks: [..] const u8, premultiplied = false, compression: u32 = 0, width: u32 = 4, height: u32 = 4, topDown = true, rawLength: u64 = 0, transfer: u8 = 0)->ConcatBuffer
{
    let kvdSize    = topDown ? 0_u32 : 24_u32
    let dataOffset = 136_u64 + kvdSize
    var result: #returntype
    result.addBytes([171_u8, 75, 84, 88, 32, 50, 48, 187, 13, 10, 26, 10])
    result.addLittleEndian!{u32}(vkFormat)
    result.addLittleEndian!{u32}(1)     // Type size.
    result.addLittleEndian!{u32}(width)
    result.addLittleEndian!{u32}(height)
    result.addLittleEndian!{u32}(0)     // Depth.
    result.addLittleEndian!{u32}(0)     // Layer count.
    result.addLittleEndian!{u32}(1)     // Face count.
    result.addLittleEndian!{u32}(1)     // Level count.
    result.addLittleEndian!{u32}(compression)
    result.addLittleEndian!{u32}(104)     // Data format descriptor offset.
    result.addLittleEndian!{u32}(28)      // Data format descriptor length.
    result.addLittleEndian!{u32}(topDown ? 0_u32 : 132_u32)
    result.addLittleEndian!{u32}(kvdSize)
    result.addLittleEndian!{u64}(0)       // Supercompression global data offset.
    result.addLittleEndian!{u64}(0)       // Supercompression global data length.
    result.addLittleEndian!{u64}(dataOffset)
    result.addLittleEndian!{u64}(blocks.count)
    result.addLittleEndian!{u64}(rawLength ? rawLength : blocks.count)

    // The descriptor sets the transfer and alpha association.
    result.addLittleEndian!{u32}(28)
    for _ in 10
    {
        result.addNative(0_u8)
    }

    result.addNative(transfer)
    result.addNative(premultiplied ? 1_u8 : 0_u8)
    for _ in 12
    {
        result.addNative(0_u8)
    }

    if not topDown
    {
        result.addLittleEndian(18_u32)
        result.addBytes("KTXorientation")
        result.addBytes([0_u8, 'r', 'u', 0, 0, 0])
    }

    for _ in 4
    {
        result.addNative(0_u8)
    }

    result.addBytes(blocks)
    return result
}
