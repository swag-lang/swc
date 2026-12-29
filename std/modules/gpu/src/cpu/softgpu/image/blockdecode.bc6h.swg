#global #[Swag.StrictSafety]
#global namespace SoftGpu.Image
#global internal

using Core

// BC6H decoder (Direct3D 11 BPTC, half-float RGB), following the Direct3D 11.3 functional spec.
//
// The mode is the first two bits, extended by three more when the second is set. Each of the
// fourteen defined modes scatters its bits over twelve endpoint words, indexed channel * 4 + element
// with the elements named w, x, y, z in the specification (the two endpoints of each subset).
// `Bc6hFields` lists, per mode, the scatter as `count << 10 | shift << 4 | target`, ending at a zero.
// A reserved mode decodes to black with an alpha of zero. Alpha of every other block is one.

const Bc6hFields: [32, 25] u32 = [
    [1094, 1098, 1099, 10240, 10244, 10248, 5121, 1095, 4102, 5125, 1035, 4103, 5129, 1051, 4106, 5122, 1067, 5123, 1083, 0, 0, 0, 0, 0, 0],
    [1110, 1095, 1111, 7168, 1035, 1051, 1098, 7172, 1114, 1067, 1094, 7176, 1083, 1115, 1099, 6145, 4102, 6149, 4103, 6153, 4106, 6146, 6147, 0, 0],
    [10240, 10244, 10248, 5121, 1184, 4102, 4101, 1188, 1035, 4103, 4105, 1192, 1051, 4106, 5122, 1067, 5123, 1083, 0, 0, 0, 0, 0, 0, 0],
    [10240, 10244, 10248, 10241, 10245, 10249, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    [10240, 10244, 10248, 4097, 1184, 1095, 4102, 5125, 1188, 4103, 4105, 1192, 1051, 4106, 4098, 1035, 1067, 4099, 1094, 1083, 0, 0, 0, 0, 0],
    [10240, 10244, 10248, 9217, 1184, 9221, 1188, 9225, 1192, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    [10240, 10244, 10248, 4097, 1184, 1098, 4102, 4101, 1188, 1035, 4103, 5129, 1192, 4106, 4098, 1051, 1067, 4099, 1099, 1083, 0, 0, 0, 0, 0],
    [10240, 10244, 10248, 8193, 1200, 1184, 8197, 1204, 1188, 8201, 1208, 1192, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    [9216, 1098, 9220, 1094, 9224, 1099, 5121, 1095, 4102, 5125, 1035, 4103, 5129, 1051, 4106, 5122, 1067, 5123, 1083, 0, 0, 0, 0, 0, 0],
    [10240, 10244, 10248, 4097, 1264, 1248, 1232, 1216, 1200, 1184, 4101, 1268, 1252, 1236, 1220, 1204, 1188, 4105, 1272, 1256, 1240, 1224, 1208, 1192, 0],
    [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    [8192, 1095, 1098, 8196, 1067, 1094, 8200, 1083, 1099, 6145, 4102, 5125, 1035, 4103, 5129, 1051, 4106, 6146, 6147, 0, 0, 0, 0, 0, 0],
    [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    [8192, 1035, 1098, 8196, 1110, 1094, 8200, 1111, 1099, 5121, 1095, 4102, 6149, 4103, 5129, 1051, 4106, 5122, 1067, 5123, 1083, 0, 0, 0, 0],
    [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    [8192, 1051, 1098, 8196, 1114, 1094, 8200, 1115, 1099, 5121, 1095, 4102, 5125, 1035, 4103, 6153, 4106, 5122, 1067, 5123, 1083, 0, 0, 0, 0],
    [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    [6144, 1095, 1035, 1051, 1098, 6148, 1110, 1114, 1067, 1094, 6152, 1111, 1083, 1115, 1099, 6145, 4102, 6149, 4103, 6153, 4106, 6146, 6147, 0, 0],
    [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]]

// Transformed flag, partition flag, endpoint bits, then the red, green and blue delta bits.
const Bc6hModes: [32, 6] u32 = [
    [1, 5, 10, 5, 5, 5],
    [1, 5, 7, 6, 6, 6],
    [1, 5, 11, 5, 4, 4],
    [0, 0, 10, 10, 10, 10],
    [0, 0, 0, 0, 0, 0],
    [0, 0, 0, 0, 0, 0],
    [1, 5, 11, 4, 5, 4],
    [1, 0, 11, 9, 9, 9],
    [0, 0, 0, 0, 0, 0],
    [0, 0, 0, 0, 0, 0],
    [1, 5, 11, 4, 4, 5],
    [1, 0, 12, 8, 8, 8],
    [0, 0, 0, 0, 0, 0],
    [0, 0, 0, 0, 0, 0],
    [1, 5, 9, 5, 5, 5],
    [1, 0, 16, 4, 4, 4],
    [0, 0, 0, 0, 0, 0],
    [0, 0, 0, 0, 0, 0],
    [1, 5, 8, 6, 5, 5],
    [0, 0, 0, 0, 0, 0],
    [0, 0, 0, 0, 0, 0],
    [0, 0, 0, 0, 0, 0],
    [1, 5, 8, 5, 6, 5],
    [0, 0, 0, 0, 0, 0],
    [0, 0, 0, 0, 0, 0],
    [0, 0, 0, 0, 0, 0],
    [1, 5, 8, 5, 5, 6],
    [0, 0, 0, 0, 0, 0],
    [0, 0, 0, 0, 0, 0],
    [0, 0, 0, 0, 0, 0],
    [0, 5, 6, 6, 6, 6],
    [0, 0, 0, 0, 0, 0]]

// Extends the low `bits` bits of `value` as a two's complement number.
func signExtend(value: s32, bits: u32)->s32
{
    if bits == 0 or bits >= 32
    {
        return value
    }

    let shift = 32 - bits
    return (value << shift) >> shift
}

// Widens a quantized endpoint to the 16-bit range the interpolation works in.
func bc6hUnquantize(value: s32, signed: bool, bits: u32)->s32
{
    if signed
    {
        if bits >= 16
        {
            return value
        }

        let negative  = value < 0
        var magnitude = negative ? -value : value
        if magnitude == 0
        {
            return 0
        }

        if magnitude >= (1 << (bits - 1)) - 1
        {
            magnitude = 0x7FFF
        }
        else
        {
            magnitude = ((magnitude << 15) + 0x4000) >> (bits - 1)
        }

        return negative ? -magnitude : magnitude
    }

    if bits >= 15
    {
        return value
    }

    if value == 0
    {
        return 0
    }

    if value == (1 << bits) - 1
    {
        return 0xFFFF
    }

    return ((value << 15) + 0x4000) >> (bits - 1)
}

// Turns an interpolated value into the bit pattern of a half-float.
func bc6hFinish(value: s32, signed: bool)->u32
{
    if signed
    {
        if value < 0
        {
            return cast(u32, ((-value) * 31) >> 5) | 0x8000
        }

        return cast(u32, (value * 31) >> 5)
    }

    return cast(u32, (value * 31) >> 6)
}

func decodeBc6h(block: [..] const u8, signed: bool, texels: [..] Math.Vector4)
{
    var position = 2_u32
    var mode     = readBits(block, 0, 2)
    if mode & 2 != 0
    {
        mode     |= readBits(block, 2, 3) << 2
        position = 5
    }

    let endpointBits = Bc6hModes[mode, 2]
    if endpointBits == 0
    {
        for index in 16
        {
            texels[index] = {0, 0, 0, 0}
        }

        return
    }

    // The twelve endpoint words, scattered from the block by the mode's field list.
    var words: [12] u32
    for field in 0 until 25
    {
        let entry = Bc6hFields[mode, field]
        if entry == 0
        {
            break
        }

        let count  = entry >> 10
        let shift  = (entry >> 4) & 63
        let target = entry & 15
        words[target] |= readBits(block, position, count) << shift
        position      += count
    }

    let transformed = Bc6hModes[mode, 0] != 0
    let partitioned = Bc6hModes[mode, 1] != 0
    let subsets     = partitioned ? 2_u32 : 1_u32
    let mask        = (1 << endpointBits) - 1

    var endpoints: [3, 4] s32
    for channel in 3
    {
        let deltaBits = Bc6hModes[mode, 3 + channel]
        var base      = cast(s32, words[channel * 4])
        if signed
        {
            base = signExtend(base, endpointBits)
        }

        endpoints[channel, 0] = base
        for slot in 1 until subsets * 2
        {
            var value = cast(s32, words[channel * 4 + slot])
            if signed or transformed
            {
                value = signExtend(value, deltaBits)
            }

            if transformed
            {
                value = (value + base) & mask
                if signed
                {
                    value = signExtend(value, endpointBits)
                }
            }

            endpoints[channel, slot] = value
        }

        for slot in subsets * 2
        {
            endpoints[channel, slot] = bc6hUnquantize(endpoints[channel, slot], signed, endpointBits)
        }
    }

    var partition = 0_u32
    var indexBits = 4_u32
    if partitioned
    {
        partition = readBits(block, position, 5)
        position  += 5
        indexBits = 3
    }

    for index in 16
    {
        let texel  = cast(u32, index)
        var subset = 0_u32
        var anchor = 0_u32
        if partitioned
        {
            subset = (Bc7Partition2[partition] >> texel) & 1
            anchor = subset != 0 ? Bc7Anchor2[partition] : 0
        }

        let count    = texel == anchor ? indexBits - 1 : indexBits
        let selector = readBits(block, position, count)
        position += count
        let weight = cast(s32, bc7Weight(indexBits, selector))

        let low = subset * 2
        var channels: [3] f32
        for channel in 3
        {
            let blended = (endpoints[channel, low] * (64 - weight) + endpoints[channel, low + 1] * weight + 32) >> 6
            channels[channel] = halfToFloat(bc6hFinish(blended, signed))
        }

        texels[index] = {channels[0], channels[1], channels[2], 1}
    }
}
