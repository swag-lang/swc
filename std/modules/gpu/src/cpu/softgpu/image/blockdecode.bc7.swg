#global #[Swag.StrictSafety]
#global namespace SoftGpu.Image
#global internal

using Core

// BC7 decoder (Direct3D 11 BPTC, mode 0 to 7).
//
// A block starts with a unary mode, then the partition, rotation and index selection fields, the
// endpoints (all red, then green, then blue, then alpha), the endpoint P bits, and the indices. The
// first index of every subset, its anchor, drops its top bit. Mode 8 and later is reserved and
// decodes to transparent black.

const Bc7Partition2: [64] u32 = [
    0xCCCC, 0x8888, 0xEEEE, 0xECC8, 0xC880, 0xFEEC, 0xFEC8, 0xEC80,
    0xC800, 0xFFEC, 0xFE80, 0xE800, 0xFFE8, 0xFF00, 0xFFF0, 0xF000,
    0xF710, 0x008E, 0x7100, 0x08CE, 0x008C, 0x7310, 0x3100, 0x8CCE,
    0x088C, 0x3110, 0x6666, 0x366C, 0x17E8, 0x0FF0, 0x718E, 0x399C,
    0xAAAA, 0xF0F0, 0x5A5A, 0x33CC, 0x3C3C, 0x55AA, 0x9696, 0xA55A,
    0x73CE, 0x13C8, 0x324C, 0x3BDC, 0x6996, 0xC33C, 0x9966, 0x0660,
    0x0272, 0x04E4, 0x4E40, 0x2720, 0xC936, 0x936C, 0x39C6, 0x639C,
    0x9336, 0x9CC6, 0x817E, 0xE718, 0xCCF0, 0x0FCC, 0x7744, 0xEE22]

const Bc7Anchor2: [64] u32 = [
    15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15,
    15, 2, 8, 2, 2, 8, 8, 15, 2, 8, 2, 2, 8, 8, 2, 2,
    15, 15, 6, 8, 2, 8, 15, 15, 2, 8, 2, 2, 2, 15, 15, 6,
    6, 2, 6, 8, 15, 15, 2, 2, 15, 15, 15, 15, 15, 2, 2, 15]

const Bc7Partition3: [64] u32 = [
    0xAA685050, 0x6A5A5040, 0x5A5A4200, 0x5450A0A8,
    0xA5A50000, 0xA0A05050, 0x5555A0A0, 0x5A5A5050,
    0xAA550000, 0xAA555500, 0xAAAA5500, 0x90909090,
    0x94949494, 0xA4A4A4A4, 0xA9A59450, 0x2A0A4250,
    0xA5945040, 0x0A425054, 0xA5A5A500, 0x55A0A0A0,
    0xA8A85454, 0x6A6A4040, 0xA4A45000, 0x1A1A0500,
    0x0050A4A4, 0xAAA59090, 0x14696914, 0x69691400,
    0xA08585A0, 0xAA821414, 0x50A4A450, 0x6A5A0200,
    0xA9A58000, 0x5090A0A8, 0xA8A09050, 0x24242424,
    0x00AA5500, 0x24924924, 0x24499224, 0x50A50A50,
    0x500AA550, 0xAAAA4444, 0x66660000, 0xA5A0A5A0,
    0x50A050A0, 0x69286928, 0x44AAAA44, 0x66666600,
    0xAA444444, 0x54A854A8, 0x95809580, 0x96969600,
    0xA85454A8, 0x80959580, 0xAA141414, 0x96960000,
    0xAAAA1414, 0xA05050A0, 0xA0A5A5A0, 0x96000000,
    0x40804080, 0xA9A8A9A8, 0xAAAAAA44, 0x2A4A5254]

const Bc7Anchor3: [128] u32 = [
    3, 3, 15, 15, 8, 3, 15, 15, 8, 8, 6, 6, 6, 5, 3, 3,
    3, 3, 8, 15, 3, 3, 6, 10, 5, 8, 8, 6, 8, 5, 15, 15,
    8, 15, 3, 5, 6, 10, 8, 15, 15, 3, 15, 5, 15, 15, 15, 15,
    3, 15, 5, 5, 5, 8, 5, 10, 5, 10, 8, 13, 15, 12, 3, 3,
    15, 8, 8, 3, 15, 15, 3, 8, 15, 15, 15, 15, 15, 15, 15, 8,
    15, 8, 15, 3, 15, 8, 15, 8, 3, 15, 6, 10, 15, 15, 10, 8,
    15, 3, 15, 10, 10, 8, 9, 10, 6, 15, 8, 15, 3, 6, 6, 8,
    15, 3, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 3, 15, 15, 8]

// Number of subsets, partition bits, rotation bits, index selection bits, color bits, alpha bits,
// per-endpoint P bits, shared P bits, bits of the first index set, bits of the second, per mode.
const Bc7Modes: [8, 10] u32 = [
    [3, 4, 0, 0, 4, 0, 1, 0, 3, 0],
    [2, 6, 0, 0, 6, 0, 0, 1, 3, 0],
    [3, 6, 0, 0, 5, 0, 0, 0, 2, 0],
    [2, 6, 0, 0, 7, 0, 1, 0, 2, 0],
    [1, 0, 2, 1, 5, 6, 0, 0, 2, 3],
    [1, 0, 2, 0, 7, 8, 0, 0, 2, 2],
    [1, 0, 0, 0, 7, 7, 1, 0, 4, 0],
    [2, 6, 0, 0, 5, 5, 1, 0, 2, 0]]

const Bc7Weights2: [4] u32  = [0, 21, 43, 64]
const Bc7Weights3: [8] u32  = [0, 9, 18, 27, 37, 46, 55, 64]
const Bc7Weights4: [16] u32 = [0, 4, 9, 13, 17, 21, 26, 30, 34, 38, 43, 47, 51, 55, 60, 64]

// Reads `count` bits starting at bit `position`, the lowest bit of the block first.
func readBits(block: [..] const u8, position, count: u32)->u32
{
    var result = 0_u32
    for bit in count
    {
        let at = position + cast(u32, bit)
        result |= ((cast(u32, block[at >> 3]) >> (at & 7)) & 1) << cast(u32, bit)
    }

    return result
}

func bc7Weight(bits, index: u32)->u32
{
    switch bits
    {
    case 2:  return Bc7Weights2[index]
    case 3:  return Bc7Weights3[index]
    default: return Bc7Weights4[index]
    }
}

// Widens a quantized value to eight bits by replicating its top bits into the vacated low bits.
func bc7Expand(value, bits: u32)->u32
{
    let shifted = value << (8 - bits)
    return shifted | (shifted >> bits)
}

func decodeBc7(block: [..] const u8, srgb: bool, texels: [..] Math.Vector4)
{
    var position = 0_u32
    var mode     = 0_u32
    while mode < 8 and readBits(block, position, 1) == 0
    {
        mode     += 1
        position += 1
    }

    if mode == 8
    {
        for index in 16
        {
            texels[index] = {0, 0, 0, 0}
        }

        return
    }

    position += 1

    let subsets       = Bc7Modes[mode, 0]
    let partitionBits = Bc7Modes[mode, 1]
    let rotationBits  = Bc7Modes[mode, 2]
    let selectionBits = Bc7Modes[mode, 3]
    let colorBits     = Bc7Modes[mode, 4]
    let alphaBits     = Bc7Modes[mode, 5]
    let endpointP     = Bc7Modes[mode, 6]
    let sharedP       = Bc7Modes[mode, 7]
    let bits0         = Bc7Modes[mode, 8]
    let bits1         = Bc7Modes[mode, 9]
    let pBits         = endpointP != 0 ? endpointP : sharedP

    let partition = readBits(block, position, partitionBits)
    position += partitionBits
    let rotation = readBits(block, position, rotationBits)
    position += rotationBits
    let selection = readBits(block, position, selectionBits)
    position += selectionBits

    // Endpoints, indexed [channel, subset * 2 + end].
    var endpoints: [4, 6] u32
    let used = subsets * 2
    for channel in 3
    {
        for slot in used
        {
            endpoints[channel, slot] = readBits(block, position, colorBits) << pBits
            position += colorBits
        }
    }

    if alphaBits != 0
    {
        for slot in used
        {
            endpoints[3, slot] = readBits(block, position, alphaBits) << pBits
            position += alphaBits
        }
    }
    else
    {
        for slot in used
        {
            endpoints[3, slot] = 255
        }
    }

    if pBits != 0
    {
        for subset in subsets
        {
            let first = readBits(block, position, pBits)
            position += pBits
            var second = first
            if sharedP == 0
            {
                second   = readBits(block, position, pBits)
                position += pBits
            }

            for channel in 4
            {
                if channel == 3 and alphaBits == 0
                {
                    continue
                }

                endpoints[channel, subset * 2]     |= first
                endpoints[channel, subset * 2 + 1] |= second
            }
        }
    }

    for subset in subsets
    {
        for end in 2
        {
            let slot = subset * 2 + end
            for channel in 3
            {
                endpoints[channel, slot] = bc7Expand(endpoints[channel, slot], colorBits + pBits)
            }

            if alphaBits != 0
            {
                endpoints[3, slot] = bc7Expand(endpoints[3, slot], alphaBits + pBits)
            }
        }
    }

    let hasSecond = bits1 != 0
    var offset0   = position
    var offset1   = position + subsets * (16 * bits0 - 1)
    for index in 16
    {
        let texel  = cast(u32, index)
        var subset = 0_u32
        var anchor = 0_u32
        if subsets == 2
        {
            subset = (Bc7Partition2[partition] >> texel) & 1
            anchor = subset != 0 ? Bc7Anchor2[partition] : 0
        }
        else if subsets == 3
        {
            subset = (Bc7Partition3[partition] >> (2 * texel)) & 3
            anchor = subset != 0 ? Bc7Anchor3[(subset - 1) * 64 + partition] : 0
        }

        let isAnchor = texel == anchor ? 1_u32 : 0_u32
        let count0   = bits0 - isAnchor
        let index0   = readBits(block, offset0, count0)
        offset0 += count0
        var index1 = index0
        var count1 = bits0
        if hasSecond
        {
            count1  = bits1 - isAnchor
            index1  = readBits(block, offset1, count1)
            offset1 += count1
        }

        // The selected set blends color; the other one blends alpha.
        var colorWeight = bc7Weight(bits0, index0)
        var alphaWeight = bc7Weight(hasSecond ? bits1 : bits0, index1)
        if selection != 0
        {
            colorWeight = bc7Weight(bits1, index1)
            alphaWeight = bc7Weight(bits0, index0)
        }

        let low   = subset * 2
        let high  = low + 1
        var r     = (endpoints[0, low] * (64 - colorWeight) + endpoints[0, high] * colorWeight + 32) >> 6
        var g     = (endpoints[1, low] * (64 - colorWeight) + endpoints[1, high] * colorWeight + 32) >> 6
        var b     = (endpoints[2, low] * (64 - colorWeight) + endpoints[2, high] * colorWeight + 32) >> 6
        var a     = (endpoints[3, low] * (64 - alphaWeight) + endpoints[3, high] * alphaWeight + 32) >> 6
        let alpha = a
        switch rotation
        {
        case 1:
            a = r
            r = alpha

        case 2:
            a = g
            g = alpha

        case 3:
            a = b
            b = alpha

        default:
            break
        }

        put8(texels, texel, r, g, b, a, srgb)
    }
}
