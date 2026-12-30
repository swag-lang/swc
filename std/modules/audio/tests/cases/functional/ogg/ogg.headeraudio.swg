#global #[Swag.StrictSafety]

using Core, Core.Errors

private struct OggTestPage
{
    offset: u64
    bytes:  u64
    header: Ogg.PageHeader
}

private func oggTestPage(source: [..] const u8, wantedIndex: u64)->OggTestPage fail
{
    var offset = 0_u64
    var index  = 0_u64
    for
    {
        if offset >= source.count
        {
            break
        }

        let header = try Ogg.readPageHeader(source, offset)
        let bytes  = header.totalBytes()
        if bytes > source.count - offset
        {
            fail InvalidFormatError{"Ogg test page runs past its fixture"}
        }

        if index == wantedIndex
        {
            return OggTestPage{offset, bytes, header}
        }

        offset += bytes
        index  += 1
    }

    fail InvalidFormatError{"Ogg test fixture has too few pages"}
}

func oggRefreshTestChecksum(page: *Array!{u8})
{
    for index in 4
    {
        page[22 + index] = 0
    }

    let checksum = Ogg.pageChecksum(page.toSlice())
    for index in 4
    {
        page[22 + index] = cast(u8, (checksum >> cast(u32, index * 8)) & 0xFF_u32)
    }
}

// Moves the first audio page's packets onto the page that ends the codec headers.
private func oggMoveAudioPageAfterHeaders(source: [..] const u8,
                                          headerPageIndex,
                                          audioPageIndex: u64)->Array!{u8} fail
{
    if audioPageIndex <= headerPageIndex
    {
        fail BadParameterError{"Ogg test audio page must follow its header page"}
    }

    let headerPage = try oggTestPage(source, headerPageIndex)
    let audioPage  = try oggTestPage(source, audioPageIndex)
    if headerPage.header.serial != audioPage.header.serial
    {
        fail InvalidFormatError{"Ogg test pages must belong to the same stream"}
    }

    let segmentCount = headerPage.header.segments + audioPage.header.segments
    if segmentCount > 255
    {
        fail InvalidFormatError{"Ogg test page exceeds its segment table"}
    }

    var merged: Array!{u8}
    merged.add(source[headerPage.offset until headerPage.offset + Ogg.PageHeaderSize])
    merged[26] = cast(u8, segmentCount)
    for index in 8
    {
        merged[6 + index] = cast(u8, (audioPage.header.granule >> cast(u32, index * 8)) & 0xFF_u64)
    }

    for index in headerPage.header.segments
    {
        merged.add(headerPage.header.lacing[index])
    }

    for index in audioPage.header.segments
    {
        merged.add(audioPage.header.lacing[index])
    }

    merged.add(source[headerPage.offset + headerPage.header.headerBytes until
                      headerPage.offset + headerPage.bytes])
    merged.add(source[audioPage.offset + audioPage.header.headerBytes until
                      audioPage.offset + audioPage.bytes])
    oggRefreshTestChecksum(ref merged)

    var result: Array!{u8}
    var offset = 0_u64
    var index  = 0_u64
    for
    {
        if offset >= source.count
        {
            break
        }

        let header = try Ogg.readPageHeader(source, offset)
        let bytes  = header.totalBytes()
        if index == headerPageIndex
        {
            result.add(merged.toSlice())
        }
        else if index != audioPageIndex
        {
            var page: Array!{u8}
            page.add(source[offset until offset + bytes])
            if index > audioPageIndex
            {
                let sequence = header.sequence - 1
                for part in 4
                {
                    page[18 + part] = cast(u8, (sequence >> cast(u32, part * 8)) & 0xFF_u32)
                }

                oggRefreshTestChecksum(ref page)
            }

            result.add(page.toSlice())
        }

        offset += bytes
        index  += 1
    }

    return result
}

// Sets an impossible continuation bit on a later page and keeps that page's CRC valid.
private func oggSetUnexpectedContinuation(source: [..] const u8)->Array!{u8} fail
{
    var previous: OggTestPage
    var hasPrevious = false
    var offset      = 0_u64
    for
    {
        if offset >= source.count
        {
            break
        }

        let header = try Ogg.readPageHeader(source, offset)
        let page   = OggTestPage{offset, header.totalBytes(), header}
        if hasPrevious and
           page.header.serial == previous.header.serial and
           previous.header.sequence < Swag.U32.Max and
           page.header.sequence == previous.header.sequence + 1 and
           page.header.sequence >= 3 and
           not (page.header.flags & Ogg.ContinuedPacket) and
           previous.header.segments and
           previous.header.lacing[previous.header.segments - 1] < 255
        {
            var changedPage: Array!{u8}
            changedPage.add(source[offset until offset + page.bytes])
            changedPage[5] |= Ogg.ContinuedPacket
            oggRefreshTestChecksum(ref changedPage)

            var result: #returntype
            result.add(source[until offset])
            result.add(changedPage.toSlice())
            result.add(source[offset + page.bytes to])
            return result
        }

        previous    = page
        hasPrevious = true
        offset      += page.bytes
    }

    fail InvalidFormatError{"Ogg fixture has no eligible page for a continuation flag mutation"}
}

// Skips a page sequence number between the first two pages of the sound stream.
private func oggSetHeaderSequenceGap(source: [..] const u8)->Array!{u8} fail
{
    var serial    = 0_u32
    var hasStream = false
    var offset    = 0_u64
    for
    {
        if offset >= source.count
        {
            break
        }

        let header = try Ogg.readPageHeader(source, offset)
        let bytes  = header.totalBytes()
        if bytes > source.count - offset
        {
            fail InvalidFormatError{"Ogg test page runs past its fixture"}
        }

        if not hasStream and (header.flags & Ogg.FirstPage) != 0
        {
            serial    = header.serial
            hasStream = true
        }
        else if hasStream and header.serial == serial
        {
            if header.sequence > Swag.U32.Max - 2
            {
                fail InvalidFormatError{"Ogg test page sequence cannot carry a gap"}
            }

            var changedPage: Array!{u8}
            changedPage.add(source[offset until offset + bytes])
            let sequence = header.sequence + 2
            for part in 4
            {
                changedPage[18 + part] = cast(u8, (sequence >> cast(u32, part * 8)) & 0xFF_u32)
            }

            oggRefreshTestChecksum(ref changedPage)

            var result: #returntype
            result.add(source[until offset])
            result.add(changedPage.toSlice())
            result.add(source[offset + bytes to])
            return result
        }

        offset += bytes
    }

    fail InvalidFormatError{"Ogg fixture has no second page of its sound stream"}
}

// Claims a header packet continues even though the preceding header page completed it.
private func oggSetUnexpectedHeaderContinuation(source: [..] const u8)->Array!{u8} fail
{
    var serial    = 0_u32
    var hasStream = false
    var previous: OggTestPage
    var offset    = 0_u64
    for
    {
        if offset >= source.count
        {
            break
        }

        let header = try Ogg.readPageHeader(source, offset)
        let bytes  = header.totalBytes()
        if bytes > source.count - offset
        {
            fail InvalidFormatError{"Ogg test page runs past its fixture"}
        }

        if not hasStream and (header.flags & Ogg.FirstPage) != 0
        {
            serial    = header.serial
            hasStream = true
            previous  = OggTestPage{offset, bytes, header}
        }
        else if hasStream and header.serial == serial
        {
            if not previous.header.segments or previous.header.lacing[previous.header.segments - 1] == 255
            {
                fail InvalidFormatError{"Ogg first header page does not complete its last packet"}
            }

            if (header.flags & Ogg.ContinuedPacket) != 0
            {
                fail InvalidFormatError{"Ogg second header page already continues a packet"}
            }

            var changedPage: Array!{u8}
            changedPage.add(source[offset until offset + bytes])
            changedPage[5] |= Ogg.ContinuedPacket
            oggRefreshTestChecksum(ref changedPage)

            var result: #returntype
            result.add(source[until offset])
            result.add(changedPage.toSlice())
            result.add(source[offset + bytes to])
            return result
        }

        if hasStream and header.serial == serial
        {
            previous = OggTestPage{offset, bytes, header}
        }

        offset += bytes
    }

    fail InvalidFormatError{"Ogg fixture has no second page of its sound stream"}
}

private func oggAssertMatchesPcm(decoded: [..] const s16, expected: [..] const u8)
{
    Swag.require(decoded.count * #sizeof(s16) == expected.count)
    let reference = audioPcm16Samples(expected)
    var energy: f64
    for index in decoded.count
    {
        let difference = cast(f64, decoded[index]) - cast(f64, reference[index])
        energy += difference * difference
    }

    let rms = Math.sqrt(energy / cast(f64, decoded.count)) / 32768.0_f64
    Swag.require(rms <= 0.0001_f64)
}

// The folded CRC matches the defining polynomial at short, block and group boundaries.
#test
{
    var bytes: [256] u8
    for index in bytes.count
    {
        bytes[index] = cast(u8, (23 * index + 7) & 255)
    }

    for length in [0_u64, 21, 22, 25, 26, 89, 90, 91, 105, 106, 107, 153, 154, 155, 256]
    {
        var expected = 0_u32
        for index in length
        {
            let value = index >= 22 and index < 26 ? 0_u8 : bytes[index]
            expected ^= cast(u32, value) << 24
            for _ in 8
            {
                expected = (expected << 1) ^ (expected & 0x80000000 ? 0x04C11DB7 : 0)
            }
        }

        Swag.require(Ogg.pageChecksum(bytes[until length]) == expected)
    }
}

// Ogg FLAC keeps its lossless PCM, including audio placed on the last setup page.
#test
{
    let path       = audioGetTestFixturePath("flac-stereo-44100.oga")
    let nativePath = audioGetTestFixturePath("flac-stereo-44100.flac")
    let native     = expect SoundFile.load(nativePath)
    let expected   = expect audioDecodeSoundPcm16(ref native)
    let ogg        = expect SoundFile.load(path)
    Swag.require(ogg.sampleEncoding() == .Flac and ogg.numChannels() == 2 and ogg.sampleRateHz() == 44_100)
    Swag.require(Slice.equals((expect audioDecodeSoundPcm16(ref ogg)).toSlice(), expected.toSlice()))

    let source    = expect File.readAllBytes(path)
    let merged    = expect oggMoveAudioPageAfterHeaders(source.toSlice(), 1, 2)
    let mixedPath = audioTempPath("ogg-flac", "oga")
    defer discard catch File.delete(mixedPath)
    expect File.writeAllBytes(mixedPath, merged.toSlice())
    let mixed = expect SoundFile.load(mixedPath)
    Swag.require(Slice.equals((expect audioDecodeSoundPcm16(ref mixed)).toSlice(), expected.toSlice()))
}

// A zero Ogg FLAC header count is resolved from the last metadata packet even across pages.
#test
{
    for name in ["flac-stereo-44100.oga", "flac-4.0-20bit-250000.oga"]
    {
        let path      = audioGetTestFixturePath(name)
        let reference = expect SoundFile.load(path)
        let expected  = expect audioDecodeSoundPcm16(ref reference)

        let source = expect File.readAllBytes(path)
        let first  = expect oggTestPage(source.toSlice(), 0)
        let count  = first.header.headerBytes + 7
        var bytes: Array!{u8}
        bytes.add(source.toSlice()[until first.bytes])
        Swag.require(bytes[count] or bytes[count + 1])
        bytes[count]     = 0
        bytes[count + 1] = 0
        oggRefreshTestChecksum(ref bytes)
        bytes.add(source.toSlice()[first.bytes until])

        let changedPath = audioTempPath("ogg-flac-unknown-headers", "oga")
        defer discard catch File.delete(changedPath)
        expect File.writeAllBytes(changedPath, bytes.toSlice())
        let changed = expect SoundFile.load(changedPath)
        Swag.require(changed.speakerChannelMask() == reference.speakerChannelMask(), name)
        Swag.require(Slice.equals((expect audioDecodeSoundPcm16(ref changed)).toSlice(), expected.toSlice()), name)
    }
}

// A frame split across Ogg pages survives intervening pages of another logical stream.
#test
{
    const FragmentBytes = 255_u64

    let flac      = expect File.readAllBytes(audioGetTestFixturePath("flac-stereo-44100.oga"))
    let firstFlac = expect oggTestPage(flac.toSlice(), 0)
    let audio     = expect oggTestPage(flac.toSlice(), 2)
    let body      = audio.offset + audio.header.headerBytes
    Swag.require(audio.header.lacing[0] == FragmentBytes and audio.header.sequence == 2)

    var firstPart: Array!{u8}
    firstPart.add(flac.toSlice()[audio.offset until audio.offset + Ogg.PageHeaderSize])
    firstPart[5]  = 0
    firstPart[26] = 1
    for index in 8
    {
        firstPart[6 + index] = 0xFF
    }

    firstPart.add(255)
    firstPart.add(flac.toSlice()[body until body + FragmentBytes])
    oggRefreshTestChecksum(ref firstPart)

    var lastPart: Array!{u8}
    lastPart.add(flac.toSlice()[audio.offset until audio.offset + Ogg.PageHeaderSize])
    lastPart[5]  |= Ogg.ContinuedPacket
    lastPart[18] += 1
    lastPart[26] -= 1
    lastPart.add(flac.toSlice()[audio.offset + Ogg.PageHeaderSize + 1 until body])
    lastPart.add(flac.toSlice()[body + FragmentBytes until audio.offset + audio.bytes])
    oggRefreshTestChecksum(ref lastPart)

    let other      = expect File.readAllBytes(audioGetTestFixturePath("vorbis-stereo-44100.ogg"))
    let firstOther = expect oggTestPage(other.toSlice(), 0)
    var mixed: Array!{u8}
    mixed.add(flac.toSlice()[until firstFlac.bytes])
    mixed.add(other.toSlice()[until firstOther.bytes])
    mixed.add(flac.toSlice()[firstFlac.bytes until audio.offset])
    mixed.add(firstPart.toSlice())
    mixed.add(other.toSlice()[firstOther.bytes to])
    mixed.add(lastPart.toSlice())

    let path = audioTempPath("ogg-flac-split", "oga")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, mixed.toSlice())
    let decoded    = expect SoundFile.load(path)
    let nativePath = audioGetTestFixturePath("flac-stereo-44100.flac")
    let native     = expect SoundFile.load(nativePath)
    Swag.require(Slice.equals((expect audioDecodeSoundPcm16(ref decoded)).toSlice(), (expect audioDecodeSoundPcm16(ref native)).toSlice()))
}

// Header and audio packets may share an Ogg page; indexing and decoding retain every audio packet.
#test
{
    const HeaderPage = 1_u64
    const AudioPage  = 2_u64

    let opusSource = expect File.readAllBytes(audioGetTestFixturePath("opus-stereo-48000.opus").toString())
    let opusMerged = expect oggMoveAudioPageAfterHeaders(opusSource.toSlice(), HeaderPage, AudioPage)
    let opusPath   = audioTempPath("ogg-opus-headers", "opus")
    defer discard catch File.delete(opusPath.toString())
    expect File.writeAllBytes(opusPath.toString(), opusMerged.toSlice())
    var opusSound = expect SoundFile.load(opusPath.toString())
    Swag.require(opusSound.sampleFrameCount() == 48_000)
    let opusDecoded = expect audioDecodeSoundPcm16(ref opusSound)
    Swag.require(opusDecoded.count == 48_000 * 2)
    let opusExpected = expect File.readAllBytes(audioGetTestFixturePath("opus-stereo-48000.pcm").toString())
    oggAssertMatchesPcm(opusDecoded.toSlice(), opusExpected.toSlice())

    let vorbisSource = expect File.readAllBytes(audioGetTestFixturePath("vorbis-stereo-44100.ogg").toString())
    let vorbisMerged = expect oggMoveAudioPageAfterHeaders(vorbisSource.toSlice(), HeaderPage, AudioPage)
    let vorbisPath   = audioTempPath("ogg-vorbis-headers", "ogg")
    defer discard catch File.delete(vorbisPath.toString())
    expect File.writeAllBytes(vorbisPath.toString(), vorbisMerged.toSlice())
    var vorbisSound = expect SoundFile.load(vorbisPath.toString())
    Swag.require(vorbisSound.sampleFrameCount() == 44_160)
    let vorbisDecoded = expect audioDecodeSoundPcm16(ref vorbisSound)
    Swag.require(vorbisDecoded.count == 44_160 * 2)
    let vorbisExpected = expect File.readAllBytes(audioGetTestFixturePath("vorbis-stereo-44100.pcm").toString())
    oggAssertMatchesPcm(vorbisDecoded.toSlice(), vorbisExpected.toSlice())
}

// A stream cut out of a longer one keeps the granule positions it had there. The sound is the one
// of its packets, with no silence for what came before the file.
#test
{
    const Offset = 5_000_000_u64
    for name in ["vorbis-stereo-44100.ogg", "vorbis-6.1-continued-48000.ogg", "flac-stereo-44100.oga"]
    {
        let fixture   = audioGetTestFixturePath(name)
        let reference = expect SoundFile.load(fixture)
        let expected  = expect audioDecodeSoundPcm16(ref reference)
        let source    = expect File.readAllBytes(fixture)
        var moved:  Array!{u8}
        var offset: u64
        while offset < source.count
        {
            let header = expect Ogg.readPageHeader(source.toSlice(), offset)
            var page: Array!{u8}
            page.add(source.toSlice()[offset until offset + header.totalBytes()])
            if header.granule and header.granule != Ogg.NoGranule
            {
                Math.writeLittleEndian(page.toSlice(), 6, header.granule + Offset)
                oggRefreshTestChecksum(ref page)
            }

            moved.add(page.toSlice())
            offset += header.totalBytes()
        }

        let path = audioTempPath("ogg-moved", "ogg")
        defer discard catch File.delete(path)
        expect File.writeAllBytes(path, moved.toSlice())
        let sound   = expect SoundFile.load(path)
        let decoded = expect audioDecodeSoundPcm16(ref sound)
        Swag.require(sound.sampleFrameCount() * sound.numChannels() == decoded.count, name)
        Swag.require(decoded.count == expected.count, name)
        Swag.require(Slice.equals(decoded.toSlice(), expected.toSlice()), name)
    }
}

// An inconsistent continuation flag is invalid even when the page checksum is correct.
#test
{
    let source = expect File.readAllBytes(audioGetTestFixturePath("opus-stereo-48000.opus").toString())
    let broken = expect oggSetUnexpectedContinuation(source.toSlice())
    let path   = audioTempPath("ogg-continuation", "opus")
    defer discard catch File.delete(path.toString())
    expect File.writeAllBytes(path.toString(), broken.toSlice())

    requireError(try SoundFile.load(path.toString()), InvalidFormatError)
}

// Header pages of one Ogg stream must have consecutive sequence numbers too.
#test
{
    let source = expect File.readAllBytes(audioGetTestFixturePath("vorbis-stereo-44100.ogg").toString())
    let broken = expect oggSetHeaderSequenceGap(source.toSlice())
    let path   = audioTempPath("ogg-header-sequence", "ogg")
    defer discard catch File.delete(path.toString())
    expect File.writeAllBytes(path.toString(), broken.toSlice())

    requireError(try SoundFile.load(path.toString()), InvalidFormatError)
}

// Header pages must carry the continuation flag only when the previous page ends mid-packet.
#test
{
    let source = expect File.readAllBytes(audioGetTestFixturePath("opus-stereo-48000.opus").toString())
    let broken = expect oggSetUnexpectedHeaderContinuation(source.toSlice())
    let path   = audioTempPath("ogg-header-continuation", "opus")
    defer discard catch File.delete(path.toString())
    expect File.writeAllBytes(path.toString(), broken.toSlice())

    requireError(try SoundFile.load(path.toString()), InvalidFormatError)
}

// SIMD folding masks the stored checksum even at the first complete vector group.
#test
{
    var page: [129] u8
    for index in page.count
    {
        page[index] = cast(u8, (index * 167 + 11) & 255)
    }

    for size in [63_u64, 64, 65, 79, 80, 89, 90, 127, 128, 129]
    {
        var expected: u32
        for index in size
        {
            let byte = index >= 22 and index < 26 ? 0_u32 : cast(u32, page[index])
            expected ^= byte << 24
            for _ in 8
            {
                expected = (expected << 1) ^ (expected & 0x8000_0000 ? 0x04C1_1DB7 : 0)
            }
        }

        Swag.require(Ogg.pageChecksum(page[until size]) == expected)
    }
}
