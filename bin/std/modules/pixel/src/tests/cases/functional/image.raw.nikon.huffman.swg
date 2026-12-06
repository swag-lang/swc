#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

// An explicit big-endian curve, distinct predictor pairs and negative differences.
#test
{
    const Entropy:  [8] u8   = [0xF7, 0x6D, 0xCF, 0x57, 0x96, 0xB7, 0x79, 0xE0]
    const Expected: [12] u16 = [20, 26, 24, 24, 30, 30, 28, 34, 24, 28, 22, 28]
    var metadata: Array!{u8}
    var writer = ByteStream.openWrite(ref metadata)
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
    discard catch Raw.decodeNikonHuffman(samples, Entropy[until 2], metadata.toSlice(), 4, 3, 12, false) into error
    Swag.require(error.value() is InvalidFormatError)
    discard catch Raw.decodeNikonHuffman(samples, Entropy, metadata.toSlice()[until 15], 4, 3, 12, false) into error
    Swag.require(error.value() is InvalidFormatError)
}

// A split row changes codebook and introduces difference symbols with implicit bits.
#test
{
    const Entropy:  [13] u8  = [0xFB, 0xBE, 0x7D, 0xB0, 0x00, 0x1F, 0xF3, 0xFA, 0xA2, 0xFF, 0x0F, 0xD3, 0xD7]
    const Expected: [12] u16 = [1542, 2241, 1536, 2244, 3999, 2331, 3996, 2337, 144, 2220, 156, 2289]
    var metadata: Array!{u8}
    var writer = ByteStream.openWrite(ref metadata)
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

#test
{
    const Entropy:  [6] u8  = [0xE3, 0x9E, 0x78, 0xCB, 0x1C, 0x72]
    const Expected: [8] u16 = [0, 4095, 1, 4094, 514, 1022, 512, 1024]
    var note:    [10] u8 = [0x46, 0x30, 0, 1, 0x0F, 0xFE, 2, 0, 4, 0]
    var samples: [8] u16
    expect Raw.decodeNikonHuffman(samples, Entropy, note, 4, 2, 12, false)
    Swag.require(Memory.compare(samples.buffer, Expected.buffer, #sizeof(Expected)) == 0)

    var error: Swag.Error
    note[3] = 0
    discard catch Raw.decodeNikonHuffman(samples, Entropy, note, 4, 2, 12, false) into error
    Swag.require(error.value() is InvalidFormatError)
    note[3] = 1
    note[5] = 0xFF
    discard catch Raw.decodeNikonHuffman(samples, Entropy, note, 4, 2, 12, false) into error
    Swag.require(error.value() is InvalidFormatError)
}

#test
{
    const Entropy:  [8] u8  = [0xFC, 0xFD, 0xFD, 0xFC, 0xF6, 0xF5, 0xF5, 0xF6]
    const Expected: [8] u16 = [0, 16383, 1, 16382, 514, 1022, 512, 1024]
    var note:    [10] u8 = [0x46, 0x30, 0, 1, 0x3F, 0xFE, 2, 0, 4, 0]
    var samples: [8] u16
    expect Raw.decodeNikonHuffman(samples, Entropy, note, 4, 2, 14, false)
    Swag.require(Memory.compare(samples.buffer, Expected.buffer, #sizeof(Expected)) == 0)

    var error: Swag.Error
    note[3] = 0
    discard catch Raw.decodeNikonHuffman(samples, Entropy, note, 4, 2, 14, false) into error
    Swag.require(error.value() is InvalidFormatError)
    note[3] = 1
    note[5] = 0xFF
    discard catch Raw.decodeNikonHuffman(samples, Entropy, note, 4, 2, 14, false) into error
    Swag.require(error.value() is InvalidFormatError)
}

#test
{
    // After the split both ends extend by sixteen codes. Preserve the curve endpoints.
    const Entropy:  [4] u8  = [0xF7, 0xBF, 0x3E, 0xBF]
    const Invalid:  [4] u8  = [0xF7, 0xB3, 0xBE, 0xBF]
    const Expected: [4] u16 = [100, 290, 100, 4000]
    var note: Array!{u8}
    var writer = ByteStream.openWrite(ref note)
    writer.writeBigEndian(0x4420_u16)
    for value in [1_u16, 200, 0, 4095, 2, 100, 4000]
    {
        writer.writeBigEndian(value)
    }

    note.resize(564)
    note[563] = 1
    var samples: [4] u16
    expect Raw.decodeNikonHuffman(samples, Entropy, note.toSlice(), 2, 2, 12, false)
    Swag.require(Memory.compare(samples.buffer, Expected.buffer, #sizeof(Expected)) == 0)
    var error: Swag.Error
    discard catch Raw.decodeNikonHuffman(samples, Invalid, note.toSlice(), 2, 2, 12, false) into error
    Swag.require(error.value() is InvalidFormatError)
}
