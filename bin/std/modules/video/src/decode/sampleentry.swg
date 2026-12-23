//! Format: Format-neutral description of one coded access unit.
//! Supported: Where an access unit lives in its source, how long it is, when it is shown, and whether it starts a clean decode.
//! Not supported: This file does not decode or encode a concrete picture format.
//! Role: This file owns the container's view of one sample, which every coded picture format shares.
//
#global internal

using Core, Core.Errors, Pixel

// A stored picture that the container needs for decoding but excludes from display.
const NoDisplaySampleTime = Audio.Mp4.NoDisplayTime

// One stored access unit of a coded video track in decode order.
//
// The payload stays in the source. The reader indexes its location and presentation order.
struct SampleEntry
{
    offset:               u64      // Absolute byte offset of the access unit in the source file.
    size:                 u64      // Access unit size in bytes.
    presentationTime:     s64      // Presentation timestamp, in the container's own units.
    isSync:               bool     // Whether the unit starts a decode that needs nothing before it.
    repeatPrevious:       bool     // A container slot that holds the preceding picture.
    needsBeforeSync:      bool     // A leading picture may reference samples before its random access point.
    startsSequence:       bool     // Pictures stored before this sync sample are not its references.
    undisplayedKeyBefore: bool     // The VP8 reference prefix contains a key picture.
    undisplayedBefore:    u32      // VP8 reference packets preceding a displayed picture.
    fieldOffset:          u64      // Where the second field of the frame lives when it is stored apart.
    fieldSize:            u64      // Its size in bytes, or zero when the unit is stored whole.
    parameterSets:        u32      // Entry of the stream's `sampleSets` that goes before the unit, from one, or zero.
    leftOutBefore:        u32      // H.264 leading reference pictures before the unit that the index leaves out.
    isDeflated:           bool     // The container compressed the unit with zlib.
}

impl SampleEntry
{
    #[Swag.Inline]
    mtd const startsDecodableGroup()->bool => .isSync or .undisplayedKeyBefore
}

// Restores a frame that a container compressed with zlib.
func inflateFrame(stored: [..] const u8)->Array!{u8} fail
{
    let options = DecodeOptions{}
    var codec: Compress.ZLib
    return try codec.decompress(stored, maxOutputSize: options.maxInputBytes)
}

// Reads one stored frame, putting back whatever the container took off its front.
//
// A writer that knows every frame of a track begins with the same bytes may store them once and
// strip them, so what lies in the file is not the whole frame. A decoder is handed the frame, and
// both fields of one that the container stores as two samples.
func readStoredFrame(source: *ByteSource, entry: SampleEntry, prefix: [..] const u8, payload: *Array!{u8}) fail
{
    if entry.isDeflated
    {
        payload.clear()
        for field in 2_u64 where not field or entry.fieldSize
        {
            try source.seek(field ? entry.fieldOffset : entry.offset)
            let size   = field ? entry.fieldSize : entry.size
            let stored = try source.peek(size)
            payload.add((try inflateFrame(stored[until size])).toSlice())
        }

        return
    }

    let count      = prefix.count
    let firstCount = entry.size + count
    let totalCount = firstCount + (entry.fieldSize ? entry.fieldSize + count : 0)
    if payload.count != totalCount
    {
        // Every byte is filled below, so default-initializing a growing access unit only adds a
        // full memory pass before the source overwrites it.
        payload.grow(totalCount)
        payload.count = totalCount
    }

    if count
    {
        Memory.copy(payload.storage(), prefix.buffer, count)
    }

    try source.seek(entry.offset)
    try source.readExact(payload.toSlice()[count until firstCount])
    if entry.fieldSize
    {
        if count
        {
            Memory.copy(payload.storage() + firstCount, prefix.buffer, count)
        }

        try source.seek(entry.fieldOffset)
        try source.readExact(payload.toSlice()[firstCount + count until totalCount])
    }
}
