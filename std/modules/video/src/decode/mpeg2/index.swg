//! Format: MPEG-1 and MPEG-2 video (ISO/IEC 11172-2 and 13818-2) elementary stream.
//! Supported: Access units of frames and of field pairs, display order from the coding types, film cadences, and presentation times stated apart.
//! Not supported: Streams without an intra picture.
//! Role: This file lists the access units of a stream that no container indexes, and times them.
//
#global #[Swag.StrictSafety]
#global namespace Mpeg2
#global internal

using Core, Core.Errors

// Bounds a stream that is not what it claims to be.
private const MaxUnits    = 4 * 1_048_576_u64
private const MaxUnitSize = 64 * 1024 * 1024_u64

// The most a header this file reads takes past its start code: a sequence header with both of
// its matrices.
private const MaxHeaderSize = 140_u64

// Caption bytes for a picture, or for the frames of a group, take far fewer.
private const MaxUserData = 1024_u64

// Units per second of the times this file assigns.
const TimesPerSecond = 1_000_000_000_u64

// A stated time this near the one the display durations give is the same, rounded by its clock.
private const TimeTolerance = 1_000_000_s64

private const NoMark = Swag.U64.Max

// A presentation time a multiplex states for the first access unit that begins at or after a
// position of the elementary stream.
struct TimeMark
{
    offset: u64
    time:   s64     // In nanoseconds of the clock below.
    epoch:  u32     // Which clock states it. A multiplex joined from several restarts its clock.
}

// One access unit in decoding order.
private struct AccessUnit
{
    offset:       u64
    size:         u64
    kind:         u32              // Coding type of the frame, or of its first field.
    fields:       u32              // Halves of a frame period it is shown for.
    isUnreadable: bool             // A picture whose references the stream does not hold.
    mark:         u64 = NoMark     // The time the multiplex states for it.
}

// Lists the access units of an elementary stream, then orders and times them.
//
// Call `read` once, then `schedule`. The frames it builds go to `Mpeg2Stream.open` with
// `setup` as the configuration, and address the same stream `read` was given.
#[Swag.NoCopy]
struct PictureIndex
{
    sequence:   Sequence
    frames:     Array!{SampleEntry}     // Displayable pictures in decoding order.
    start:      s64            // Presentation time of the first picture shown.
    end:        s64            // When the last one leaves the screen.
    setup:      Array!{u8}     // The headers before the first picture.
    units:      Array!{AccessUnit}
    rate:       FrameRate       // Whole frames a second, before any repeated field.
    fieldCount: u64             // Halves of a frame period all pictures are shown for.
    shifts:     Array!{s64}     // What turns the times of each clock into those of the pictures, or `NoDisplaySampleTime`.

    unit:        AccessUnit     // The unit the walk is in.
    picture:     PictureHeader
    isOpen:      bool     // A header of the unit has been met.
    hasPicture:  bool     // Its first picture header too.
    hasSlices:   bool
    needsField:  bool           // Its first picture is a field without its pair.
    inPicture:   bool           // The last header met above the slices is that of a picture.
    isClosed:    bool           // The current group states that no picture refers before it.
    isBroken:    bool           // The current group states that the one before it was cut away.
    anchors:     u32            // References since the last break, up to two.
    header:      Array!{u8}     // Header bytes with the padding the bit reader needs.
    captions:    Subtitle.CaptionData     // Closed captions, by unit until `schedule`, when they are wanted.
    isCaptioned: bool
}

impl PictureIndex
{
    // Walks every start code of the stream.
    mtd read(source: *ByteSource) fail
        where ends .captions.pairs
        where ends .header
        where ends .setup
        where ends .units
        where ends source.window
        where ends me
        where me apart from source
        where source.window apart from me
    {
        try source.seek(0)
        while source.remaining() >= StartCodeSize
        {
            let position = source.position()
            let bytes    = try source.peek(StartCodeSize)
            let at       = nextStartCode(bytes, 0)
            if at >= bytes.count
            {
                // A code can begin in the last bytes of the window.
                try source.skip(bytes.count - (StartCodeSize - 1))
                continue
            }

            try source.skip(at)
            let code = bytes[at + 3]
            try .visit(source, position + at, code)
            try source.seek(position + at + StartCodeSize)
        }

        try .finishUnit(source.size())
        if .units.isEmpty()
        {
            fail InvalidFormatError{"MPEG-2 video stream has no intra picture"}
        }

        try .readSetup(source)
    }

    // Leaves out the last group of a stream that goes on, whose pictures are not all there.
    //
    // The pictures stored before an intra picture are shown before the ones stored after it, so
    // what is left keeps its rank. Returns false when nothing is left.
    mtd keepWholeGroups()->bool
        where ends .captions.pairs
        where ends .units
    {
        var count = .units.count
        while count
        {
            count -= 1
            if .units[count].kind == PictureIntra
            {
                break
            }
        }

        .units.resize(count)
        .captions.keepPictures(count)
        return count != 0
    }

    // Takes one start code at `offset`, where the source stands.
    private mtd visit(source: *ByteSource, offset: u64, code: u8) fail
    {
        if code >= CodeFirstSlice and code <= CodeLastSlice
        {
            .hasSlices = .hasPicture
            return
        }

        // A stream cut from a longer one begins at its first sequence header.
        if not .sequence.width and code != CodeSequenceHeader
        {
            return
        }

        switch code
        {
        case CodeSequenceHeader, CodeGroup:
            try .startUnit(offset)
            .inPicture = false

            var reader = try .readHeader(source)
            if code == CodeSequenceHeader
            {
                try .sequence.readHeader(ref reader)
            }
            else
            {
                // The time code before these flags only labels the group.
                reader.bitPos += 25
                .isClosed     = reader.flag()
                .isBroken     = reader.flag()
            }

        case CodePicture:

            // The second field of a frame has a header of its own.
            if not .needsField
            {
                try .startUnit(offset)
            }

            var reader = try .readHeader(source)
            try .picture.readHeader(ref reader)
            .inPicture = true
            if .needsField
            {
                .needsField = false
            }
            else
            {
                .unit.kind   = .picture.kind
                .unit.fields = 2
                .hasPicture  = true
            }

        case CodeExtension:
            var reader = try .readHeader(source)
            try .readExtension(ref reader)

        case CodeUserData where .isCaptioned:
            let bytes = try source.peek(Math.min(source.remaining(), StartCodeSize + MaxUserData))
            let data  = bytes[StartCodeSize until Math.min(bytes.count, StartCodeSize + MaxUserData)]
            .captions.picture = cast(u32, .units.count)
            .captions.addUserData(data[until Math.min(nextStartCode(data, 0), data.count)])

        default:
            break
        }
    }

    private mtd readExtension(reader: *BitReader) fail
    {
        switch reader.read(4)
        {
        case ExtensionSequence where not .inPicture:
            try .sequence.readExtension(reader)

        case ExtensionDisplay where not .inPicture:
            try .sequence.readDisplay(reader)

        case ExtensionPictureCoding where .inPicture:
            let isFirst = not .hasSlices
            try .picture.readExtension(reader)
            if isFirst
            {
                .needsField  = .picture.structure != StructureFrame
                .unit.fields = .picture.displayedFields(ref .sequence)
            }

        default:
            break
        }
    }

    // Copies the header at the source out of its window, with the start code skipped.
    private mtd readHeader(source: *ByteSource)->BitReader fail
    {
        let count = Math.min(source.remaining(), StartCodeSize + MaxHeaderSize)
        .header.resize(MaxHeaderSize + PayloadPadding)
        .header.fill(0)
        if count > StartCodeSize
        {
            let bytes = try source.peek(count)
            Slice.copy(.header.toSlice()[until count - StartCodeSize], bytes[StartCodeSize until count])
        }

        return BitReader.create(.header.toSlice(), 0, MaxHeaderSize)
    }

    // Opens an access unit at a header that begins one, closing the unit before it.
    private mtd startUnit(offset: u64) fail
    {
        if .hasPicture
        {
            try .finishUnit(offset)
        }

        if not .isOpen
        {
            .unit   = {offset: offset}
            .isOpen = true
        }
    }

    private mtd finishUnit(end: u64) fail
    {
        let isComplete = .isOpen and .hasPicture and .hasSlices
        defer
        {
            .isOpen     = false
            .hasPicture = false
            .hasSlices  = false
            .needsField = false

            // The captions of a picture that is left out go with it.
            .captions.keepPictures(.units.count)
        }

        if not isComplete
        {
            return
        }

        .unit.size = end - .unit.offset
        if .unit.size > MaxUnitSize
        {
            fail UnsupportedFormatError{"MPEG-2 access unit exceeds 64 MiB"}
        }

        // Nothing before the first intra picture can be decoded, nor the pictures shown between
        // it and references that were cut away.
        if .unit.kind == PictureBidirectional
        {
            .unit.isUnreadable = .anchors < (.isClosed ? 1_u32 : 2_u32)
        }
        else
        {
            if .unit.kind == PictureIntra and .isBroken
            {
                .anchors  = 0
                .isBroken = false
            }

            .unit.isUnreadable = not .anchors and .unit.kind != PictureIntra
            if not .unit.isUnreadable
            {
                .anchors  = Math.min(.anchors + 1, 2)
                .isClosed = .isClosed and .unit.kind == PictureIntra
            }
        }

        if .units.isEmpty() and .unit.isUnreadable
        {
            return
        }

        if .units.count == MaxUnits
        {
            fail UnsupportedFormatError{"MPEG-2 video stream exceeds 4194304 pictures"}
        }

        .units.add(.unit)
    }

    // Keeps the headers of the first unit, which the decoder is configured with.
    private mtd readSetup(source: *ByteSource) fail
    {
        const MaxSetupSize = 64 * 1024_u64
        let first = .units.frontPtr()
        try source.seek(first.offset)
        let bytes = try source.peek(Math.min(first.size, MaxSetupSize))
        .setup.add(setupHeaders(bytes[until Math.min(first.size, bytes.count)]))
        .rate = .sequence.frameRate()
        if not .rate.isValid()
        {
            fail InvalidFormatError{"MPEG-2 sequence states a reserved frame rate"}
        }
    }

    // Puts the pictures in display order and gives each a presentation time.
    //
    // A reference is shown once the next one is met, and a bidirectional picture at once, clause
    // 6.1.1.11. Each picture stays for the fields it states; a mark moves the clock where the
    // multiplex disagrees by more than its rounding.
    mtd schedule(marks: [..] const TimeMark)
        where ends .frames
        where ends .shifts
    {
        // The last mark at or before a unit belongs to it unless an earlier unit took it.
        var markAt = 0_u64
        for ref unit in .units
        {
            while markAt < marks.count and marks[markAt].offset <= unit.offset
            {
                unit.mark = markAt
                markAt    += 1
            }
        }

        var clock = DisplayClock{rate: .rate}
        .frames.clear()
        .frames.reserve(.units.count)

        // The reference that waits for the next one, by unit and by frame.
        var hasHeld:   bool
        var heldUnit:  u64
        var heldFrame: u64
        for unit, index in .units where not unit.isUnreadable
        {
            .frames.add({unit.offset, unit.size, 0, unit.kind == PictureIntra})
            if unit.kind == PictureBidirectional
            {
                .frames.backPtr().presentationTime = clock.show(marks, unit)
                continue
            }

            if hasHeld
            {
                .frames[heldFrame].presentationTime = clock.show(marks, .units[heldUnit])
            }

            hasHeld   = true
            heldUnit  = index
            heldFrame = .frames.count - 1
        }

        if hasHeld
        {
            .frames[heldFrame].presentationTime = clock.show(marks, .units[heldUnit])
        }

        .start      = clock.start
        .end        = clock.now()
        .fieldCount = clock.shown
        .shifts     = #move clock.shifts
    }

    // Returns when each unit is shown, in seconds from the first picture, or a negative time for one
    // that cannot be decoded. The frames must be scheduled.
    mtd const displaySeconds()->Array!{f64}
    {
        var result: #returntype
        var frame = 0_u64
        for ref unit in .units
        {
            if unit.isUnreadable
            {
                result.add(-1)
                continue
            }

            result.add(cast(f64, .frames[frame].presentationTime - .start) / cast(f64, TimesPerSecond))
            frame += 1
        }

        return result
    }

    // The rate of the pictures themselves, which repeated fields make lower than the rate of the
    // sequence. A film cadence of three and two fields gives four fifths of it.
    mtd const averageRate()->FrameRate
    {
        let plain = cast(u64, .frames.count) * 2
        if .fieldCount == plain
        {
            return .rate
        }

        var shown     = 4_u64
        var nominal   = 5_u64
        let isCadence = Math.abs(cast(s64, .fieldCount) * 4 - cast(s64, plain) * 5) <= 8
        if not isCadence
        {
            shown   = plain
            nominal = .fieldCount
        }

        let numerator   = shown * .rate.numerator()
        let denominator = nominal * .rate.denominator()
        let divisor     = cast(u64, assume Math.gcd(cast(s64, numerator), cast(s64, denominator)))
        if numerator / divisor > Swag.U32.Max or denominator / divisor > Swag.U32.Max
        {
            return .rate
        }

        return catch FrameRate.create(cast(u32, numerator / divisor), cast(u32, denominator / divisor)) orelse .rate
    }
}

// Gives successive pictures of the display order their times.
#[Swag.NoCopy]
private struct DisplayClock
{
    rate:   FrameRate
    base:   s64     // The last time a mark set.
    fields: u64     // Fields shown since.
    shown:  u64     // Fields shown in all.
    start:  s64
    last:   s64
    shifts: Array!{s64}     // By clock, `NoDisplaySampleTime` for one that times no picture.
}

impl DisplayClock
{
    // When the next picture is due.
    //
    // Whole fields count from the last mark, so the rounding of one never adds to the next.
    mtd const now()->s64
    {
        let halves  = 2 * cast(f64, .rate.numerator())
        let elapsed = cast(f64, .fields) * cast(f64, .rate.denominator()) * cast(f64, TimesPerSecond) / halves
        return .base + cast(s64, Math.round(elapsed))
    }

    // Shows a picture for the fields it states and returns when it appears.
    mtd show(marks: [..] const TimeMark, unit: AccessUnit)->s64
    {
        let due  = .now()
        var time = due
        if unit.mark != NoMark
        {
            let mark = marks[unit.mark]
            if mark.epoch >= .shifts.count
            {
                // The first picture of another clock follows the last of the one before.
                while .shifts.count < mark.epoch
                {
                    .shifts.add(NoDisplaySampleTime)
                }

                .shifts.add(.shown ? due - mark.time : 0)
            }

            // The clock never goes back: a mark that would reorder pictures is wrong.
            let stated = mark.time + .shifts[mark.epoch]
            if not .shown or (stated > .last and Math.abs(stated - due) > TimeTolerance)
            {
                .base   = stated
                .fields = 0
                time    = stated
            }
        }

        if not .shown
        {
            .start = time
        }

        .last   = time
        .fields += unit.fields
        .shown  += unit.fields
        return time
    }
}
