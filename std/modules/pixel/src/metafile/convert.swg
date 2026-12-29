#global #[Swag.StrictSafety]
#global namespace Metafile

using Core, Core.Errors

private const EncodedLimit = 256 * 1024 * 1024_u64

// The view box of a drawing has at least this many units along its longest side, so that coordinates with a few decimals stay
// precise.
private const ViewBoxSide = 1024.0_f64

// A thin line is as wide as on a picture of this many pixels.
private const LineReference = 640.0_f64

// What a metafile asks of the fonts, for a [[Pixel.Metafile.FaceResolver]].
//
// For a missing character, the resolver is called again with the next `attempt` until a face has the
// character or the resolver returns null.
public struct FaceRequest
{
    public
    {
        family:     string     // The wanted family, or an empty name when only `character` matters.
        bold:       bool
        italic:     bool
        fixedPitch: bool     // The family has letters of one width.
        character:  rune     // A character that the wanted family does not have, or 0.
        attempt:    u32      // How many faces were refused before for want of `character`.
    }
}

// Returns the face to draw some text with, or null to leave the text out.
//
// The face stays borrowed until the conversion returns.
public alias FaceResolver = maybe func(*const FaceRequest)->maybe *const TypeFace

// Decodes bytes of a Windows code page, or returns an empty text for bytes that it does not know.
//
// Code pages 42 and 43 stand for the Symbol and the Wingdings encodings. The bytes hold one
// character.
public alias TextDecoder = maybe func([..] const u8, u32)->String

// Selects the resources that [[Pixel.Metafile.convert]] draws text with.
public struct ConvertOptions
{
    public
    {
        typeFace:   FaceResolver     // Chooses the faces. Null looks among the installed fonts.
        decodeText: TextDecoder      // Reads text of code pages. Null reads Windows-1252 only.
    }
}

// A drawing converted by [[Pixel.Metafile.convert]].
public struct Conversion
{
    public
    {
        svg:     String           // An SVG document, which holds its letters as outlines.
        size:    Math.Vector2     // The size that the file states, in pixels of 1/96 inch.
        omitted: Omission         // What the drawing leaves out or simplifies.
        empty:   bool             // The file draws nothing.
    }
}

// Returns whether some bytes start as a WMF or an EMF file.
public func isMetafile(bytes: [..] const u8)->bool
{
    if isEmf(bytes)
    {
        return true
    }

    var reader = RecordReader{bytes}
    if reader.readU32() == PlaceableKey
    {
        return true
    }

    // A plain header has its type, its size in words and a version.
    reader.at = 0
    let kind    = reader.readU16()
    let words   = reader.readU16()
    let version = reader.readU16()
    return not reader.short and
           (kind == 1 or kind == 2) and
           words == 9 and
           (version == 0x0100 or version == 0x0300)
}

// Returns the size that a WMF or an EMF file states, in pixels of 1/96 inch.
//
// A WMF file without a placeable header has only proportions, and its longest side counts 400
// pixels. Fails when the file states no size.
public func naturalSize(bytes: [..] const u8)->Math.Vector2 fail
{
    const Longest = 1_000_000.0_f64

    let size = isEmf(bytes) ? emfSize(bytes) : wmfSize(bytes)
    if not (size.x > 0 and size.y > 0 and size.x <= Longest and size.y <= Longest)
    {
        fail InvalidFormatError{"metafile states no valid size"}
    }

    return {cast(f32, size.x), cast(f32, size.y)}
}

// Converts a WMF or an EMF file to an SVG document that [[Pixel.Svg.Drawing.parse]] draws.
//
// Reads placeable and plain WMF files, EMF files, and the EMF+ records of an EMF file. A file that
// holds a picture twice is drawn from its EMF+ records when they are complete, and from the EMF ones
// otherwise. A damaged file gives what comes before the damage, and [[Pixel.Metafile.Conversion.omitted]]
// states it. Nothing outside `bytes` is read. Fails when `bytes` is not a metafile or states no size.
public func convert(bytes: [..] const u8, options: ConvertOptions = {})->Conversion fail
    where waits
{
    if not isMetafile(bytes)
    {
        fail InvalidFormatError{"data is not a WMF or an EMF file"}
    }

    if bytes.count > EncodedLimit
    {
        fail UnsupportedFormatError{"metafile exceeds the encoded byte limit"}
    }

    let size    = try naturalSize(bytes)
    let longest = cast(f64, Math.max(size.x, size.y))
    let scale   = Math.max(ViewBoxSide / longest, 1.0)
    let width   = size.x * scale
    let height  = size.y * scale
    var device: Device
    device.canvas = Canvas.create(width, height, Math.max(longest / LineReference, 0.75) * scale)

    // A program that plays a small picture larger still draws its thin lines one device pixel wide.
    device.canvas.thinnest = Math.max(longest / LineReference, 0.35) * scale
    device.typeFace        = options.typeFace
    device.decodeText      = options.decodeText
    device.placement       = {m11: width, m22: height}
    device.whole           = device.canvas.wholeClip()
    device.state.clip      = device.whole
    playMetafile(ref device, bytes)

    var result = Conversion{size: size}
    result.svg     = device.canvas.finish(size.x, size.y)
    result.omitted = device.canvas.omitted
    result.empty   = not device.canvas.body.count
    return result
}

// Plays a metafile over the place of a device.
internal func playMetafile(device: *Device, bytes: [..] const u8)
    where ends device.canvas
    where ends device.fallbacks
    where ends device.fonts
    where ends device.objects
    where ends device.palette
    where ends device.path.points
    where ends device.path.verbs
    where ends device.saved
    where ends device.state
    where waits
    where waits
{
    if not isEmf(bytes)
    {
        let copy = readEnhancedCopy(bytes)
        if isWholeEmf(copy.toSlice())
        {
            playEnhanced(device, copy.toSlice())
        }
        else
        {
            playWmf(device, bytes)
        }

        return
    }

    if not isWholeEmf(bytes)
    {
        // A damaged file can still hold its picture as a WMF file.
        let plain = windowsCopy(bytes)
        if plain.count
        {
            device.leaveOut(.Damage)
            playWmf(device, plain)
            return
        }
    }

    playEnhanced(device, bytes)
}

private func playEnhanced(device: *Device, enhanced: [..] const u8)
    where ends device.canvas
    where ends device.fallbacks
    where ends device.fonts
    where ends device.objects
    where ends device.palette
    where ends device.path.points
    where ends device.path.verbs
    where ends device.saved
    where ends device.state
{
    let content = inspectPlus(enhanced)
    if not content.present or (content.dual and not content.complete)
    {
        playEmf(device, enhanced)
        return
    }

    var plus = PlusPlayer.create()
    playEmf(device, enhanced, ref plus)
}
