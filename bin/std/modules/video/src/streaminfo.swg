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

        avcColor: AvcColorDescription     // Colour from the initial AVC configuration of an ISO-BMFF track, when available.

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
