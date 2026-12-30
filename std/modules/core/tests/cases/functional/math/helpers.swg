#global #[Swag.StrictSafety]
#global private

using Swag

#test
{
    Swag.require(Math.clamp(5, 0, 10) == 5)
    Swag.require(Math.clamp(-1, 0, 10) == 0)
    Swag.require(Math.clamp(11, 0, 10) == 10)
    Swag.require(Math.clamp(2.5_f32, 3_f32, 4_f32) == 3_f32)
    Swag.require(Math.clamp(5, 10, 0) == 10)

    Swag.require(Math.min(5, 2) == 2)
    Swag.require(Math.max(5, 2) == 5)
    Swag.require(Math.min(5, 2, -1) == -1)
    Swag.require(Math.max(5, 2, -1) == 5)
    Swag.require(Math.min(5, 2, -1, 9) == -1)
    Swag.require(Math.max(5, 2, -1, 9) == 9)

    // Every order of three values, and a repeated one.
    for order in [[1, 2, 3], [1, 3, 2], [2, 1, 3], [2, 3, 1], [3, 1, 2], [3, 2, 1], [2, 2, 5], [5, 2, 2], [2, -7, 2]]
    {
        Swag.require(Math.median(order[0], order[1], order[2]) == 2)
    }
}

#test
{
    Swag.require(Math.bigEndianToNative(Math.nativeToBigEndian(0x12345678_u32)) == 0x12345678_u32)
    Swag.require(Math.littleEndianToNative(Math.nativeToLittleEndian(0x12345678_u32)) == 0x12345678_u32)

    #static if BIG_ENDIAN
    {
        Swag.require(Math.bigEndianToNative(0x1234_u16) == 0x1234_u16)
        Swag.require(Math.nativeToBigEndian(0x12345678_u32) == 0x12345678_u32)
        Swag.require(Math.littleEndianToNative(0x12345678_u32) == 0x78563412_u32)
    }
    else
    {
        Swag.require(Math.bigEndianToNative(0x1234_u16) == 0x3412_u16)
        Swag.require(Math.nativeToBigEndian(0x12345678_u32) == 0x78563412_u32)
        Swag.require(Math.littleEndianToNative(0x12345678_u32) == 0x12345678_u32)
    }
}

// Signed fields, and single bytes, travel through the same conversion family.
#test
{
    #static if BIG_ENDIAN
    {
        Swag.require(Math.nativeToBigEndian(800_s16) == 800_s16)
        Swag.require(Math.bigEndianToNative(800_s16) == 800_s16)
    }
    else
    {
        Swag.require(Math.nativeToBigEndian(800_s16) == 0x2003_s16)
        Swag.require(Math.bigEndianToNative(0x2003_s16) == 800_s16)
    }

    Swag.require(Math.bigEndianToNative(Math.nativeToBigEndian(-800_s16)) == -800_s16)
    Swag.require(Math.bigEndianToNative(Math.nativeToBigEndian(-70000_s32)) == -70000_s32)
    Swag.require(Math.bigEndianToNative(Math.nativeToBigEndian(-5_000_000_000_s64)) == -5_000_000_000_s64)

    Swag.require(Math.littleEndianToNative(Math.nativeToLittleEndian(-800_s16)) == -800_s16)
    Swag.require(Math.littleEndianToNative(Math.nativeToLittleEndian(-70000_s32)) == -70000_s32)
    Swag.require(Math.littleEndianToNative(Math.nativeToLittleEndian(-5_000_000_000_s64)) == -5_000_000_000_s64)

    Swag.require(Math.nativeToBigEndian(200_u8) == 200_u8)
    Swag.require(Math.nativeToLittleEndian(-100_s8) == -100_s8)
    Swag.require(Math.bigEndianToNative(-100_s8) == -100_s8)
}

// Stored integers are read and written at any address, in the byte order the format asks for.
#test
{
    let stored: [9] u8 = [0xFF, 1, 2, 3, 4, 5, 6, 7, 8]
    let source         = stored.buffer + 1
    #[Swag.Trusted("The array has nine bytes, and the value that the call reads starts at the second one")]
    {
        Swag.require(Math.readBigEndian!{u16}(source) == 0x0102)
    }

    #[Swag.Trusted("The array has nine bytes, and the value that the call reads starts at the second one")]
    {
        Swag.require(Math.readBigEndian!{u32}(source) == 0x0102_0304)
    }

    #[Swag.Trusted("The array has nine bytes, and the value that the call reads starts at the second one")]
    {
        Swag.require(Math.readBigEndian!{u64}(source) == 0x0102_0304_0506_0708)
    }

    #[Swag.Trusted("The array has nine bytes, and the value that the call reads starts at the second one")]
    {
        Swag.require(Math.readLittleEndian!{u16}(source) == 0x0201)
    }

    #[Swag.Trusted("The array has nine bytes, and the value that the call reads starts at the second one")]
    {
        Swag.require(Math.readLittleEndian!{u32}(source) == 0x0403_0201)
    }

    #[Swag.Trusted("The array has nine bytes, and the value that the call reads starts at the second one")]
    {
        Swag.require(Math.readLittleEndian!{u64}(source) == 0x0807_0605_0403_0201)
    }

    #[Swag.Trusted("The array has nine bytes, and the call reads its first two")]
    {
        Swag.require(Math.readBigEndian!{s16}(stored.buffer) == -255)
    }

    let bytes = cast([..] const u8, stored)
    Swag.require(Math.readBigEndian!{u32}(bytes, 5) == 0x0506_0708)
    Swag.require(Math.readLittleEndian!{u32}(bytes, 5) == 0x0807_0605)
    Swag.require(Math.readLittleEndian!{s16}(bytes, 0) == 0x01FF)

    var target: [9] u8
    #[Swag.Trusted("The array has nine bytes, and the four that the call writes are in it")]
    {
        Math.writeBigEndian!{u32}(target.buffer + 1, 0x0102_0304)
    }

    #[Swag.Trusted("The array has nine bytes, and the four that the call writes are in it")]
    {
        Math.writeLittleEndian!{u32}(target.buffer + 5, 0x0807_0605)
    }

    Swag.require(target[0] == 0)
    for index in 1 to 8
    {
        Swag.require(target[index] == stored[index])
    }
}
