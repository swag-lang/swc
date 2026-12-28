#global #[Swag.StrictSafety]

//! Role: Gives the metadata records of every format one vocabulary.

#global public
#global namespace Metadata

using Swag, Core, Core.Errors, Core.Math

// Pixels per inch along both axes. Both are zero when the density is unknown.
struct Density
{
    public
    {
        x: f64
        y: f64
    }
}

impl Density
{
    // Tells whether both values are positive.
    mtd const isKnown()->bool => .x > 0 and .y > 0
}

// Names a text that several formats store.
enum TextField
{
    Title           // Short name of the picture.
    Description     // What the picture shows.
    Author          // Who made the picture.
    Copyright       // Copyright notice.
    Software        // Program that wrote the picture.
    Comment         // Any other text.
}

internal const JpegXmpTag = "http://ns.adobe.com/xap/1.0/"

private
{
    const MetersPerInch = 0.0254
    const JfifTag       = "JFIF"
    const DensityTag    = "pHYs"
    const PngXmpKeyword = "XML:com.adobe.xmp"
    const MaxTextBytes  = 1024_u64 * 1024

    // The PNG names of the texts, in the order of `TextField`.
    const Keywords = ["Title", "Description", "Author", "Copyright", "Software", "Comment"]
}

// Returns the density that the records give, which is unknown when they give none.
//
// JPEG JFIF headers come first, then PNG `pHYs` records, which other decoders use for the same
// purpose, then EXIF. A PNG density counts pixels per meter, so one within its rounding of a whole
// number per inch returns that number.
func densityOf(metadata: [..] const ImageMetadata)->Density
{
    for ref record in metadata where record.signature == 0 and record.isTag(JfifTag) and record.value.count >= 7
    {
        // The unit follows the two bytes of the version: 1 per inch, and 2 per centimeter.
        let bytes = record.value.toSlice()
        let x     = cast(f64, Math.readBigEndian!{u16}(bytes, 3))
        let y     = cast(f64, Math.readBigEndian!{u16}(bytes, 5))
        if (bytes[2] == 1 or bytes[2] == 2) and x > 0 and y > 0
        {
            let scale = bytes[2] == 1 ? 1.0 : 2.54
            return Density{x * scale, y * scale}
        }
    }

    for ref record in metadata where isDensityRecord(record) and record.value[8] == 1
    {
        let x = Math.readBigEndian!{u32}(record.value.toSlice(), 0)
        let y = Math.readBigEndian!{u32}(record.value.toSlice(), 4)
        if x and y
        {
            return Density{perInch(x), perInch(y)}
        }
    }

    return exifDensity(Exif.Fields.ofMetadata(metadata))
}

// Replaces the density of the records. Both values must be positive.
//
// Adds a PNG `pHYs` record, which the encoders translate, and updates the JFIF and EXIF records
// that hold a density already.
func setDensity(metadata: *Array!{ImageMetadata}, density: Density)
    where ends metadata
{
    Swag.assert(density.isKnown(), "image density must be positive")
    for i in reversed(metadata.count) where isDensityRecord(ref (deref metadata)[i])
    {
        metadata.removeAtOrdered(i)
    }

    for ref record in deref metadata
    {
        if record.signature == 0 and record.isTag(JfifTag) and record.value.count >= 7
        {
            writeJfifDensity(record.value.toSlice()[2 until 7], density)
        }
        else if record.signature == 1 and record.isTag("Exif")
        {
            updateExifDensity(record, density)
        }
    }

    metadata.add(densityRecord(density))
}

// Returns a text of the picture in UTF-8, or an empty string when the records do not hold it.
//
// Reads the PNG text of the matching keyword, compressed or not, then the EXIF fields. A JPEG
// comment is a `Comment`. An XMP packet is not searched; see [[Metadata.xmpOf]].
func textOf(metadata: [..] const ImageMetadata, field: TextField)->String
{
    let keyword = Keywords[cast(u32, field)]
    for ref record in metadata where record.signature == 0
    {
        if record.isTag(keyword)
        {
            return readText(record.toSlice())
        }

        let isInternational = record.isTag("iTXt")
        if (isInternational or record.isTag("zTXt")) and Slice.equals(record.value.toSlice()[until keywordCount(record)], cast([..] const u8, keyword))
        {
            return isInternational ? internationalText(record) : compressedText(record.value.toSlice()[keywordCount(record) to])
        }
    }

    let fields = Exif.Fields.ofMetadata(metadata)
    var tag: u32
    switch field
    {
    case .Title:       return {}
    case .Description: tag = Exif.TagDescription
    case .Author:      tag = Exif.TagArtist
    case .Copyright:   tag = Exif.TagCopyright
    case .Software:    tag = Exif.TagSoftware
    case .Comment:     return exifComment(ref fields)
    }

    let found = fields.find(tag)
    return found and found.type == 2 ? readText(found.bytes.toSlice()) : String{}
}

// Returns the XMP packet of the picture, or an empty slice. The result borrows `metadata`.
func xmpOf(metadata: [..] const ImageMetadata)->[..] const u8
{
    for ref record in metadata where isXmp(record)
    {
        return record.toSlice()
    }

    return []
}

// Returns the JPEG file that EXIF stores as a preview of the picture, or an empty slice.
//
// The preview has the orientation of the stored pixels. The result borrows `metadata`.
func thumbnailOf(metadata: [..] const ImageMetadata)->[..] const u8
{
    let layout = catch Tiff.FileLayout.parse(Exif.recordOf(metadata)) { return [] }
    let second = catch layout.nextDirectory(layout.firstDirectory) { return [] }
    let table  = catch layout.entries(second) { return [] }
    var offset, count: u64
    for i in second ? table.count / layout.entrySize() : 0_u64
    {
        let entry = table.buffer + i * layout.entrySize()
        let tag   = cast(u32, Tiff.rd16(entry, layout.littleEndian))
        if tag == Exif.TagThumbnail or tag == Exif.TagThumbnailBytes
        {
            let values = catch layout.readValues(entry) { return [] }
            if values.count and tag == Exif.TagThumbnail
            {
                offset = values.read(0)
            }
            else if values.count
            {
                count = values.read(0)
            }
        }
    }

    let result = catch layout.view(offset, count) { return [] }
    return result.count > 2 and result[0] == 0xFF and result[1] == 0xD8 ? result : []
}

// Returns the ICC profile of the samples, whose JPEG segments are joined, or nothing.
internal func profileOf(metadata: [..] const ImageMetadata)->Array!{u8}
{
    for ref record in metadata where record.signature == 0 and record.isTag("ICC") and record.value.count
    {
        return record.value
    }

    return catch Icc.profileBytes(metadata) orelse {}
}

internal func isDensityRecord(record: *const ImageMetadata)->bool =>
    record.signature == 0 and record.isTag(DensityTag) and record.value.count == 9

internal func isXmp(record: *const ImageMetadata)->bool =>
    (record.signature == 0 and record.isTag("XMP")) or (record.signature == 1 and record.isTag(JpegXmpTag))

internal func isJfif(record: *const ImageMetadata)->bool =>
    record.signature == 0 and record.isTag(JfifTag) and record.value.count >= 7

// Returns a density in pixels per meter.
internal func perMeter(density: Density)->[2] u32
{
    func round(value: f64)->u32 => cast(u32, Math.clamp(Math.round(value / MetersPerInch), 1.0, cast(f64, Swag.S32.Max)))
    return [round(density.x), round(density.y)]
}

internal func densityRecord(density: Density)->ImageMetadata
{
    let meters = perMeter(density)
    return meterRecord(meters[0], meters[1])
}

internal func meterRecord(x, y: u32)->ImageMetadata
{
    var result: #returntype
    result.tag = DensityTag
    result.value.resize(9)
    Math.writeBigEndian!{u32}(result.value.toSlice(), 0, x)
    Math.writeBigEndian!{u32}(result.value.toSlice(), 4, y)
    result.value[8] = 1
    return result
}

internal func xmpRecord(packet: [..] const u8)->ImageMetadata
{
    var result: #returntype
    result.tag = "XMP"
    result.value.add(packet)
    return result
}

// Writes the unit and the two densities of a JFIF header.
internal func writeJfifDensity(output: [..] u8, density: Density)
{
    // Whole numbers per centimeter are the other exact form.
    let metric   = density.x / 2.54
    let height   = density.y / 2.54
    let isWhole  = Math.round(density.x) == density.x and Math.round(density.y) == density.y
    let isMetric = not isWhole and
                   Math.abs(Math.round(metric) - metric) < 0.01 and
                   Math.abs(Math.round(height) - height) < 0.01
    output[0] = isMetric ? 2 : 1
    Math.writeBigEndian!{u16}(output, 1, cast(u16, Math.clamp(Math.round(isMetric ? metric : density.x), 1.0, 65535.0)))
    Math.writeBigEndian!{u16}(output, 3, cast(u16, Math.clamp(Math.round(isMetric ? height : density.y), 1.0, 65535.0)))
}

// Writes the payload of a PNG `iTXt` chunk that holds an XMP packet.
internal func internationalXmp(packet: [..] const u8)->Array!{u8}
{
    var result: #returntype
    result.reserve(PngXmpKeyword.count + 5 + packet.count)
    result.add(cast([..] const u8, PngXmpKeyword))
    result.add([0_u8, 0, 0, 0, 0])     // No compression, language, or translated keyword.
    result.add(packet)
    return result
}

// Returns the XMP packet of a PNG `iTXt` payload, or nothing when it holds another text.
internal func internationalPacket(payload: [..] const u8)->Array!{u8}
{
    let keyword = cast([..] const u8, PngXmpKeyword)
    if payload.count <= keyword.count or
       not Slice.equals(payload[until keyword.count], keyword) or
       payload[keyword.count]
    {
        return {}
    }

    return internationalBytes(payload)
}

private
{
    func perInch(perMeter: u32)->f64
    {
        let result = cast(f64, perMeter) * MetersPerInch
        let whole  = Math.round(result)
        return whole > 0 and Math.abs(whole / MetersPerInch - cast(f64, perMeter)) < 1 ? whole : result
    }

    func exifDensity(fields: Exif.Fields)->Density
    {
        func rational(field: maybe *const Exif.Field)->f64
        {
            if not field or field.type != 5
            {
                return 0
            }

            let bottom = Math.readLittleEndian!{u32}(field.bytes.toSlice(), 4)
            return bottom ? cast(f64, Math.readLittleEndian!{u32}(field.bytes.toSlice(), 0)) / cast(f64, bottom) : 0.0
        }

        let unit  = fields.find(Exif.TagResolutionUnit)
        let code  = unit and unit.type == 3 ? unit.bytes[0] : 2_u8
        let scale = code == 2 ? 1.0 : code == 3 ? 2.54 : 0.0
        let x     = rational(fields.find(Exif.TagResolutionX)) * scale
        let y     = rational(fields.find(Exif.TagResolutionY)) * scale
        if x > 0 and y > 0
        {
            return Density{x, y}
        }

        return {}
    }

    // Changes the values in place, which keeps the offsets of the block.
    func updateExifDensity(record: *ImageMetadata, density: Density)
    {
        let block  = Exif.blockOf(record)
        let start  = record.value.count - block.count
        let layout = catch Tiff.FileLayout.parse(block)
        {
            return
        }
        let table  = catch layout.entries(layout.firstDirectory)
        {
            return
        }
        for i in table.count / layout.entrySize()
        {
            let at    = table.buffer + i * layout.entrySize()
            let tag   = cast(u32, Tiff.rd16(at, layout.littleEndian))
            let entry = layout.readEntry(at)
            var words: [2] u32
            var size  = 4_u32
            if tag == Exif.TagResolutionUnit and entry.type == 3
            {
                words[0] = 2
                size     = 2
            }
            else if (tag == Exif.TagResolutionX or tag == Exif.TagResolutionY) and entry.type == 5
            {
                words = Exif.rationalOf(tag == Exif.TagResolutionX ? density.x : density.y)
            }
            else
            {
                continue
            }

            let field  = catch layout.fieldBytes(entry.first(), size == 2 ? 2 : 8) { continue }
            let target = record.value.toSlice()[start + cast(u64, field.buffer - block.buffer) to]
            for byte in field.count
            {
                let shift = (layout.littleEndian ? byte % size : size - 1 - byte % size) * 8
                target[byte] = cast(u8, (words[byte / size] >> cast(u32, shift)) & 255)
            }
        }
    }

    // Texts are Latin-1 or UTF-8, and only the bytes tell.
    func readText(bytes: [..] const u8)->String
    {
        var text = bytes
        for byte, i in bytes where byte == 0
        {
            text = bytes[until i]
            break
        }

        var result: String
        if Utf8.isValid(text)
        {
            result.append(cast(string, text))
            return result
        }

        for byte in text
        {
            result.append(cast(rune, byte))
        }

        return result
    }

    // The bytes of the keyword that starts a `zTXt` or `iTXt` payload.
    func keywordCount(record: *const ImageMetadata)->u64
    {
        let at = Slice.findLinear(record.toSlice(), 0_u8)
        return at < record.value.count ? at : 0_u64
    }

    func inflate(bytes: [..] const u8)->Array!{u8}
    {
        var zlib: Compress.ZLib
        return catch zlib.decompress(bytes, maxOutputSize: MaxTextBytes) orelse {}
    }

    func compressedText(bytes: [..] const u8)->String
    {
        // The end of the keyword and a zero, the only compression method.
        return bytes.count > 2 and not bytes[1] ? readText(inflate(bytes[2 to]).toSlice()) : String{}
    }

    func internationalText(record: *const ImageMetadata)->String => readText(internationalBytes(record.toSlice()).toSlice())

    // The keyword, the compression flag and method, the language and the translated keyword precede the text.
    func internationalBytes(payload: [..] const u8)->Array!{u8}
    {
        let flag = Slice.findLinear(payload, 0_u8)
        if flag >= payload.count or payload.count - flag < 5
        {
            return {}
        }

        let isPacked = payload[flag + 1] != 0
        var rest     = payload[flag + 3 to]
        for _ in 2
        {
            let end = Slice.findLinear(rest, 0_u8)
            if end >= rest.count
            {
                return {}
            }

            rest = rest[end + 1 to]
        }

        if isPacked
        {
            return inflate(rest)
        }

        var result: #returntype
        result.add(rest)
        return result
    }

    // The first eight bytes name the characters of the comment.
    func exifComment(fields: *const Exif.Fields)->String
    {
        let found = fields.find(Exif.TagUserComment)
        if not found or found.bytes.count <= 8
        {
            return {}
        }

        let text = found.bytes.toSlice()[8 to]
        if found.bytes[0] == 'U'
        {
            var units: Array!{u16}
            for i in text.count / 2
            {
                let first  = cast(u16, text[2 * i])
                let second = cast(u16, text[2 * i + 1])
                units.add(fields.littleEndian ? (second << 8) | first : (first << 8) | second)
            }

            return Utf8.fromUtf16(units.toSlice()[until Utf16.lengthUntilZero(units.toSlice())])
        }

        return found.bytes[0] == 'A' or not found.bytes[0] ? readText(text) : String{}
    }
}
