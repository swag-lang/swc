//! Role: Copies the descriptive fields of EXIF and TIFF directories between files.

#global namespace Exif
#global private
#global #[Swag.StrictSafety]

using Swag, Core, Core.Errors, Core.Math

internal
{
    const TagDescription    = 0x010E_u32
    const TagOrientation    = 0x0112_u32
    const TagResolutionX    = 0x011A_u32
    const TagResolutionY    = 0x011B_u32
    const TagResolutionUnit = 0x0128_u32
    const TagSoftware       = 0x0131_u32
    const TagArtist         = 0x013B_u32
    const TagThumbnail      = 0x0201_u32
    const TagThumbnailBytes = 0x0202_u32
    const TagXmp            = 0x02BC_u32
    const TagCopyright      = 0x8298_u32
    const TagPhoto          = 0x8769_u32
    const TagGps            = 0x8825_u32
    const TagUserComment    = 0x9286_u32
}

const TagInteroperability = 0xA005_u32

// Make, Model and DateTime complete the named fields. The others describe how a file stores its pixels.
const ImageTags = [TagDescription, 0x010F_u32, 0x0110, TagOrientation, TagResolutionX, TagResolutionY, TagResolutionUnit,
                   TagSoftware, 0x0132, TagArtist, TagCopyright]

// Kept below the size of a JPEG segment, which also carries the headers of the directories.
const MaxFieldBytes = 56_000_u64
const MaxFields     = 1024

// One directory entry with its values in little-endian order.
internal struct Field
{
    tag:   u32
    type:  u32
    count: u32
    bytes: Array!{u8}
}

// The fields that describe a picture, without the ones that describe its storage.
internal struct Fields
{
    image, photo, gps: Array!{Field}
    littleEndian:      bool     // Order of the file, which undefined values can keep.
}

func valueSize(type: u32)->u32
{
    switch type
    {
    case 1, 2, 6, 7:   return 1
    case 3, 8:         return 2
    case 4, 9, 11, 13: return 4
    case 5, 10, 12:    return 8
    default:           return 0
    }
}

// Values swap by words, and the numerator and denominator of a rational separately.
func swapSize(type, size: u32)->u32 => type == 5 or type == 10 ? 4_u32 : size

impl Fields
{
    func collectDirectory(layout: Tiff.FileLayout, offset: u64, result: *Array!{Field}, isImage: bool, budget: *u64) fail
    {
        let table = try layout.entries(offset)
        var entry = table.buffer
        for Math.min(table.count / layout.entrySize(), MaxFields)
        {
            let tag    = cast(u32, Tiff.rd16(entry, layout.littleEndian))
            let field  = layout.readEntry(entry)
            let size   = valueSize(field.type)
            var wanted = not isImage
            for listed in ImageTags where listed == tag
            {
                wanted = true
            }

            // The interoperability directory is not copied, so neither is its location.
            wanted = wanted and tag != TagInteroperability
            entry  += layout.entrySize()
            if not wanted or not size or not field.count or field.count > MaxFieldBytes
            {
                continue
            }

            let cost = field.count * size + 12
            if cost > deref budget
            {
                continue
            }

            let source = catch layout.fieldBytes(field, size) { continue; }
            deref budget -= cost
            var copy = Field{tag: tag, type: field.type, count: cast(u32, field.count)}
            copy.bytes.add(source)
            let word = swapSize(field.type, size)
            if not layout.littleEndian and word > 1
            {
                for var at = 0_u64; at < copy.bytes.count; at += word
                {
                    Slice.reverse(copy.bytes.toSlice()[at until at + word])
                }
            }

            result.add(#move copy)
        }
    }

    // Reads the directory at `offset` and the photo and GPS ones that it points to. Damaged
    // fields are left out.
    internal func collect(layout: Tiff.FileLayout, offset: u64)->Fields
    {
        var result = Fields{littleEndian: layout.littleEndian}
        var budget = MaxFieldBytes
        catch collectDirectory(layout, offset, ref result.image, true, ref budget)
        let table = catch layout.entries(offset) { return result; }
        var entry = table.buffer
        for table.count / layout.entrySize()
        {
            let tag = cast(u32, Tiff.rd16(entry, layout.littleEndian))
            if tag == TagPhoto or tag == TagGps
            {
                let values = catch layout.readValues(entry) { return result; }
                let place  = values.count ? values.read(0) : 0_u64
                if place
                {
                    let target = tag == TagPhoto ? ref result.photo : ref result.gps
                    target.clear()
                    catch collectDirectory(layout, place, target, false, ref budget)
                }
            }

            entry += layout.entrySize()
        }

        return result
    }

    // Reads the EXIF record of an image, or nothing when there is none.
    internal func ofMetadata(metadata: [..] const ImageMetadata)->Fields
    {
        let payload = recordOf(metadata)
        let layout  = catch Tiff.FileLayout.parse(payload) { return {}; }
        return collect(layout, layout.firstDirectory)
    }

    internal mtd const isEmpty()->bool => .image.isEmpty() and .photo.isEmpty() and .gps.isEmpty()

    internal mtd const find(tag: u32)->maybe *const Field
    {
        for list in [ref .image, ref .photo]
        {
            for ref field in deref list where field.tag == tag
            {
                return field
            }
        }

        return null
    }

    internal mtd removeImageField(tag: u32)
        where ends .image
    {
        for i in reversed(.image.count) where .image[i].tag == tag
        {
            .image.removeAtOrdered(i)
        }
    }

    internal mtd addDensity(density: Metadata.Density)
        where ends .image
    {
        .image.add(rationalField(TagResolutionX, density.x))
        .image.add(rationalField(TagResolutionY, density.y))
        .image.add(shortField(TagResolutionUnit, [2]))     // Per inch.
    }

    // Appends the image directory, then the photo and GPS ones, and returns the offset in `output`
    // of the link to the next image directory. `base` is the file offset of the first byte of
    // `output`, which must be even.
    internal mtd write(output: *Array!{u8}, base: u64)->u64
        where ends .gps
        where ends .image
        where ends .photo
        where ends output.buffer
    {
        let start = output.count
        for list, i in [ref .photo, ref .gps] where list.count != 0
        {
            .image.add(longField(i ? TagGps : TagPhoto, 0))
        }

        let link = writeDirectory(output, base, ref .image)
        for list, i in [ref .photo, ref .gps] where list.count != 0
        {
            let place = cast(u32, base + output.count)
            for ref field, index in .image where field.tag == (i ? TagGps : TagPhoto)
            {
                putLittleEndian(output.toSlice(), start + 2 + cast(u64, index) * 12 + 8, place)
            }

            discard i ? writeDirectory(output, base, ref .gps) : writeDirectory(output, base, ref .photo)
        }

        return link
    }

    // Returns a TIFF block that holds the fields.
    internal mtd encode()->Array!{u8}
        where ends .gps
        where ends .image
        where ends .photo
    {
        var result: #returntype
        result.add([0x49_u8, 0x49, 42, 0, 8, 0, 0, 0])
        discard .write(ref result, 0)
        return result
    }
}

internal func shortField(tag: u32, values: [..] const u16)->Field
{
    var result = Field{tag: tag, type: 3, count: cast(u32, values.count)}
    for value in values
    {
        result.bytes.add(cast(u8, value & 255))
        result.bytes.add(cast(u8, value >> 8))
    }

    return result
}

internal func longField(tag, value: u32)->Field
{
    var result = Field{tag: tag, type: 4, count: 1}
    result.bytes.addLittleEndian(value)
    return result
}

internal func byteField(tag, type: u32, bytes: [..] const u8)->Field
{
    var result = Field{tag: tag, type: type, count: cast(u32, bytes.count)}
    result.bytes.add(bytes)
    return result
}

// A value with four decimals, or a whole number when it is one.
internal func rationalOf(value: f64)->[2] u32
{
    let whole = Math.round(value)
    if whole == value or value > 100_000
    {
        return [cast(u32, Math.min(whole, cast(f64, Swag.U32.Max))), 1]
    }

    return [cast(u32, Math.round(value * 10_000)), 10_000]
}

func rationalField(tag: u32, value: f64)->Field
{
    var result = Field{tag: tag, type: 5, count: 1}
    for part in rationalOf(value)
    {
        result.bytes.addLittleEndian(part)
    }

    return result
}

// Writes a value at an offset of `bytes`, which must have room for it.
#[Swag.Inline]
func putLittleEndian!{T}(bytes: [..] u8, offset: u64, value: T) => Slice.storeAt(bytes, offset, Math.nativeToLittleEndian(value))

// Appends a directory with its values, sorted by tag, and returns the offset in `output` of the
// link to the next directory. `base` is the file offset of the first byte of `output`.
func writeDirectory(output: *Array!{u8}, base: u64, fields: *Array!{Field})->u64
{
    fields.sort(func(a, b) => a.tag <=> b.tag)
    let start  = output.count
    let values = start + 2 + fields.count * 12 + 4
    output.resize(values)
    putLittleEndian(output.toSlice(), start, cast(u16, fields.count))
    for ref field, i in deref fields
    {
        let entry = output.toSlice()[start + 2 + cast(u64, i) * 12 to]
        putLittleEndian(entry, 0, cast(u16, field.tag))
        putLittleEndian(entry, 2, cast(u16, field.type))
        putLittleEndian(entry, 4, field.count)
        if field.bytes.count <= 4
        {
            Slice.copy(entry[8 until 8 + field.bytes.count], field.bytes.toSlice())
            continue
        }

        putLittleEndian(entry, 8, cast(u32, base + output.count))
        output.add(field.bytes.toSlice())
        if output.count & 1
        {
            output.add(0)
        }
    }

    return values - 4
}

// Returns the TIFF block of the first EXIF record, or nothing.
//
// The identifier and the zeros that some formats keep before the block are skipped.
internal func recordOf(metadata: [..] const ImageMetadata)->[..] const u8
{
    for ref record in metadata where record.isTag("EXIF") or (record.signature == 1 and record.isTag("Exif"))
    {
        return blockOf(record)
    }

    return []
}

internal func blockOf(record: *const ImageMetadata)->[..] const u8
{
    let payload = record.value.toSlice()
    for byte, i in payload where byte == 'I' or byte == 'M'
    {
        return payload[i to]
    }

    return payload     // Not a TIFF block. Encoders keep it as it is.
}

// Returns the EXIF block to write in a format that has no density of its own. A density from
// another format becomes a block when there is none.
internal func blockWithDensity(metadata: [..] const ImageMetadata)->Array!{u8}
{
    var result: #returntype
    result.add(recordOf(metadata))
    let density = Metadata.densityOf(metadata)
    if result.count or not density.isKnown()
    {
        return result
    }

    var fields: Fields
    fields.addDensity(density)
    return fields.encode()
}
