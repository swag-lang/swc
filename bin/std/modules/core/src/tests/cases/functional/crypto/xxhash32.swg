#global if #command == Swag.CompilerCommand.Test

using Swag

#assert(Hash.xxHash32("") == 0x02CC_5D05_u32)
#assert(Hash.xxHash32("", 0xFFFF_FFFF_u32) == 0x9061_DA9D_u32)
#assert(Hash.xxHash32("abc") == 0x32D1_53FF_u32)
#assert(Hash.xxHash32("The quick brown fox jumps over the lazy dog") == 0xE85E_A4DE_u32)

#test
{
    Swag.require(Hash.xxHash32("a") == 0x550D_7456_u32)
    Swag.require(Hash.xxHash32("message digest") == 0x7C94_8494_u32)
    Swag.require(Hash.xxHash32("abcdefghijklmnopqrstuvwxyz") == 0x63A1_4D5F_u32)
    Swag.require(Hash.xxHash32("123456789") == 0x937B_AD67_u32)
    Swag.require(Hash.xxHash32("abc", 1) == 0xAA3D_A8FF_u32)
    Swag.require(Hash.xxHash32("The quick brown fox jumps over the lazy dog", 0xFFFF_FFFF_u32) == 0x5A2A_0096_u32)
    Swag.require(Hash.xxHash32("The quick brown fox jumps over the lazy dog", 1) == 0x234F_8471_u32)
}

#test
{
    const Lengths = [0_u64, 1, 3, 4, 15, 16, 17, 31, 32, 63, 64, 127, 128, 255, 256]
    const Hashes  = [
        0x02CC_5D05_u32, 0x3FE5_A29D, 0x4021_AF28, 0x1EB8_F11A, 0x1629_86EB,
        0x96AC_9FA6, 0x3CDF_B1A2, 0xDF85_3FBF, 0xDA80_72DC, 0x00BF_10C5,
        0x0439_13C6, 0x76A8_C2E8, 0x387A_E0C9, 0xED4A_BA76, 0x8021_D20C]
    const SeededHashes = [
        0x36B7_8AE7_u32, 0x35BA_CFE6, 0xD3C7_2124, 0xDBF0_C597, 0x5D30_0D8F,
        0x6D8A_765E, 0x642C_F14D, 0x9960_79FE, 0xE60D_CCBD, 0xADCE_9CE5,
        0xE5C3_C7CD, 0x10B8_9DA2, 0x8FF7_7B41, 0xBF2C_47CE, 0xFAFA_B4BB]

    var storage: [280] u8
    const Offsets = [0_u64, 1, 7]
    for offset in Offsets
    {
        for index in Lengths.count
        {
            for byteIndex in Lengths[index]
            {
                storage[offset + byteIndex] = cast(u8, (byteIndex * 37 + 11) & 0xFF)
            }

            let input = Swag.makeSlice(cast([*] const u8, storage.buffer) + offset, Lengths[index])
            Swag.require(Hash.xxHash32(input) == Hashes[index])
            Swag.require(Hash.xxHash32(input, 0x9E37_79B1_u32) == SeededHashes[index])
        }
    }
}
