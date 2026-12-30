#global #[Swag.StrictSafety]
#global internal

using Swag, Core

const AiffSamples: [4] s16 = [-32_767_s16, 4_660, 32_766, -2]

// Returns a file of two stereo sample frames, whose samples `payload` holds as they are stored.
func aiffFile(bits: u16, compression: string, payload: [..] const u8)->Array!{u8}
{
    var bytes: Array!{u8}
    var writer = ByteStream.openWrite(ref bytes)
    writer.writeBytes(cast([..] const u8, "FORM"))
    writer.writeBigEndian(0_u32)
    let aifc = compression.count != 0
    writer.writeBytes(cast([..] const u8, aifc ? "AIFC" : "AIFF"))
    if aifc
    {
        writer.writeBytes(cast([..] const u8, "FVER"))
        writer.writeBigEndian(4_u32)
        writer.writeBigEndian(0xA2805140_u32)
    }

    writer.writeBytes(cast([..] const u8, "COMM"))
    writer.writeBigEndian(aifc ? 24_u32 : 18_u32)
    writer.writeBigEndian(2_u16)
    writer.writeBigEndian(2_u32)
    writer.writeBigEndian(bits)
    writer.writeBigEndian(0x400E_u16)
    writer.writeBigEndian(0xAC44_0000_0000_0000_u64)     // 44100 as an extended precision float.
    if aifc
    {
        writer.writeBytes(cast([..] const u8, compression))
        writer.writeBigEndian(0_u16)     // Empty compression name and its pad.
    }

    writer.writeBytes(cast([..] const u8, "JUNK"))
    writer.writeBigEndian(1_u32)
    writer.writeBytes([0x7F_u8, 0x00])     // Odd-length chunk and its pad.
    writer.writeBytes(cast([..] const u8, "SSND"))
    writer.writeBigEndian(10_u32 + cast(u32, payload.count))
    writer.writeBigEndian(2_u32)     // The first sound sample begins after two offset bytes.
    writer.writeBigEndian(0_u32)     // No block alignment.
    writer.writeBytes([0xFE_u8, 0xED])
    writer.writeBytes(payload)
    writer.setPosition(4)
    writer.writeBigEndian(cast(u32, bytes.count - 8))
    return bytes
}

func aiffFixture(bits: u16, compression: string = "")->Array!{u8}
{
    var payload: Array!{u8}
    var writer = ByteStream.openWrite(ref payload)
    for sample in AiffSamples
    {
        if compression == "sowt"
        {
            if bits == 24
            {
                writer.writeBigEndian(0xAB_u8)
            }

            writer.writeLittleEndian(sample)
        }
        else
        {
            writer.writeBigEndian(sample)
            if bits == 24
            {
                writer.writeBigEndian(0xAB_u8)
            }
        }
    }

    return aiffFile(bits, compression, payload.toSlice())
}
