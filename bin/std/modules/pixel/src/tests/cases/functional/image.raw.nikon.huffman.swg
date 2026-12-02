#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

// An explicit big-endian curve, distinct predictor pairs and negative differences.
#test
{
    const Entropy: [8] u8 = [0xF7, 0x6D, 0xCF, 0x57, 0x96, 0xB7, 0x79, 0xE0]
    const Expected: [12] u16 = [20, 26, 24, 24, 30, 30, 28, 34, 24, 28, 22, 28]
    var metadata: Array!{u8}
    var writer = ByteStream.openWrite(&metadata)
    writer.writeBigEndian(0x4410_u16)
    for value in [5_u16, 7, 10, 12, 32]
    {
        writer.writeBigEndian(value)
    }

    for index in 32_u16
    {
        writer.writeBigEndian(index * 2 + 10)
    }

    var samples: [12] u16
    expect Raw.decodeNikonHuffman(samples, Entropy, metadata.toSlice(), 4, 3, 12, false)
    Swag.require(Memory.compare(samples.buffer, Expected.buffer, Expected.count * 2) == 0)

    var error: Swag.Error
    discard catch Raw.decodeNikonHuffman(samples, Entropy[until 2], metadata.toSlice(), 4, 3, 12, false) as error
    Swag.require(error.value() is InvalidFormatError)
    discard catch Raw.decodeNikonHuffman(samples, Entropy, metadata.toSlice()[until 15], 4, 3, 12, false) as error
    Swag.require(error.value() is InvalidFormatError)
}

// A split row changes codebook and introduces difference symbols with implicit bits.
#test
{
    const Entropy: [13] u8 = [0xFB, 0xBE, 0x7D, 0xB0, 0x00, 0x1F, 0xF3, 0xFA, 0xA2, 0xFF, 0x0F, 0xD3, 0xD7]
    const Expected: [12] u16 = [1542, 2241, 1536, 2244, 3999, 2331, 3996, 2337, 144, 2220, 156, 2289]
    var metadata: Array!{u8}
    var writer = ByteStream.openWrite(&metadata)
    writer.writeBigEndian(0x4440_u16)
    for value in [514_u16, 744, 1075, 1031, 3, 0, 6144, 12288]
    {
        writer.writeLittleEndian(value)
    }

    metadata.resize(564)
    metadata[562] = 1
    var samples: [12] u16
    expect Raw.decodeNikonHuffman(samples, Entropy, metadata.toSlice(), 4, 3, 14, true)
    Swag.require(Memory.compare(samples.buffer, Expected.buffer, Expected.count * 2) == 0)
}
