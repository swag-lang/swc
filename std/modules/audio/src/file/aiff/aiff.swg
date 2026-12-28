//! Format: Audio Interchange File Format and AIFF-C.
//! Supported: Uncompressed PCM of 1 to 32 bits, IEEE Float32 and Float64, and G.711 A-law and mu-law, with the AIFF-C spellings of each.
//! Not supported: Nonintegral rates, compression into blocks, markers, loops, and writing.
//! Role: Validates the FORM, COMM, FVER, and SSND chunks and exposes the original PCM payload.
//
#global #[Swag.StrictSafety]
#global namespace Aiff

using Core, Core.Errors

func matchesFileHeader(bytes: [..] const u8)->bool
{
    return bytes.count >= 12 and
           bytes[0 until 4] == cast([..] const u8, "FORM") and
           Math.readBigEndian!{u32}(bytes, 4) >= 4 and
           (bytes[8 until 12] == cast([..] const u8, "AIFF") or bytes[8 until 12] == cast([..] const u8, "AIFC"))
}

private struct Common
{
    channels:   u16
    frames:     u32
    bits:       u16     // Meaningful bits of a sample, which fill the high end of its bytes.
    sampleRate: u32
    encoding:   SoundFileEncoding
}

// AIFF's extended precision rate is a 15-bit biased exponent and an explicit 64-bit significand.
// SoundFile stores an integer rate. Decode it directly without assuming host 80-bit float support.
private func readSampleRate(bytes: [..] const u8)->u32 fail
{
    let exponent    = Math.readBigEndian!{u16}(bytes, 0)
    let significand = Math.readBigEndian!{u64}(bytes, 2)
    if exponent < 16383 or exponent > 16383 + 31 or not (significand >> 63)
    {
        fail UnsupportedFormatError{"unsupported AIFF sample rate"}
    }

    let shift = 63 - cast(u32, exponent - 16383)
    let rate  = significand >> shift
    if rate << shift != significand
    {
        fail UnsupportedFormatError{"AIFF sample rate is not an integer"}
    }

    return cast(u32, rate)
}

private func readCommon(source: *ByteSource, bytes: u64, aifc: bool)->Common fail
{
    let headerSize = aifc ? 23_u64 : 18_u64
    if bytes < headerSize
    {
        fail InvalidFormatError{"truncated AIFF common chunk"}
    }

    var header: [23] u8
    try source.readExact(header[until headerSize])
    var result: Common
    result.channels   = Math.readBigEndian!{u16}(header, 0)
    result.frames     = Math.readBigEndian!{u32}(header, 2)
    result.bits       = Math.readBigEndian!{u16}(header, 6)
    result.sampleRate = try readSampleRate(header[8 until 18])
    if not result.channels
    {
        fail InvalidFormatError{"AIFF declares no channels"}
    }

    var compression = "NONE"
    if aifc
    {
        let nameBytes = 1 + cast(u64, header[22])
        if bytes - 22 < nameBytes
        {
            fail InvalidFormatError{"truncated AIFF-C compression name"}
        }

        compression = cast(string, header[18 until 22])
    }

    result.encoding = try encodingOf(compression, result.bits)

    // Some writers state another width beside a compression that implies one.
    if not isIntegerPcm(compression)
    {
        result.bits = cast(u16, pcmSampleBits(result.encoding))
    }

    return result
}

// Returns whether a compression stores integers of the width that the common chunk states.
private func isIntegerPcm(compression: string)->bool
{
    return compression == "NONE" or compression == "twos" or compression == "sowt" or compression == "raw "
}

// Returns how the samples are stored, in the whole bytes that hold `bits`.
private func encodingOf(compression: string, bits: u16)->SoundFileEncoding fail
{
    switch compression
    {
    case "fl32", "FL32": return .Float32Be
    case "fl64", "FL64": return .Float64Be
    case "alaw", "ALAW": return .ALaw
    case "ulaw", "ULAW": return .MuLaw
    case "in24":         return .Pcm24Be
    case "in32":         return .Pcm32Be
    case "42ni":         return .Pcm24
    case "23ni":         return .Pcm32
    }

    if not isIntegerPcm(compression)
    {
        fail UnsupportedFormatError{"unsupported AIFF-C compression"}
    }

    let isLittleEndian = compression == "sowt"
    switch (cast(u32, bits) + 7) / 8
    {
    case 1:  return compression == "raw " ? .Pcm8 : .Pcm8Signed
    case 2:  return isLittleEndian ? .Pcm16 : .Pcm16Be
    case 3:  return isLittleEndian ? .Pcm24 : .Pcm24Be
    case 4:  return isLittleEndian ? .Pcm32 : .Pcm32Be
    default: fail UnsupportedFormatError{"unsupported AIFF PCM sample width"}
    }
}

// Returns whether the chunks from `offset` on have names and end exactly where the form does.
private func chunksFit(file: *File.FileStream, offset, formEnd: u64)->bool fail
{
    // A form holds a handful of chunks. The limit bounds the reads a hostile one asks for.
    const MaxChunks = 1024
    var position = offset
    for _ in MaxChunks
    {
        if position == formEnd
        {
            return true
        }

        var header: [8] u8
        if position > formEnd or
           formEnd - position < header.count or
           not (try file.readExactAt(position, header))
        {
            return false
        }

        for letter in header[until 4] where letter < ' ' or letter > '~'
        {
            return false
        }

        let size = cast(u64, Math.readBigEndian!{u32}(header, 4))
        position += header.count + size + (size & 1)
    }

    return false
}

// Returns where the chunk after the sound chunk starts.
//
// GarageBand leaves out the byte that pads a sound chunk of odd length. The chunks after it then
// make sense without that byte only, which is the sole case where it is not skipped.
internal func soundChunkEnd(file: *File.FileStream, payloadAt, size: u64)->u64 fail
{
    let packedEnd = payloadAt + size
    let paddedEnd = packedEnd + (size & 1)
    var form: [8] u8
    if packedEnd == paddedEnd or not (try file.readExactAt(0, form))
    {
        return paddedEnd
    }

    let formEnd = 8 + cast(u64, Math.readBigEndian!{u32}(form, 4))
    if formEnd > try file.size() or (try chunksFit(file, paddedEnd, formEnd))
    {
        return paddedEnd
    }

    return (try chunksFit(file, packedEnd, formEnd)) ? packedEnd : paddedEnd
}

func openFile(path: string, preloadData: bool)->SoundFile fail
{
    var source = try ByteSource.openFile(path, .ReadWrite)
    var form: [12] u8
    if source.size() < form.count
    {
        fail InvalidFormatError{"truncated AIFF form"}
    }

    try source.readExact(form)
    if not matchesFileHeader(form)
    {
        fail InvalidFormatError{"invalid AIFF form"}
    }

    // A form longer than the file was cut: its sound chunk plays up to the cut.
    let declaredEnd = 8 + cast(u64, Math.readBigEndian!{u32}(form, 4))
    let formEnd     = Math.min(declaredEnd, source.size())
    let cut         = declaredEnd > formEnd

    let aifc        = form[8 until 12] == cast([..] const u8, "AIFC")
    var common: Common
    var seenCommon, seenSound, seenVersion: bool
    var dataOffset, availableBytes:         u64
    var chunkOffset = 12_u64
    while chunkOffset < formEnd
    {
        var header: [8] u8
        if formEnd - chunkOffset < header.count
        {
            if cut and seenSound
            {
                break
            }

            fail InvalidFormatError{"truncated AIFF chunk header"}
        }

        try source.seek(chunkOffset)
        try source.readExact(header)
        let kind      = cast(string, header[0 until 4])
        let payloadAt = chunkOffset + header.count
        let available = formEnd - payloadAt
        var size      = cast(u64, Math.readBigEndian!{u32}(header, 4))
        var padded    = size + (size & 1)
        if kind == "SSND" and size & 1
        {
            var file = try File.open(path, .Open, .Read, .ReadWrite)
            padded = (try soundChunkEnd(ref file, payloadAt, size)) - payloadAt
        }

        if padded > available
        {
            if cut and seenSound
            {
                break
            }

            if not cut or kind != "SSND"
            {
                fail InvalidFormatError{"AIFF chunk exceeds the form"}
            }

            size   = Math.min(size, available)
            padded = available
        }

        switch kind
        {
        case "COMM":
            if seenCommon
            {
                fail InvalidFormatError{"duplicate AIFF common chunk"}
            }

            common     = try readCommon(ref source, size, aifc)
            seenCommon = true

        case "SSND":
            var location: [8] u8
            if seenSound or size < location.count
            {
                fail InvalidFormatError{"invalid AIFF sound chunk"}
            }

            try source.readExact(location)
            let offset = cast(u64, Math.readBigEndian!{u32}(location, 0))
            if offset > size - location.count
            {
                fail InvalidFormatError{"AIFF sound offset exceeds the sound chunk"}
            }

            dataOffset     = payloadAt + location.count + offset
            availableBytes = size - location.count - offset
            seenSound      = true

        case "FVER":
            if aifc
            {
                var version: [4] u8
                if seenVersion or size != version.count
                {
                    fail InvalidFormatError{"invalid AIFF-C version chunk"}
                }

                try source.readExact(version)
                if Math.readBigEndian!{u32}(version, 0) != 0xA2805140
                {
                    fail UnsupportedFormatError{"unsupported AIFF-C version"}
                }

                seenVersion = true
            }
        }

        chunkOffset = payloadAt + padded
    }

    if not seenCommon or (aifc and not seenVersion)
    {
        fail InvalidFormatError{"incomplete AIFF format header"}
    }

    let sampleBits    = pcmSampleBits(common.encoding)
    let bytesPerFrame = cast(u64, common.channels) * (sampleBits / 8)
    var frames        = cast(u64, common.frames)
    if frames * bytesPerFrame > availableBytes
    {
        if not cut or availableBytes < bytesPerFrame
        {
            fail InvalidFormatError{"AIFF sound chunk is shorter than its sample count"}
        }

        frames = availableBytes / bytesPerFrame
    }

    let dataSize = frames * bytesPerFrame

    var result: SoundFile
    result.path               = path
    result.encoding           = common.encoding
    result.sampleRate         = common.sampleRate
    result.channelCount       = common.channels
    result.bitsPerSample      = sampleBits
    result.validBitsPerSample = common.bits
    result.frameCount         = frames
    result.dataOffset         = dataOffset
    result.dataSize           = dataSize
    result.incomplete         = frames < common.frames
    result.durationSeconds    = cast(f32, cast(f64, frames) / cast(f64, common.sampleRate))
    result.availableFields    = .Format |
                                .SampleRate |
                                .ChannelCount |
                                .BitsPerSample |
                                .ValidBitsPerSample |
                                .FrameCount |
                                .Data |
                                .Duration
    if preloadData and dataSize
    {
        result.data.resize(dataSize)
        try source.seek(dataOffset)
        try source.readExact(result.data.toSlice())
    }

    return result
}
