//! Format: Apple ProRes (SMPTE RDD 36) decoder component.
//! Supported: Frame headers of versions 0 and 1, and the picture headers and slice tables of progressive and interlaced frames.
//! Not supported: ProRes RAW, whose streams share nothing but the name, and slices taller than one macroblock.
//! Role: This file owns the syntax above the slice layer and the names of the profiles.
//
#global #[Swag.StrictSafety]
#global namespace ProRes
#global internal

using Core, Core.Errors, Pixel, Audio

// The profiles, by the four characters a container names them with.
private struct Profile
{
    fourCc: u32
    name:   string
}

private const Profiles = [
    Profile{Mp4.fourCc('a'_u32, 'p'_u32, 'c'_u32, 'o'_u32), "Apple ProRes 422 Proxy"},
    Profile{Mp4.fourCc('a'_u32, 'p'_u32, 'c'_u32, 's'_u32), "Apple ProRes 422 LT"},
    Profile{Mp4.fourCc('a'_u32, 'p'_u32, 'c'_u32, 'n'_u32), "Apple ProRes 422"},
    Profile{Mp4.fourCc('a'_u32, 'p'_u32, 'c'_u32, 'h'_u32), "Apple ProRes 422 HQ"},
    Profile{Mp4.fourCc('a'_u32, 'p'_u32, '4'_u32, 'h'_u32), "Apple ProRes 4444"},
    Profile{Mp4.fourCc('a'_u32, 'p'_u32, '4'_u32, 'x'_u32), "Apple ProRes 4444 XQ"}]

// Returns the name of the profile `fourCc` stands for, or null when it is not a ProRes one.
func codecName(fourCc: u32)->maybe string
{
    for profile in Profiles where profile.fourCc == fourCc
    {
        return profile.name
    }

    return null
}

// The most bytes a frame takes up to the end of its header: the atom, the fixed fields and two
// matrices.
const MaxSetupSize = AtomHeaderSize + FixedHeaderSize + 2 * MatrixSize

private const AtomHeaderSize    = 8_u64
private const FixedHeaderSize   = 20_u64
private const MatrixSize        = 64_u64
private const PictureHeaderSize = 8_u64
private const SliceEntrySize    = 2_u64
private const MinSliceSize      = 6_u64
private const DefaultWeight     = 4_u8

// The largest picture, twice the area of an 8192 by 8192 one. A few bytes a slice would otherwise
// claim gigabytes of samples.
private const MaxSamples = 16_384_u64 * 8192

// How the lines of a frame are coded. An interlaced frame holds one picture a field.
enum FrameStructure
{
    Progressive
    TopFieldFirst
    BottomFieldFirst
}

// The alpha samples a frame codes beside its colour.
enum AlphaKind
{
    None
    Bits8
    Bits16
}

struct FrameHeader
{
    width:              u32
    height:             u32
    is444:              bool
    structure:          FrameStructure
    alpha:              AlphaKind
    primaries:          u8     // H.273 codes. Zero leaves the choice to the container, as two does.
    transfer:           u8
    matrixCoefficients: u16
    lumaWeights:        [64] u8     // In raster order.
    chromaWeights:      [64] u8
}

impl FrameHeader
{
    // Reads the header at the start of `frame`, which `frameContent` returned. Returns its size.
    mtd read(frame: [..] const u8)->u64 fail
    {
        if frame.count < FixedHeaderSize
        {
            fail InvalidFormatError{"ProRes frame header is truncated"}
        }

        let size    = cast(u64, Math.make16(frame[0], frame[1]))
        let version = Math.make16(frame[2], frame[3])
        if version > 1
        {
            fail UnsupportedFormatError{"ProRes frame uses an unsupported bitstream version"}
        }

        let flags       = frame[19]
        let loadsLuma   = flags & 2 != 0
        let loadsChroma = flags & 1 != 0
        let content     = FixedHeaderSize + (loadsLuma ? MatrixSize : 0) + (loadsChroma ? MatrixSize : 0)
        if size < content or size > frame.count
        {
            fail InvalidFormatError{"ProRes frame header has an invalid size"}
        }

        .width  = Math.make16(frame[8], frame[9])
        .height = Math.make16(frame[10], frame[11])
        if not .width or not .height
        {
            fail InvalidFormatError{"ProRes frame has a zero dimension"}
        }

        if cast(u64, .width) * .height > MaxSamples
        {
            fail UnsupportedFormatError{"ProRes frame exceeds the largest supported picture"}
        }

        switch frame[12] >> 6
        {
        case 2:  .is444 = false
        case 3:  .is444 = true
        default: fail InvalidFormatError{"ProRes frame states a reserved chroma format"}
        }

        switch (frame[12] >> 2) & 3
        {
        case 0:  .structure = .Progressive
        case 1:  .structure = .TopFieldFirst
        case 2:  .structure = .BottomFieldFirst
        default: fail InvalidFormatError{"ProRes frame states a reserved interlace mode"}
        }

        switch frame[17] & 15
        {
        case 0:  .alpha = .None
        case 1:  .alpha = .Bits8
        case 2:  .alpha = .Bits16
        default: fail InvalidFormatError{"ProRes frame states a reserved alpha format"}
        }

        .primaries = frame[14]
        .transfer  = frame[15]
        .matrixCoefficients = frame[16]

        // A matrix the frame leaves out is flat. Chroma then takes the one of luma.
        var at = FixedHeaderSize
        if loadsLuma
        {
            Slice.copy(.lumaWeights, frame[at until at + MatrixSize])
            at += MatrixSize
        }
        else
        {
            Slice.fill(.lumaWeights, DefaultWeight)
        }

        .chromaWeights = .lumaWeights
        if loadsChroma
        {
            Slice.copy(.chromaWeights, frame[at until at + MatrixSize])
        }

        return size
    }

    mtd const isInterlaced()->bool => .structure != .Progressive

    mtd const mbWidth()->u32 => (.width + 15) / 16

    // The macroblock rows of one picture, a whole frame or one of its fields.
    mtd const mbHeight()->u32 => .isInterlaced() ? (.height + 31) / 32 : (.height + 15) / 16

    // Returns the colours the frame declares.
    mtd const color()->FrameColor =>
    {range: .Limited,
     primaries: colorCode(.primaries),
     transfer: colorCode(.transfer),
     matrix: colorCode(.matrixCoefficients)}

    // The matrix that turns the planes to RGB. `declared` is the one the container states, for a
    // frame that leaves its own unspecified.
    mtd const yuvMatrix(declared: u16)->YuvMatrix
    {
        for coefficients in [.matrixCoefficients, declared]
        {
            switch coefficients
            {
            case 1:     return .Bt709
            case 5, 6:  return .Bt601
            case 9, 10: return .Bt2020
            }
        }

        return .width >= 1280 or .height > 576 ? .Bt709 : .Bt601
    }
}

// Returns a stored frame without its `icpf` atom header, which Matroska takes off.
func frameContent(stored: [..] const u8)->[..] const u8
{
    if stored.count >= AtomHeaderSize and Utf8.startsWith(stored[4 to], "icpf")
    {
        return stored[AtomHeaderSize until stored.count]
    }

    return stored
}

// Where one slice lies in its frame and in its picture.
struct SliceRange
{
    start:   u64
    end:     u64
    mbX:     u32
    mbY:     u32
    mbCount: u32
}

// Lists the slices of the picture that begins at `start`. Returns the offset of its end.
func readPicture(frame: [..] const u8, start: u64, header: *const FrameHeader, slices: *Array!{SliceRange})->u64 fail
    where ends slices
{
    let left = frame.count - start
    if left < PictureHeaderSize
    {
        fail InvalidFormatError{"ProRes picture header is truncated"}
    }

    let bytes       = frame[start until frame.count]
    let headerSize  = cast(u64, bytes[0] >> 3)
    let pictureSize = cast(u64, Math.make32(bytes[1], bytes[2], bytes[3], bytes[4]))
    if headerSize < PictureHeaderSize or pictureSize < headerSize or pictureSize > left
    {
        fail InvalidFormatError{"ProRes picture header has an invalid size"}
    }

    let log2Width = cast(u32, bytes[7] >> 4)
    if log2Width > 3 or bytes[7] & 15
    {
        fail InvalidFormatError{"ProRes picture has an invalid slice size"}
    }

    // Slices fill a row from the left at their nominal width, then at the smaller powers of two
    // that end it. The count the header states is not needed, and decoders ignore it.
    let mbWidth   = header.mbWidth()
    let mbHeight  = header.mbHeight()
    let perRow    = (mbWidth >> log2Width) + Swag.countOnes(mbWidth & ((1_u32 << log2Width) - 1))
    let count     = cast(u64, perRow) * mbHeight
    let tableSize = count * SliceEntrySize
    if tableSize + count * MinSliceSize > pictureSize - headerSize
    {
        fail InvalidFormatError{"ProRes picture misses slices"}
    }

    slices.clear()
    slices.reserve(count)
    var entry = headerSize
    var at    = headerSize + tableSize
    for mbY in mbHeight
    {
        var mbX     = 0_u32
        var mbCount = 1_u32 << log2Width
        while mbX < mbWidth
        {
            while mbCount > mbWidth - mbX
            {
                mbCount >>= 1
            }

            let size = cast(u64, Math.make16(bytes[entry], bytes[entry + 1]))
            if size < MinSliceSize or size > pictureSize - at
            {
                fail InvalidFormatError{"ProRes slice has an invalid size"}
            }

            slices.add({start + at, start + at + size, mbX, mbY, mbCount})
            entry += SliceEntrySize
            at    += size
            mbX   += mbCount
        }
    }

    return start + pictureSize
}
