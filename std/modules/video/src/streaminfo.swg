#global #[Swag.StrictSafety]
#global public

using Core

// Declared range of the coded picture samples.
enum VideoSampleRange
{
    Unspecified     // The stream did not declare a range.
    Limited         // The coded samples use video-range levels.
    Full            // The coded samples use full-range levels.
}

// Colour signalling in the initial AVC sequence parameter set.
struct AvcColorDescription
{
    public
    {
        range: VideoSampleRange       // The value of the full-range flag when present.
        hasColorDescription: bool     // Whether the SPS declares the three H.273 codes.

        primaries: u8 = 2     // H.273 colour primaries code, 2 for unspecified.
        transfer:  u8 = 2     // H.273 transfer characteristics code, 2 for unspecified.
        matrix:    u8 = 2     // H.273 matrix coefficients code, 2 for unspecified.
    }
}

// Numeric colour description carried by an ISO-BMFF visual sample entry.
enum IsoBmffColorKind
{
    None     // No supported numeric colour description was read.
    Nclx     // An ISO-BMFF `nclx` declaration with an explicit sample range.
    Nclc     // A QuickTime `nclc` declaration without a sample-range field.
}

// Source colour values declared by the selected visual sample entry's `colr` box.
//
// These values describe the container declaration independently of codec headers and rendering.
struct IsoBmffColorDescription
{
    public
    {
        kind:      IsoBmffColorKind     // Encoding of the numeric fields, or `.None` when absent.
        range:     VideoSampleRange     // Sample-range flag when the format contains one.
        primaries: u16                  // Original 16-bit colour primaries code.
        transfer:  u16                  // Original 16-bit transfer characteristics code.
        matrix:    u16                  // Original 16-bit matrix coefficients code.
    }
}

private const MaxRetainedIsoBmffBrands = 16_u64

// File-type declaration from the ISO-BMFF `ftyp` box.
//
// Brand codes keep the four original bytes as big-endian integers. The first sixteen
// compatible brands are retained in the order in which they appear.
struct IsoBmffFileType
{
    public
    {
        present:              bool     // Whether a well-formed file-type declaration was read.
        majorBrand:           u32      // FourCC of the file's major brand.
        minorVersion:         u32      // Revision of the major brand as declared by the file.
        compatibleBrandCount: u64      // Total compatible brands declared in the box.
    }

    internal compatibleBrands: [MaxRetainedIsoBmffBrands] u32
}

impl IsoBmffFileType
{
    // Returns how many compatible brands were retained for inspection.
    mtd const retainedBrandCount()->u64 => Math.min(.compatibleBrandCount, MaxRetainedIsoBmffBrands)

    // Returns a retained compatible brand in source order, or zero outside that range.
    mtd const compatibleBrand(index: u64)->u32 => index < .retainedBrandCount() ? .compatibleBrands[index] : 0
}

// Describes the video stream a codec opened or is about to write.
//
// It is what a decoder reports from the header of a stream, and what an encoder is handed
// before its first frame, so the two sides of a format describe a stream the same way.
struct StreamInfo
{
    public
    {
        width:  s32     // Frame width, in pixels.
        height: s32     // Frame height, in pixels.

        // Size the frame is meant to be shown at, in pixels, when that is not its stored size.
        //
        // A picture with non-square samples, common in television standards and disc sources, can store a
        // different width than its displayed width. H.264 and H.265 VUI, ISO-BMFF `pasp`, and Matroska
        // display geometry can state this ratio. Zero means the stored and displayed sizes match.
        displayWidth:  s32
        displayHeight: s32     // Display height in pixels; zero uses the stored frame height.

        sampleAspectWidth:  u32     // Declared horizontal sample spacing, or zero when unavailable.
        sampleAspectHeight: u32     // Declared vertical sample spacing, or zero when unavailable.

        // Source clockwise turns after sample-aspect correction, in the range 0 to 3.
        // Zero also covers absent or unsupported source transforms.
        displayRotationQuarterTurns: u32

        codecName: string = ""     // Name of the decoded picture codec; empty when the stream did not identify it.

        // Codec identifier of a picture track the reader could not decode while opening the
        // sound alone. Empty when a picture is available or the container has only sound.
        unavailablePictureCodec: String

        avcColor:        AvcColorDescription         // Colour from the initial AVC configuration of an ISO-BMFF track, when available.
        isoBmffFileType: IsoBmffFileType             // File-type declaration when the ISO-BMFF source supplies one.
        isoBmffColor:    IsoBmffColorDescription     // Numeric colour declaration of the selected ISO-BMFF visual sample entry.

        // Colors the container declares for its pictures: the values of ISO-BMFF `colr`, `vpcC`, `mdcv` and
        // `clli`, or of the Matroska `Colour` element. The color of each decoded frame completes what its
        // own stream states with them.
        color: FrameColor

        frameRate: FrameRate     // Exact playback rate.

        // Number of frames in the stream, or zero when the format cannot report it without decoding the whole stream.
        //
        // Zero is not an error and not an empty stream: it means the count is unknown, so a
        // caller reads frames in order until decoding fails at the end of the stream instead
        // of driving a bounded loop. It is always zero when an encoder is handed one, since a
        // writer accepts frames until it is ended.
        frameCount: u64
    }
}
