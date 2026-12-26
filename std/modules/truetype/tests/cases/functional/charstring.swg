using Swag, Core

#test
{
    var state: Type2State
    state.stack[0] = 2
    state.stack[1] = 0
    state.depth    = 2
    expect execType2Escape(ref state, 3)
    Swag.require(state.depth == 1 and state.stack[0] == 0)

    state.stack[1] = 3
    state.depth    = 2
    expect execType2Escape(ref state, 4)
    Swag.require(state.depth == 1 and state.stack[0] == 1)

    state.stack[0] = -2
    state.depth    = 1
    expect execType2Escape(ref state, 5)
    Swag.require(state.depth == 1 and state.stack[0] == 0)

    state.stack[0] = 4
    state.stack[1] = 4
    state.depth    = 2
    expect execType2Escape(ref state, 15)
    Swag.require(state.depth == 1 and state.stack[0] == 1)

    state.stack[0] = 9
    state.depth    = 1
    expect execType2Escape(ref state, 3)
    Swag.require(state.depth == 1 and state.stack[0] == 9)
}

#test
{
    var state: Type2State
    state.stack[0] = 15
    state.stack[1] = 20
    state.stack[2] = 1
    state.stack[3] = 2
    state.depth    = 4
    expect execType2Escape(ref state, 22)
    Swag.require(state.depth == 1 and state.stack[0] == 15)

    state.stack[0] = 20
    state.stack[1] = 15
    state.stack[2] = 2
    state.stack[3] = 1
    state.depth    = 4
    expect execType2Escape(ref state, 22)
    Swag.require(state.depth == 1 and state.stack[0] == 15)

    state.stack[0] = 1
    state.stack[1] = 2
    state.stack[2] = 3
    state.depth    = 3
    expect execType2Escape(ref state, 22)
    Swag.require(state.depth == 3)
}

#test
{
    var first:  Type2State
    var second: Type2State
    expect execType2Escape(ref first, 23)
    expect execType2Escape(ref second, 23)
    Swag.require(first.depth == 1 and second.depth == 1)
    Swag.require(first.stack[0] > 0 and first.stack[0] < 1)
    Swag.require(first.stack[0] == second.stack[0])
}

#test
{
    var state: Type2State
    state.stack[0] = 10
    state.stack[1] = 20
    state.stack[2] = 30
    state.stack[3] = 1
    state.depth    = 4
    expect execType2Escape(ref state, 29)
    Swag.require(state.depth == 4 and state.stack[3] == 20)

    state.stack[3] = 20
    state.depth    = 4
    expect execType2Escape(ref state, 29)
    Swag.require(state.depth == 4 and state.stack[3] == 10)

    state.stack[3] = -2
    state.depth    = 4
    expect execType2Escape(ref state, 29)
    Swag.require(state.depth == 4 and state.stack[3] == 30)
}

#test
{
    var state: Type2State
    state.stack[0] = 1
    state.stack[1] = 2
    state.stack[2] = 3
    state.stack[3] = 3
    state.stack[4] = -1
    state.depth    = 5
    expect execType2Escape(ref state, 30)
    Swag.require(state.depth == 3)
    Swag.require(state.stack[0] == 2 and state.stack[1] == 3 and state.stack[2] == 1)
}

#test
{
    const PlainCharstring: [8] u8 = ['3', ' ', 'R', 'D', ' ', 10, 20, 30]
    let entry = expect readCharstringData(PlainCharstring, 0)
    Swag.require(entry.bytes.count == 3)
    Swag.require(entry.bytes[0] == 10 and entry.bytes[1] == 20 and entry.bytes[2] == 30)
    Swag.require(entry.next == PlainCharstring.count)
}

// Type 2 and Type 1 reject operands beyond their bounded charstring stacks.
#test
{
    var code: Array!{u8}
    for MaxCharstringStack + 1
    {
        code.add(32)
    }

    var indexBytes: Array!{u8}
    indexBytes.add([0, 1, 1, 1, cast(u8, code.count + 1)])
    indexBytes.add(code.toSlice())
    var type2: CffFont
    type2.block       = indexBytes.toSlice()
    type2.charStrings = expect readCffIndex(type2.block, 0)
    requireError(try runType2Charstring(ref type2, 0, null))

    var type1: Type1Font
    type1.charstrings.add(type1.storeCode(code.toSlice(), -1))
    requireError(try runType1Charstring(ref type1, 0, null))
}

// Escaped operators that push also reject overflow instead of silently changing the program.
#test
{
    var state: Type2State
    state.depth = MaxCharstringStack

    requireError(try execType2Escape(ref state, 27))

    state.depth = MaxCharstringStack
    requireError(try execType2Escape(ref state, 23))
}

// Type 1 OtherSubr retains the full set of values it returns to the charstring stack.
#test
{
    var charstring: Array!{u8}
    charstring.add(139)     // zero side bearing
    charstring.add(139)     // zero advance
    charstring.add(13)      // hsbw
    for index in 33
    {
        charstring.add(cast(u8, index + 140))
    }

    charstring.add(172)     // OtherSubr argument count 33
    charstring.add(142)     // OtherSubr 3, which returns its arguments unchanged
    charstring.add(12)
    charstring.add(16)     // callothersubr
    charstring.add(12)
    charstring.add(17)     // pop the first returned value
    charstring.add(12)
    charstring.add(17)     // pop the second returned value
    charstring.add(12)
    charstring.add(33)     // setcurrentpoint
    charstring.add(139)
    charstring.add(139)
    charstring.add(21)     // rmoveto
    charstring.add(140)
    charstring.add(139)
    charstring.add(5)      // rlineto
    charstring.add(14)     // endchar

    var font: Type1Font
    font.charstrings.add(font.storeCode(charstring.toSlice(), -1))

    var face: FaceImpl
    var builder = OutlineBuilder.create(ref face, 1000, 1000, 1000)
    discard expect runType1Charstring(ref font, 0, ref builder)

    Swag.require(face.outlinePoints.count == 2)
    Swag.require(face.outlinePoints[0].x == 64 and face.outlinePoints[0].y == 128)
}

// A width set in a nested subroutine ends width-only execution in its callers.
#test
{
    const Glyphs: [11] u8 = [
        0, 1, 1, 1, 7,
        189, 32, 10, 255, 0, 0]     // width 50, local subr 0, truncated fixed operand
    const Local: [8] u8 = [
        0, 1, 1, 1, 4,
        32, 29, 11]     // global subr 0, return
    const Global: [9] u8 = [
        0, 1, 1, 1, 5,
        139, 139, 21, 11]     // rmoveto (0, 0), return

    var font: CffFont
    font.block       = Glyphs
    font.charStrings = expect readCffIndex(Glyphs, 0)
    font.defaultPrivate.subrs = expect readCffIndex(Local, 0)
    font.globalSubrs = expect readCffIndex(Global, 0)
    Swag.require(expect runType2Charstring(ref font, 0, null) == 50)
    Swag.require(expect type2CharstringWidth(ref font, 0) == 50)

    var face: FaceImpl
    var builder = OutlineBuilder.create(ref face, 1000, 1000, 1000)
    requireError(try runType2Charstring(ref font, 0, ref builder))
}

// Literal widths and fallback arithmetic agree with the full interpreter.
#test
{
    const Glyphs: [27] u8 = [
        0, 4, 1, 1, 2, 6, 12, 20,
        14,     // default width
        28, 0xFF, 0xCE, 14,         // short -50, endchar
        255, 0, 50, 128, 0, 14,     // fixed 50.5, endchar
        239, 141, 12, 12, 139, 139, 21, 14]     // 100 2 div, rmoveto, endchar

    var font: CffFont
    font.block                       = Glyphs
    font.charStrings                 = expect readCffIndex(Glyphs, 0)
    font.defaultPrivate.nominalWidth = 10
    font.defaultPrivate.defaultWidth = 500
    Swag.require(expect type2CharstringWidth(ref font, 0) == 500)
    Swag.require(expect type2CharstringWidth(ref font, 1) == -40)
    Swag.require(expect type2CharstringWidth(ref font, 2) == 60.5)
    Swag.require(expect type2CharstringWidth(ref font, 3) == 60)
}

// Returns a charstring of `segments` runs of 24 lines each, which ends with `ending`.
private func buildLineCharstring(segments: u32, ending: [..] const u8)->Array!{u8}
{
    var code: #returntype
    code.add([139, 139, CharstringOp.RMoveTo])
    for segments
    {
        for 24
        {
            code.add([140, 140])
        }

        code.add(CharstringOp.RLineTo)
    }

    code.add(ending)
    return code
}

// Returns a CFF font whose only named glyph is `A`, drawn by the charstring.
private func oneGlyphCff(code: [..] const u8)->CffFont
{
    var font: #returntype
    font.block = code
    font.charStrings.data       = code
    font.charStrings.itemCount  = 2
    font.charStrings.offsetSize = 4
    font.glyphNames.entries.add(".notdef")
    font.glyphNames.entries.add("A")
    return font
}

private func bigOffsets(count: u64)->[12] u8
{
    var bytes: #returntype
    Math.writeBigEndian!{u32}(bytes, 0, 1)
    Math.writeBigEndian!{u32}(bytes, 4, 1)
    Math.writeBigEndian!{u32}(bytes, 8, cast(u32, count) + 1)
    return bytes
}

// A malformed charstring fails: one with more points than a contour can name, and one that has itself as a part.
#test
{
    func failsToRun(font: *CffFont)
    {
        var faceData: FaceImpl
        faceData.unitsPerEm = 1000
        var builder = OutlineBuilder.create(ref faceData, 16, 16, 1000)
        requireError(try runType2Charstring(font, 1, ref builder))
    }

    let long        = buildLineCharstring(1400, [CharstringOp.EndChar])
    let longOffsets = bigOffsets(long.count)
    var longFont    = oneGlyphCff(long.toSlice())
    longFont.charStrings.offsets = longOffsets
    failsToRun(ref longFont)

    // The four operands of `endchar` are an offset and the codes of the two parts, which are both `A`.
    let circle        = buildLineCharstring(1, [139, 139, 204, 204, CharstringOp.EndChar])
    let circleOffsets = bigOffsets(circle.count)
    var circleFont    = oneGlyphCff(circle.toSlice())
    circleFont.charStrings.offsets = circleOffsets
    failsToRun(ref circleFont)
}
