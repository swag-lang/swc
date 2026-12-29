#global #[Swag.StrictSafety]
#global public

using Core, Pixel

// Where the chroma samples of a subsampled picture lie among its luma samples.
//
// The names tell the place inside each square of two by two luma samples. In 4:2:2, only the
// horizontal place has a meaning.
enum ChromaLocation
{
    Unspecified     // The stream did not declare a place.
    Left            // Between the two luma samples of the left column.
    Center          // In the middle of the four luma samples.
    TopLeft         // On the upper left luma sample.
    Top             // Between the two luma samples of the upper row.
    BottomLeft      // On the lower left luma sample.
    Bottom          // Between the two luma samples of the lower row.
}

// The display a high dynamic range picture was graded on, as SMPTE ST 2086 describes it.
struct MasteringDisplay
{
    public
    {
        isPresent:        bool     // Whether the stream describes the display.
        primaries:        ColorPrimaries     // Chromaticities of red, green, blue and white.
        maximumLuminance: f32      // Brightest level, in candelas per square meter.
        minimumLuminance: f32      // Darkest level, in candelas per square meter.
    }
}

// The light levels of a whole high dynamic range program, as CTA-861.3 defines them.
struct ContentLight
{
    public
    {
        isPresent:           bool     // Whether the stream states the levels.
        maximumLevel:        u32      // Brightest pixel of the program, in candelas per square meter, or zero when unknown.
        maximumFrameAverage: u32      // Brightest average of one picture, in candelas per square meter, or zero when unknown.
    }
}

// What a stream declares about the colors of one picture.
//
// The codes are those of Rec. ITU-T H.273, and two stands for unspecified. A value the picture leaves
// unspecified comes from its container. One that neither states stays unspecified here, and the
// fields `matrix` and `studioRange` of the picture tell what the reader assumes instead.
struct FrameColor
{
    public
    {
        range:          VideoSampleRange     // Levels of the samples.
        primaries:      u8 = 2               // Color primaries code.
        transfer:       u8 = 2               // Transfer characteristics code. A stream that states a preferred one besides gives that one.
        matrix:         u8 = 2               // Matrix coefficients code.
        chromaLocation: ChromaLocation       // Place of the chroma samples.
        mastering:      MasteringDisplay     // Display the picture was graded on.
        contentLight:   ContentLight         // Light levels of the program.
    }
}

impl FrameColor
{
    // Reports whether the samples follow the PQ or the HLG curve of Rec. ITU-R BT.2100.
    mtd const isHighDynamicRange()->bool => .transfer == PqTransfer or .transfer == HlgTransfer

    // Takes from `declared` what this description leaves unspecified.
    internal mtd complete(declared: *const FrameColor)
    {
        .range          = .range == .Unspecified ? declared.range : .range
        .primaries      = .primaries == 2 ? declared.primaries : .primaries
        .transfer       = .transfer == 2 ? declared.transfer : .transfer
        .matrix         = .matrix == 2 ? declared.matrix : .matrix
        .chromaLocation = .chromaLocation == .Unspecified ? declared.chromaLocation : .chromaLocation
        if not .mastering.isPresent
        {
            .mastering = declared.mastering
        }

        if not .contentLight.isPresent
        {
            .contentLight = declared.contentLight
        }
    }
}

internal const PqTransfer  = 16_u8
internal const HlgTransfer = 18_u8

// Returns the location that `chroma_sample_loc_type` of H.264 and H.265 names.
internal func chromaLocationOf(code: u32)->ChromaLocation
{
    switch code
    {
    case 0:  return .Left
    case 1:  return .Center
    case 2:  return .TopLeft
    case 3:  return .Top
    case 4:  return .BottomLeft
    case 5:  return .Bottom
    default: return .Unspecified
    }
}

// Returns a primaries or transfer code that a container stores in a wider field, or two when it has no meaning.
internal func colorCode(value: u64)->u8 => value and value <= Swag.U8.Max ? cast(u8, value) : 2

// Returns a matrix code the same way. Zero stands for red, green and blue planes.
internal func matrixCode(value: u64)->u8 => value <= Swag.U8.Max ? cast(u8, value) : 2
