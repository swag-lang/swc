//! Format: MPEG-4 Part 2 (Simple and Advanced Simple Profile) decoder component.
//! Supported: Rectangular 8-bit 4:2:0 video object layers: I, P, B and GMC planes, half- and quarter-sample motion, four motion vectors a macroblock, unrestricted vectors, interlaced pictures, intra AC/DC prediction, data partitioning with reversible codes, and both the H.263 and MPEG quantisers.
//! Not supported: Static sprites, sprite brightness, scalability, reduced resolution, new prediction, complexity estimation, and arbitrary object shapes.
//! Role: This file owns what is known of the encoders that departed from the format, and how a stream names its encoder.
//
#global #[Swag.StrictSafety]
#global namespace Mpeg4
#global internal

using Core

// How the vector of a quarter-sample macroblock is halved for the chrominance planes.
enum QuarterChroma: u8
{
    Standard     // Towards zero, clause 7.6.5.
    LastBit      // Rounded down, with the lost bit put back.
    Eighths      // Rounded down, plus one for three of the eight last positions.
}

// Where the encoder of a stream departed from the format.
//
// An encoder predicts from its own reconstruction, so a stream made with a mistake shows
// correctly only when the decoder repeats it. Encoders sign their streams in the user data,
// which tells these apart.
struct EncoderHabits
{
    quarterChroma: QuarterChroma
    wholeDirect:   bool     // A direct macroblock with one vector is filtered as one block.
    fieldChroma:   bool     // The lines of a chrominance field vector are cut, not rounded.
    splitFields:   bool     // A quarter-sample field is filtered as two blocks side by side.
    isXvid:        bool     // XviD also signs as the DivX build it stands in for.
}

// The first DivX 5 build whose quarter-sample chrominance follows the format.
private const RepairedDivxBuild = 1814_u32

impl EncoderHabits
{
    // Reads one user data section, and keeps what is known when it names no encoder.
    mtd read(text: [..] const u8)
    {
        if startsWith(text, "Lavc") or startsWith(text, "FFmpeg")
        {
            deref me = {splitFields: true}
        }
        else if startsWith(text, "XviD")
        {
            let build = readNumber(text, 4).value
            deref me = {quarterChroma: build <= 1 ? QuarterChroma.LastBit : .Standard, isXvid: true}
        }
        else if startsWith(text, "DivX") and not .isXvid
        {
            // `DivX503b1393p` and `DivX501Build413` both state a version and a build.
            let version = readNumber(text, 4)
            var at      = version.at
            while at < text.count and not isDigit(text[at]) and at < version.at + 5
            {
                at += 1
            }

            let build = readNumber(text, at)
            if build.at == at
            {
                return
            }

            deref me     = {}
            .wholeDirect = true
            .fieldChroma = true
            if version.value >= 500 and build.value < RepairedDivxBuild
            {
                .quarterChroma = version.value > 502 ? QuarterChroma.Eighths : .LastBit
            }
        }
    }
}

private func startsWith(text: [..] const u8, name: string)->bool
{
    if text.count < name.count
    {
        return false
    }

    for index in name.count
    {
        if text[index] != name[index]
        {
            return false
        }
    }

    return true
}

private func isDigit(value: u8)->bool => value >= '0' and value <= '9'

// Reads the decimal digits at `at`, and says where they end.
private func readNumber(text: [..] const u8, at: u64)->struct {value: u32, at: u64}
{
    var index = at
    var value = 0_u32
    while index < text.count and isDigit(text[index]) and value < 1_000_000
    {
        value = value * 10 + cast(u32, text[index] - '0')
        index += 1
    }

    return {value, index}
}

// Halves one component of a quarter-sample vector the way `habit` names.
func halveQuarter(value: s32, habit: QuarterChroma)->s32
{
    switch habit
    {
    case .Standard:
        return value / 2

    case .LastBit:
        return (value >> 1) | (value & 1)

    case .Eighths:
        let last = value & 7
        return (value >> 1) + (last == 2 or last == 3 or last == 7 ? 1 : 0)
    }
}
