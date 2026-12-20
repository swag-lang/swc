#global private

using Swag, Core

// SFNT table data starts on a four-byte boundary.
func appendPostTable(font: *Array!{u8}, recordOffset: u64, table: [..] const u8)
{
    while (font.count & 3) != 0
    {
        font.add(0)
    }

    let tableOffset = cast(u32, font.count)
    font.add(table)
    writeBigU32(font, recordOffset + 8, tableOffset)
    writeBigU32(font, recordOffset + 12, cast(u32, table.count))
}

func buildPostFormat1Font(sfnt: [..] const u8)->Array!{u8} fail
{
    var maxpOffset = Swag.U32.Max
    var hheaOffset = Swag.U32.Max
    var postRecord = 0_u64
    let tableCount = try readU16(sfnt, 4)
    for index in tableCount
    {
        let record = 12_u64 + cast(u64, index) * 16
        let tag    = try readU32(sfnt, record)
        if tag == TAG_MAXP
        {
            maxpOffset = try readU32(sfnt, record + 8)
        }
        else if tag == TAG_HHEA
        {
            hheaOffset = try readU32(sfnt, record + 8)
        }
        else if tag == TAG_POST
        {
            postRecord = record
        }
    }

    Swag.require(maxpOffset != Swag.U32.Max and hheaOffset != Swag.U32.Max and postRecord != 0)

    var result: Array!{u8}
    result.add(sfnt)
    writeBigU16(ref result, maxpOffset + 4, 258)
    writeBigU16(ref result, hheaOffset + 34, 258)

    var post: Array!{u8}
    post.resize(32)
    writeBigU32(ref post, 0, 0x00010000)
    appendPostTable(ref result, postRecord, post.toSlice())
    return result
}

// Replaces the sfnt `post` table with a small synthetic name map for parser tests.
func buildPostFormat2Font(sfnt: [..] const u8, firstGlyph, firstNameIndex: u16, secondGlyph, secondNameIndex: u16, customNames: [..] const string, truncate: bool = false)->Array!{u8} fail
{
    var glyphCount = 0_u16
    var postRecord = 0_u64
    let tableCount = try readU16(sfnt, 4)
    for index in tableCount
    {
        let record = 12_u64 + cast(u64, index) * 16
        let tag    = try readU32(sfnt, record)
        if tag == TAG_MAXP
        {
            let offset = try readU32(sfnt, record + 8)
            glyphCount = try readU16(sfnt, offset + 4)
        }
        else if tag == TAG_POST
        {
            postRecord = record
        }
    }

    Swag.require(glyphCount > secondGlyph)
    Swag.require(postRecord != 0)

    var post: Array!{u8}
    post.resize(34 + cast(u64, glyphCount) * 2)
    writeBigU32(ref post, 0, 0x00020000)
    writeBigU16(ref post, 32, glyphCount)
    writeBigU16(ref post, 34 + cast(u64, firstGlyph) * 2, firstNameIndex)
    writeBigU16(ref post, 34 + cast(u64, secondGlyph) * 2, secondNameIndex)
    for name in customNames
    {
        post.add(cast(u8, name.count))
        post.add(cast([..] const u8, name))
    }

    if truncate and post.count
    {
        post.resize(post.count - 1)
    }

    var result: Array!{u8}
    result.add(sfnt)
    appendPostTable(ref result, postRecord, post.toSlice())
    return result
}

func buildPostFormat25Font(sfnt: [..] const u8, glyphIndex: u16, standardNameIndex: u8)->Array!{u8} fail
{
    var postRecord = 0_u64
    var maxpOffset = Swag.U32.Max
    var hheaOffset = Swag.U32.Max
    let tableCount = try readU16(sfnt, 4)
    for index in tableCount
    {
        let record = 12_u64 + cast(u64, index) * 16
        let tag    = try readU32(sfnt, record)
        if tag == TAG_POST
        {
            postRecord = record
        }
        else if tag == TAG_MAXP
        {
            maxpOffset = try readU32(sfnt, record + 8)
        }
        else if tag == TAG_HHEA
        {
            hheaOffset = try readU32(sfnt, record + 8)
        }
    }

    Swag.require(postRecord != 0 and maxpOffset != Swag.U32.Max and hheaOffset != Swag.U32.Max)
    Swag.require(258 > glyphIndex)

    var post: Array!{u8}
    post.resize(34 + 258)
    writeBigU32(ref post, 0, 0x00025000)
    writeBigU16(ref post, 32, 258)
    post[34 + glyphIndex] = cast(u8, cast(s16, standardNameIndex) - cast(s16, glyphIndex))

    var result: Array!{u8}
    result.add(sfnt)
    writeBigU16(ref result, maxpOffset + 4, 258)
    writeBigU16(ref result, hheaOffset + 34, 258)
    appendPostTable(ref result, postRecord, post.toSlice())
    return result
}

func buildPostFormat3Font(sfnt: [..] const u8)->Array!{u8} fail
{
    var postRecord = 0_u64
    let tableCount = try readU16(sfnt, 4)
    for index in tableCount
    {
        let record = 12_u64 + cast(u64, index) * 16
        if try readU32(sfnt, record) == TAG_POST
        {
            postRecord = record
        }
    }

    Swag.require(postRecord != 0)

    var post: Array!{u8}
    post.resize(32)
    writeBigU32(ref post, 0, 0x00030000)
    var result: Array!{u8}
    result.add(sfnt)
    appendPostTable(ref result, postRecord, post.toSlice())
    return result
}

func truncatePostTable(font: *Array!{u8}, length: u32)
{
    for index in readBigU16(font, 4)
    {
        let record = 12_u64 + cast(u64, index) * 16
        if readBigU32(font, record) == TAG_POST
        {
            writeBigU32(font, record + 12, length)
            return
        }
    }

    Swag.panic("post table missing from test font", #curlocation)
}

// TrueType post format 2 maps Macintosh standard names and font-specific Pascal strings.
#test
{
    let bytes = loadFontBytes("arial-regular.ttf")
    var font  = expect buildPostFormat2Font(bytes.toSlice(), 36, 36, 200, 258, ["CustomGlyph"])
    let face  = expect Face.load(font.toSlice())
    defer face.destroy()
    font.fill(0)

    Swag.require(face.glyphIndexByName("A") == 36)
    Swag.require(face.glyphIndexByName("CustomGlyph") == 200)
    Swag.require(face.glyphIndexByName("MissingGlyph") == 0)
    Swag.require(face.glyphName(36) == "A")
    Swag.require(face.glyphName(200) == "CustomGlyph")
    Swag.require(face.glyphName(face.glyphCount) == null)
}

// Duplicate names preserve the first glyph index, matching the CFF and Type 1 maps.
#test
{
    let bytes = loadFontBytes("arial-regular.ttf")
    let font  = expect buildPostFormat2Font(bytes.toSlice(), 200, 258, 201, 259, ["Repeated", "Repeated"])
    let face  = expect Face.load(font.toSlice())
    defer face.destroy()

    Swag.require(face.glyphIndexByName("Repeated") == 200)
    Swag.require(face.glyphName(200) == "Repeated")
    Swag.require(face.glyphName(201) == "Repeated")
}

// Custom name indices without their complete Pascal-string payload are rejected.
#test
{
    let bytes = loadFontBytes("arial-regular.ttf")
    let font  = expect buildPostFormat2Font(bytes.toSlice(), 200, 258, 201, 259, ["OnlyOne"], true)
    var rejected: Swag.Error
    discard catch Face.load(font.toSlice()) into rejected
    Swag.require(rejected.value() != null)
}

// Format 2.5 offsets address the same Macintosh standard glyph names.
#test
{
    let bytes = loadFontBytes("arial-regular.ttf")
    let font  = expect buildPostFormat25Font(bytes.toSlice(), 36, 36)
    let face  = expect Face.load(font.toSlice())
    defer face.destroy()

    Swag.require(face.glyphIndexByName("A") == 36)
    Swag.require(face.glyphName(36) == "A")
}

// Format 1 gives each glyph its position in the Macintosh standard order.
#test
{
    let bytes = loadFontBytes("arial-regular.ttf")
    let font  = expect buildPostFormat1Font(bytes.toSlice())
    let face  = expect Face.load(font.toSlice())
    defer face.destroy()

    Swag.require(face.glyphIndexByName("A") == 36)
    Swag.require(face.glyphName(36) == "A")
}

// Format 3 carries no glyph names.
#test
{
    let bytes = loadFontBytes("arial-regular.ttf")
    let font  = expect buildPostFormat3Font(bytes.toSlice())
    let face  = expect Face.load(font.toSlice())
    defer face.destroy()

    Swag.require(face.glyphIndexByName("A") == 0)
    Swag.require(face.glyphName(0) == null)
}

// CFF and Type 1 names borrow the corresponding name already owned by their font data.
#test
{
    var cffFace: FaceImpl
    cffFace.face.setGlyphCount(3)
    cffFace.outlineSource = .Cff
    cffFace.cff.glyphNames.entries.add([".notdef", "fi", ""])
    Swag.require(cffFace.face.glyphName(0) == ".notdef")
    Swag.require(cffFace.face.glyphName(1) == "fi")
    Swag.require(cffFace.face.glyphName(2) == null)
    Swag.require(cffFace.face.glyphName(3) == null)

    var type1Face: FaceImpl
    type1Face.face.setGlyphCount(2)
    type1Face.outlineSource = .Type1
    type1Face.type1.glyphNames.add(".notdef")
    type1Face.type1.glyphNames.add("Aacute")
    Swag.require(type1Face.face.glyphName(0) == ".notdef")
    Swag.require(type1Face.face.glyphName(1) == "Aacute")
    Swag.require(type1Face.face.glyphName(2) == null)
}

// A post table shorter than its fixed header is rejected even for format 3.
#test
{
    let bytes = loadFontBytes("arial-regular.ttf")
    var font  = expect buildPostFormat3Font(bytes.toSlice())
    truncatePostTable(ref font, 11)
    var rejected: Swag.Error
    discard catch Face.load(font.toSlice()) into rejected
    Swag.require(rejected.value() != null)
}

// A full batch of Pascal strings leaves the final record subject to its declared length.
#test
{
    var table: Array!{u8}
    table.resize(44)
    writeBigU16(ref table, 32, 5)
    for index in 5
    {
        writeBigU16(ref table, 34 + index * 2, cast(u16, 258 + index))
    }

    for index in 4
    {
        let start = table.count
        table.resize(start + 256)
        table[start] = 255
        Memory.set(table.storage() + start + 1, cast(u8, 'A' + index), 255)
    }

    table.add([4_u8, 'T'_u8, 'a'_u8, 'i'_u8, 'l'_u8])

    var faceData: FaceImpl
    faceData.face.setGlyphCount(5)
    expect parsePostGlyphNames(ref faceData.postNames, faceData.face.glyphCount, table.toSlice(), 0x00020000)
    for index in 4
    {
        let name = unwrap faceData.face.glyphName(cast(u32, index))
        Swag.require(name.count == 255 and name[0] == cast(u8, 'A' + index))
    }

    Swag.require(faceData.face.glyphName(4) == "Tail")

    var truncated: FaceImpl
    truncated.face.setGlyphCount(5)
    table.removeBack()
    var rejected: Swag.Error
    catch parsePostGlyphNames(ref truncated.postNames, truncated.face.glyphCount, table.toSlice(), 0x00020000) into rejected
    Swag.require(rejected.value() != null)
}

// Long runs of equal-length names can include irregular strings and a partial tail.
#test
{
    const GlyphCount = 1027_u16
    const Names      = ["uni1234", "uni1235", "longerName", "A", "tail"]
    var table:    Array!{u8}
    var expected: Array!{string}
    table.resize(34 + GlyphCount * 2)
    writeBigU16(ref table, 32, GlyphCount)
    for index in GlyphCount
    {
        writeBigU16(ref table, 34 + index * 2, cast(u16, 258 + index))
        let name  = index == 8 ? Names[2] : (index == 61 ? Names[3] : Names[index % 2])
        let value = index + 1 == GlyphCount ? Names[4] : name
        expected.add(value)
        table.add(cast(u8, value.count))
        table.add(cast([..] const u8, value))
    }

    var faceData: FaceImpl
    faceData.face.setGlyphCount(GlyphCount)
    expect parsePostGlyphNames(ref faceData.postNames, GlyphCount, table.toSlice(), 0x00020000)
    for index in GlyphCount
    {
        Swag.require(faceData.face.glyphName(cast(u32, index)) == expected[index])
    }

    Swag.require(faceData.face.glyphIndexByName(Names[1]) == 1)
    Swag.require(faceData.face.glyphIndexByName(Names[4]) == GlyphCount - 1)

    var truncated: FaceImpl
    truncated.face.setGlyphCount(GlyphCount)
    table.removeBack()
    var rejected: Swag.Error
    catch parsePostGlyphNames(ref truncated.postNames, GlyphCount, table.toSlice(), 0x00020000) into rejected
    Swag.require(rejected.value() != null)
}

// A shared post table owns its names and lazily built reverse index until the last face closes.
#test
{
    let bytes = loadFontBytes("arial-regular.ttf")
    let font  = expect buildPostFormat2Font(bytes.toSlice(), 36, 36, 200, 258, ["SharedName"])
    var allocator: Swag.Allocator
    allocator.setup()
    defer allocator.releaseAll()
    let allocationView: IAllocator = ref allocator
    let baseline = allocator.stats().countAlloc

    var source  = FontSource.copy(font.toSlice(), allocationView)
    let first   = expect source.loadFace()
    let second  = expect source.loadFace()
    let backing = cast(*FaceImpl, cast(*void, second))
    Swag.require(backing.sharedPostNames != null)
    Swag.require(first.glyphIndexByName("SharedName") == 200)
    Swag.require(backing.sharedPostNames.ready.isRaised())
    source = {}
    first.destroy()

    Swag.require(second.glyphName(200) == "SharedName")
    Swag.require(second.glyphIndexByName("SharedName") == 200)
    second.destroy()
    Swag.require(allocator.stats().countAlloc == baseline)
}
