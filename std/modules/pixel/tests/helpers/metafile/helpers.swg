#global internal

using Swag, Core

// Writes the records of a metafile for a test. The pictures measure 96 by 96 pixels.
struct MetafileWriter
{
    bytes:   Array!{u8}
    plus:    Array!{u8}     // The EMF+ records of the comment being written.
    records: u32
}

impl MetafileWriter
{
    func addWord(file: *Array!{u8}, word: u16)
    {
        file.add(cast(u8, word & 255))
        file.add(cast(u8, word >> 8))
    }

    func addLong(file: *Array!{u8}, value: u32)
    {
        addWord(file, cast(u16, value & 0xFFFF))
        addWord(file, cast(u16, value >> 16))
    }

    // Starts a 16-bit metafile, with a header that states its size when `placeable` is set.
    func wmf(placeable = true)->MetafileWriter
    {
        var result: #returntype
        if placeable
        {
            for word in [0xCDD7_u16, 0x9AC6, 0, 0, 0, 96, 96, 96, 0, 0, 0x5711]
            {
                addWord(ref result.bytes, word)
            }
        }

        for word in [1_u16, 9, 0x0300, 0, 0, 16, 0, 0, 0]
        {
            addWord(ref result.bytes, word)
        }

        result.words(0x020B, [0, 0])
        result.words(0x020C, [96, 96])
        return result
    }

    // Adds a record of a 16-bit metafile.
    mtd words(function: u16, values: [..] const u16)
    {
        addLong(ref .bytes, cast(u32, values.count + 3))
        addWord(ref .bytes, function)
        for value in values
        {
            addWord(ref .bytes, value)
        }
    }

    // Starts a 32-bit metafile whose device has 96 pixels per inch.
    func emf()->MetafileWriter
    {
        var result: #returntype
        result.longs(1, [0, 0, 95, 95, 0, 0, 2540, 2540, 0x464D4520, 0x10000, 0, 0, 16, 0, 0, 0, 9600, 9600, 2540, 2540])
        return result
    }

    // Adds a record of a 32-bit metafile.
    mtd longs(kind: u32, values: [..] const u32)
    {
        addLong(ref .bytes, kind)
        addLong(ref .bytes, cast(u32, 8 + values.count * 4))
        for value in values
        {
            addLong(ref .bytes, value)
        }

        .records += 1
    }

    // Adds an EMF+ record to the current comment.
    mtd extended(kind, flags: u16, values: [..] const u32)
    {
        addWord(ref .plus, kind)
        addWord(ref .plus, flags)
        addLong(ref .plus, cast(u32, 12 + values.count * 4))
        addLong(ref .plus, cast(u32, values.count * 4))
        for value in values
        {
            addLong(ref .plus, value)
        }
    }

    // Starts the EMF+ records of a file. A `dual` file draws the same picture with its other records.
    mtd startExtended(dual = false) => .extended(0x4001, dual ? 1 : 0, [0xDBC01002, 0, 96, 96])

    // Writes the comment that holds the EMF+ records so far.
    mtd endComment()
    {
        addLong(ref .bytes, 70)
        addLong(ref .bytes, cast(u32, 16 + .plus.count))
        addLong(ref .bytes, cast(u32, 4 + .plus.count))
        addLong(ref .bytes, 0x2B464D45)
        .bytes.add(.plus.toSlice())
        .plus.clear()
        .records += 1
    }

    // Ends the file, and returns its drawing.
    mtd finish()->Metafile.Conversion
    {
        if .records
        {
            .longs(14, [0, 0, 20])
        }
        else
        {
            .words(0, [])
        }

        return expect Metafile.convert(.bytes.toSlice(), {typeFace: ref metafileTestFace})
    }
}

// Every family has the letters of the font fixture.
private func metafileTestFace(request: *const Metafile.FaceRequest)->maybe *const TypeFace
{
    if request.character
    {
        return null
    }

    return expect TypeFace.load(getTestFixturePath("segoeui.ttf"))
}

func floatBits(value: f32)->u32 => cast #bit(u32, value)

struct MetafileMark
{
    x, y: s32
    argb: u32
}

// Draws a converted metafile, and compares pixels of its natural size.
func requireMarks(conversion: *const Metafile.Conversion, marks: [..] const MetafileMark)
{
    let drawing = expect Svg.Drawing.parse(conversion.svg.toString())
    let image   = drawing.rasterize(cast(s32, Math.round(conversion.size.x)), cast(s32, Math.round(conversion.size.y)))
    for mark in marks
    {
        let color = image.pixelColor(mark.x, mark.y)
        let ink   = color.a ? color.argb : 0_u32
        Swag.require(ink == mark.argb, Format.toString("% %: %", mark.x, mark.y, ink))
    }
}
