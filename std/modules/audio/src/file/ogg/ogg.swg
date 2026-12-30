//! Format: Ogg transport of Vorbis, Opus, and FLAC sound.
//! Supported: Page checksums, packets spanning pages, multiplexed streams, indexed page runs, and chained links of one shape.
//! Not supported: Chained links that change codec, sample rate, or channel count, Speex, Theora, and writing Ogg.
//! Role: This file owns Ogg page syntax, file traversal, and the streamed packet sound it builds; the codecs assemble packets from the pages they are handed.
//
#global #[Swag.StrictSafety]
#global namespace Ogg
#global internal

using Core, Core.Errors

const PageHeaderSize = 27_u64
const MaxSegments    = 255_u64
const MaxPageSize    = PageHeaderSize + MaxSegments + MaxSegments * 255

// The granule position of a page on which no packet ends.
const NoGranule = Swag.U64.Max

// Flags of the page header type byte.
const ContinuedPacket = 0x01_u8
const FirstPage       = 0x02_u8
const LastPage        = 0x04_u8

// The generator every page checksum is computed with, clause 6 of RFC 3533.
private const ChecksumPolynomial = 0x04C11DB7_u32
private const ChecksumOffset     = 22_u64
private const ChecksumEnd        = ChecksumOffset + #sizeof(u32)
private const ChecksumTable      = #run buildChecksumTable()

// What one page header states.
struct PageHeader
{
    headerBytes: u64     // Header size including the segment table.
    bodyBytes:   u64     // Sum of the segment sizes.
    flags:       u8
    granule:     u64     // [[NoGranule]] when no packet ends on the page.
    serial:      u32
    sequence:    u32
    segments:    u32
    lacing:      [255] u8     // Segment sizes; a segment of 255 bytes continues into the next.
}

impl PageHeader
{
    mtd const totalBytes()->u64 => .headerBytes + .bodyBytes
}

// Reads the page header at `offset`, which needs the capture pattern, the fixed header, and the
// segment table to be inside `bytes`.
func readPageHeader(bytes: [..] const u8, offset: u64)->PageHeader fail
{
    if offset > bytes.count
    {
        fail InvalidFormatError{"Ogg page header is truncated"}
    }

    if bytes.count - offset < PageHeaderSize
    {
        fail InvalidFormatError{"Ogg page header is truncated"}
    }

    if bytes[offset] != 'O' or
       bytes[offset + 1] != 'g' or
       bytes[offset + 2] != 'g' or
       bytes[offset + 3] != 'S'
    {
        fail InvalidFormatError{"Ogg page has no capture pattern"}
    }

    if bytes[offset + 4] != 0
    {
        fail UnsupportedFormatError{"Ogg page uses an unknown stream structure version"}
    }

    if bytes[offset + 5] & 0xF8
    {
        fail InvalidFormatError{"Ogg page sets reserved header flags"}
    }

    with var result: #returntype
    {
        .flags       = bytes[offset + 5]
        .granule     = Math.readLittleEndian!{u64}(bytes, offset + 6)
        .serial      = Math.readLittleEndian!{u32}(bytes, offset + 14)
        .sequence    = Math.readLittleEndian!{u32}(bytes, offset + 18)
        .segments    = cast(u32, bytes[offset + 26])
        .headerBytes = PageHeaderSize + .segments
    }

    if bytes.count - offset < result.headerBytes
    {
        fail InvalidFormatError{"Ogg page segment table is truncated"}
    }

    for index in result.segments
    {
        result.lacing[index] = bytes[offset + PageHeaderSize + index]
        result.bodyBytes     += result.lacing[index]
    }

    return result
}

// The checksum a page must carry, computed over the page with its own checksum field zeroed.
internal func pageChecksum(page: [..] const u8)->u32
{
    #static if not Core.BIG_ENDIAN
    {
        let foldBytes = page.count & ~15_u64
        if foldBytes >= 64
        {
            let block = foldMsbChecksum!{32_u32, ChecksumPolynomial, true}(page[until foldBytes], 0)
            return updateChecksum(page[foldBytes until], updateChecksum(block, 0))
        }
    }

    var crc = 0_u32
    let beforeChecksum = Math.min(page.count, ChecksumOffset)
    let afterChecksum  = Math.min(page.count, ChecksumEnd)
    for index in beforeChecksum
    {
        crc = (crc << 8) ^ ChecksumTable[0, (crc >> 24) ^ page[index]]
    }

    for _ in beforeChecksum until afterChecksum
    {
        crc = (crc << 8) ^ ChecksumTable[0, crc >> 24]
    }

    return updateChecksum(page[afterChecksum until], crc)
}

private func updateChecksum(bytes: [..] const u8, initial: u32)->u32
{
    // The tables fold each byte's contribution after up to seven further bytes.
    var crc    = initial
    var offset = 0_u64
    while bytes.count - offset >= #sizeof(u64)
    {
        let word  = Math.readBigEndian!{u64}(bytes, offset)
        let mixed = word ^ (cast(u64, crc) << 32)
        crc = ChecksumTable[7, mixed >> 56] ^
              ChecksumTable[6, (mixed >> 48) & 0xFF] ^
              ChecksumTable[5, (mixed >> 40) & 0xFF] ^
              ChecksumTable[4, (mixed >> 32) & 0xFF] ^
              ChecksumTable[3, (mixed >> 24) & 0xFF] ^
              ChecksumTable[2, (mixed >> 16) & 0xFF] ^
              ChecksumTable[1, (mixed >> 8) & 0xFF] ^
              ChecksumTable[0, mixed & 0xFF]
        offset += #sizeof(u64)
    }

    for index in offset until bytes.count
    {
        crc = (crc << 8) ^ ChecksumTable[0, (crc >> 24) ^ bytes[index]]
    }

    return crc
}

private func buildChecksumTable()->[8, 256] u32
{
    var result: #returntype
    for index in 256
    {
        var value = cast(u32, index) << 24
        for _ in 8
        {
            value = value & 0x80000000 ? (value << 1) ^ ChecksumPolynomial : value << 1
        }

        result[0, index] = value
    }

    for slice in 1 until 8
    {
        for index in 256
        {
            let previous = result[slice - 1, index]
            result[slice, index] = (previous << 8) ^ result[0, previous >> 24]
        }
    }

    return result
}

// Which codec a stream carries, found from its first packet.
private enum StreamKind
{
    Unknown
    Vorbis
    Opus
    Flac
}

// What the first packet of the sound stream says about it.
private struct StreamInfo
{
    kind:                     StreamKind
    serial:                   u32
    channels:                 u32
    sampleRate:               u32
    headerPackets:            u32     // Packets the codec setup occupies before the sound starts.
    preSkip:                  u64     // Opus priming frames omitted before audible frame zero.
    speakerMask:              u32
    firstAudioSequence:       u32
    headerPacketsOnAudioPage: u32
}

private impl StreamInfo
{
    mtd const encoding()->SoundFileEncoding
    {
        switch .kind
        {
        case .Vorbis: return .Vorbis
        case .Opus:   return .Opus
        case .Flac:   return .Flac
        default:      unreachable
        }
    }
}

// Reads the identification packet at the start of a first page's body.
private func identify(body: [..] const u8)->StreamInfo fail
{
    var result: #returntype
    if body.count >= 30 and
       body[0] == 1 and
       body[1] == 'v' and
       body[2] == 'o' and
       body[3] == 'r' and
       body[4] == 'b' and
       body[5] == 'i' and
       body[6] == 's'
    {
        if Math.readLittleEndian!{u32}(body, 7) != 0
        {
            fail UnsupportedFormatError{"Vorbis stream uses an unknown version"}
        }

        result.kind          = .Vorbis
        result.channels      = cast(u32, body[11])
        result.sampleRate    = Math.readLittleEndian!{u32}(body, 12)
        result.headerPackets = 3
        if not result.channels or result.channels > Vorbis.MaxChannels
        {
            fail UnsupportedFormatError{"Vorbis stream needs one to eight channels"}
        }

        if not result.sampleRate
        {
            fail InvalidFormatError{"Vorbis stream declares no sample rate"}
        }

        result.speakerMask = Vorbis.speakerMask(result.channels)
        return result
    }

    if body.count >= 19 and
       body[0] == 'O' and
       body[1] == 'p' and
       body[2] == 'u' and
       body[3] == 's' and
       body[4] == 'H' and
       body[5] == 'e' and
       body[6] == 'a' and
       body[7] == 'd'
    {
        if (body[8] >> 4) != 0
        {
            fail UnsupportedFormatError{"Opus stream uses an unknown version"}
        }

        result.kind          = .Opus
        result.preSkip       = cast(u64, body[10]) | (cast(u64, body[11]) << 8)
        result.sampleRate    = Opus.OutputRate
        result.headerPackets = 2
        let mapping = try Opus.readChannelMapping(body)
        result.channels    = mapping.channels
        result.speakerMask = mapping.speakerMask
        return result
    }

    if body.count >= 5 and body[0] == 0x7F and body[1 until 5] == cast([..] const u8, "FLAC")
    {
        // The nine-byte mapping header is followed by the native marker and STREAMINFO block.
        if body.count != 51 or
           body[9 until 13] != cast([..] const u8, "fLaC") or
           (body[13] & 0x7F) != 0 or
           body[14] != 0 or
           body[15] != 0 or
           body[16] != 34
        {
            fail InvalidFormatError{"Ogg FLAC identification packet does not hold STREAMINFO"}
        }

        if body[5] != 1 or body[6] != 0
        {
            fail UnsupportedFormatError{"Ogg FLAC stream mapping needs version 1.0"}
        }

        var probe: Flac.Codec
        try probe.readStreamInfo(body[9 to])
        result.kind       = .Flac
        result.channels   = probe.info.channels
        result.sampleRate = probe.info.sampleRate
        let following = (cast(u32, body[7]) << 8) | body[8]
        if following or (body[13] & 0x80)
        {
            result.headerPackets = following + 1
        }
    }

    return result
}

// Walks the pages of a file, verifies them, and records the sound stream they carry.
//
// A page is at most [[MaxPageSize]] bytes, which one read window of the source holds, so the
// walk peeks at pages in place and never copies one.
private struct Walker
{
    source:    ByteSource
    offset:    u64     // Where the page being examined starts.
    packets:   Array!{SoundPacket}
    readLimit: u64 = Swag.U64.Max     // An optional bound for header-only inspection.
    isCut:     bool     // The file ends inside a page.
}

private impl Walker
{
    // Reads and verifies the page at `.offset`, or returns false at the end of the file and at a
    // page that the end of the file cuts.
    mtd next(header: *PageHeader)->bool fail
    {
        let end = Math.min(.source.size(), .readLimit)
        if .offset >= end
        {
            return false
        }

        try .source.seek(.offset)
        let remaining = end - .offset
        let head      = try .source.peek(Math.min(PageHeaderSize + MaxSegments, remaining))
        if head[0] == 'O' and (remaining < PageHeaderSize or remaining - PageHeaderSize < head[PageHeaderSize - 1])
        {
            .isCut = true
            return false
        }

        deref header = try readPageHeader(head, 0)
        let total = header.totalBytes()
        if total > remaining
        {
            .isCut = true
            return false
        }

        let bytes = head.count < total ? try .source.peek(total) : head
        let page  = bytes[until total]
        if pageChecksum(page) != Math.readLittleEndian!{u32}(page, ChecksumOffset)
        {
            fail InvalidFormatError{"Ogg page checksum does not match its content"}
        }

        return true
    }

    // Verifies interleaved pages while advancing to the requested stream.
    mtd nextStreamPage(serial: u32, header: *PageHeader)->bool fail
    {
        while try .next(header)
        {
            if header.serial == serial
            {
                return true
            }

            .offset += header.totalBytes()
        }

        return false
    }

    // Advances to the next page of the requested stream, or returns false at the first page of
    // another link, which every stream of a chained file starts with.
    mtd nextLinkPage(serial: u32, header: *PageHeader)->bool fail
    {
        while try .next(header)
        {
            if header.flags & FirstPage
            {
                return false
            }

            if header.serial == serial
            {
                return true
            }

            .offset += header.totalBytes()
        }

        return false
    }

    // Advances to the first page of the next link, or returns false when there is none.
    mtd nextLink()->bool fail
    {
        var header: PageHeader
        while try .next(ref header)
        {
            if header.flags & FirstPage
            {
                return true
            }

            .offset += header.totalBytes()
        }

        return false
    }

    // Returns the body of the page at `.offset`, whose header was just read.
    //
    // The slice borrows the source's window and is valid until the walk moves on.
    mtd body(header: *const PageHeader)->[..] const u8 fail
        where ends .source.window
            => (try .source.peek(header.totalBytes()))[header.headerBytes until header.totalBytes()]
}

// Finds the sound stream among the first pages, which every stream of the file opens with.
private func findStream(walker: *Walker)->StreamInfo fail
{
    var header: PageHeader
    while try walker.next(ref header)
    {
        if not (header.flags & FirstPage)
        {
            break
        }

        let info = try identify(walker.body(ref header))
        if info.kind != .Unknown
        {
            var result = info
            result.serial = header.serial
            return result
        }

        walker.offset += header.totalBytes()
    }

    fail UnsupportedFormatError{"Ogg file carries no Vorbis, Opus, or FLAC stream"}
}

internal func matchesFileHeader(bytes: [..] const u8)->bool
{
    if bytes.count < PageHeaderSize or bytes[until 4] != cast([..] const u8, "OggS")
    {
        return false
    }

    // Ogg also carries codecs this reader cannot open. Verify the starting pages with the
    // same checksum and identification rules as the decoder, within the given prefix.
    var walker = Walker{source: ByteSource.openMemory(bytes)}
    let stream = catch findStream(ref walker) { return false }
    return stream.kind != .Unknown
}

private struct HeaderEnd
{
    configEnd:  u64     // End of the page containing the last header packet.
    audioStart: u64     // Start of that page when audio follows its headers; otherwise `configEnd`.
}

// A zero Ogg FLAC header count leaves the last-block flag to identify the end of metadata.
private func countFlacHeaders(walker: *Walker, serial: u32)->u32 fail
{
    let start = walker.offset
    defer walker.offset = start

    var headers       = 0_u32
    var packetBytes   = 0_u64
    var metadataBytes = 0_u64
    var last          = false
    var page: PageHeader
    while try walker.nextStreamPage(serial, ref page)
    {
        let body   = try walker.body(ref page)
        var offset = 0_u64
        for segment in page.segments
        {
            let size = page.lacing[segment]
            if headers
            {
                if not packetBytes
                {
                    if size < 4
                    {
                        fail InvalidFormatError{"Ogg FLAC metadata packet has no complete block header"}
                    }

                    let kind = body[offset] & 0x7F
                    if not kind or kind == 127 or (headers == 1 and kind != 4)
                    {
                        fail InvalidFormatError{"Ogg FLAC metadata packet has an invalid block type"}
                    }

                    metadataBytes = 4 + Math.make32(0, body[offset + 1], body[offset + 2], body[offset + 3])
                    last = (body[offset] & 0x80) != 0
                }

                packetBytes += size
                if packetBytes > metadataBytes or (size < 255 and packetBytes != metadataBytes)
                {
                    fail InvalidFormatError{"Ogg FLAC metadata packet size differs from its block header"}
                }
            }

            if size < 255
            {
                headers += 1
                if last
                {
                    return headers
                }

                packetBytes = 0
            }

            offset += size
        }

        walker.offset += page.totalBytes()
    }

    fail InvalidFormatError{"Ogg FLAC stream ends before its last metadata block"}
}

// Checks that header pages in one logical stream carry consecutive packets.
private struct HeaderPageOrder
{
    pageSequence: u32
    hasSequence:  bool
    continued:    bool
}

private impl HeaderPageOrder
{
    mtd accept(header: *const PageHeader) fail
    {
        if .hasSequence
        {
            let expectedSequence = .pageSequence == Swag.U32.Max ? 0 : .pageSequence + 1
            if header.sequence != expectedSequence
            {
                fail InvalidFormatError{"Ogg header page sequence has a gap"}
            }

            if ((header.flags & ContinuedPacket) != 0) != .continued
            {
                fail InvalidFormatError{"Ogg header continued-packet flag disagrees with the preceding page lacing"}
            }
        }
        else if header.sequence != 0 or (header.flags & ContinuedPacket) != 0
        {
            fail InvalidFormatError{"Ogg first header page has an invalid sequence or continuation flag"}
        }

        .pageSequence = header.sequence
        .hasSequence  = true
        .continued    = header.segments != 0 and header.lacing[header.segments - 1] == 255
    }
}

func readTags(path: string, flags: SoundTagReadFlags)->SoundTags fail
    => try readTags(try ByteSource.openFile(path, .ReadWrite | .Delete), flags)

// Reads the tags from the header pages of one link.
func readTags(config: [..] const u8, flags: SoundTagReadFlags)->SoundTags fail
    => try readTags(ByteSource.openMemory(config), flags)

// Reads the second packet in the same logical stream that playback identifies as sound.
// Every codec carries its comments in that packet, before any sound data.
private func readTags(source: #move ByteSource, flags: SoundTagReadFlags)->SoundTags fail
{
    // Multiplexed pages also use this budget. Leave room for page headers and identification.
    var walker: Walker
    walker.source    = #move source
    walker.readLimit = 2 * TagSizeLimit
    let info = try findStream(ref walker)

    var order:  HeaderPageOrder
    var identificationDone = false
    var packet: Array!{u8}
    var header: PageHeader
    while try walker.nextStreamPage(info.serial, ref header)
    {
        try order.accept(ref header)
        let body   = try walker.body(ref header)
        var offset = 0_u64
        for index in header.segments
        {
            let size = cast(u64, header.lacing[index])
            if identificationDone
            {
                if size > TagSizeLimit - packet.count
                {
                    return SoundTags{}
                }

                packet.add(body[offset until offset + size])
                if size < 255
                {
                    return readCommentPacket(packet.toSlice(), info.kind, flags)
                }
            }
            else
            {
                identificationDone = size < 255
            }

            offset += size
        }

        if header.flags & LastPage
        {
            break
        }

        walker.offset += header.totalBytes()
    }

    return SoundTags{}
}

private func readCommentPacket(packet: [..] const u8, kind: StreamKind, flags: SoundTagReadFlags)->SoundTags
{
    if kind == .Flac
    {
        var tags: SoundTags
        if packet.count < 4 or
           (packet[0] & 0x7F) != 4 or
           not tags.decodeVorbisComment(packet[4 until], .Flac, flags)
        {
            return SoundTags{}
        }

        return tags
    }

    let prefix = kind == .Vorbis ? "\x03vorbis" : "OpusTags"
    if packet.count < prefix.count or packet[until prefix.count] != cast([..] const u8, prefix)
    {
        return SoundTags{}
    }

    var tags:        SoundTags
    let commentKind: VorbisCommentKind = kind == .Vorbis ? .Vorbis : .Opus
    if not tags.decodeVorbisComment(packet[prefix.count to], commentKind, flags)
    {
        return SoundTags{}
    }

    return tags
}

// Advances past the pages holding the codec's header packets and returns where the sound starts.
private func skipHeaders(walker: *Walker, info: *StreamInfo)->HeaderEnd fail
{
    if not info.headerPackets
    {
        info.headerPackets = try countFlacHeaders(walker, info.serial)
    }

    var completed = 0_u32
    var order:  HeaderPageOrder
    var header: PageHeader
    while try walker.next(ref header)
    {
        let pageOffset = walker.offset
        if header.serial == info.serial
        {
            try order.accept(ref header)

            var completedOnPage = 0_u32
            for index in header.segments
            {
                if header.lacing[index] < 255
                {
                    completed       += 1
                    completedOnPage += 1
                    if completed == info.headerPackets
                    {
                        let pageEnd = pageOffset + header.totalBytes()
                        if index + 1 < cast(u64, header.segments)
                        {
                            info.firstAudioSequence       = header.sequence
                            info.headerPacketsOnAudioPage = completedOnPage
                            walker.offset = pageOffset
                            return HeaderEnd{pageEnd, pageOffset}
                        }

                        info.firstAudioSequence = header.sequence == Swag.U32.Max ? 0 : header.sequence + 1
                        walker.offset = pageEnd
                        return HeaderEnd{pageEnd, pageEnd}
                    }
                }
            }
        }

        walker.offset += header.totalBytes()
    }

    fail InvalidFormatError{"Ogg stream ends inside its header packets"}
}

// Reads the FLAC setup and identifies where audio starts on a page shared with metadata.
func flacSetup(config: [..] const u8)->struct {streamInfo: [..] const u8, serial: u32, firstAudioSequence: u32, headerPacketsOnAudioPage: u32} fail
{
    var walker: Walker
    walker.source = ByteSource.openMemory(config)
    var info = try findStream(ref walker)
    if info.kind != .Flac
    {
        fail InvalidFormatError{"Ogg FLAC configuration has no FLAC identification packet"}
    }

    var header: PageHeader
    if not try walker.next(ref header)
    {
        fail InvalidFormatError{"Ogg FLAC configuration ends before the identification page"}
    }

    let start = walker.offset + header.headerBytes + 9
    discard try skipHeaders(ref walker, ref info)
    return {config[start until start + 42], info.serial, info.firstAudioSequence, info.headerPacketsOnAudioPage}
}

// One run of pages being merged into a packet of the index.
private struct Run
{
    start:   u64 = Swag.U64.Max
    bytes:   u64
    frames:  u64      // Frames the packets completed in the run play, when they are measured.
    pending: u64      // Frames of the packet that is still open.
    open:    bool     // A packet continues from the previous page.
}

private impl Run
{
    // Adds the packets of one page after its first `headers` ones.
    mtd measure(probe: *PacketDurationProbe, body: [..] const u8, page: *const PageHeader, headers: u32) fail
        where ends probe.vorbis
    {
        var at      = 0_u64
        var skipped = 0_u32
        for index in page.segments
        {
            let size = cast(u64, page.lacing[index])

            // The first segment of a packet holds its whole header. An empty packet plays nothing.
            if not .open and skipped == headers and size
            {
                .pending = try probe.frames(body[at until at + size])
            }

            .open = size == 255
            at    += size
            if .open
            {
                continue
            }

            if skipped < headers
            {
                skipped += 1
                continue
            }

            if .frames > Swag.U64.Max - .pending
            {
                fail OverflowError{"Ogg run sample count overflows"}
            }

            .frames  += .pending
            .pending = 0
        }
    }
}

// The last page of a run on which a packet ends.
private struct RunEnd
{
    bytes:   u64     // Size of the run up to the end of that page.
    frames:  u64
    granule: u64 = NoGranule
}

// Builds the page-run index of the sound stream.
//
// A run ends on a page that completes at least one packet and whose successor starts a fresh
// packet, so a codec handed one run never needs a byte from the run before it. The first run and
// the last one are trimmed by the granule positions as the formats require. The first granule
// position may count sound that is not in the file, as in a recording that joins a broadcast, so
// the first run never lasts longer than its packets. A stream that is cut ends its last run with a
// packet that no page completes; the codecs leave it out. The walk stops at the next link of a
// chained file.
private func indexRuns(walker: *Walker, info: *const StreamInfo, config: [..] const u8)->u64 fail
{
    var probe: PacketDurationProbe
    try probe.initialize(info.encoding(), config)
    var packets:   Array!{SoundPacket}
    var run:       Run
    var runEnd:    RunEnd
    var total             = 0_u64
    var previous          = 0_u64     // Granule position at the end of the previous run.
    var sequence          = 0_u32
    var hasSequence       = false
    var expectedContinued = false
    var firstRun          = true
    var header:    PageHeader
    var lookahead: PageHeader
    if not (try walker.nextStreamPage(info.serial, ref header))
    {
        return 0
    }

    for
    {
        let pageOffset = walker.offset
        let pageBytes  = header.totalBytes()

        let continued = (header.flags & ContinuedPacket) != 0
        if hasSequence
        {
            if continued != expectedContinued
            {
                fail InvalidFormatError{"Ogg continued-packet flag disagrees with the preceding page lacing"}
            }

            let expectedSequence = sequence == Swag.U32.Max ? 0 : sequence + 1
            if header.sequence != expectedSequence
            {
                fail InvalidFormatError{"Ogg page sequence has a gap"}
            }
        }

        sequence          = header.sequence
        hasSequence       = true
        expectedContinued = false
        if header.segments
        {
            expectedContinued = header.lacing[header.segments - 1] == 255
        }

        if run.start == Swag.U64.Max
        {
            run.start = pageOffset
            run.open  = (header.flags & ContinuedPacket) != 0
        }

        run.bytes += pageBytes

        if firstRun or info.kind == .Opus
        {
            let headers = header.sequence == info.firstAudioSequence ? info.headerPacketsOnAudioPage : 0_u32
            try run.measure(ref probe, walker.body(ref header), ref header, headers)
        }

        // Keep the verified lookahead for the next iteration. What follows the last page belongs to
        // another link, or to no Ogg stream at all.
        let pageEnd = pageOffset + pageBytes
        walker.offset = pageEnd
        let more      = (header.flags & LastPage) == 0 and (try walker.nextLinkPage(info.serial, ref lookahead))
        let continues = more and (lookahead.flags & ContinuedPacket) != 0
        let last      = not more

        if header.granule != NoGranule
        {
            runEnd = {run.bytes, run.frames, header.granule}
        }

        if last ? runEnd.granule != NoGranule : not continues and header.granule != NoGranule
        {
            let granule = runEnd.granule
            if granule < previous
            {
                fail InvalidFormatError{"Ogg granule position runs backwards"}
            }

            var frames = granule - previous
            if firstRun or (last and info.kind == .Opus)
            {
                frames = Math.min(frames, runEnd.frames)
            }
            else if info.kind == .Opus
            {
                frames = runEnd.frames
            }

            if frames or last
            {
                if not frames
                {
                    // A final page that completes no frame extends the run before it.
                    if not packets.isEmpty()
                    {
                        let previousBytes = cast(u64, packets.backPtr().byteSize)
                        if runEnd.bytes > Swag.U32.Max or runEnd.bytes > Swag.U32.Max - previousBytes
                        {
                            fail InvalidFormatError{"Ogg page run is larger than a packet may be"}
                        }

                        packets.backPtr().byteSize += cast(u32, runEnd.bytes)
                    }
                }
                else
                {
                    if runEnd.bytes > Swag.U32.Max or frames > Swag.U32.Max
                    {
                        fail InvalidFormatError{"Ogg page run is larger than a packet may be"}
                    }

                    if total > Swag.U64.Max - frames
                    {
                        fail OverflowError{"Ogg sound sample count overflows"}
                    }

                    packets.add(SoundPacket{run.start, cast(u32, runEnd.bytes), cast(u32, frames)})
                    total += frames
                }

                previous = granule
                firstRun = false
                run      = {}
                runEnd   = {}
            }
        }

        if last
        {
            // The packet that the last page leaves open is missing its end.
            walker.isCut = walker.isCut or expectedContinued
            break
        }

        // Interleaved pages belong to the byte range only while an audio run is open.
        if run.start != Swag.U64.Max
        {
            run.bytes += walker.offset - pageEnd
        }

        header = lookahead
    }

    walker.packets = #move packets
    return total
}

// FLAC Ogg places its Vorbis comment block in the second packet. The setup pages
// have already been checked, and a comment contained in one page can be read in place.
private func readFlacQuadSpeakerMask(config: [..] const u8, serial: u32)->u32 fail
{
    const MaxMetadataPacket = 0xFF_FFFF_u64 + 4
    var comment: Array!{u8}
    var packets = 0_u32
    var offset  = 0_u64
    while offset < config.count
    {
        let page = try readPageHeader(config, offset)
        let end  = offset + page.totalBytes()
        if end > config.count
        {
            return 0
        }

        if page.serial == serial
        {
            var at = offset + page.headerBytes
            for segment in page.segments
            {
                let size = page.lacing[segment]
                let last = size < 255
                if packets == 1
                {
                    let part = config[at until at + size]
                    if last and comment.isEmpty()
                    {
                        return try Flac.readQuadSpeakerMask(part)
                    }

                    if comment.count + size > MaxMetadataPacket
                    {
                        return 0
                    }

                    comment.add(part)
                    if last
                    {
                        return try Flac.readQuadSpeakerMask(comment.toSlice())
                    }
                }

                at += size
                if last
                {
                    packets += 1
                }
            }
        }

        offset = end
    }

    return 0
}

// Reads the link that starts at the current page: its shape, its header pages, and the index of its
// sound, which replaces the packets of the walker. Returns the sample frames the index covers.
private func readLink(walker: *Walker, info: *StreamInfo, config: *Array!{u8})->u64 fail
{
    let start = walker.offset
    deref info = try findStream(walker)
    let headerEnd = try skipHeaders(walker, info)
    walker.offset = headerEnd.audioStart
    walker.packets.clear()
    config.resize(headerEnd.configEnd - start)
    try walker.source.seek(start)
    try walker.source.readExact(config.toSlice())

    let frames = try indexRuns(walker, info, config.toSlice())
    if walker.packets.isEmpty()
    {
        fail InvalidFormatError{"Ogg stream carries no sound page"}
    }

    return frames
}

// Opens an Ogg file as a streamed packet sound.
//
// The audio stays in the file: opening verifies every page and records where each run of pages
// starts and how many sample frames it completes. The codec receives the header pages as its
// configuration and the runs as its packets. A chained file goes on with links of the same shape, each
// with its own header pages.
#[Swag.Propagate]
func openFile(path: string)->SoundFile fail
{
    var walker: Walker
    walker.source = ByteSource.openFile(path)

    var info:   StreamInfo
    var config: Array!{u8}
    var total      = readLink(ref walker, ref info, ref config)
    var packets    = #move walker.packets
    var incomplete = false
    var links:  Array!{SoundLink}
    links.add(SoundLink{0, total - Math.min(info.preSkip, total), 0, config})

    // Bytes after the sound that are not a page are no reason to refuse it.
    while total > info.preSkip and (catch walker.nextLink() orelse false)
    {
        // A link that is cut or damaged, or that another decoder has to read, does not take the
        // sound before it away.
        var next:       StreamInfo
        var nextConfig: Array!{u8}
        let frames = catch readLink(ref walker, ref next, ref nextConfig) orelse 0
        if not frames or
           next.kind != info.kind or
           next.sampleRate != info.sampleRate or
           next.channels != info.channels
        {
            incomplete = true
            break
        }

        if frames > Swag.U64.Max - total
        {
            fail OverflowError{"Ogg sound sample count overflows"}
        }

        if frames <= next.preSkip
        {
            continue
        }

        // Only the priming of the first link comes before the whole sound.
        var priming = next.preSkip
        links.add(SoundLink{total - info.preSkip, frames - priming, packets.count, #move nextConfig})
        total += frames - priming
        for ref packet in walker.packets
        {
            let omitted = cast(u32, Math.min(priming, packet.sampleFrameCount))
            packet.omittedBefore    = omitted
            packet.sampleFrameCount -= omitted
            priming -= omitted
        }

        packets.add(walker.packets.toSlice())
    }

    walker.source.close()

    if info.kind == .Flac and info.channels == 4 and info.headerPackets > 1
    {
        info.speakerMask = catch readFlacQuadSpeakerMask(config.toSlice(), info.serial) orelse 0
    }

    var result = SoundFile.openPacketStream(path, info.encoding(), info.sampleRate, info.channels, total, packets.toSlice(), config.toSlice(), {leadingTrimFrames: info.preSkip, speakerMask: info.speakerMask})
    result.incomplete = incomplete or walker.isCut
    if links.count > 1
    {
        result.linkTable = #move links
    }

    return result
}
