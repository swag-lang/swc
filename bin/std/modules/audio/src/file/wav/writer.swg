//! Format: RIFF/WAVE and RF64 PCM16 streaming writer.
//! Supported: Mono and stereo interleaved signed 16-bit PCM of any length with a playable flushed prefix.
//! Not supported: More than two channels, and compressed samples.
//! Role: This file writes a sound-only recording without retaining its samples in memory.
//
#global namespace Wav
#global export

using Core, Core.Errors

// Writes a mono or stereo PCM16 WAVE file one group of sample frames at a time.
//
// A new file contains a valid empty WAVE header. Each `flush` updates both length fields and
// makes the complete prefix playable if recording stops unexpectedly. The writer buffers at most
// one [[Core.ByteSink.WindowSize]] window; the caller retains ownership of its input samples.
// Call `end` to finalize the file and report write errors.
//
// The 32-bit sizes of a classic WAVE file end at 4 GiB. The header keeps room for 64-bit ones, and
// the flush that first needs them turns the file into RF64, as EBU Tech 3306 describes. A shorter
// recording stays a classic file that every reader opens.
#[Swag.NoCopy]
struct Writer
{
    private
    {
        sink:       ByteSink
        frameCount: u64
        sampleRate: u32
        channels:   u16
        headerSize: u32      // Bytes before the first sample.
        isLong:     bool     // The file is RF64 already.
        isEnded:    bool
    }

    // Largest value written in a 32-bit size. Tests lower it to reach the 64-bit ones in a small file.
    shortSizeLimit: u64 = MaxShortSize
}

// Size of the header this writer makes, which keeps room for the `ds64` chunk in a `JUNK` one.
private const LongHeaderSize = 80_u32

// Size of the header without that room, which files of other writers have.
private const ShortHeaderSize = 44_u32

// Largest value of the 32-bit sizes. The one above stands for a size that is somewhere else.
private const MaxShortSize = cast(u64, Swag.U32.Max) - 1

// Where the sizes start in the room for the `ds64` chunk, after the RIFF header and its own.
private const LongSizesOffset = 20_u64

// What the header of a stopped recording commits.
private struct WriterHeader
{
    size:       u32
    channels:   u16
    sampleRate: u32
    riffSize:   u64
    dataSize:   u64
    isLong:     bool
}

// Reads the header of a file made by this writer, or a plain PCM16 one.
private func readWriterHeader(source: *ByteSource)->WriterHeader fail
{
    var bytes: [LongHeaderSize] u8
    try source.readExact(bytes[until ShortHeaderSize])
    let marker = cast(string, bytes[until 4])
    var result: #returntype
    result.size     = ShortHeaderSize
    result.riffSize = Math.readLittleEndian!{u32}(bytes, 4)
    result.isLong   = marker == "RF64"
    let room = cast(string, bytes[12 until 16])
    if room == (result.isLong ? "ds64" : "JUNK") and Math.readLittleEndian!{u32}(bytes, 16) == LongSizesBytes
    {
        result.size = LongHeaderSize
        try source.readExact(bytes[ShortHeaderSize until LongHeaderSize])
    }

    // The two chunk headers and the format between them end every header.
    let format = bytes[result.size - 32 until result.size]
    if (marker != "RIFF" and (not result.isLong or result.size != LongHeaderSize)) or
       cast(string, bytes[8 until 12]) != "WAVE" or
       cast(string, format[until 4]) != "fmt " or
       cast(string, format[24 until 28]) != "data"
    {
        fail InvalidFormatError{"WAV resume needs the PCM16 header of this writer"}
    }

    result.channels   = Math.readLittleEndian!{u16}(format, 10)
    result.sampleRate = Math.readLittleEndian!{u32}(format, 12)
    result.dataSize   = Math.readLittleEndian!{u32}(format, 28)
    if result.isLong
    {
        result.riffSize = Math.readLittleEndian!{u64}(bytes, LongSizesOffset)
        result.dataSize = Math.readLittleEndian!{u64}(bytes, LongSizesOffset + 8)
    }

    if Math.readLittleEndian!{u32}(format, 4) != 16 or
       Math.readLittleEndian!{u16}(format, 8) != 1 or
       (result.channels != 1 and result.channels != 2) or
       not result.sampleRate or
       cast(u64, result.channels) * result.sampleRate * 2 != Math.readLittleEndian!{u32}(format, 16) or
       Math.readLittleEndian!{u16}(format, 20) != result.channels * 2 or
       Math.readLittleEndian!{u16}(format, 22) != 16 or
       result.dataSize % (result.channels * 2)
    {
        fail InvalidFormatError{"WAV resume header or committed samples are invalid"}
    }

    return result
}

impl Writer
{
    // Creates a PCM16 WAVE file, replacing any file at `fileName`.
    //
    // `channels` must be one or two and `sampleRate` positive. The header is flushed before
    // returning, so an interrupted recording with no samples remains a valid empty file.
    func create(fileName: string, channels: u16, sampleRate: u32)->Writer fail
    {
        if (channels != 1 and channels != 2) or
           not sampleRate or
           cast(u64, channels) * sampleRate * 2 > Swag.U32.Max
        {
            fail BadParameterError{"WAV writer needs mono or stereo PCM16 at a representable sample rate"}
        }

        with var result: #returntype
        {
            .sink       = try ByteSink.createFile(fileName)
            .channels   = channels
            .sampleRate = sampleRate
            .headerSize = LongHeaderSize
        }

        try result.writeHeader()
        try result.sink.flush()
        return result
    }

    // Continues a stopped PCM16 WAVE file made by this writer.
    //
    // The last flushed header determines the complete sample prefix. Bytes beyond that prefix
    // are discarded before new samples are written. A malformed or truncated committed prefix
    // fails without changing the file. The file must remain unchanged during validation; an
    // I/O failure after truncation leaves the already playable prefix in place.
    func resume(fileName: string)->Writer fail
    {
        let originalSize = (try File.info(fileName)).size
        var source       = try ByteSource.openFile(fileName)
        let header       = try readWriterHeader(ref source)
        source.close()

        let afterMarker = header.size - 8
        if originalSize < header.size or
           header.dataSize > originalSize - header.size or
           header.riffSize < header.dataSize + afterMarker or
           header.riffSize > originalSize - 8
        {
            fail InvalidFormatError{"WAV resume header or committed samples are invalid"}
        }

        scope
        {
            var file = try File.open(fileName, .Open, .ReadWrite, .Zero)
            if try file.size() != originalSize
            {
                fail InvalidFormatError{"WAV file changed during resume"}
            }

            // A stop between two header updates leaves the RIFF size ahead of the samples.
            let riffSize = header.dataSize + afterMarker
            if header.riffSize != riffSize
            {
                var committedSize = Math.nativeToLittleEndian(riffSize)
                let bytes         = Swag.makeSlice(cast([*] const u8, ref committedSize), header.isLong ? 8 : 4)
                try file.writeAllAt(header.isLong ? LongSizesOffset : 4, bytes)
                try file.flush()
            }

            try file.resize(header.dataSize + header.size)
            file.close()
        }

        var result: #returntype
        result.sink       = try ByteSink.openAppendFile(fileName)
        result.channels   = header.channels
        result.sampleRate = header.sampleRate
        result.headerSize = header.size
        result.isLong     = header.isLong
        result.frameCount = header.dataSize / (header.channels * 2)
        return result
    }

    // Returns the number of complete sample frames successfully submitted.
    mtd const sampleFrameCount()->u64 => .frameCount

    // Returns the accepted file byte count, including bytes still in the sink's write window.
    mtd const writtenByteCount()->u64 => .sink.position()

    // Appends interleaved signed 16-bit samples as complete sample frames.
    //
    // The input count must be divisible by the channel count. Its bytes are copied or written
    // before this call returns and may then be reused. A file that [[Audio.Wav.Writer.resume]]
    // continues can lack the room for 64-bit sizes, when another writer made it. Samples past the
    // 4 GiB of its 32-bit sizes are then refused before any is appended.
    mtd addFrames(samples: [..] const s16) fail
    {
        if .isEnded
        {
            fail BadParameterError{"cannot append to an ended WAV writer"}
        }

        if samples.count % .channels
        {
            fail BadParameterError{"WAV samples must contain complete interleaved frames"}
        }

        try .validateAdditionalFrames(samples.count / .channels)
        let bytes = samples.count * #sizeof(s16)

        if Core.BIG_ENDIAN
        {
            for sample in samples
            {
                try .sink.writeLittleEndian(sample)
            }
        }
        else
        {
            try .sink.write(Swag.makeSlice(cast([*] const u8, samples.buffer), bytes))
        }

        .frameCount += samples.count / .channels
    }

    // Appends `count` silent sample frames using a fixed-size zero buffer.
    //
    // This fills a gap without allocating memory proportional to its duration. A request that
    // exceeds what the sizes of the header can state fails before writing any silence.
    mtd addSilence(count: u64) fail
    {
        if .isEnded
        {
            fail BadParameterError{"cannot append to an ended WAV writer"}
        }

        try .validateAdditionalFrames(count)
        let bytesPerFrame = cast(u64, .channels) * #sizeof(s16)
        let windowFrames  = Math.min(count, ByteSink.WindowSize / bytesPerFrame)
        let windowBytes   = windowFrames * bytesPerFrame
        var zeros: Array!{u8}
        zeros.reserve(windowBytes)
        Memory.clear(zeros.storage(), windowBytes)

        var remaining = count
        while remaining
        {
            let frames = Math.min(remaining, windowFrames)
            try .sink.write(Swag.makeSlice(zeros.storage(), frames * bytesPerFrame))
            .frameCount += frames
            remaining   -= frames
        }
    }

    // Updates the lengths in the header and flushes a playable prefix to the file.
    //
    // The samples are written before the header that counts them, so an interruption keeps the
    // prefix of the flush before.
    mtd flush() fail
    {
        if .isEnded
        {
            fail BadParameterError{"cannot flush an ended WAV writer"}
        }

        try .sink.flush()
        let dataSize = .dataBytes()
        let riffSize = dataSize + .headerSize - 8
        if riffSize <= .shortSizeLimit
        {
            try .patchSize(4, cast(u32, riffSize))
            try .patchSize(.headerSize - 4, cast(u32, dataSize))
            return
        }

        try .patchSize(LongSizesOffset, riffSize)
        try .patchSize(LongSizesOffset + 8, dataSize)
        try .patchSize(LongSizesOffset + 16, .frameCount)
        if not .isLong
        {
            // The marker comes last. Until then, the file is a classic one whose sound runs to its end.
            var marker: [16] u8
            Memory.copy(ref marker[0], "RF64----WAVEds64".buffer, marker.count)
            Memory.set(ref marker[4], 0xFF, 4)
            try .patchSize(.headerSize - 4, UnknownSize)
            try .sink.patch(0, marker)
            .isLong = true
        }
    }

    // Finalizes the lengths and closes the file; repeated calls do nothing.
    mtd end() fail
    {
        if .isEnded
        {
            return
        }

        try .flush()
        try .sink.close()
        .isEnded = true
    }
}

private impl Writer
{
    mtd const dataBytes()->u64 => .frameCount * .channels * #sizeof(s16)

    // Overwrites one little-endian size of the header.
    mtd patchSize!{T}(offset: u64, value: T) fail
    {
        var stored = Math.nativeToLittleEndian(value)
        try .sink.patch(offset, Swag.makeSlice(cast([*] const u8, ref stored), #sizeof(T)))
    }

    mtd validateAdditionalFrames(count: u64) fail
    {
        let hasRoom       = .headerSize == LongHeaderSize
        let limit         = (hasRoom ? cast(u64, Swag.S64.Max) : .shortSizeLimit) - .headerSize
        let bytesPerFrame = cast(u64, .channels) * #sizeof(s16)
        if count > (limit - .dataBytes()) / bytesPerFrame
        {
            fail OverflowError{hasRoom ? "WAV recording is too long" : "WAV data exceeds the classic RIFF size limit"}
        }
    }

    mtd writeHeader() fail
    {
        try .sink.writeText("RIFF")
        try .sink.writeLittleEndian(LongHeaderSize - 8)
        try .sink.writeText("WAVEJUNK")
        try .sink.writeLittleEndian(cast(u32, LongSizesBytes))
        for LongSizesBytes
        {
            try .sink.writeByte(0)
        }

        try .sink.writeText("fmt ")
        try .sink.writeLittleEndian(16_u32)
        try .sink.writeLittleEndian(1_u16)
        try .sink.writeLittleEndian(.channels)
        try .sink.writeLittleEndian(.sampleRate)
        try .sink.writeLittleEndian(cast(u32, .sampleRate * .channels * 2))
        try .sink.writeLittleEndian(cast(u16, .channels * 2))
        try .sink.writeLittleEndian(16_u16)
        try .sink.writeText("data")
        try .sink.writeLittleEndian(0_u32)
    }
}
