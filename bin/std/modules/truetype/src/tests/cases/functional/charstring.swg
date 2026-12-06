#global if #command == Swag.CompilerCommand.Test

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
    var type2Outcome: Swag.Error
    discard catch runType2Charstring(ref type2, 0, null) into type2Outcome
    Swag.require(type2Outcome.value() != null)

    var type1: Type1Font
    type1.charstrings.add(type1.storeCode(code.toSlice(), -1))
    var type1Outcome: Swag.Error
    discard catch runType1Charstring(ref type1, 0, null) into type1Outcome
    Swag.require(type1Outcome.value() != null)
}

// Escaped operators that push also reject overflow instead of silently changing the program.
#test
{
    var state: Type2State
    state.depth = MaxCharstringStack

    var duplicateOutcome: Swag.Error
    discard catch execType2Escape(ref state, 27) into duplicateOutcome
    Swag.require(duplicateOutcome.value() != null)

    state.depth = MaxCharstringStack
    var randomOutcome: Swag.Error
    discard catch execType2Escape(ref state, 23) into randomOutcome
    Swag.require(randomOutcome.value() != null)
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

    var face:  FaceImpl
    var builder = OutlineBuilder.create(ref face, 1000, 1000, 1000)
    var error: Swag.Error
    discard catch runType2Charstring(ref font, 0, ref builder) into error
    Swag.require(error.value() != null)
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
