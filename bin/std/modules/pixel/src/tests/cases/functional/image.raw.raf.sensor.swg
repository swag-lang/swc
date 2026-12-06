#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

func packRafWords(samples: [..] const u16)->Array!{u8}
{
    var result: #returntype
    result.resize(samples.count * 14 / 8)
    for value, index in samples
    {
        for bit in 14_u64
        {
            if value & (1_u16 << (13 - bit))
            {
                let offset = index * 14 + bit

                // Logical MSB-first bytes are stored in little-endian 32-bit words.
                result[(offset / 8) ^ 3] |= 0x80_u8 >> (offset & 7)
            }
        }
    }

    return #move result
}

#test
{
    var samples: [64] u16
    for ref sample, index in samples
    {
        deref sample = cast(u16, (index * 1049 + 65) & 0x3FFF)
    }

    let packed = packRafWords(samples)
    for value, index in samples
    {
        Swag.require(Raw.readRafPacked!{14}(packed.storage(), index * 14) == value)
    }

    let words = Swag.makeSlice(cast([*] const u8, samples.buffer), #sizeof(samples))
    const Matrix = Math.Matrix3x3{m: [[1.0, 0, 0], [0, 1.0, 0], [0, 0, 1.0]]}
    for crop in [0_u32, 1, 8]
    {
        let y      = crop ? 1_u32 : 0_u32
        let phase  = (crop & 1) | (y << 1)
        var layout = Raw.DngSensorPreview{rawWidth: 16, rawHeight: 4, bits: 14, compression: 1,
                                          cropX: crop, cropY: y, width: (16 - crop) / 2, height: (4 - y) / 2,
                                          channels: [phase, phase ^ 1, phase ^ 2, phase ^ 3],
                                          black: [1024.0, 1024.0, 1024.0, 1024.0],
                                          inverseRange: 1.0 / 15359.0, toSrgb: Matrix, littleEndian: true}
        for side in [0_u32, 2]
        {
            layout.bits      = 14
            layout.rafPacked = true
            layout.data      = {0, packed.count}
            let actual = expect Raw.decodeDngSensorPreview(packed.toSlice(), ref layout, {}, rasterSide: side)
            layout.bits      = 16
            layout.rafPacked = false
            layout.data      = {0, words.count}
            let reference = expect Raw.decodeDngSensorPreview(words, ref layout, {}, rasterSide: side)
            Swag.require(actual.byteCount == reference.byteCount)
            Swag.require(Memory.compare(actual.pixels.storage(), reference.pixels.storage(), actual.byteCount) == 0)
        }
    }
}
