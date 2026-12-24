#global private

using Swag, Core

// A composite record names its components, their offsets and its own instructions.
#test
{
    var scoped: FaceScope
    scoped.init()
    let face   = unwrap scoped.face
    let record = expect face.glyphRecord(face.glyphIndex('é'))
    Swag.require(record.tableTag == TAG_GLYF and record.offset == 19460 and record.length == 46)
    Swag.require(record.instructionBytes == 19 and record.glyphClass == .Base)
    Swag.require(record.hasLeftSideBearing and record.leftSideBearing == 96)
    Swag.require(record.components.count == 2)

    let letter = record.components[0]
    let accent = record.components[1]
    Swag.require(letter.glyphIndex == face.glyphIndex('e') and letter.hasOffset and letter.xOffset == 0)
    Swag.require(accent.glyphIndex == face.glyphIndex('´') and accent.xOffset == 271 and accent.yOffset == 0)
    Swag.require(accent.xx == 1 and accent.yy == 1 and accent.xy == 0 and accent.yx == 0)
}

// The linear terms of a component keep their sign, as in a letter turned by half a turn.
#test
{
    var scoped: FaceScope
    scoped.init()
    let face   = unwrap scoped.face
    let record = expect face.glyphRecord(face.glyphIndex(cast(rune, 0xA4D2)))
    Swag.require(record.components.count == 1 and record.components[0].glyphIndex == face.glyphIndex('P'))
    Swag.require(record.components[0].xx == -1 and record.components[0].yy == -1)
}

// A simple outline and a combining mark have no component; an index past the face is refused.
#test
{
    var scoped: FaceScope
    scoped.init()
    let face   = unwrap scoped.face
    let simple = expect face.glyphRecord(face.glyphIndex('A'))
    Swag.require(simple.components.isEmpty() and simple.offset == 5628 and simple.length == 276)
    Swag.require(simple.instructionBytes == 208 and simple.leftSideBearing == 22)

    let mark = expect face.glyphRecord(face.glyphIndex('\u0301'))
    Swag.require(mark.glyphClass == .Mark and mark.leftSideBearing == 100)

    var refused: Swag.Error
    discard catch face.glyphRecord(face.glyphCount) into refused
    Swag.require(refused.value() != null)
}

// PostScript outlines point at their charstring and state no component or instruction.
#test
{
    var scoped: FaceScope
    scoped.init("cff2-sans-fixture.otf")
    let face     = unwrap scoped.face
    let faceData = getFaceData(face)
    let glyph    = face.glyphCount - 1
    let record   = expect face.glyphRecord(glyph)
    Swag.require(record.tableTag == TAG_CFF2 and record.length != 0)
    Swag.require(record.components.isEmpty() and record.instructionBytes == 0)

    let table      = findTable(faceData, TAG_CFF2)
    let charstring = faceData.cffFont().charStrings.item(glyph)
    Swag.require(record.offset + record.length <= table.length)
    let start = table.offset + record.offset
    Swag.require(faceData.fontBytes()[start until start + record.length] == charstring)
}

// A truncated composite fails instead of describing the bytes that follow it.
#test
{
    var record: GlyphRecord
    const Truncated: [14] u8 = [0xFF, 0xFF, 0, 0, 0, 0, 0, 0, 0, 0, 0x00, 0x22, 0, 7]
    var refused: Swag.Error
    catch record.readOutline(Truncated) into refused
    Swag.require(refused.value() != null)
}

// Every encoding record is listed, and the one the face reads is marked.
#test
{
    var scoped: FaceScope
    scoped.init("google-colrv1-test-glyphs.ttf")
    let records = expect (unwrap scoped.face).charMapRecords()
    Swag.require(records.count == 3)
    Swag.require(records[0].platformID == 0 and
                 records[0].encodingID == 3 and
                 records[0].format == 4 and
                 not records[0].selected)
    Swag.require(not records[1].selected)
    Swag.require(records[2].platformID == 3 and
                 records[2].encodingID == 10 and
                 records[2].format == 12 and
                 records[2].selected)
}

private struct VariationTrace
{
    text: String
    stop: u32
    seen: u32
}

// The visit covers the ordinary ranges and the replaced glyphs, and stops when asked.
#test
{
    var faceData: FaceImpl
    faceData.fontData.add(CmapVariationFixture)
    faceData.tables.add({tag: TAG_CMAP, length: CmapVariationFixture.count})
    faceData.face.setGlyphCount(64)
    expect parseCMap(ref faceData, false)

    var trace: VariationTrace
    let record = func|ref trace|(character, selector: rune, glyph: u32)->bool
    {
        trace.text += Format.toString("%{X}/%{X}/% ", cast(u32, character), cast(u32, selector), glyph)
        trace.seen += 1
        return trace.seen != trace.stop
    }

    faceData.face.visitVariationSequences(record)
    Swag.require(trace.text == "41/FE0E/0 42/FE0E/0 43/FE0E/0 42/FE0F/42 ", trace.text)

    trace = VariationTrace{stop: 2}
    faceData.face.visitVariationSequences(record)
    Swag.require(trace.seen == 2, trace.text)
}
