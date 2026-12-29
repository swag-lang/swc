//! Format: Avid DNxHD and DNxHR (VC-3, SMPTE ST 2019-1) decoder component.
//! Supported: Coding unit headers of every compression identifier, version 1 to 5.
//! Not supported: Time code, user data and the checksum at the end of a coding unit, which are skipped.
//! Role: This file owns what the header of a frame states, and the offsets of its macroblock rows.
//
#global #[Swag.StrictSafety]
#global namespace Dnxhd
#global internal

using Core, Core.Errors, Pixel

// Header fields, ST 2019-1 clause 9.3.
private const MinHeaderSize  = 640_u64
private const RowTableOffset = 0x170_u64
const FirstHrIdentity        = 1270_u32

// Bytes that are enough to read the size and the format of the pictures.
const MaxSetupSize = MinHeaderSize

// What one compression identifier stands for, ST 2019-1 tables C.1 and C.2.
struct Profile
{
    weights:  u32      // Number of the weights in annex D.
    codebook: u32      // Number of the first of three tables in annex E, divided by three.
    divisor:  u32      // Constant p of formula 10.1, as a shift.
    isField:  bool     // Each field is a coding unit of its own.
    isDeep:   bool     // Coefficients have thirteen bits, and the quantization range identifier can be 2 or 3.
}

struct FrameHeader
{
    profile:      Profile
    identity:     u32     // Compression identifier.
    headerSize:   u64
    width:        u32
    height:       u32     // Of the whole frame, for the two fields.
    mbWidth:      u32
    mbRows:       u32     // Of one coding unit.
    depth:        u32     // Bits of a sample: 8, 10 or 12.
    shiftX:       u32     // Chroma subsampling.
    shiftY:       u32
    isRgb:        bool
    isSecond:     bool     // The first coding unit holds the second field of the frame.
    isAdaptive:   bool     // Macroblocks choose between the frame and its fields.
    aspectWidth:  u32
    aspectHeight: u32
    matrix:       YuvMatrix
    statesMatrix: bool     // The stream tells its colour volume itself.
    isWideGamut:  bool     // That volume is the one of BT.2020 rather than BT.709.
}

// Returns what `identity` stands for, or nothing for an unknown one.
//
// Table C.2 of the 2026 edition gives the weights of table D.1 to identifier 1271. The files that
// exist use those of table D.4, and only these give their edges the same shape in every row.
private func findProfile(identity: u32)->Profile
{
    switch identity
    {
    case 1235: return {1, 0, 3, isDeep: true}
    case 1237: return {2, 1, 5}
    case 1238: return {3, 2, 5}
    case 1241: return {4, 0, 3, isField: true, isDeep: true}
    case 1242: return {5, 1, 5, isField: true}
    case 1243: return {6, 2, 5, isField: true}
    case 1244: return {7, 1, 5, isField: true}
    case 1250: return {8, 3, 3, isDeep: true}
    case 1251: return {9, 4, 5}
    case 1252: return {10, 5, 5}
    case 1253: return {2, 1, 5}
    case 1256: return {11, 0, 5, isDeep: true}
    case 1258: return {10, 5, 5}
    case 1259: return {2, 1, 5}
    case 1260: return {7, 1, 5}
    case 1270: return {11, 0, 5, isDeep: true}
    case 1271: return {4, 0, 5, isDeep: true}
    case 1272: return {3, 2, 5}
    case 1273: return {2, 1, 5}
    case 1274: return {2, 1, 5}
    case 1300: return {11, 2, 5}
    case 1301: return {11, 1, 5}
    default:   return {}
    }
}

// Returns the samples of a line that the identifier fixes, ST 2019-1 table C.1, or zero. Files of the
// narrow rasters can state the width of the picture they stand for.
private func lineSamples(identity: u32)->u32
{
    switch identity
    {
    case 1235, 1237, 1238, 1241, 1242, 1243, 1253, 1256: return 1920
    case 1250, 1251, 1252: return 1280
    case 1244, 1259, 1260: return 1440
    case 1258:             return 960
    default:               return 0
    }
}

// Reports whether `bytes` starts a coding unit.
func startsUnit(bytes: [..] const u8)->bool
{
    if bytes.count < 5
    {
        return false
    }

    let size = cast(u64, Math.make32(bytes[0], bytes[1], bytes[2], bytes[3]))
    return size >= MinHeaderSize and size < 0x10000 and not (size & 3) and bytes[4] and bytes[4] <= 5
}

impl FrameHeader
{
    // Reads the header of the first coding unit of a frame.
    mtd read(bytes: [..] const u8) fail
    {
        const FieldEncoding = 0x80_u8
        if bytes.count < MinHeaderSize or not startsUnit(bytes)
        {
            fail InvalidFormatError{"DNxHD frame has no valid header"}
        }

        .identity = Math.make32(bytes[0x28], bytes[0x29], bytes[0x2A], bytes[0x2B])
        .profile  = findProfile(.identity)
        if not .profile.weights
        {
            fail UnsupportedFormatError{"DNxHD compression identifier is unknown"}
        }

        .headerSize = Math.make32(bytes[0], bytes[1], bytes[2], bytes[3])
        .width      = Math.make16(bytes[0x1A], bytes[0x1B])
        let lines   = cast(u32, Math.make16(bytes[0x18], bytes[0x19]))
        let samples = lineSamples(.identity)
        if samples
        {
            .width = samples
        }

        .mbWidth = (.width + 15) / 16
        .mbRows  = (lines + 15) / 16
        .height  = .profile.isField ? lines * 2 : lines
        if not .width or not lines
        {
            fail InvalidFormatError{"DNxHD frame has no size"}
        }

        try DecodeOptions{}.checkImage(cast(s32, .width), cast(s32, .height), .RGB8)
        if RowTableOffset + cast(u64, .mbRows) * 4 > .headerSize
        {
            fail InvalidFormatError{"DNxHD header does not hold the offset of every macroblock row"}
        }

        // The sample depth tells how the range of the coefficients maps to the pictures. An identifier
        // with an eight-bit range states nothing else.
        let range = bytes[0x21] >> 5
        .depth = not .profile.isDeep ? 8 : range == 3 ? 12 : 10
        if .profile.isDeep and range != 2 and range != 3 and range != 1
        {
            fail InvalidFormatError{"DNxHD header has a reserved quantization range"}
        }

        let control = bytes[0x2C]
        let is444   = .identity == 1256 or .identity == 1270 or .identity == 1300 or .identity == 1301
        .shiftX     = is444 ? 0 : 1
        .shiftY     = not is444 and ((control >> 5) & 3) == 1 ? 1 : 0
        .isRgb      = is444 and (control & 1) != 0
        .isSecond   = .profile.isField and (bytes[5] & 1) != 0
        .isAdaptive = .identity == 1260
        .readAspect(bytes)

        let volume = (control >> 1) & 3
        .statesMatrix = volume != 3
        .isWideGamut  = volume == 1 or volume == 2
        .matrix       = .isRgb ? .Identity : volume == 1 or volume == 2 ? .Bt2020 : .Bt709
    }

    private mtd readAspect(bytes: [..] const u8)
    {
        .aspectWidth  = 1
        .aspectHeight = 1
        if .identity < FirstHrIdentity
        {
            // Rasters of 1440 and 960 samples a line stand for 1920 and 1280 square ones.
            if .width == 1440 or .width == 960
            {
                .aspectWidth  = 4
                .aspectHeight = 3
            }

            return
        }

        let width  = (cast(u32, (bytes[0x1C] >> 2) & 3) << 8) | bytes[0x1F]
        let height = (cast(u32, bytes[0x1C] & 3) << 8) | bytes[0x20]
        if width and height
        {
            .aspectWidth  = width
            .aspectHeight = height
        }
    }

    // Returns the bytes that code the macroblock row `row` of the coding unit `unit`.
    mtd const rowBytes(unit: [..] const u8, row: u64)->[..] const u8 fail
        where result from unit
    {
        func offsetOf(unit: [..] const u8, row: u64)->u64
        {
            let at = RowTableOffset + row * 4
            return cast(u64, Math.make32(unit[at], unit[at + 1], unit[at + 2], unit[at + 3]))
        }

        if unit.count <= .headerSize
        {
            fail InvalidFormatError{"DNxHD frame ends inside its header"}
        }

        let payload = unit.count - .headerSize
        let start   = offsetOf(unit, row)
        if start >= payload
        {
            fail InvalidFormatError{"DNxHD macroblock row starts past the end of its frame"}
        }

        var end = row + 1 < .mbRows ? offsetOf(unit, row + 1) : payload
        if end <= start or end > payload
        {
            end = payload
        }

        return unit[.headerSize + start until .headerSize + end]
    }
}
