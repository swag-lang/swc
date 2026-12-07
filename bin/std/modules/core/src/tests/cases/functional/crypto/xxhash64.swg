#global if #command == Swag.CompilerCommand.Test

using Swag

#assert(Hash.xxHash64("") == 0xEF46_DB37_51D8_E999_u64)
#assert(Hash.xxHash64("", 0xFFFF_FFFF_FFFF_FFFF_u64) == 0x298F_4C84_B24F_5380_u64)
#assert(Hash.xxHash64("abc") == 0x44BC_2CF5_AD77_0999_u64)
#assert(Hash.xxHash64("The quick brown fox jumps over the lazy dog") == 0x0B24_2D36_1FDA_71BC_u64)

#test
{
    Swag.require(Hash.xxHash64("a") == 0xD24E_C4F1_A98C_6E5B_u64)
    Swag.require(Hash.xxHash64("abc", 0xFFFF_FFFF_FFFF_FFFF_u64) == 0x2830_6E58_9CC0_2176_u64)
    Swag.require(Hash.xxHash64("The quick brown fox jumps over the lazy dog", 0xFFFF_FFFF_FFFF_FFFF_u64)
                 == 0x9F3D_039C_D26E_EAFC_u64)
}

#test
{
    const Lengths = [0_u64, 1, 7, 8, 31, 32, 33, 63, 64, 127, 255, 256, 1024]
    const Hashes  = [
        0xEF46_DB37_51D8_E999_u64, 0xF592_C0C7_639C_4CB6, 0x5613_AC51_0496_C04E,
        0x57CB_2B75_21F3_E21A, 0xE4A0_E629_E519_A4AE, 0xCC6B_8AAA_DA79_0B2D,
        0x35EC_4985_0475_A832, 0xBF9F_0BA3_CF95_B28A, 0x155C_CCE4_BF32_BEFC,
        0xF648_9614_4946_1A69, 0x178E_A4A7_D231_9ABE, 0x43C9_2F09_CB3E_28CF,
        0x3C8B_642B_9E1D_662F]
    const SeededHashes = [
        0x6EC6_D05F_61C7_E7A7_u64, 0x11C1_5BC6_4227_A259, 0xEB83_E677_ABC7_457F,
        0x0EAC_B01D_241D_894D, 0x5C59_F004_B661_1B70, 0x7B07_2322_41D2_CE0C,
        0x7B94_D2F1_9B05_1EFF, 0xA4BD_F9E7_D15F_7ED0, 0xD10D_FAE7_E9E3_EDEC,
        0xD328_C42B_0254_9DF6, 0x83AF_98E2_2622_0A71, 0x81F1_B189_17FE_0860,
        0x6D9A_B40C_6E8D_8B9A]

    var storage: [1040] u8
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
            Swag.require(Hash.xxHash64(input) == Hashes[index])
            Swag.require(Hash.xxHash64(input, 0x9E37_79B1_85EB_CA87_u64) == SeededHashes[index])
        }
    }
}
