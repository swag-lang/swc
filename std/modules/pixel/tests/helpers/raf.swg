#global #[Swag.StrictSafety]
#global internal

using Core

// Packs fourteen-bit samples the way Fujifilm cameras store them.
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
