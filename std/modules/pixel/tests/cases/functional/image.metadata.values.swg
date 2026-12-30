#global #[Swag.StrictSafety]

#global private

using Swag, Core

const Packet = "<x:xmpmeta xmlns:x='adobe:ns:meta/'></x:xmpmeta>"

func number(bytes: *Array!{u8}, value, size: u32, little: bool)
{
    for i in size
    {
        bytes.add(cast(u8, (value >> (8 * (little ? i : size - 1 - i))) & 255))
    }
}

func entry(bytes: *Array!{u8}, tag, type, count, value: u32, little: bool)
{
    number(bytes, tag, 2, little)
    number(bytes, type, 2, little)
    number(bytes, count, 4, little)
    let isShort = type == 3
    number(bytes, value, isShort ? 2 : 4, little)
    number(bytes, 0, isShort ? 2 : 0, little)
}

// An EXIF block with an orientation, a density of 50 by 40 pixels per centimeter, an author, an
// exposure time, a comment, and a thumbnail directory.
func exifBlock(little: bool)->Array!{u8}
{
    const Values  = 86_u32
    const Photo   = 104_u32
    const Preview = 164_u32
    const Artist  = 200_u32
    const Comment = 208_u32
    const Thumb   = 222_u32
    var result: #returntype
    result.add(little ? 'I'_u8 : 'M'_u8)
    result.add(result[0])
    number(ref result, 42, 2, little)
    number(ref result, 8, 4, little)
    number(ref result, 6, 2, little)
    entry(ref result, 0x0112, 3, 1, 6, little)
    entry(ref result, 0x011A, 5, 1, Values, little)
    entry(ref result, 0x011B, 5, 1, Values + 8, little)
    entry(ref result, 0x0128, 3, 1, 3, little)
    entry(ref result, 0x013B, 2, 6, Artist, little)
    entry(ref result, 0x8769, 4, 1, Photo, little)
    number(ref result, Preview, 4, little)
    Swag.require(result.count == Values)
    for value in [100_u32, 2, 40, 1]
    {
        number(ref result, value, 4, little)
    }

    result.resize(Photo)
    number(ref result, 2, 2, little)
    entry(ref result, 0x829A, 5, 1, Photo + 32, little)
    entry(ref result, 0x9286, 7, 14, Comment, little)
    number(ref result, 0, 4, little)
    result.resize(Photo + 32)
    number(ref result, 1, 4, little)
    number(ref result, 125, 4, little)

    result.resize(Preview)
    number(ref result, 2, 2, little)
    entry(ref result, 0x0201, 4, 1, Thumb, little)
    entry(ref result, 0x0202, 4, 1, 5, little)
    number(ref result, 0, 4, little)
    result.resize(Artist)
    result.add(cast([..] const u8, "Me Too"))
    result[Artist + 5] = 0
    result.resize(Comment)
    result.add(cast([..] const u8, "UNICODE"))
    result.add(0)
    for unit in [0x65E5_u32, 'x', 0xE9]
    {
        number(ref result, unit, 2, little)
    }

    result.add([0xFF_u8, 0xD8, 1, 2, 3])
    Swag.require(result.count == 227)
    return result
}

func record(signature: u32, tag: string, value: [..] const u8)->ImageMetadata
{
    var result = ImageMetadata{signature: signature}
    result.tag = tag
    result.value.add(value)
    return result
}

func picture()->Image
{
    var result = Image.create(6, 4, .RGB8)
    for i in result.pixels.count
    {
        result.pixels[i] = cast(u8, 3 * i)
    }

    return result
}

func encoded(image: Image, name: string)->Array!{u8}
{
    var buffer = expect image.encode(name)
    return buffer.moveToArray()
}

func again(image: Image, name: string)->Image => expect Image.decode(name, encoded(image, name).toSlice(), {})

func requireNear(value, wanted: f64) => Swag.require(Math.abs(value - wanted) < 0.02)

func requireDensity(metadata: [..] const ImageMetadata, x, y: f64)
{
    let density = Metadata.densityOf(metadata)
    requireNear(density.x, x)
    requireNear(density.y, y)
}

// Each kind of record gives the density in pixels per inch.
#test
{
    Swag.require(not Metadata.densityOf([]).isKnown())
    requireDensity([record(0, "JFIF", [1, 1, 1, 0, 72, 1, 44, 0, 0])], 72, 300)
    requireDensity([record(0, "JFIF", [1, 1, 2, 0, 10, 0, 20, 0, 0])], 25.4, 50.8)
    requireDensity([record(0, "pHYs", [0, 0, 0x0B, 0x13, 0, 0, 0x2E, 0x23, 1])], 72, 300)
    requireDensity([record(1, "Exif", exifBlock(true).toSlice())], 127, 101.6)
    requireDensity([record(1, "Exif", exifBlock(false).toSlice())], 127, 101.6)

    // A ratio of the sides is not a density, and the next record can have one.
    Swag.require(not Metadata.densityOf([record(0, "JFIF", [1, 1, 0, 0, 1, 0, 1, 0, 0])]).isKnown())
    Swag.require(not Metadata.densityOf([record(0, "pHYs", [0, 0, 0, 1, 0, 0, 0, 1, 0])]).isKnown())
    requireDensity([record(0, "JFIF", [1, 1, 0, 0, 1, 0, 1, 0, 0]), record(1, "Exif", exifBlock(true).toSlice())], 127, 101.6)

    // The nearest value of a whole number returns that number.
    Swag.require(Metadata.densityOf([record(0, "pHYs", [0, 0, 0x0B, 0x13, 0, 0, 0x0B, 0x13, 1])]).x == 72)
}

// A new density replaces the ones that the records hold.
#test
{
    for little in [true, false]
    {
        var records: Array!{ImageMetadata}
        records.add(record(0, "pHYs", [0, 0, 0, 1, 0, 0, 0, 1, 1]))
        records.add(record(0, "JFIF", [1, 1, 1, 0, 72, 1, 44, 0, 0]))
        records.add(record(1, "Exif", exifBlock(little).toSlice()))
        Metadata.setDensity(ref records, {150, 90.5})
        Swag.require(records.count == 3)
        requireDensity(records.toSlice(), 150, 91)
        for ref one, index in records where not one.isTag("JFIF")
        {
            requireDensity(records.toSlice()[index until index + 1], 150, 90.5)
        }

        // The other fields stay.
        Swag.require(Exif.orientationOf(records.toSlice()) == 6)
        Swag.require(Metadata.textOf(records.toSlice(), .Author) == "Me To")
    }
}

// PNG texts, compressed or not, EXIF fields and comments answer to the same names.
#test
{
    var zlib:  Compress.ZLib
    let packed = expect zlib.compress(cast([..] const u8, "caf\u00E9"))
    var latin: Array!{u8}
    latin.add(cast([..] const u8, "Title"))
    latin.add([0_u8, 0])
    latin.add((expect zlib.compress([0x63_u8, 0xE9])).toSlice())
    var plain: Array!{u8}
    plain.add(cast([..] const u8, "Software"))
    plain.add([0_u8, 0, 0, 'e', 'n', 0, 'x', 0])
    plain.add(cast([..] const u8, "Swag"))
    var compressed: Array!{u8}
    compressed.add(cast([..] const u8, "Description"))
    compressed.add([0_u8, 1, 0, 0, 0])
    compressed.add(packed.toSlice())

    let records = [record(0, "zTXt", latin.toSlice()), record(0, "iTXt", plain.toSlice()), record(0, "iTXt", compressed.toSlice()),
                   record(0, "Copyright", [0xA9, 'x']), record(1, "Exif", exifBlock(false).toSlice())]
    Swag.require(Metadata.textOf(records, .Title) == "c\u00E9")
    Swag.require(Metadata.textOf(records, .Software) == "Swag")
    Swag.require(Metadata.textOf(records, .Description) == "caf\u00E9")
    Swag.require(Metadata.textOf(records, .Copyright) == "\u00A9x")
    Swag.require(Metadata.textOf(records, .Author) == "Me To")
    Swag.require(Metadata.textOf(records, .Comment) == "\u65E5x\u00E9")
    Swag.require(Metadata.textOf([], .Comment).isEmpty())
}

// The EXIF preview keeps its bytes, and a damaged location gives none.
#test
{
    for little in [true, false]
    {
        var records = [record(1, "Exif", exifBlock(little).toSlice())]
        Swag.require(Slice.equals(Metadata.thumbnailOf(records), [0xFF_u8, 0xD8, 1, 2, 3]))
        discard records[0].value.popBack()
        Swag.require(not Metadata.thumbnailOf(records).count)
    }

    Swag.require(not Metadata.thumbnailOf([]).count)
}

// The formats exchange the density, the fields, the packet and the profile, and the orientation is
// applied once, by the decoder or by the caller.
#test
{
    for little in [true, false]
    {
        for origin in ["a.jpg", "a.png", "a.webp", "a.tif", "a.jxl"]
        {
            var source = picture()
            source.metadata.add(record(1, "Exif", exifBlock(little).toSlice()))
            source.metadata.add(record(0, "XMP", cast([..] const u8, Packet)))
            source.metadata.add(record(0, "pHYs", [0, 0, 0x0B, 0x13, 0, 0, 0x2E, 0x23, 1]))
            let first = again(source, origin)
            for target in ["b.jpg", "b.png", "b.webp", "b.tif", "b.jxl"]
            {
                var last    = again(first, target)
                let records = last.metadata.toSlice()
                Swag.require(Metadata.textOf(records, .Author) == "Me To")
                Swag.require(Slice.equals(Metadata.xmpOf(records), cast([..] const u8, Packet)))
                var exposure: String
                for property in expect Exif.decodeMetadata(records) where property.tag == 0x829A
                {
                    exposure = property.value
                }

                Swag.require(exposure == "1/125")

                // WebP and JPEG XL have no density beside the one of EXIF.
                let isDirect = origin != "a.webp" and
                               origin != "a.jxl" and
                               target != "b.webp" and
                               target != "b.jxl"
                if isDirect
                {
                    requireDensity(records, 72, 300)
                }
                else
                {
                    Swag.require(Metadata.densityOf(records).isKnown())
                }

                last.orient(Exif.orientationOf(records))
                Swag.require(last.width == 4 and last.height == 6)
                Swag.require(Exif.orientationOf(last.metadata.toSlice()) == 1)
                if origin != "a.jpg" and target != "b.jpg"
                {
                    var upright = picture()
                    upright.orient(6)
                    Swag.require(Slice.equals(last.convertedTo(.RGB8).pixels.toSlice(), upright.pixels.toSlice()))
                }
            }
        }
    }
}

// A density without EXIF reaches every format that has a place for it.
#test
{
    for name in ["a.jpg", "a.png", "a.webp", "a.tif", "a.jxl", "a.bmp"]
    {
        var source = picture()
        Swag.require(not Metadata.densityOf(again(source, name).metadata.toSlice()).isKnown())
        Metadata.setDensity(ref source.metadata, {300, 150})
        requireDensity(again(source, name).metadata.toSlice(), 300, 150)
    }
}

// JPEG files keep comments, large profiles and unknown segments, and leave out a packet that exceeds a segment.
#test
{
    var source = picture()
    var profile: Array!{u8}
    profile.resize(140_000)
    for i in profile.count
    {
        profile[i] = cast(u8, (i / 251) & 255)
    }

    source.metadata.add(record(0, "Comment", cast([..] const u8, "one")))
    source.metadata.add(record(0, "Comment", cast([..] const u8, "two")))
    source.metadata.add(record(7, "Private", [0, 1, 2]))
    source.metadata.add(record(0, "ICC", profile.toSlice()))
    source.metadata.add(record(0, "XMP", profile.toSlice()))
    let first = again(source, "a.jpg")
    let bytes = encoded(first, "b.jpg")
    Swag.require(Slice.equals(encoded(source, "a.jpg").toSlice()[until 300], bytes.toSlice()[until 300]))
    let last = again(first, "c.jpg")
    var comments, segments, others: u32
    for ref one in last.metadata
    {
        comments += cast(u32, one.signature == 0 and one.isTag("Comment") and one.value.count == 3)
        segments += cast(u32, one.signature == 2 and one.isTag("ICC_PROFILE"))
        others   += cast(u32, one.signature == 7 and one.isTag("Private") and Slice.equals(one.toSlice(), [0_u8, 1, 2]))
    }

    Swag.require(comments == 2 and segments == 3 and others == 1)
    Swag.require(not Metadata.xmpOf(last.metadata.toSlice()).count)

    let tiff = again(last, "d.tif")
    for ref one in tiff.metadata where one.isTag("ICC")
    {
        segments = 0
        Swag.require(Slice.equals(one.toSlice(), profile.toSlice()))
    }

    Swag.require(not segments)
}

// Damaged EXIF blocks neither stop an encoder nor make it read beyond them.
#test
{
    let block = exifBlock(true)
    for i in block.count
    {
        for value in [0_u8, 0x7F, 0xFF]
        {
            var source  = picture()
            var damaged = block
            damaged[i] = value
            source.metadata.add(record(1, "Exif", damaged.toSlice()))
            discard Metadata.densityOf(source.metadata.toSlice())
            discard Metadata.textOf(source.metadata.toSlice(), .Comment)
            discard Metadata.thumbnailOf(source.metadata.toSlice())
            Metadata.setDensity(ref source.metadata, {72, 72})
            Swag.require(again(source, "a.tif").isValid())
        }
    }
}
