#global #[Swag.StrictSafety]
//! Format: H.264/AVC decoder component.
//! Role: This file recognizes the encoder builds the decoder treats apart.
//
#global namespace H264
#global internal

using Core

// The first x264 build without the mistakes [[Decoder.legacy444]] names.
const X264First444Build = 151_u32

// Returns the x264 build an access unit names in its user data, or zero.
func x264BuildOf(sample: [..] const u8)->u32
{
    let marker = cast([..] const u8, "x264 - core ")
    if sample.count < marker.count
    {
        return 0
    }

    // The message comes before the first slice, after a few parameter sets at most.
    let end = Math.min(sample.count - marker.count, 4096_u64)
    for start in end where Core.Slice.equals(sample[start until start + marker.count], marker)
    {
        var build = 0_u32
        for value in sample[start + marker.count until sample.count] where build < 10_000
        {
            if value < '0' or value > '9'
            {
                break
            }

            build = build * 10 + (value - '0')
        }

        return build
    }

    return 0
}
