#global #[Swag.StrictSafety]
#global private

using Core

// Whatever a file holds, its conversion ends with a valid drawing or an error.
private func requireSafe(bytes: [..] const u8)->Metafile.Omission
{
    let picture = catch Metafile.convert(bytes) orelse {}
    if picture.svg.count
    {
        let drawing = expect Svg.Drawing.parse(picture.svg.toString())
        Swag.require(drawing.rasterize(48, 48, 1).isValid())
    }

    return picture.omitted
}

// A file cut anywhere, or with any value in a field, gives the part that can be drawn or nothing.
#test
{
    for name in ["shapes.wmf", "shapes.emf"]
    {
        let bytes = expect File.readAllBytes(getTestFixturePath(name))
        for part in 1_u64 until 8
        {
            Swag.require(requireSafe(bytes[0 until bytes.count * part / 8]) & .Damage)
        }

        var state = 0x51F1_5EED_u32
        for _ in 60
        {
            var damaged = bytes
            for _ in 4
            {
                let at = 40 + nextRandom(ref state) % cast(u32, bytes.count - 44)
                damaged[at]     = cast(u8, nextRandom(ref state) & 255)
                damaged[at + 1] = nextRandom(ref state) & 1 ? 0xFF : 0x7F
            }

            discard requireSafe(damaged.toSlice())
        }
    }
}

// Records that ask for missing objects, more points than they hold, huge bitmaps or states never saved are left out, and
// the rest is drawn.
#test
{
    var file = MetafileWriter.wmf()
    file.words(0x012D, [0xFFFF])     // Selects an object that does not exist.
    file.words(0x01F0, [0x7FFF])     // Deletes one.
    file.words(0x0127, [0x8000])     // Restores a state that was never saved.
    file.words(0x0324, [0xFFFF, 1, 1])
    file.words(0x0538, [0xFFFF, 0xFFFF, 0xFFFF, 1, 1])
    file.words(0x0521, [0xFFFF, 0x4141])
    file.words(0x0626, [0x000F, 0xFFFF, 0x4141])
    file.words(0x0F43, [0x0020, 0x00CC, 0, 0x7FFF, 0x7FFF, 0, 0, 0x7FFF, 0x7FFF, 0, 0,
                        40, 0, 0xFFFF, 0x7FFF, 0xFFFF, 0x7FFF, 1, 32, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
    file.words(0x02FC, [0, 0x00FF, 0, 0])
    file.words(0x012D, [0])
    file.words(0x061D, [0x0021, 0x00F0, 48, 96, 0, 0])
    let picture = file.finish()
    Swag.require(picture.omitted & .Damage)
    const Marks: [?] MetafileMark = [{48, 20, 0xFFFF0000}, {48, 70, 0}]
    requireMarks(ref picture, Marks)
}

// Repeated full-size work stops at a bound: the picture keeps what was drawn, and states the limit.
#test
{
    var file = MetafileWriter.wmf()
    for _ in 800_000
    {
        file.words(0x0418, [96, 96, 0, 0])
    }

    let picture = file.finish()
    Swag.require(picture.omitted & .Limit)
}

// Files without a size, and files of another format, are refused.
#test
{
    Swag.require(not Metafile.isMetafile([]))
    Swag.require(not Metafile.isMetafile(cast([..] const u8, "a file that no metafile reader claims, although it has a length")))

    var error: Swag.Error
    discard catch Metafile.convert(cast([..] const u8, "not a metafile")) into error
    Swag.require(error.value() is Errors.InvalidFormatError)

    // An empty frame and empty bounds leave no size.
    var file = MetafileWriter.emf()
    for offset in 8_u64 until 40
    {
        file.bytes[offset] = 0
    }

    var sizeless: Swag.Error
    discard catch Metafile.convert(file.bytes.toSlice()) into sizeless
    Swag.require(sizeless.value() is Errors.InvalidFormatError)
}
