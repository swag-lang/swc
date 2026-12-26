//! Format: Adobe Photoshop document decoder.
//! Role: This file describes the channels of a composite beyond its colors, and mixes the inks of a multichannel document.
//
#global #[Swag.StrictSafety]
#global namespace Psd

using Core, Core.Errors, Core.Math

// Image resources that describe the extra channels, in channel order.
private const AlphaNamesId       = 1006_u16
private const DisplayInfoId      = 1007_u16     // Integer colors, one padded record for each channel.
private const UnicodeNamesId     = 1045_u16
private const AlphaIdentifiersId = 1053_u16
private const DisplayInfoWideId  = 1077_u16     // The same records after a version, without padding.

// Color models of a channel record.
private const ColorRgb  = 0
private const ColorHsb  = 1
private const ColorCmyk = 2
private const ColorLab  = 7
private const ColorGray = 8

// What the color of a channel record stands for.
private const UseMasked = 1
private const UseInk    = 2

// Reads the colors that the document gives to its extra channels.
struct ChannelResources
{
    #[Swag.View]
    names: [..] const u8 = []     // Unicode names.

    #[Swag.View]
    shortNames: [..] const u8 = []     // Length-prefixed names of older documents.

    #[Swag.View]
    identifiers: [..] const u8 = []     // Four bytes for each channel; zero names the merged transparency.

    #[Swag.View]
    displays: [..] const u8 = []

    displaySize: u64 = 14
}

impl ChannelResources
{
    func find(resources: [..] const u8)->ChannelResources
    {
        var result: #returntype
        result.names       = findResource(resources, UnicodeNamesId) orelse []
        result.shortNames  = findResource(resources, AlphaNamesId) orelse []
        result.identifiers = findResource(resources, AlphaIdentifiersId) orelse []
        result.displays    = findResource(resources, DisplayInfoId) orelse []
        let wide = findResource(resources, DisplayInfoWideId) orelse []
        if wide.count > 4
        {
            result.displays    = wide[4 to]
            result.displaySize = 13
        }

        return result
    }

    // Tells what the first extra channel is by its name, for a document without layers.
    mtd const firstPlane()->ExtraPlane
    {
        const Transparency = "Transparency"
        if .identifiers.count >= 4
        {
            return Math.readBigEndian!{u32}(.identifiers, 0) ? .Selection : .Unnamed
        }

        let name = .shortName(0)
        return name and cast(string, name) != Transparency ? .Selection : .Unnamed
    }

    private mtd const shortName(index: u32)->maybe [..] const u8
    {
        var rest = .shortNames
        for index
        {
            if not rest.count or rest.count - 1 < rest[0]
            {
                return null
            }

            rest = rest[cast(u64, rest[0]) + 1 to]
        }

        return rest.count and rest[0] and rest.count - 1 >= rest[0] ? rest[1 until cast(u64, rest[0]) + 1] : null
    }

    private mtd const unicodeName(index: u32)->String
    {
        var rest = .names
        for skipped in index + 1
        {
            if rest.count < 4
            {
                break
            }

            let bytes = cast(u64, Math.readBigEndian!{u32}(rest, 0)) * 2
            if bytes > rest.count - 4
            {
                break
            }

            if skipped == index
            {
                return readUnicode(rest[4 until 4 + bytes])
            }

            rest = rest[4 + bytes to]
        }

        return ""
    }

    private mtd const name(index: u32)->String
    {
        let wide = .unicodeName(index)
        if wide.count
        {
            return wide
        }

        let short = .shortName(index)
        return short ? String.from(cast(string, short)) : ""
    }

    // Fills the name, the color and the role of the extra channel `index`.
    mtd const describe(index: u32, inks: maybe *const Icc.Transform, frame: *ImageFrameInfo)
        where ends frame.name
    {
        let offset = cast(u64, index) * .displaySize
        if .displays.count < 13 or offset > .displays.count - 13
        {
            frame.name = .name(index)
            return
        }

        let record = .displays[offset until offset + 13]
        let state  = ref frame.channelState
        state.color    = readDisplayColor(record, inks)
        state.opacity  = Math.min(cast(f32, Math.readBigEndian!{u16}(record, 10)) / 100, 1)
        state.isInk    = record[12] == UseInk
        state.isMasked = record[12] == UseMasked
        frame.name     = .name(index)
    }
}

// Converts the color of a channel record. An unknown color book gives black.
private func readDisplayColor(record: [..] const u8, inks: maybe *const Icc.Transform)->Color
{
    let words = [Math.readBigEndian!{u16}(record, 2), Math.readBigEndian!{u16}(record, 4),
                 Math.readBigEndian!{u16}(record, 6), Math.readBigEndian!{u16}(record, 8)]
    const FullScale = 65535_f32
    switch Math.readBigEndian!{u16}(record, 0)
    {
    case ColorRgb:
        return Color.fromRgbF32(cast(f32, words[0]) / FullScale, cast(f32, words[1]) / FullScale, cast(f32, words[2]) / FullScale)

    case ColorHsb:
        let saturation = cast(f32, words[1]) / FullScale
        let value      = cast(f32, words[2]) / FullScale
        let lightness  = value * (1 - saturation / 2)
        let range      = Math.min(lightness, 1 - lightness)
        return Color.fromHsl(cast(f32, words[0]) / FullScale, range > 0 ? (value - lightness) / range : 0, lightness)

    case ColorCmyk:

        // Full scale is bare paper, as in the samples.
        var amounts: [4] f32
        for ref amount, index in amounts
        {
            deref amount = 1 - cast(f32, words[index]) / FullScale
        }

        if inks
        {
            return linearColor(inks.toLinearSrgb(amounts))
        }

        let light = 1 - amounts[3]
        return Color.fromRgbF32((1 - amounts[0]) * light, (1 - amounts[1]) * light, (1 - amounts[2]) * light)

    case ColorLab:
        let a = cast(f32, cast #bit(s16, words[1])) / 100
        let b = cast(f32, cast #bit(s16, words[2])) / 100
        return linearColor(Icc.labToLinearSrgb(cast(f32, Math.min(words[0], 10000_u16)) / 100, a, b))

    case ColorGray:
        let gray = Math.min(cast(f32, words[0]) / 10000, 1)
        return Color.fromRgbF32(gray, gray, gray)
    }

    return Color.fromRgb(0, 0, 0)
}

private func linearColor(light: Math.Vector3)->Color =>
    Color.fromRgb(linearToSrgbByte(light.x), linearToSrgbByte(light.y), linearToSrgbByte(light.z))

// One ink of a multichannel document, in encoded sRGB.
struct Ink
{
    color:   Math.Vector3
    opacity: f32
}

// Prints the inks over white paper, one after the other. Full samples are bare paper.
//
// An opaque ink hides the ones below it, and a clear one filters their light.
private func storeInkRow!{T}(destination: [..] u8, rows: [..] [..] const u8, inks: [..] const Ink, width: u64)
{
    const FullScale = T == u16 ? 65535_f32 : 255_f32
    for x in width
    {
        var paper = Math.Vector3{1, 1, 1}
        for ink, index in inks
        {
            let amount = 1 - cast(f32, readSample!{T}(rows[index], x)) / FullScale
            if amount
            {
                let print = ink.color * ink.opacity + paper * ink.color * (1 - ink.opacity)
                paper = paper * (1 - amount) + print * amount
            }
        }

        let pixel = destination[x * 3 * #sizeof(T) until (x + 1) * 3 * #sizeof(T)]
        Slice.storeAt(pixel, 0, cast(T, paper.x * FullScale + 0.5))
        Slice.storeAt(pixel, #sizeof(T), cast(T, paper.y * FullScale + 0.5))
        Slice.storeAt(pixel, 2 * #sizeof(T), cast(T, paper.z * FullScale + 0.5))
    }
}

// Shows a multichannel document as its inks. Without any ink, the first channel is a gray picture.
func storeInks(image: *Image, layout: ColorLayout, planes: [..] Plane, channels: ChannelResources) fail
{
    var inks:   Array!{Ink}
    var chosen: Array!{Plane}
    for ref plane, index in planes
    {
        var frame: ImageFrameInfo
        frame.channelState = defaultInk(cast(u32, index))
        channels.describe(cast(u32, index), null, ref frame)
        let state = ref frame.channelState
        if state.isInk
        {
            let color = state.color
            inks.add({{cast(f32, color.r) / 255, cast(f32, color.g) / 255, cast(f32, color.b) / 255}, state.opacity})
            chosen.add(deref plane)
        }
    }

    if not inks.count
    {
        inks.add({{0, 0, 0}, 1})
        chosen.add(planes[0])
    }

    var scratch: Array!{u8}
    scratch.resizeUninitialized(layout.rowBytes(cast(u64, image.width)) * chosen.count)
    try storeInkRows(image, ref layout, chosen.toSlice(), inks.toSlice(), scratch.toSlice())
}

// Prints every row of the planes. `unpacked` has room for one row of each plane.
private func storeInkRows(image: *Image, layout: *const ColorLayout, chosen: [..] Plane, inks: [..] const Ink, unpacked: [..] u8) fail
{
    let width    = cast(u64, image.width)
    let height   = cast(u64, image.height)
    let stride   = cast(u64, image.rowStride)
    let rowBytes = layout.rowBytes(width)
    var rows: Array!{[..] const u8}
    rows.reserve(chosen.count)
    for y in height
    {
        rows.clear()
        for ref plane, index in chosen
        {
            rows.add(try plane.readRow(y, unpacked[index * rowBytes until (index + 1) * rowBytes]))
        }

        let target = image.pixels[(height - y - 1) * stride until (height - y) * stride]
        if layout.depth == 8
        {
            storeInkRow!{u8}(target, rows.toSlice(), inks, width)
        }
        else
        {
            storeInkRow!{u16}(target, rows.toSlice(), inks, width)
        }
    }
}

// The inks of a document that does not describe them, in printing order.
func defaultInk(index: u32)->ImageChannelState
{
    const Colors = [Color.fromRgb(0, 255, 255), Color.fromRgb(255, 0, 255), Color.fromRgb(255, 255, 0)]
    return {isInk: true, opacity: 0, color: index < Colors.count ? Colors[index] : Color.fromRgb(0, 0, 0)}
}
