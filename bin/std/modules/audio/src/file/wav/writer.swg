//! Format: RIFF/WAVE PCM16 streaming writer.
//! Supported: Mono and stereo interleaved signed 16-bit PCM with a playable flushed prefix.
//! Not supported: RF64, more than two channels, compressed samples, and files over the RIFF size limit.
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
// Call `end` to finalize the file and report write errors. The classic RIFF container limits the
// data chunk to 4 GiB minus its header; this writer fails before crossing that limit.
#[Swag.NoCopy]
struct Writer
{
    private
    {
        sink:       ByteSink
        frameCount: u64
        sampleRate: u32
        channels:   u16
        isEnded:    bool
    }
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
        var header: [44] u8
        try source.readExact(Swag.makeSlice(ref header[0], header.count))
        if Memory.compare(ref header[0], "RIFF".buffer, 4) != 0 or
           Memory.compare(ref header[8], "WAVEfmt ".buffer, 8) != 0 or
           Memory.compare(ref header[36], "data".buffer, 4) != 0
        {
            fail InvalidFormatError{"WAV resume needs a classic PCM16 header"}
        }

        try source.seek(4)
        let riffSize = try source.readLittleEndian!{u32}()
        try source.seek(16)
        let formatSize    = try source.readLittleEndian!{u32}()
        let formatTag     = try source.readLittleEndian!{u16}()
        let channels      = try source.readLittleEndian!{u16}()
        let sampleRate    = try source.readLittleEndian!{u32}()
        let byteRate      = try source.readLittleEndian!{u32}()
        let blockAlign    = try source.readLittleEndian!{u16}()
        let bitsPerSample = try source.readLittleEndian!{u16}()
        try source.seek(40)
        let dataSize = try source.readLittleEndian!{u32}()
        if formatSize != 16 or
           formatTag != 1 or
           (channels != 1 and channels != 2) or
           not sampleRate or
           blockAlign != channels * 2 or
           bitsPerSample != 16 or
           cast(u64, channels) * sampleRate * 2 != byteRate or
           dataSize > Swag.U32.Max - 36 or
           riffSize < dataSize + 36 or
           riffSize > originalSize - 8 or
           dataSize % blockAlign or
           cast(u64, dataSize) + 44 > originalSize
        {
            fail InvalidFormatError{"WAV resume header or committed samples are invalid"}
        }

        source.close()

        scope
        {
            var file = try File.open(fileName, .Open, .ReadWrite, .Zero)
            if try file.size() != originalSize
            {
                fail InvalidFormatError{"WAV file changed during resume"}
            }

            if riffSize != dataSize + 36
            {
                var committedSize = Math.nativeToLittleEndian(dataSize + 36)
                try file.writeAllAt(4, Swag.makeSlice(cast([*] const u8, ref committedSize), 4))
                try file.flush()
            }

            try file.resize(cast(u64, dataSize) + 44)
            file.close()
        }

        var result: #returntype
        result.sink       = try ByteSink.openAppendFile(fileName)
        result.channels   = channels
        result.sampleRate = sampleRate
        result.frameCount = dataSize / blockAlign
        return result
    }

    // Returns the number of complete sample frames successfully submitted.
    mtd const sampleFrameCount()->u64 => .frameCount

    // Returns the accepted file byte count, including bytes still in the sink's write window.
    mtd const writtenByteCount()->u64 => .sink.position()

    // Appends interleaved signed 16-bit samples as complete sample frames.
    //
    // The input count must be divisible by the channel count. Its bytes are copied or written
    // before this call returns and may then be reused. The file remains within classic RIFF's
    // 32-bit length limit; exceeding it fails before appending the new samples.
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
    // exceeds the remaining RIFF capacity fails before writing any silence.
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

    // Updates the RIFF and data lengths and flushes a playable prefix to the file.
    mtd flush() fail
    {
        if .isEnded
        {
            fail BadParameterError{"cannot flush an ended WAV writer"}
        }

        let dataBytes = .frameCount * .channels * #sizeof(s16)
        var riffSize  = Math.nativeToLittleEndian(cast(u32, 36 + dataBytes))
        var dataSize  = Math.nativeToLittleEndian(cast(u32, dataBytes))
        try .sink.patch(4, Swag.makeSlice(cast([*] const u8, ref riffSize), 4))
        try .sink.patch(40, Swag.makeSlice(cast([*] const u8, ref dataSize), 4))
        try .sink.flush()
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
    mtd validateAdditionalFrames(count: u64) fail
    {
        let usedBytes     = .frameCount * .channels * #sizeof(s16)
        let bytesPerFrame = cast(u64, .channels) * #sizeof(s16)
        if count > (Swag.U32.Max - 36 - usedBytes) / bytesPerFrame
        {
            fail OverflowError{"WAV data exceeds the classic RIFF size limit"}
        }
    }

    mtd writeHeader() fail
    {
        try .sink.writeText("RIFF")
        try .sink.writeLittleEndian(36_u32)
        try .sink.writeText("WAVEfmt ")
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
