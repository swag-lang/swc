//! Format: Closed captions inside the stored pictures of MP4 and Matroska tracks.
//! Supported: The captions of H.264, H.265 and MPEG-2 pictures, found by the messages and user data in front of their slices.
//! Not supported: Pictures the container compressed.
//! Role: This file reads the start of stored pictures for captions, and tells soon whether a film has any.
//
#global #[Swag.StrictSafety]
#global internal

using Core

// How much of a picture is read. The messages come before its slices.
const CaptionHeadBytes = 8 * 1024_u64

// How many pictures tell whether a film has captions. Broadcasts reserve the space in each of them.
private const ProbedPictures = 32_u64

// Collects the captions of the pictures of a track, in the order of the container.
struct StoredCaptions
{
    data:       Subtitle.CaptionData
    times:      Array!{f64}     // When each picture is shown, in seconds.
    rbsp:       Array!{u8}
    kind:       PictureKind
    lengthSize: u32
    isOver:     bool = true     // The track has no captions, and no other picture needs to be read.
}

impl StoredCaptions
{
    // Prepares to read the pictures of a track, whose decoder record is `config`.
    mtd start(kind: PictureKind, config: [..] const u8)
    {
        const AvcLengthAt  = 4_u64
        const HevcLengthAt = 21_u64
        .kind = kind
        switch kind
        {
        case .Mpeg2:
            .isOver = false

        case .Avc, .Hevc:
            let at = kind == .Avc ? AvcLengthAt : HevcLengthAt
            .isOver     = config.count <= at
            .lengthSize = .isOver ? 0 : cast(u32, (config[at] & 3)) + 1

        default:
            .isOver = true
        }
    }

    // Takes the next picture, shown at `time` seconds. `head` holds its first bytes.
    mtd accept(head: [..] const u8, time: f64)
        where ends .data.pairs
        where ends .times
        where ends .rbsp
    {
        if .isOver
        {
            return
        }

        .data.picture = cast(u32, .times.count)
        .times.add(time)
        .addPart(head)
        .isOver = (.times.count >= ProbedPictures and not .data.isPresent) or .times.count >= Swag.U32.Max
    }

    // Takes the start of the second field of the last picture.
    mtd addPart(head: [..] const u8)
        where ends .data.pairs
        where ends .rbsp
    {
        if .kind == .Mpeg2
        {
            .readUserData(head)
        }
        else
        {
            .readUnits(head)
        }
    }

    // Decodes what was collected. `origin` is the time at which the timeline of the reader starts.
    mtd decode(origin: f64)->Array!{Subtitle.Track}
    {
        if .data.pairs.isEmpty()
        {
            return {}
        }

        var first = Swag.F64.Inf
        var last  = 0_f64
        for ref time in .times
        {
            deref time -= origin
            if deref time >= 0
            {
                first = Math.min(first, deref time)
                last  = Math.max(last, deref time)
            }
        }

        // The last picture lasts as long as the others.
        let interval = .times.count > 1 and last > first ? (last - first) / (.times.count - 1) : 0.04_f64
        return .data.decode(.times.toSlice(), last + interval)
    }

    private mtd readUserData(head: [..] const u8)
    {
        const FirstSlice = 1_u8
        const LastSlice  = 0xAF_u8
        var at = Mpeg2.nextStartCode(head, 0)
        while at < head.count
        {
            let code = head[at + 3]
            let next = Mpeg2.nextStartCode(head, at + 4)
            if code >= FirstSlice and code <= LastSlice
            {
                return
            }

            if code == Mpeg2.CodeUserData
            {
                .data.addUserData(head[at + 4 until Math.min(next, head.count)])
            }

            at = next
        }
    }

    private mtd readUnits(head: [..] const u8)
    {
        const AvcMessages         = 6_u8
        const HevcMessages        = 39_u8
        const HevcFirstNonPicture = 32_u8
        let headerSize = .kind == .Avc ? 1_u64 : 2
        var at         = 0_u64
        while at + .lengthSize + headerSize < head.count
        {
            var size = 0_u64
            for byte in head[at until at + .lengthSize]
            {
                size = (size << 8) | byte
            }

            at += .lengthSize
            let kind      = .kind == .Avc ? head[at] & 31 : (head[at] >> 1) & 63
            let isPicture = .kind == .Avc ? kind >= 1 and kind <= 5 : kind < HevcFirstNonPicture
            if isPicture or size <= headerSize or size > head.count - at
            {
                return
            }

            if kind == (.kind == .Avc ? AvcMessages : HevcMessages)
            {
                unescapeRbsp(ref .rbsp, head[at + headerSize until at + size])
                .data.addMessages(.rbsp.toSlice())
            }

            at += size
        }
    }
}
