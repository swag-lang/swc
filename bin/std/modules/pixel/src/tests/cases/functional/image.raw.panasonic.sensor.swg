#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

#test
{
    const Packed: [32] u8 = [
        0x00, 0x40, 0x00, 0xF0, 0xFF, 0x03, 0x80, 0x00, 0x3E, 0x40, 0xF0, 0x1F, 0xFC, 0x3F, 0x55, 0xD5,
        0x29, 0x40, 0x01, 0x50, 0x07, 0xAC, 0x02, 0xEE, 0x40, 0x0D, 0x00, 0x64, 0x00, 0xCF, 0xFE, 0xFF,
    ]
    const Expected: [18] u16 = [0, 1, 16383, 8192, 15872, 256, 511, 4095, 5461, 41, 5, 117, 171, 238, 53, 1600, 13248, 16382]
    var samples: [18] u16
    expect Raw.decodePanasonicC7(samples, Packed, 9, 2)
    Swag.require(Memory.compare(samples.buffer, Expected.buffer, #sizeof(Expected)) == 0)


    // Pairs include the ninth sample and the first sample in the next packed block.
    for index in Expected.count - 1
    {
        let first = cast(u32, Expected[index])
        let second = cast(u32, Expected[index + 1])
        Swag.require(Raw.readPanasonicC7Sample(Packed.buffer, index) == first)
        Swag.require(Raw.readPanasonicC7Pair(Packed.buffer, index) == (first | (second << 14)))
    }

    var error: Swag.Error
    discard catch Raw.decodePanasonicC7(samples, Packed[until 31], 9, 2) as error
    Swag.require(error.value() is InvalidFormatError)
    discard catch Raw.decodePanasonicC7(samples, Packed, 8, 2) as error
    Swag.require(error.value() is InvalidFormatError)
}
