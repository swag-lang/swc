//! Groups OpenEXR channels into images: the colors of each layer or view, luminance and chroma
//! triplets, and every remaining channel by itself.
//
#global namespace Exr

using Core, Core.Errors

const UintSamples  = 0_u32
const HalfSamples  = 1_u32
const FloatSamples = 2_u32

// Member slots of a channel group. A group of one plain channel uses the luminance slot.
const RedMember        = 0_u64
const GreenMember      = 1_u64
const BlueMember       = 2_u64
const AlphaMember      = 3_u64
const LumaMember       = 4_u64
const RedChromaMember  = 5_u64
const BlueChromaMember = 6_u64
const GroupMembers     = 7_u64
const NoChannel        = Swag.U32.Max

enum GroupKind
{
    Color      // Three channels, with optional alpha.
    Gray       // One channel, with optional alpha.
    Chroma     // Luminance with two color differences, with optional alpha.
}

struct ChannelGroup
{
    name:        string = ""     // Layer, view or channel name; empty for the default layer.
    kind:        GroupKind
    members:     [GroupMembers] u32     // Channel indices, or `NoChannel`.
    planeBytes:  [GroupMembers] u64     // Row offsets at width one, including all preceding planes.
    halfMask:    u8
    hasIntegers: bool
    xSampling, ySampling: u32     // Shared by the channels that set the image dimensions.
    pixelFormat: PixelFormat
}

private const LayerSlots = GroupMembers + 2
private const XSlot      = GroupMembers
private const ZSlot      = GroupMembers + 1

private struct Layer
{
    prefix:  string
    members: [LayerSlots] u32
}

private func memberSlot(suffix: string)->u64
{
    switch suffix
    {
    case "R":  return RedMember
    case "G":  return GreenMember
    case "B":  return BlueMember
    case "A":  return AlphaMember
    case "Y":  return LumaMember
    case "RY": return RedChromaMember
    case "BY": return BlueChromaMember
    case "X":  return XSlot
    case "Z":  return ZSlot
    default:   return LayerSlots
    }
}

func sharesSampling(channels: [..] const Channel, first, second: u64)->bool
{
    return channels[first].xSampling == channels[second].xSampling and channels[first].ySampling == channels[second].ySampling
}

private func hasSampling(channel: Channel, factor: u32)->bool => channel.xSampling == factor and channel.ySampling == factor

// Selects the members of the image a layer holds, or returns false when it only has separate planes.
private func composeLayer(channels: [..] const Channel, layer: *const Layer, group: *ChannelGroup)->bool
{
    let slots = layer.members
    var alphaPeer: u32
    for slot in GroupMembers
    {
        group.members[slot] = NoChannel
    }

    let red   = slots[RedMember]
    let green = slots[GreenMember]
    let blue  = slots[BlueMember]
    let luma  = slots[LumaMember]
    if red != NoChannel and
       green != NoChannel and
       blue != NoChannel and
       sharesSampling(channels, red, green) and
       sharesSampling(channels, red, blue)
    {
        group.kind                 = .Color
        group.members[RedMember]   = red
        group.members[GreenMember] = green
        group.members[BlueMember]  = blue
        alphaPeer                  = red
    }
    else if luma == NoChannel
    {
        return false
    }
    else if slots[XSlot] != NoChannel and
            slots[ZSlot] != NoChannel and
            sharesSampling(channels, luma, slots[XSlot]) and
            sharesSampling(channels, luma, slots[ZSlot])
    {
        // Normals, positions and similar vectors name their components X, Y and Z.
        group.kind                 = .Color
        group.members[RedMember]   = slots[XSlot]
        group.members[GreenMember] = luma
        group.members[BlueMember]  = slots[ZSlot]
        alphaPeer                  = luma
    }
    else
    {
        let redChroma  = slots[RedChromaMember]
        let blueChroma = slots[BlueChromaMember]
        group.kind = .Gray
        group.members[LumaMember] = luma
        alphaPeer  = luma
        if redChroma != NoChannel and
           blueChroma != NoChannel and
           hasSampling(channels[luma], 1) and
           sharesSampling(channels, redChroma, blueChroma) and
           (hasSampling(channels[redChroma], 1) or hasSampling(channels[redChroma], 2))
        {
            group.kind = .Chroma
            group.members[RedChromaMember]  = redChroma
            group.members[BlueChromaMember] = blueChroma
        }
    }

    let alpha = slots[AlphaMember]
    if alpha != NoChannel and sharesSampling(channels, alpha, alphaPeer)
    {
        group.members[AlphaMember] = alpha
    }

    group.xSampling = channels[alphaPeer].xSampling
    group.ySampling = channels[alphaPeer].ySampling
    return true
}

private func finishGroup(channels: [..] const Channel, planeBytes: [..] const u64, group: *ChannelGroup)
{
    group.halfMask    = 0
    group.hasIntegers = false
    var allHalf = true
    for slot in GroupMembers
    {
        group.planeBytes[slot] = 0
        let member = group.members[slot]
        if member == NoChannel
        {
            continue
        }

        let type = channels[member].pixelType
        group.planeBytes[slot] = planeBytes[member]
        group.hasIntegers      = group.hasIntegers or type == UintSamples
        allHalf = allHalf and type == HalfSamples
        if type == HalfSamples
        {
            group.halfMask |= 1_u8 << cast(u8, slot)
        }
    }

    let alpha = group.members[AlphaMember] != NoChannel
    if group.kind == .Gray
    {
        let half  = alpha ? PixelFormat.GrayAlphaF16 : PixelFormat.GrayF16
        let float = alpha ? PixelFormat.GrayAlphaF32 : PixelFormat.GrayF32
        group.pixelFormat = allHalf ? half : float
        return
    }

    let half  = alpha ? PixelFormat.RGBAF16 : PixelFormat.RGBF16
    let float = alpha ? PixelFormat.RGBAF32 : PixelFormat.RGBF32
    group.pixelFormat = allHalf ? half : float
}

// Lists the default layer first, then the other layers with colors, then every separate channel,
// each in file order. The result has at least one group.
func groupChannels(channels: [..] const Channel)->Array!{ChannelGroup}
{
    var planeBytes: Array!{u64}
    planeBytes.reserve(channels.count)
    var layers: Array!{Layer}
    var known:  HashTable!{string, u64}
    var offset: u64
    for index in channels.count
    {
        let name  = channels[index].name
        var start = name.count
        while start and name[start - 1] != '.'
        {
            start -= 1
        }

        let prefix = cast(string, Swag.makeSlice(name.buffer, start))
        var slot   = layers.count
        if let found = known.tryFind(prefix)
        {
            slot = found.value
        }
        else
        {
            known.add(prefix, slot)
            var layer: Layer = {prefix: prefix}
            for member in LayerSlots
            {
                layer.members[member] = NoChannel
            }

            layers.add(layer)
        }

        let member = memberSlot(cast(string, Swag.makeSlice(name.buffer + start, name.count - start)))
        if member < LayerSlots
        {
            layers[slot].members[member] = cast(u32, index)
        }

        planeBytes.add(offset)
        offset += channels[index].pixelType == HalfSamples ? 2 : 4
    }

    var result: #returntype
    var used:   Array!{bool}
    used.resize(channels.count)
    Memory.clear(used.storage(), used.count)
    for pass in 2
    {
        for ref layer in layers where (layer.prefix.count == 0) == (pass == 0)
        {
            var group: ChannelGroup = {}
            if not composeLayer(channels, layer, ref group)
            {
                continue
            }

            group.name = layer.prefix.count ? cast(string, layer.prefix[until layer.prefix.count - 1]) : ""
            finishGroup(channels, planeBytes.toSlice(), ref group)
            for member in group.members where member != NoChannel
            {
                used[member] = true
            }

            result.add(group)
        }
    }

    for index in channels.count where not used[index]
    {
        var group: ChannelGroup = {}
        for slot in GroupMembers
        {
            group.members[slot] = NoChannel
        }

        group.name      = channels[index].name
        group.kind      = .Gray
        group.members[LumaMember] = cast(u32, index)
        group.xSampling = channels[index].xSampling
        group.ySampling = channels[index].ySampling
        finishGroup(channels, planeBytes.toSlice(), ref group)
        result.add(group)
    }

    return result
}
