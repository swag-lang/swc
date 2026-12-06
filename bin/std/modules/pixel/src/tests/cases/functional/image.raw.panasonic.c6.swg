#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

#test
{
    // An initially empty predictor becomes active, and the per-group scale changes.
    const Packed:   [16] u8  = [0xC9, 0x09, 0x05, 0xF3, 0x1A, 0x06, 0xC9, 0x62, 0x21, 0x50, 0x20, 0x40, 0x04, 0x80, 0x07, 0x00]
    const Expected: [14] u16 = [0, 1905, 2, 1777, 114, 1525, 29, 1357, 245, 1381, 737, 65, 129, 3201]
    var result: [14] u16
    expect Raw.decodePanasonicC6(result, Packed, 14, 1)
    Swag.require(Memory.compare(result.buffer, Expected.buffer, #sizeof(Expected)) == 0)

    const Initialized:         [16] u8  = [0xC9, 0x09, 0x05, 0xF3, 0x1A, 0x06, 0xC9, 0x62, 0x21, 0xD0, 0x3F, 0x24, 0x00, 0x08, 0x07, 0x40]
    const ExpectedInitialized: [14] u16 = [1009, 1785, 881, 1801, 1008, 1549, 796, 1381, 544, 1405, 784, 65, 129, 3201]
    expect Raw.decodePanasonicC6(result, Initialized, 14, 1)
    Swag.require(Memory.compare(result.buffer, ExpectedInitialized.buffer, #sizeof(ExpectedInitialized)) == 0)

    var error: Swag.Error
    discard catch Raw.decodePanasonicC6(result, Packed[until 15], 14, 1) into error
    Swag.require(error.value() is InvalidFormatError)
}
