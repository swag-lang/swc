//! Format: JPEG 2000 Part 15 high-throughput block coding.
//! Role: Decodes the cleanup, significance propagation and magnitude refinement passes of a block.
//

#global namespace Jp2Tier1
#global #[Swag.StrictSafety]

using Core, Core.Errors

// Each cleanup pass codes quads of two by two samples in three interleaved streams. MagSgn grows
// forward from the start with the magnitudes and signs. VLC grows backward from the end with the
// significance patterns and exponents. MEL fills the space between them with runs of empty quads.
internal struct HtBlock
{
    width, height:       u32
    bitPlanes:           u32     // Bit planes left at and below the cleanup pass.
    magnitudeBits:       u32     // Bit planes of the whole subband.
    passes:              u32     // One cleanup pass and up to two refinement passes.
    verticalCausal:      bool
    cleanup, refinement: [..] const u8
}

// Reads bits from the least significant one. A byte after 0xFF holds seven.
private struct ForwardBits
{
    bytes:  [..] const u8
    fill:   u8
    offset: u64
    value:  u64
    count:  u32
    full:   bool     // Whether the last byte was 0xFF.
}

private impl ForwardBits
{
    #[Swag.Inline]
    mtd refill()
    {
        while .count <= 56
        {
            let byte = .offset < .bytes.count ? .bytes[.offset] : .fill
            .offset += 1
            .value  |= cast(u64, .full ? byte & 0x7F : byte) << .count
            .count  += .full ? 7 : 8
            .full   = byte == 0xFF
        }
    }

    #[Swag.Inline]
    mtd skip(bits: u32)
    {
        .value >>= bits
        .count -= bits
    }

    #[Swag.Inline]
    mtd bit()->u32
    {
        if not .count
        {
            .refill()
        }

        let result = cast(u32, .value & 1)
        .skip(1)
        return result
    }
}

// Reads bytes backward and their bits from the least significant one. A byte holds seven bits when
// they are all set and the byte that follows it in the file is above 0x8F.
private struct BackwardBits
{
    bytes: [..] const u8
    value: u64
    count: u32
    high:  bool
}

private impl BackwardBits
{
    #[Swag.Inline]
    mtd refill()
    {
        while .count <= 56
        {
            var byte: u8
            if .bytes.count
            {
                byte   = .bytes[.bytes.count - 1]
                .bytes = .bytes[until .bytes.count - 1]
            }

            let short = .high and (byte & 0x7F) == 0x7F
            .value |= cast(u64, short ? byte & 0x7F : byte) << .count
            .count += short ? 7 : 8
            .high  = byte > 0x8F
        }
    }

    #[Swag.Inline]
    mtd take(bits: u32)->u32
    {
        let result = cast(u32, .value & ((1_u64 << bits) - 1))
        .value >>= bits
        .count -= bits
        return result
    }

    #[Swag.Inline]
    mtd bit()->u32
    {
        if not .count
        {
            .refill()
        }

        return .take(1)
    }
}

// Run lengths of zero events, coded from the most significant bit with an adaptive state.
private struct MelRuns
{
    bytes:  [..] const u8
    offset: u64
    value:  u32
    count:  u32
    state:  u32
    zeros:  u32
    ends:   bool     // Whether an event of one follows the zeros.
}

private const MelExponents: [13] u8 = [0, 0, 0, 1, 1, 1, 2, 2, 2, 3, 3, 4, 5]

private impl MelRuns
{
    mtd bit()->u32
    {
        if not .count
        {
            .count = .value == 0xFF ? 7 : 8
            .value = 0xFF
            if .offset < .bytes.count
            {
                .value  = .bytes[.offset]
                .offset += 1

                // VLC shares the low half of the last byte.
                if .offset == .bytes.count
                {
                    .value |= 0x0F
                }
            }
        }

        .count -= 1
        return (.value >> .count) & 1
    }

    #[Swag.Inline]
    mtd event()->bool
    {
        if not .zeros and not .ends
        {
            let exponent = cast(u32, MelExponents[.state])
            if .bit()
            {
                .zeros = 1_u32 << exponent
                .state = Math.min(.state + 1, 12_u32)
            }
            else
            {
                .ends  = true
                .state -= cast(u32, .state != 0)
                for _ in exponent
                {
                    .zeros = (.zeros << 1) | .bit()
                }
            }
        }

        if .zeros
        {
            .zeros -= 1
            return false
        }

        .ends = false
        return true
    }
}

// Bits 0-2 hold the code length, bit 3 announces an exponent, and the next groups of four hold the
// significance pattern, the known top bits, and the samples these bits apply to.
private func buildCodeTable(codes: [..] const u32)->[1024] u16
{
    var result: #returntype
    for code in codes
    {
        let length = code & 7
        let entry  = length | (((code >> 18) & 1) << 3) | (((code >> 19) & 15) << 4) |
                     (((code >> 10) & 15) << 8) | (((code >> 14) & 15) << 12)
        var index = ((code >> 23) << 7) | ((code >> 3) & 127)
        for _ in 1_u32 << (7 - length)
        {
            result[index] = cast(u16, entry)
            index         += 1_u32 << length
        }
    }

    return result
}

private const FirstRowCodes: [444] u32 = [
    0x0080034, 0x00C45FF, 0x0100003, 0x0148BFF, 0x018008D, 0x01C8AFF, 0x01CC4FF, 0x0200013, 0x025109E, 0x0280075, 0x02D111E, 0x02D447F,
    0x030001E, 0x034037F, 0x038017F, 0x03C8A7F, 0x03C806E, 0x0400023, 0x04621EE, 0x04800EE, 0x04C016E, 0x050000D, 0x05621AE, 0x0568BBF,
    0x05801BF, 0x05C46BF, 0x05C404E, 0x06000F5, 0x06730BF, 0x06710AE, 0x067212E, 0x068033F, 0x06C453F, 0x06D523F, 0x06F603F, 0x07003DF,
    0x0748A5F, 0x076A02E, 0x07791DF, 0x07802DF, 0x07E64DF, 0x07EEB5F, 0x07FF15F, 0x07FE1CE, 0x07F9B9F, 0x07F88CE, 0x07FD45F, 0x07FD14E,
    0x07FC59F, 0x0800002, 0x0880074, 0x08C44FF, 0x0900034, 0x09489DE, 0x09800DE, 0x09C01EE, 0x0A00054, 0x0A5115E, 0x0A8005E, 0x0AD119E,
    0x0AD47FF, 0x0B0009E, 0x0B4011E, 0x0B801FF, 0x0BC8AFF, 0x0BC801E, 0x0C00014, 0x0C620EE, 0x0C8016E, 0x0CC006E, 0x0D001AE, 0x0D620AE,
    0x0D68B7F, 0x0D8017F, 0x0DC467F, 0x0DC408E, 0x0E0000D, 0x0E6212E, 0x0E7102E, 0x0E8007F, 0x0EC44BF, 0x0ED51CE, 0x0EF63BF, 0x0F001BF,
    0x0F48ABF, 0x0F6A0CE, 0x0F7933F, 0x0F8003F, 0x0FEE14E, 0x0FE213F, 0x0FE884E, 0x0FF918E, 0x0FFC63F, 0x1000002, 0x1080074, 0x10C44DE,
    0x1100034, 0x11489FF, 0x118015E, 0x11C459E, 0x11CCBFF, 0x1200054, 0x125105E, 0x128000D, 0x12D557F, 0x12D449E, 0x12D511E, 0x130001E,
    0x13402FF, 0x13800FF, 0x13C8B7F, 0x13CC48E, 0x13DD1BF, 0x1400014, 0x146227F, 0x14801EE, 0x14C00EE, 0x150016E, 0x154006E, 0x158007F,
    0x15C8BBF, 0x15C81AE, 0x16000AE, 0x165112E, 0x16722BF, 0x16800BF, 0x16E202E, 0x16F11CE, 0x16F473F, 0x170013F, 0x1748BDF, 0x17480CE,
    0x178023F, 0x17FC54E, 0x17C444E, 0x17CC83F, 0x17DD18E, 0x17FE1DF, 0x1800003, 0x1880024, 0x18C45EE, 0x1900065, 0x1948A7F, 0x19800EE,
    0x19C442E, 0x19CCBFF, 0x1A000B5, 0x1A5116E, 0x1A80035, 0x1AD54D5, 0x1AD446E, 0x1AD51AE, 0x1B001FF, 0x1B512FF, 0x1B588FF, 0x1B8037F,
    0x1BD997F, 0x1BD90AE, 0x1BDCFBF, 0x1BDC52E, 0x1BDC87F, 0x1C00055, 0x1C6203F, 0x1C801CE, 0x1CC45BF, 0x1CE62BF, 0x1D000CE, 0x1D6214E,
    0x1D688BF, 0x1D8033F, 0x1DEC53F, 0x1DC463F, 0x1DCC84E, 0x1DEE3DF, 0x1E0018E, 0x1E5108E, 0x1E721DF, 0x1E802DF, 0x1EE64DF, 0x1EF555F,
    0x1EF450E, 0x1EF735F, 0x1EF500E, 0x1EF625F, 0x1F0005F, 0x1F7939F, 0x1F5109F, 0x1F721F6, 0x1F7899F, 0x1F8029F, 0x1FEA876, 0x1FEE71F,
    0x1FFF01F, 0x1FFE095, 0x1FF991F, 0x1FFD4F6, 0x1FFD015, 0x1FFCE1F, 0x1FFC4E5, 0x1FFC976, 0x2000002, 0x2080074, 0x20C45FF, 0x2100034,
    0x21488DE, 0x218015E, 0x21C89EE, 0x21CC7FF, 0x2200054, 0x22512FF, 0x228005E, 0x22C019E, 0x230009E, 0x234011E, 0x23800FF, 0x23D137F,
    0x23D001E, 0x2400014, 0x24620EE, 0x248008E, 0x24C03BF, 0x250000D, 0x256A97F, 0x256896E, 0x256A06E, 0x258027F, 0x25EC87F, 0x25C01AE,
    0x26000AE, 0x266212E, 0x26711BF, 0x26802BF, 0x26C443F, 0x26C402E, 0x27000BF, 0x27511CE, 0x27720CE, 0x2778B3F, 0x278013F, 0x27E663F,
    0x27E454E, 0x27DDBDF, 0x27DC84E, 0x27EE18E, 0x27FD1DF, 0x2800003, 0x28800D5, 0x28C47FF, 0x2900055, 0x29488EE, 0x298016E, 0x29CCEFF,
    0x29CC9CE, 0x29CC5FF, 0x2A00095, 0x2A510FF, 0x2A8006E, 0x2AD11AE, 0x2AD477F, 0x2B000AE, 0x2B4892E, 0x2B5917F, 0x2B8027F, 0x2BD9ABF,
    0x2BD902E, 0x2BDCC7F, 0x2BDCBBF, 0x2BDC5BF, 0x2C00015, 0x2C620CE, 0x2C80136, 0x2CE20BF, 0x2CE473F, 0x2D000E5, 0x2D6A94E, 0x2D6884E,
    0x2D6A18E, 0x2D8013F, 0x2DE643F, 0x2DE608E, 0x2DECE3F, 0x2DEC90E, 0x2DEC7DF, 0x2E0000E, 0x2E621F6, 0x2E711DF, 0x2E802DF, 0x2EE675F,
    0x2EE60F6, 0x2EF54DF, 0x2EF5176, 0x2EF455F, 0x2F0025F, 0x2F5985F, 0x2F7A99F, 0x2F78876, 0x2F7B39F, 0x2F7A1B6, 0x2F7929F, 0x2F8009F,
    0x2FDDE1F, 0x2FDD8B6, 0x2FDD71F, 0x2FFF11F, 0x2FFD065, 0x2FF641F, 0x2FFE9EF, 0x2FFE0A5, 0x2FFCFEF, 0x2FFC825, 0x2FFC436, 0x3000003,
    0x3080024, 0x30C441E, 0x3100065, 0x314886E, 0x31800D5, 0x31CCDEE, 0x31CC4EE, 0x31CC96E, 0x3200055, 0x32511FF, 0x32801AE, 0x32C44AE,
    0x32D53FF, 0x330012E, 0x3348AFF, 0x33590FF, 0x338037F, 0x33D9A7F, 0x33D902E, 0x33DCD7F, 0x33DC5B6, 0x33DCBBF, 0x3400095, 0x346207F,
    0x34801CE, 0x34C45BF, 0x34E62BF, 0x35000CE, 0x354894E, 0x356A0BF, 0x358033F, 0x35E663F, 0x35E444E, 0x35EE93F, 0x35EC98E, 0x35EE3DF,
    0x360008E, 0x367303F, 0x367210E, 0x36711DF, 0x36802DF, 0x36D559F, 0x36D500E, 0x36F20DF, 0x36F475F, 0x370015F, 0x3778A5F, 0x374885F,
    0x377B39F, 0x377A1F6, 0x377929F, 0x378009F, 0x37D98F6, 0x37FA976, 0x37FCC76, 0x37FC815, 0x37EE71F, 0x37FF0B6, 0x37FE036, 0x37FD51F,
    0x37FC4E5, 0x37FD136, 0x3800095, 0x388002E, 0x38C47FF, 0x39001CE, 0x39489FF, 0x39802FF, 0x39CCCFF, 0x39CCB7F, 0x39CC57F, 0x3A0027F,
    0x3A5107F, 0x3A802BF, 0x3AC44CE, 0x3AD53BF, 0x3B001BF, 0x3B4014E, 0x3B800BF, 0x3BD9B3F, 0x3BDCD3F, 0x3BDCA3F, 0x3BDD4DF, 0x3BDC44E,
    0x3BDD03F, 0x3C003DF, 0x3C621DF, 0x3C802DF, 0x3CC018E, 0x3D0029F, 0x3D4888E, 0x3D6A35F, 0x3D8015F, 0x3DE665F, 0x3DECC5F, 0x3DEC79F,
    0x3DEE99F, 0x3DEC90E, 0x3DEE09F, 0x3E0031F, 0x3E6211F, 0x3E7121F, 0x3E8001F, 0x3EE67EF, 0x3EF56EF, 0x3EF440E, 0x3EF71EF, 0x3EF51F6,
    0x3EF60EF, 0x3F0036F, 0x3F5996F, 0x3F7A86F, 0x3F788F6, 0x3F7B26F, 0x3F7A076, 0x3F793AF, 0x3F800AF, 0x3FFFC35, 0x3FFF5AF, 0x3FFDEAF,
    0x3FFD4D5, 0x3FFED2F, 0x3FFCC55, 0x3FFE576, 0x3FFC404, 0x3FFFB2F, 0x3FFD9B6, 0x3FFE815, 0x3FFC864, 0x3FFF0B6, 0x3FFE024, 0x3FFD044]

private const OtherRowCodes: [358] u32 = [
    0x0080003, 0x00C453E, 0x0100033, 0x01488BE, 0x018006D, 0x01C01DE, 0x0200013, 0x025103E, 0x02800AD, 0x02C015E, 0x030000D, 0x03403FF,
    0x03800FF, 0x03C00DE, 0x0400023, 0x046202D, 0x04800CD, 0x04C009E, 0x050004D, 0x056205E, 0x05689FF, 0x05802FF, 0x05C019E, 0x060008D,
    0x066211E, 0x067137F, 0x068007F, 0x06C001E, 0x070017F, 0x075127F, 0x07501EE, 0x07803BF, 0x07C45BF, 0x07C40EE, 0x0800001, 0x088002C,
    0x08C47FF, 0x090004C, 0x09488FF, 0x09800ED, 0x09C45FF, 0x09CCAFF, 0x0A0006D, 0x0A511BF, 0x0A8001E, 0x0AC037F, 0x0B0017F, 0x0B4027F,
    0x0B8007F, 0x0BC03BF, 0x0C0000C, 0x0C620BF, 0x0C8005E, 0x0CC02BF, 0x0D0019E, 0x0D4033F, 0x0D8013F, 0x0DC015F, 0x0E0009E, 0x0E4023F,
    0x0E8003F, 0x0EC03DF, 0x0F001DF, 0x0F402DF, 0x0F800DF, 0x0FD135F, 0x0FD011E, 0x1000001, 0x108004C, 0x10C47FF, 0x110000C, 0x114891E,
    0x11801EE, 0x11C89FF, 0x11CC4FF, 0x12000AD, 0x12512FF, 0x128001E, 0x12C037F, 0x130017F, 0x134027F, 0x138007F, 0x13C00BF, 0x140002D,
    0x14623BF, 0x14801BF, 0x14C02BF, 0x15000EE, 0x156ABDF, 0x156896E, 0x156A33F, 0x158013F, 0x15ECA3F, 0x15C003F, 0x160006E, 0x16401DF,
    0x16802DF, 0x16C00DF, 0x170035F, 0x175115F, 0x175025F, 0x178005F, 0x17D139F, 0x17D459F, 0x17DCA9F, 0x17FE09F, 0x1800002, 0x1880054,
    0x18C445E, 0x1900014, 0x194891E, 0x1980075, 0x19CCFFF, 0x19CC99E, 0x19CC49E, 0x1A000B5, 0x1A511FF, 0x1A8001E, 0x1AC45EE, 0x1AD50FF,
    0x1B000EE, 0x1B402FF, 0x1B8016E, 0x1BD117F, 0x1BD44F6, 0x1BDCB7F, 0x1C00035, 0x1C6227F, 0x1C8006E, 0x1CC01AE, 0x1D000AE, 0x1D4892E,
    0x1D6A07F, 0x1D8002E, 0x1DE21CE, 0x1DECCBF, 0x1DEC8CE, 0x1DEC7BF, 0x1E0014E, 0x1E4004E, 0x1E801BF, 0x1ED12BF, 0x1ED018E, 0x1F0033F,
    0x1F5113F, 0x1F7223F, 0x1F78B5F, 0x1F8008E, 0x1FD983F, 0x1FDCFDF, 0x1FFE9DF, 0x1FFC90E, 0x1FFE00E, 0x1FEA2DF, 0x1FFD4DF, 0x1FFC5F6,
    0x1FFD15F, 0x2000001, 0x208006D, 0x20C47FF, 0x21000AD, 0x21489FF, 0x21802FF, 0x21C037F, 0x220004C, 0x225111E, 0x228019E, 0x22C00FF,
    0x230009E, 0x234017F, 0x238027F, 0x23C02BF, 0x240000C, 0x246207F, 0x24803BF, 0x24C01BF, 0x25000EE, 0x25400BF, 0x258033F, 0x25C035F,
    0x260002D, 0x267313F, 0x267223F, 0x267103F, 0x26803DF, 0x26C01DF, 0x27002DF, 0x27488DF, 0x274801E, 0x278015F, 0x27C465F, 0x27CC85F,
    0x27CC1EE, 0x2800002, 0x28800F5, 0x28C45DE, 0x2900055, 0x29489FF, 0x29800DE, 0x29C005E, 0x2A00014, 0x2A5115E, 0x2A80075, 0x2AD119E,
    0x2AD47FF, 0x2B0009E, 0x2B4037F, 0x2B8011E, 0x2BC8AFF, 0x2BC80AE, 0x2C000B5, 0x2C6201E, 0x2C801EE, 0x2CC00FF, 0x2D000EE, 0x2D4016E,
    0x2D8006E, 0x2DC467F, 0x2DC41AE, 0x2E00035, 0x2E5112E, 0x2E7217F, 0x2E8002E, 0x2EC47BF, 0x2ED51CE, 0x2EF607F, 0x2F000CE, 0x2F48ABF,
    0x2F6A00E, 0x2F791BF, 0x2F800D5, 0x2FE64BF, 0x2FF573F, 0x2FFCC3F, 0x2FFC54E, 0x2FDD93F, 0x2FFF04E, 0x2FFD18E, 0x2FFEA3F, 0x2FFE08E,
    0x2FFC90E, 0x3000003, 0x3080014, 0x30C441E, 0x3100064, 0x31489EE, 0x31800EE, 0x31C886E, 0x31CC7FF, 0x3200024, 0x325116E, 0x3280055,
    0x32D11AE, 0x32D457F, 0x33000AE, 0x33489FF, 0x33592FF, 0x338012E, 0x33C894E, 0x33CC4FF, 0x33DD37F, 0x34000B5, 0x346202E, 0x34801CE,
    0x34C00CE, 0x3500035, 0x356A87F, 0x356884E, 0x356A27F, 0x3580076, 0x35ECBBF, 0x35C89BF, 0x35EA2BF, 0x35EC63F, 0x36000D5, 0x36730BF,
    0x367233F, 0x367113F, 0x368018E, 0x36F503F, 0x36D13DF, 0x36F21DF, 0x36F455F, 0x370008E, 0x37792DF, 0x37510DF, 0x377AB5F, 0x377A10E,
    0x377899F, 0x378000E, 0x37CCE5F, 0x37DD85F, 0x37FEB9F, 0x37FC9F6, 0x37EE69F, 0x37FF31F, 0x37FE0F6, 0x37FD49F, 0x37FD176, 0x37FC51F,
    0x3800024, 0x388019E, 0x38C449E, 0x390011E, 0x3948BFF, 0x398001E, 0x39C45FF, 0x39CCB7F, 0x3A0016E, 0x3A512FF, 0x3A800B5, 0x3AC45EE,
    0x3AD50FF, 0x3B000EE, 0x3B403BF, 0x3B80035, 0x3BDD17F, 0x3BD127F, 0x3BDCC7F, 0x3BDC46E, 0x3BDCABF, 0x3C001AE, 0x3C621BF, 0x3C800AE,
    0x3CC013F, 0x3D0012E, 0x3D4014E, 0x3D800D5, 0x3DEC4BF, 0x3DC473F, 0x3DCC82E, 0x3DEE3DF, 0x3E001CE, 0x3E400CE, 0x3E80065, 0x3EF463F,
    0x3EC443F, 0x3ED504E, 0x3EF60DF, 0x3F0018E, 0x3F789DF, 0x3F48ADF, 0x3F6A1F6, 0x3F7905F, 0x3F80003, 0x3FFFF5F, 0x3FFDD5F, 0x3FFEE5F,
    0x3FFCC8E, 0x3FDD90E, 0x3FFE80E, 0x3FFC855, 0x3FEE4F6, 0x3FFF076, 0x3FFE095, 0x3FFD576, 0x3FFC415, 0x3FFD0E5]

private const FirstRowTable = #run buildCodeTable(FirstRowCodes)
private const OtherRowTable = #run buildCodeTable(OtherRowCodes)

// The value and length of an exponent prefix, then the length of its suffix.
private struct ExponentPrefix
{
    value, length, suffix: u8
}

private const ExponentPrefixes: [8] ExponentPrefix = [
    {5, 3, 5}, {1, 1, 0}, {2, 2, 0}, {1, 1, 0}, {3, 3, 1}, {1, 1, 0}, {2, 2, 0}, {1, 1, 0}]

// Reads the exponents of a pair of quads. `coded` tells which quads have one.
#[Swag.Inline]
private func readExponents(vlc: *BackwardBits, firstRow, extended: bool, coded0, coded1: bool)->[2] u32
{
    var first, second: ExponentPrefix
    if coded0
    {
        first = ExponentPrefixes[vlc.value & 7]
        discard vlc.take(first.length)
    }

    if coded1
    {
        if firstRow and coded0 and not extended and first.length == 3
        {
            second.value = cast(u8, vlc.take(1) + 1)
        }
        else
        {
            second = ExponentPrefixes[vlc.value & 7]
            discard vlc.take(second.length)
        }
    }

    var result: [2] u32
    result[0] = first.value + vlc.take(first.suffix)
    result[1] = second.value + vlc.take(second.suffix)
    for ref exponent in result where (deref exponent) > 32
    {
        deref exponent += vlc.take(4) << 2
    }

    if extended
    {
        result[0] += 2
        result[1] += 2
    }

    return result
}

private struct HtRows
{
    exponents: [1028] u8     // Bit lengths of the samples above the current quads, after one empty column.
}

private func decodeCleanup!{T}(output: [..] T, block: *const HtBlock) fail
{
    let bytes = block.cleanup
    if bytes.count < 2
    {
        fail InvalidFormatError{"JPEG 2000 high-throughput block has no cleanup pass"}
    }

    let last   = bytes.count - 1
    let suffix = (cast(u64, bytes[last]) << 4) | (bytes[last - 1] & 15)
    if suffix < 2 or suffix > bytes.count or suffix > 4079
    {
        fail InvalidFormatError{"JPEG 2000 high-throughput block has invalid stream sizes"}
    }

    let start      = bytes.count - suffix
    let highest    = block.magnitudeBits - block.bitPlanes + 2
    let shift      = block.bitPlanes - 1
    let width      = cast(u64, block.width)
    let height     = cast(u64, block.height)
    var magnitudes = ForwardBits{bytes: bytes[until start], fill: 0xFF}
    var mel        = MelRuns{bytes: bytes[start until last]}
    var vlc        = BackwardBits{bytes: bytes[start until last - 1], value: bytes[last - 1] >> 4, count: 4, high: bytes[last - 1] >= 0x90}
    if (vlc.value & 7) == 7
    {
        vlc.value = 7
        vlc.count = 3
    }

    // Samples outside the block count as insignificant, with an empty column on the left.
    var rows: HtRows
    var y:    u64
    while y < height
    {
        let table: [..] const u16 = y ? OtherRowTable : FirstRowTable
        var x:       u64
        var pattern: u32     // Significance of the quad on the left.
        var corner:  u8 = rows.exponents[0]
        while x < width
        {
            vlc.refill()
            var codes: [2] u32
            for quad in 2_u64 where x + quad * 2 < width
            {
                var context: u32
                if y
                {
                    // The exponents start after the empty column.
                    let column = 1 + x + quad * 2
                    let before = quad ? rows.exponents[column - 1] : corner
                    context = cast(u32, (before | rows.exponents[column]) != 0) |
                              (cast(u32, (pattern & 12) != 0) << 1) |
                              (cast(u32, (rows.exponents[column + 1] | rows.exponents[column + 2]) != 0) << 2)
                }
                else
                {
                    context = cast(u32, (pattern & 3) != 0) | ((pattern >> 1) & 6)
                }

                pattern = 0
                if context or mel.event()
                {
                    let code = cast(u32, table[(context << 7) | cast(u32, vlc.value & 127)])
                    discard vlc.take(code & 7)
                    codes[quad] = code
                    pattern     = (code >> 4) & 15
                }
            }

            let coded0    = (codes[0] & 8) != 0
            let coded1    = (codes[1] & 8) != 0
            let extended  = not y and coded0 and coded1 and mel.event()
            let exponents = readExponents(ref vlc, not y, extended, coded0, coded1)
            for quad in 2_u64 where x + quad * 2 < width
            {
                let code        = codes[quad]
                let left        = x + quad * 2
                let column      = 1 + left
                let significant = (code >> 4) & 15
                var bound: u32  = 1
                if y and (significant & (significant - #wrap 1))
                {
                    let known = Math.max(Math.max(corner, rows.exponents[column]), Math.max(rows.exponents[column + 1], rows.exponents[column + 2]))
                    bound = Math.max(cast(u32, known), 2_u32) - 1
                }

                corner                     = rows.exponents[column + 1]
                rows.exponents[column]     = 0
                rows.exponents[column + 1] = 0
                if not significant
                {
                    continue
                }

                bound += exponents[quad]
                if bound > highest
                {
                    fail InvalidFormatError{"JPEG 2000 high-throughput block has an invalid magnitude"}
                }

                for sample in 4_u32 where significant & (1_u32 << sample)
                {
                    magnitudes.refill()
                    let bits  = bound - ((code >> (12 + sample)) & 1)
                    let value = (magnitudes.value & ((1_u64 << bits) - 1)) | (cast(u64, (code >> (8 + sample)) & 1) << bits)
                    magnitudes.skip(bits)
                    let sampleX = left + (sample >> 1)
                    let sampleY = y + (sample & 1)
                    if sample & 1
                    {
                        rows.exponents[column + (sample >> 1)] = cast(u8, Math.bitWidth(value | 1))
                    }

                    // The value is twice the magnitude plus the midpoint of its interval.
                    if sampleX < width and sampleY < height
                    {
                        let magnitude = cast(T, ((value | 1) + 2) << shift)
                        output[sampleY * width + sampleX] = (value & 1) ? -magnitude : magnitude
                    }
                }
            }

            x += 4
        }

        y += 2
    }
}

private const CleanupSample    = 1_u8
private const PropagatedSample = 2_u8

private func refineBlock!{T}(output: [..] T, block: *const HtBlock)
{
    let width  = cast(u64, block.width)
    let height = cast(u64, block.height)
    let stride = width + 2

    // One empty sample surrounds the block.
    var states: [6200] u8
    for y in height
    {
        let row = (y + 1) * stride + 1
        for x in width where output[y * width + x] != 0
        {
            states[row + x] = CleanupSample
        }
    }

    let half = cast(T, 1) << cast(u32, block.bitPlanes - 2)
    var bits = ForwardBits{bytes: block.refinement}
    var stripe: u64
    while stripe < height
    {
        let end = Math.min(stripe + 4, height)
        var left: u64
        while left < width
        {
            let right = Math.min(left + 4, width)
            var added: [16] u64
            var count: u64
            for x in left until right
            {
                for y in stripe until end
                {
                    let state = (y + 1) * stride + x + 1
                    if states[state]
                    {
                        continue
                    }

                    var near = states[state + 1] | states[state - 1] |
                               states[state - stride] | states[state - stride - 1] | states[state - stride + 1]
                    if not block.verticalCausal or y + 1 < stripe + 4
                    {
                        near |= states[state + stride - 1] | states[state + stride] | states[state + stride + 1]
                    }

                    if near and bits.bit()
                    {
                        states[state] = PropagatedSample
                        added[count] = y * width + x
                        count        += 1
                    }
                }
            }

            for index in added[until count]
            {
                output[index] = bits.bit() ? -3 * half : 3 * half
            }

            left = right
        }

        stripe = end
    }

    if block.passes < 3
    {
        return
    }

    var refinements = BackwardBits{bytes: block.refinement, high: true}
    stripe = 0
    while stripe < height
    {
        let end = Math.min(stripe + 4, height)
        for x in width
        {
            for y in stripe until end
            {
                if states[(y + 1) * stride + x + 1] == CleanupSample
                {
                    let value = ref output[y * width + x]
                    let step  = refinements.bit() ? half : -half
                    deref value += (deref value) < 0 ? -step : step
                }
            }
        }

        stripe = end
    }
}

// Writes signed raster-order coefficients in half-coefficient units, as `decodeBlock` does.
// `T` needs two bits more than the subband magnitudes.
internal func decodeHtBlock!{T}(output: [..] T, block: *const HtBlock) fail
{
    let samples = cast(u64, block.width) * block.height
    if not samples or
       block.width > 1024 or
       block.height > 1024 or
       samples > 4096 or
       samples != output.count
    {
        fail InvalidFormatError{"invalid JPEG 2000 code block geometry"}
    }

    if not block.bitPlanes or
       block.bitPlanes > block.magnitudeBits or
       block.magnitudeBits > #sizeof(T) * 8 - 2 or
       block.magnitudeBits > 48
    {
        fail UnsupportedFormatError{"unsupported JPEG 2000 high-throughput block precision"}
    }

    Slice.clear(output)
    try decodeCleanup!{T}(output, block)
    if block.passes > 1
    {
        if block.passes > 3 or block.bitPlanes < 2
        {
            fail InvalidFormatError{"JPEG 2000 high-throughput block has too many coding passes"}
        }

        refineBlock!{T}(output, block)
    }
}
