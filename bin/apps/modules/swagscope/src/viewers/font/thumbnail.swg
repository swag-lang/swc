#global internal
#global namespace Viewers.Typeface

using Core, Pixel, TrueType

const SpecimenThumbnailTag = "scope.thumbnail.font-specimen"

private const FontByteLimit       = 32 * 1024 * 1024_u64
private const ReadChunkSize       = 64 * 1024_u64
private const CollectionFaceLimit = 4_u32
private const MappedGlyphLimit    = 128_u32
private const OutlinePointLimit   = 4096

// Render one face into a reusable coverage mask. Explorer applies its current ink when painting
// the tile, so a change of theme needs neither a new font load nor a separate cache entry.
func loadThumbnail(fileName: string, maxSide: u32)->Image fail
{
    if maxSide < 16 or Swag.isCancelled()
    {
        return {}
    }

    var file = catch File.openRead(fileName) { return {} }
    let size = catch file.size() { return {} }
    if not size or size > FontByteLimit
    {
        return {}
    }

    var bytes: Array!{u8}
    bytes.resize(size)
    var offset = 0_u64
    while offset < size
    {
        if Swag.isCancelled()
        {
            return {}
        }

        let next = Math.min(offset + ReadChunkSize, size)
        let read = catch file.readExact(bytes.toSlice()[offset until next]) { return {} }
        if not read
        {
            return {}
        }

        offset = next
    }

    let members = catch Face.countFaces(bytes.toSlice()) { return {} }
    for index in Math.min(members, CollectionFaceLimit)
    {
        if Swag.isCancelled()
        {
            return {}
        }

        let face = catch Face.loadAt(bytes.toSlice(), cast(u32, index)) { continue }
        defer face.destroy()
        let image = catch renderSpecimen(face, cast(s32, Math.min(maxSide, 256))) { continue }
        if image.isValid()
        {
            return image
        }
    }

    return {}
}

private func specimenGlyph(face: *Face)->u32
{
    var first, letter, visited: u32
    let choose = func|ref first, ref letter, ref visited|(character: rune, glyph: u32)->bool
    {
        visited += 1
        if Unicode.isLetter(character)
        {
            letter = glyph
            return false
        }

        if not first and not Unicode.isSpace(character)
        {
            first = glyph
        }

        return visited < MappedGlyphLimit and not Swag.isCancelled()
    }

    face.visitCharacters(0x21, choose)
    return letter != 0 ? letter : first
}

private func renderSpecimen(face: *Face, width: s32)->Image fail
{
    let height = width * 3 / 4
    let size   = height / 3
    try face.setPixelSize(0, cast(u32, size))

    // A real Aa is a useful comparison across Latin faces. A script without that pair uses a
    // mapped letter, or a symbol for a face that has no letters.
    let upper = face.glyphIndex('A')
    let lower = face.glyphIndex('a')
    let pair  = upper != 0 and lower != 0 and upper != lower
    var image = Image.create(width, height, .RGBA8)
    image.fill(Color.fromArgb(0x00FFFFFF))

    var painted: bool
    if pair
    {
        let baseline = height / 2 + size / 3
        let left     = catch drawSpecimenGlyph(face, upper, ref image, width / 2 - size / 3, baseline) orelse false
        let right    = catch drawSpecimenGlyph(face, lower, ref image, width / 2 + size / 3, baseline) orelse false
        painted = left or right
    }
    else
    {
        let glyph = specimenGlyph(face)
        if glyph
        {
            painted = try drawSpecimenGlyph(face, glyph, ref image, width / 2)
        }
    }

    if not painted or Swag.isCancelled()
    {
        return {}
    }

    image.metadata.add(ImageMetadata{tag: SpecimenThumbnailTag, value: "1"})
    return image
}

private func drawSpecimenGlyph(face: *Face, glyph: u32, image: *Image, center: s32, baseline: s32 = -1)->bool fail
{
    if Swag.isCancelled()
    {
        return false
    }

    try face.loadGlyph(glyph)
    let slot = ref face.glyph
    if slot.outline.pointCount > OutlinePointLimit or
       slot.metrics.width > image.width * 64 or
       slot.metrics.height > image.height * 64
    {
        return false
    }

    try face.renderGlyph()
    let bitmap = ref slot.bitmap
    if not bitmap.width or not bitmap.rows or bitmap.width > image.width or bitmap.rows > image.height
    {
        return false
    }

    let left = Math.clamp(center - cast(s32, bitmap.width) / 2, 0, image.width - cast(s32, bitmap.width))
    let room = image.height - cast(s32, bitmap.rows)
    let top  = baseline < 0 ? room / 2 : Math.clamp(baseline - slot.bitmapTop, 0, room)
    var painted: bool
    for row in bitmap.rows
    {
        let coverage = try bitmap.row(cast(u32, row))
        let y        = image.height - 1 - top - cast(s32, row)
        let pixels   = image.pixels.storage() + cast(u64, y * image.rowStride + left * 4)
        for alpha, x in coverage where alpha != 0
        {
            let at = x * 4 + 3
            pixels[at] = Math.max(pixels[at], alpha)
            painted    = true
        }
    }

    return painted
}
