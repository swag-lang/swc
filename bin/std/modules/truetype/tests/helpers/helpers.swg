#global internal

using Swag, Core

struct OutlineCounter
{
    moves:  u32
    lines:  u32
    conics: u32
}

private func testSourceRoot()->String
{
    let helpersDir = Path.directoryName(#curlocation.fileName)
    return unwrap Path.directoryName(helpersDir)
}

// A fixture is required even if its contents are expected to fail parsing.
func getTestFixturePath(fileName: string)->String
{
    let extension = Path.extension(fileName) orelse ""
    Swag.require(extension.count > 1)
    let path = Path.combine(testSourceRoot(), "fixtures", String.toLower(extension[1 to]), fileName)
    Swag.require(File.exists(path))
    return path
}

func loadFontBytes(fileName: string = "segoe-ui.ttf")->Array!{u8} => expect File.readAllBytes(getTestFixturePath(fileName))

func writeBigU32(buffer: *Array!{u8}, offset: u64, value: u32)
{
    buffer[offset]     = Math.byteAt(value, 3)
    buffer[offset + 1] = Math.byteAt(value, 2)
    buffer[offset + 2] = Math.byteAt(value, 1)
    buffer[offset + 3] = Math.byteAt(value, 0)
}

func writeBigU16(buffer: *Array!{u8}, offset: u64, value: u16)
{
    buffer[offset]     = Math.byteAt(value, 1)
    buffer[offset + 1] = Math.byteAt(value, 0)
}

func readBigU16(buffer: *Array!{u8}, offset: u64)->u16 => Math.make16(buffer[offset], buffer[offset + 1])

func readBigU32(buffer: *Array!{u8}, offset: u64)->u32
{
    return Math.make32(buffer[offset], buffer[offset + 1], buffer[offset + 2], buffer[offset + 3])
}

struct FaceScope
{
    bytes: Array!{u8}
    face:  maybe *Face
}

impl FaceScope
{
    mtd init(fileName: string = "segoe-ui.ttf")
    {
        .bytes = loadFontBytes(fileName)

        .face = expect Face.load(.bytes.toSlice())
        Swag.require(.face != null)
    }

    mtd opDrop()
    {
        if .face
        {
            .face.destroy()
            .face = null
        }
    }
}

func getFaceData(face: maybe *Face)->*FaceImpl
{
    let safeFace = unwrap face
    return cast(*FaceImpl, cast(*void, safeFace))
}

func countBitmapCoverage(bitmap: *const Bitmap)->u32
{
    if not bitmap.buffer
    {
        return 0
    }

    var count = 0_u32
    for index in cast(u64, bitmap.width) * bitmap.rows
    {
        if bitmap.buffer[index] != 0
        {
            count += 1
        }
    }

    return count
}

func findPointWithNonZeroY(outline: *const Outline)->u32
{
    Swag.require(outline != null)
    let pts = unwrap outline.points
    for index in cast(u32, outline.pointCount)
    {
        if pts[index].y != 0
        {
            return index
        }
    }

    Swag.require(false)
    return 0
}

const ReaderBytes:     [8] u8 = [0x12, 0x34, 0xFF, 0x80, 0x80, 0x00, 0x00, 0x01]
const ReaderS32Bytes:  [4] u8 = [0xFF, 0xFF, 0xFF, 0x80]
const FixedPointBytes: [2] u8 = [0x20, 0x00]
const BrokenFontBytes: [8] u8 = ['b'_u8, 'a'_u8, 'd'_u8, 0x00, 0x01, 0x02, 0x03, 0x04]

const Cmap4Fixture: [32] u8 = [
    0x00, 0x04, 0x00, 0x20, 0x00, 0x00, 0x00, 0x04,
    0x00, 0x04, 0x00, 0x01, 0x00, 0x00, 0x00, 0x41,
    0xFF, 0xFF, 0x00, 0x00, 0x00, 0x41, 0xFF, 0xFF,
    0xFF, 0xC2, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00]

const Cmap12Fixture: [28] u8 = [
    0x00, 0x0C, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x1C,
    0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x01,
    0x00, 0x01, 0x00, 0x00,
    0x00, 0x01, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x07]

// One trimmed run of three codes starting at 'A'.
const Cmap6Fixture: [16] u8 = [
    0x00, 0x06,
    0x00, 0x10,
    0x00, 0x00,
    0x00, 0x41,
    0x00, 0x03,
    0x00, 0x05, 0x00, 0x06, 0x00, 0x07]

// A trimmed Unicode run of three codes beginning at U+1F600.
const Cmap10Fixture: [26] u8 = [
    0x00, 0x0A,
    0x00, 0x00,
    0x00, 0x00, 0x00, 0x1A,
    0x00, 0x00, 0x00, 0x00,
    0x00, 0x01, 0xF6, 0x00,
    0x00, 0x00, 0x00, 0x03,
    0x00, 0x07, 0x00, 0x00, 0x00, 0x09]

// One group folding every code from 'A' to 'Z' onto glyph 9, which is the shape of
// a last-resort face.
const Cmap13Fixture: [28] u8 = [
    0x00, 0x0D, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x1C,
    0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x01,
    0x00, 0x00, 0x00, 0x41,
    0x00, 0x00, 0x00, 0x5A,
    0x00, 0x00, 0x00, 0x09]

// A whole 'cmap' table pairing a Windows format-4 subtable, which maps 'A' to glyph
// 3, with a Unicode format-14 subtable declaring two variation selectors:
// U+FE0E covers U+0041 through U+0043 by default, and U+FE0F maps U+0042 to glyph 42.
const CmapVariationFixture: [101] u8 = [
    0x00, 0x00,
    0x00, 0x02,
    0x00, 0x03, 0x00, 0x01, 0x00, 0x00, 0x00, 0x14,
    0x00, 0x00, 0x00, 0x05, 0x00, 0x00, 0x00, 0x34,
    0x00, 0x04, 0x00, 0x20, 0x00, 0x00, 0x00, 0x04,
    0x00, 0x04, 0x00, 0x01, 0x00, 0x00, 0x00, 0x41,
    0xFF, 0xFF, 0x00, 0x00, 0x00, 0x41, 0xFF, 0xFF,
    0xFF, 0xC2, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x0E,
    0x00, 0x00, 0x00, 0x31,
    0x00, 0x00, 0x00, 0x02,
    0x00, 0xFE, 0x0E, 0x00, 0x00, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00,
    0x00, 0xFE, 0x0F, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x28,
    0x00, 0x00, 0x00, 0x01,
    0x00, 0x00, 0x41, 0x02,
    0x00, 0x00, 0x00, 0x01,
    0x00, 0x00, 0x42, 0x00, 0x2A]

// A twelve-byte OpenType header declaring no table at all. The container is one this
// module reads, so the failure has to come from the missing tables rather than the
// signature.
const OpenTypeCffBytes: [12] u8 = ['O'_u8, 'T'_u8, 'T'_u8, 'O'_u8, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
const WoffBytes:        [12] u8 = ['w'_u8, 'O'_u8, 'F'_u8, 'F'_u8, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
const Woff2Bytes:       [12] u8 = ['w'_u8, 'O'_u8, 'F'_u8, '2'_u8, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]

// Rejected loads are caught by tests without weakening the successful face type.
func checkFaceLoad(bytes: [..] const u8) fail { (try Face.load(bytes)).destroy() }
func checkFaceLoadAt(bytes: [..] const u8, index: u32) fail { (try Face.loadAt(bytes, index)).destroy() }
