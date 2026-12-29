#global #[Swag.StrictSafety]
//! Format: VC-1 (SMPTE ST 421) pictures as containers store them.
//! Supported: Pictures of every profile, with or without start codes, and pictures that repeat the one before them.
//! Not supported: This file does not read past the start of a picture header.
//! Role: This file tells the indexes of the containers what a stored picture refers to, and when it is shown.
//
#global namespace Vc1
#global internal

using Core, Core.Errors

using Mpeg2

// Bytes at the start of a sample that hold the headers of the advanced profile.
const MaxSetupSize = 4096_u64

// Bytes that hold the start of a picture header, whatever its fields.
const KindBytes = 8_u64

// What an index needs to know about a stored picture.
struct PictureSummary
{
    isSync:      bool     // It refers to no other picture.
    isReference: bool     // Later pictures refer to it, and the ones shown before it follow it.
}

// Describes the picture whose header starts `header`.
func summarize(sequence: *const Sequence, header: [..] const u8)->PictureSummary fail
{
    var storage: [KindBytes + PayloadPadding] u8
    let count = Math.min(header.count, KindBytes)
    Slice.copy(storage[0 until count], header[0 until count])
    var bits = Mpeg2.BitReader.create(storage, 0, count)
    var picture: PictureHeader
    if sequence.profile == .Advanced
    {
        picture.readAdvancedKind(ref bits, sequence)
    }
    else if header.count <= 1
    {
        return {isReference: true}
    }
    else
    {
        try picture.readMainKind(ref bits, sequence)
    }

    return {isSync: picture.kinds[0] == .Intra, isReference: picture.isReference()}
}

// Describes the picture of a stored sample, after the headers the advanced profile puts before it.
func summarizeSample(sequence: *const Sequence, sample: [..] const u8)->PictureSummary fail
{
    let headers = sequence.profile == .Advanced ? setupSize(sample) : 0
    return try summarize(sequence, skipFrameCode(sample[headers until sample.count]))
}

// Returns the bytes of a sample up to its picture: the headers of the advanced profile.
func setupSize(sample: [..] const u8)->u64
{
    var at = nextStartCode(sample, 0)
    if at
    {
        return 0
    }

    while at + StartCodeSize <= sample.count
    {
        let code = sample[at + 3]
        if code != CodeSequence and
           code != CodeEntryPoint and
           code != CodeSequenceUser and
           code != CodeEntryPointUser
        {
            return at
        }

        at = nextStartCode(sample, at + StartCodeSize)
    }

    return sample.count
}

// Returns the bytes of a picture after its start code, which a container can leave out.
func skipFrameCode(picture: [..] const u8)->[..] const u8
{
    let isMarked = picture.count >= StartCodeSize and nextStartCode(picture, 0) == 0
    return isMarked ? picture[StartCodeSize until picture.count] : picture
}

// Shares the times of stored pictures out in the order they are shown: `samples` gives each picture the
// time of the place it is stored in, and `isReference` tells the ones shown after those that follow them.
func reorderTimes(samples: *Array!{SampleEntry}, isReference: [..] const bool)
{
    var times: Array!{s64}
    for sample in samples
    {
        times.add(sample.presentationTime)
    }

    var held = Swag.U64.Max
    var next = 0_u64
    for index in samples.count
    {
        var shown = index
        if isReference[index]
        {
            shown = held
            held  = index
        }

        if shown != Swag.U64.Max
        {
            samples[shown].presentationTime = times[next]
            next += 1
        }
    }

    if held != Swag.U64.Max
    {
        samples[held].presentationTime = times[next]
    }
}
