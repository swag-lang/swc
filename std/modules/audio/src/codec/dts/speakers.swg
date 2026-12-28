#global #[Swag.StrictSafety]
#global namespace Dts

// Speakers of the DTS-HD masks, table 6-22.
const SpeakerCenter        = 0x001_u32
const SpeakerLeft          = 0x002_u32
const SpeakerRight         = 0x004_u32
const SpeakerSurroundLeft  = 0x008_u32
const SpeakerSurroundRight = 0x010_u32
const SpeakerLowFrequency  = 0x020_u32
const SpeakerRearCenter    = 0x040_u32
const SpeakerRearPair      = 0x180_u32
const SpeakerSidePair      = 0x600_u32

// Bits from the surround pair to the side one.
const SideToSurround = 6_u32

// The most channels one sound has.
const MaxSpeakers = 8_u32

// Returns the WAVE position of one speaker, or zero without one. `all` are the speakers of the
// sound: the surround pair is at the back, unless other speakers are there. The wide pair in front is at
// the sides, the nearest place there is.
func wavePosition(speaker, all: u32)->u32
{
    const Positions: [25] u32 = [
        0x0004, 0x0001, 0x0002, 0x0010, 0x0020, 0x0008, 0x0100, 0x0010,
        0x0020, 0x0200, 0x0400, 0x0040, 0x0080, 0x1000, 0x2000, 0x4000,
        0, 0x0200, 0x0400, 0x0800, 0, 0, 0x1_0000, 0x8000,
        0x2_0000]
    const Surround = SpeakerSurroundLeft | SpeakerSurroundRight
    let index = Swag.trailingZeros(speaker)
    if index >= Positions.count
    {
        return 0
    }

    let isAside = (speaker & Surround) != 0 and (all & (SpeakerRearCenter | SpeakerRearPair)) != 0
    return isAside ? Positions[index] << 5 : Positions[index]
}

// Returns the WAVE mask of `speakers`, or zero when it cannot name each of them once.
func waveMask(speakers: u32)->u32
{
    var result: u32
    var rest = speakers
    while rest
    {
        let speaker  = rest & (~rest + 1)
        let position = wavePosition(speaker, speakers)
        if not position or (result & position) != 0
        {
            return 0
        }

        result |= position
        rest   &= ~speaker
    }

    return result
}

// Returns the usual speakers of a number of channels, for a stream that does not name them.
func usualSpeakers(channels: u32)->u32
{
    const Layouts: [9] u32 = [0, 0x001, 0x006, 0x007, 0x01E, 0x01F, 0x03F, 0x07F, 0x1BF]
    return channels < Layouts.count ? Layouts[channels] : 0
}
