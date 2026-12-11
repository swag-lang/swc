#global if #command == Swag.CompilerCommand.Test

using Swag, Core

#test
{
    var faceScope: FaceScope
    faceScope.init("arial-regular.ttf")
    let face     = unwrap faceScope.face
    let faceData = getFaceData(face)
    let hmtx     = expect getTableSlice(faceData, TAG_HMTX, 0x93)

    // Query before loading any outline; the active pixel size is irrelevant.
    let glyphA    = face.glyphIndex('A')
    let expectedA = expect readU16(hmtx, cast(u64, glyphA) * 4)
    Swag.require(expect face.getAdvanceWidth(glyphA) == expectedA)
    Swag.require(expect face.getAdvanceWidth(glyphA) > 0)

    // Glyphs after the hhea long-metric run repeat the final advance from hmtx.
    Swag.require(face.glyphCount > faceData.numLongMetrics)
    let lastGlyph       = face.glyphCount - 1
    let finalLongMetric = cast(u64, faceData.numLongMetrics - 1) * 4
    let expectedLast    = expect readU16(hmtx, finalLongMetric)
    Swag.require(expect face.getAdvanceWidth(lastGlyph) == expectedLast)

    var invalid: Swag.Error
    discard catch face.getAdvanceWidth(face.glyphCount) into invalid
    Swag.require(invalid.value() != null)
}

// CFF and Type 1 advances use the widths their charstrings declare.
#test
{
    const CffIndexBytes: [9] u8 = [
        0, 2, 1, 1, 3, 4,     // Two charstrings with one-byte offsets.
        189, 14, 14]          // Width 50, endchar, then zero-width endchar.

    var cffFace: FaceImpl
    cffFace.face.setGlyphCount(2)
    cffFace.outlineSource   = .Cff
    cffFace.cff.block       = CffIndexBytes
    cffFace.cff.charStrings = expect readCffIndex(CffIndexBytes, 0)
    expect buildCharstringMetrics(ref cffFace, ref cffFace.programTables.advances)
    Swag.require(expect cffFace.face.getAdvanceWidth(0) == 50)
    Swag.require(expect cffFace.face.getAdvanceWidth(1) == 0)

    var type1Face: FaceImpl
    type1Face.face.setGlyphCount(2)
    type1Face.outlineSource = .Type1

    var type1Width: Array!{u8}
    type1Width.add(139_u8)     // sidebearing 0
    type1Width.add(189_u8)     // width 50
    type1Width.add(13_u8)      // hsbw
    type1Width.add(14_u8)      // endchar
    type1Face.type1.charstrings.add(type1Face.type1.storeCode(type1Width.toSlice(), -1))

    var type1Zero: Array!{u8}
    type1Zero.add(139_u8)     // sidebearing 0
    type1Zero.add(139_u8)     // width 0
    type1Zero.add(13_u8)      // hsbw
    type1Zero.add(14_u8)      // endchar
    type1Face.type1.charstrings.add(type1Face.type1.storeCode(type1Zero.toSlice(), -1))

    expect buildCharstringMetrics(ref type1Face, ref type1Face.programTables.advances)
    Swag.require(expect type1Face.face.getAdvanceWidth(0) == 50)
    Swag.require(expect type1Face.face.getAdvanceWidth(1) == 0)
}
