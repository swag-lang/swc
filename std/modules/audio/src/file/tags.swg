//! Format: Descriptive tags of sound files.
//! Supported: ID3v2.2, v2.3, and v2.4 text and picture frames in MP3, ID3v1 trailers of MP3, native FLAC comments and pictures, Ogg Vorbis and Opus comments with picture blocks, Ogg FLAC comments, the title, artist and album of the RIFF WAVE LIST/INFO chunk, and optional Broadcast Wave fields.
//! Not supported: ID3v1 genres and comments, unsynchronised ID3 tags, Ogg FLAC pictures, MP4 comments, linked pictures, and writing tags.
//! Role: This file reads descriptive tags, embedded pictures, and optional source fields.
//
#global #[Swag.StrictSafety]
#global public

using Core

// Selects optional data to read with the normalized sound tags.
#[Swag.EnumFlags]
enum SoundTagReadFlags
{
    None = 0          // Keeps normalized descriptive fields only.
    Picture           // Reads embedded picture data.
    OggComments       // Keeps the original text comments of the selected Ogg Vorbis or Opus stream.
    BroadcastWave     // Reads the fixed descriptive broadcast extension fields of a RIFF WAVE file.
    FlacComments      // Keeps the original text comments of a FLAC stream, native or in Ogg.
}

// One original key and value from a Vorbis comment block or packet.
struct SoundTagComment
{
    public
    {
        name:  String     // Field name with its original spelling and casing.
        value: String     // UTF-8 field value with its original whitespace.
    }
}

// What a sound file says about the recording it holds.
//
// Every field is empty when the file does not name it.
struct SoundTags
{
    public
    {
        title:       String     // Name of the recording.
        artist:      String     // Performer or author of the recording.
        album:       String     // Collection the recording belongs to.
        year:        String     // Year of the recording or its release, as the file spells it.
        albumArtist: String     // Performer credited to the album, when the tag names one.
        track:       String     // Position of the recording on its album, as the file spells it (`3` or `3/12`).
        disc:        String     // Disc of a set the recording is on, as the file spells it (`1/2`).
        genre:       String     // Genre named in words; a bare numeric ID3v1 reference is left out.

        // Ogg text comments in packet order, including repeated field names. Requested with
        // [[Audio.SoundTagReadFlags.OggComments]]. The array owns its names and values.
        oggComments:        Array!{SoundTagComment}
        skippedOggComments: u32     // Ogg comments omitted for invalid text or size limits.

        // FLAC text comments in block order, including repeated field names. Requested
        // with [[Audio.SoundTagReadFlags.FlacComments]]. The array owns its names and values.
        flacComments:        Array!{SoundTagComment}
        skippedFlacComments: u32     // FLAC comments omitted for invalid text or size limits.

        // Original fields of a WAVE broadcast extension, requested with
        // [[Audio.SoundTagReadFlags.BroadcastWave]]. Inspect `present` before using the values.
        broadcastWave: Wav.BroadcastMetadata

        // Encoded bytes of the picture the file embeds, its front cover when it names one, and
        // the extension of their format (`.jpg`, `.png`, `.gif`, `.bmp` or `.webp`). Read only
        // when asked for; empty when the file embeds none in a format named here.
        picture: Array!{u8}
        pictureExtension: String     // File extension of the embedded picture, including its leading dot.
    }

    pictureKind: u8     // Picture type the tag gives `picture`; 3 is the front cover.
}

private const Id3HeaderSize           = 10_u64
private const Id3v1Size               = 128_u64
internal const TagSizeLimit           = 16 * 1024 * 1024_u64
private const SourceCommentLimit      = 64_u64
private const SourceCommentNameLimit  = 128_u64
private const SourceCommentValueLimit = 2048_u64

internal enum VorbisCommentKind
{
    Flac
    Vorbis
    Opus
}

impl SoundTags
{
    // Reports whether the file has no normalized descriptive text.
    //
    // Embedded artwork, original source comments and Broadcast Wave fields are independent of these fields.
    mtd const isEmpty()->bool => .title.isEmpty() and
                                 .artist.isEmpty() and
                                 .album.isEmpty() and
                                 .year.isEmpty() and
                                 .albumArtist.isEmpty() and
                                 .track.isEmpty() and
                                 .disc.isEmpty() and
                                 .genre.isEmpty()

    // Reads descriptive tags from MP3 ID3v2 and ID3v1, native FLAC, Ogg Vorbis, Ogg Opus or Ogg FLAC, and
    // the title, artist and album of the `LIST/INFO` chunk of a RIFF WAVE file. That text is read as
    // UTF-8, or as ISO-8859-1 when it is not valid UTF-8.
    //
    // A chained Ogg file gives the tags of its first recording. [[Audio.SoundLink.readTags]] reads
    // those of the others.
    //
    // The title, artist, album, year and track of the ID3v1 trailer of an MP3 file fill the
    // fields its ID3v2 tag leaves empty.
    //
    // With `withPicture`, reads the embedded picture too, favoring a declared front cover.
    // The returned value owns all of its text and picture data.
    //
    // Returns empty tags for an unsupported format, missing or malformed tags, or a tag
    // larger than 16 MiB. An unreadable Ogg picture comment leaves valid text available.
    func read(fileName: string, withPicture = false)->SoundTags
    {
        return SoundTags.read(fileName, withPicture ? SoundTagReadFlags.Picture : SoundTagReadFlags.None)
    }

    // Reads normalized tags and the optional fields selected in `flags`.
    //
    // [[Audio.SoundTagReadFlags.OggComments]] or [[Audio.SoundTagReadFlags.FlacComments]]
    // retains up to 64 valid text fields from the corresponding source. Their order, spelling
    // and duplicates are preserved. Names are limited to 128 bytes and values to 2,048 UTF-8
    // bytes without nulls. Encoded picture comments are omitted from the text independently
    // of artwork decoding.
    //
    // [[Audio.SoundTagReadFlags.BroadcastWave]] reads the fixed descriptive fields of one
    // complete RIFF WAVE `bext` chunk. The source date and time are preserved as written.
    // The sample reference and version are numeric, including valid zero values. Text containing
    // bytes outside printable ASCII or tabs and line endings is omitted field by field.
    func read(fileName: string, flags: SoundTagReadFlags)->SoundTags
    {
        let withPicture = (flags & .Picture) != .None
        var result: #returntype
        var file        = catch File.openReadLive(fileName) { return result }
        defer file.close()

        var head: [Id3HeaderSize] u8
        if not (catch file.readExactAt(0, head) orelse false)
        {
            return result
        }

        if Wav.startsWithFileMarker(head)
        {
            if flags.has(.BroadcastWave)
            {
                result.broadcastWave = catch Wav.readBroadcastMetadata(ref file) orelse {}
            }

            catch Wav.readInfoTags(ref file, ref result)
            {
                return result
            }

            return result
        }

        // Fills the fields still empty from the 128-byte ID3v1 trailer, when the file ends with one.
        func fillFromTrailer(file: *File.FileStream, fileName: string, tags: *SoundTags)
        {
            let info = catch File.info(fileName)
            {
                return
            }

            if info.size < Id3v1Size
            {
                return
            }

            var trailer: [Id3v1Size] u8
            if catch file.readExactAt(info.size - Id3v1Size, trailer) orelse false
            {
                tags.decodeId3v1(trailer)
            }
        }

        if head[0] == 'I' and head[1] == 'D' and head[2] == '3'
        {
            if not isSyncSafe(head[6 until 10])
            {
                return result
            }

            let size = Id3HeaderSize + syncSafe(head[6 until 10])
            if size > TagSizeLimit
            {
                fillFromTrailer(ref file, fileName, ref result)
                return result
            }

            var tag: Array!{u8}
            tag.resize(size)
            if catch file.readExactAt(0, tag.toSlice()) orelse false
            {
                var decoded: SoundTags
                if decoded.decodeId3(tag.toSlice(), withPicture)
                {
                    fillFromTrailer(ref file, fileName, ref decoded)
                    return decoded
                }
            }

            fillFromTrailer(ref file, fileName, ref result)
            return result
        }

        // An MPEG audio stream without a leading tag may still carry the trailer.
        if head[0] == 0xFF and (head[1] & 0xE0) == 0xE0
        {
            fillFromTrailer(ref file, fileName, ref result)
            return result
        }

        if head[until 4] == cast([..] const u8, "OggS")
        {
            return catch Ogg.readTags(fileName, flags) { return result }
        }

        if head[0] == 'f' and head[1] == 'L' and head[2] == 'a' and head[3] == 'C'
        {
            var decoded: SoundTags

            // Metadata blocks follow the signature, each a one-byte type, with the last-block
            // flag in its high bit, and a 24-bit length.
            var offset = 4_u64
            for
            {
                var block: [4] u8
                if not (catch file.readExactAt(offset, block) orelse false)
                {
                    return result
                }

                let last   = (block[0] & 0x80) != 0
                let kind   = block[0] & 0x7F
                let length = (cast(u64, block[1]) << 16) | (cast(u64, block[2]) << 8) | cast(u64, block[3])
                if (kind == 4 or (kind == 6 and withPicture)) and length > TagSizeLimit
                {
                    return result
                }

                if kind == 4
                {
                    var comment: Array!{u8}
                    comment.resize(length)
                    if not (catch file.readExactAt(offset + 4, comment.toSlice()) orelse false)
                    {
                        return result
                    }

                    if not decoded.decodeVorbisComment(comment.toSlice(), flags: flags)
                    {
                        return result
                    }

                    if not withPicture
                    {
                        return decoded
                    }
                }
                else if kind == 6 and withPicture
                {
                    var picture: Array!{u8}
                    picture.resize(length)
                    if not (catch file.readExactAt(offset + 4, picture.toSlice()) orelse false)
                    {
                        return result
                    }

                    if not decoded.decodeFlacPicture(picture.toSlice())
                    {
                        return result
                    }
                }

                if last
                {
                    break
                }

                offset += 4 + length
            }

            return decoded
        }

        return result
    }
}

internal impl SoundTags
{
    // Reads the fields of an ID3v1 trailer into those still empty. Its text is ISO-8859-1, in
    // fixed widths padded with nulls or spaces.
    mtd decodeId3v1(trailer: [..] const u8)
        where ends .title
        where ends .artist
        where ends .album
        where ends .year
        where ends .track
    {
        if trailer.count != Id3v1Size or trailer[0] != 'T' or trailer[1] != 'A' or trailer[2] != 'G'
        {
            return
        }

        func fill(field: *String, bytes: [..] const u8)
        {
            if not field.isEmpty()
            {
                return
            }

            var text: String
            for byte in bytes
            {
                if byte == 0
                {
                    break
                }

                text += cast(rune, byte)
            }

            deref field = String.from(Latin1.trim(text.toString()))
        }

        fill(ref .title, trailer[3 until 33])
        fill(ref .artist, trailer[33 until 63])
        fill(ref .album, trailer[63 until 93])
        fill(ref .year, trailer[93 until 97])

        // ID3v1.1 ends the comment with a null and the track number.
        if .track.isEmpty() and trailer[125] == 0 and trailer[126] != 0
        {
            .track = Format.toString("%", trailer[126])
        }
    }

    // Reads the text frames of a complete ID3v2 tag, header included, and its picture frames
    // with `withPicture`.
    mtd decodeId3(tag: [..] const u8, withPicture = false)->bool
        where ends .title
        where ends .artist
        where ends .albumArtist
        where ends .album
        where ends .year
        where ends .track
        where ends .disc
        where ends .genre
        where ends .picture
        where ends .pictureExtension
    {
        if tag.count < Id3HeaderSize
        {
            return false
        }

        let version = tag[3]
        if version < 2 or version > 4
        {
            return false
        }

        // An unsynchronised tag hides its frames behind inserted bytes; a reader that does not
        // undo the scheme would read garbage, so it reads nothing.
        let flags = tag[5]
        if (flags & 0x80) != 0
        {
            return false
        }

        var offset = Id3HeaderSize
        var tagEnd = tag.count
        if version == 4 and (flags & 0x10) != 0
        {
            if tagEnd < offset + Id3HeaderSize
            {
                return false
            }

            let footer = tag[tagEnd - Id3HeaderSize to]
            if footer[0] != '3' or
               footer[1] != 'D' or
               footer[2] != 'I' or
               footer[3] != version or
               footer[4] != tag[4] or
               footer[5] != flags or
               not Slice.equals(footer[6 until 10], tag[6 until 10])
            {
                return false
            }

            tagEnd -= Id3HeaderSize
        }

        if version >= 3 and (flags & 0x40) != 0
        {
            if offset + 4 > tagEnd
            {
                return false
            }

            let extendedBytes = tag[offset until offset + 4]
            if version == 4 and not isSyncSafe(extendedBytes)
            {
                return false
            }

            let extended = version == 4 ? syncSafe(extendedBytes) : cast(u64, Math.readBigEndian!{u32}(extendedBytes, 0)) + 4
            if extended > tagEnd - offset
            {
                return false
            }

            offset += extended
        }

        let idSize     = version == 2 ? 3_u64 : 4_u64
        let headerSize = version == 2 ? 6_u64 : 10_u64
        while offset < tagEnd
        {
            let remaining = tagEnd - offset
            if remaining < headerSize
            {
                for byte in tag[offset until tagEnd] where byte != 0
                {
                    return false
                }

                return true
            }

            let id = cast(string, tag[offset until offset + idSize])
            if tag[offset] == 0
            {
                for byte in tag[offset until tagEnd] where byte != 0
                {
                    return false
                }

                return true
            }

            var size: u64
            switch version
            {
            case 2:
                size = (cast(u64, tag[offset + 3]) << 16) |
                       (cast(u64, tag[offset + 4]) << 8) |
                       cast(u64, tag[offset + 5])

            case 3:
                size = Math.readBigEndian!{u32}(tag, offset + 4)

            default:
                let sizeBytes = tag[offset + 4 until offset + 8]
                if not isSyncSafe(sizeBytes)
                {
                    return false
                }

                size = syncSafe(sizeBytes)
            }

            let body = offset + headerSize
            if size > tagEnd - body
            {
                return false
            }

            let text = tag[body until body + size]
            switch id
            {
            case "TIT2", "TT2":
                if text.count and text[0] > 3
                {
                    return false
                }

                .title = textFrame(text)

            case "TPE1", "TP1":
                if text.count and text[0] > 3
                {
                    return false
                }

                .artist = textFrame(text)

            case "TPE2", "TP2":
                if text.count and text[0] > 3
                {
                    return false
                }

                .albumArtist = textFrame(text)

            case "TALB", "TAL":
                if text.count and text[0] > 3
                {
                    return false
                }

                .album = textFrame(text)

            case "TYER", "TDRC", "TYE":
                if text.count and text[0] > 3
                {
                    return false
                }

                .year = yearOf(textFrame(text))

            case "TRCK", "TRK":
                if text.count and text[0] > 3
                {
                    return false
                }

                .track = textFrame(text)

            case "TPOS", "TPA":
                if text.count and text[0] > 3
                {
                    return false
                }

                .disc = textFrame(text)

            case "TCON", "TCO":
                if text.count and text[0] > 3
                {
                    return false
                }

                .genre = genreOf(textFrame(text))

            case "APIC", "PIC":
                if withPicture and not .decodeId3Picture(text, version == 2)
                {
                    return false
                }
            }

            offset = body + size
        }

        return true
    }

    // Reads one ID3 picture frame: its text encoding, the format (a MIME type, or three letters in
    // ID3v2.2), the picture type, a description, then the picture.
    mtd decodeId3Picture(frame: [..] const u8, threeLetterFormat: bool)->bool
        where ends .picture
        where ends .pictureExtension
    {
        if frame.count < 2 or frame[0] > 3
        {
            return false
        }

        let encoding = frame[0]
        var at       = 1_u64
        if threeLetterFormat
        {
            if frame.count < 5
            {
                return false
            }

            at += 3
        }
        else
        {
            while at < frame.count and frame[at] != 0
            {
                at += 1
            }

            if at == frame.count
            {
                return false
            }

            at += 1
        }

        if at >= frame.count
        {
            return false
        }

        let kind = frame[at]
        at += 1

        // The description ends with one zero byte, or with a zero unit in UTF-16.
        if encoding == 1 or encoding == 2
        {
            var terminated = false
            while at + 1 < frame.count and (frame[at] != 0 or frame[at + 1] != 0)
            {
                at += 2
            }

            if at + 1 < frame.count
            {
                terminated = true
            }

            if not terminated
            {
                return false
            }

            at += 2
        }
        else
        {
            while at < frame.count and frame[at] != 0
            {
                at += 1
            }

            if at == frame.count
            {
                return false
            }

            at += 1
        }

        if at < frame.count
        {
            .offerPicture(kind, frame[at to])
        }

        return true
    }

    // Reads a FLAC picture block: big-endian picture type, MIME type, description, four
    // dimensions, then the picture.
    mtd decodeFlacPicture(block: [..] const u8)->bool
        where ends .picture
        where ends .pictureExtension
    {
        if block.count < 8
        {
            return false
        }

        let kind = Math.readBigEndian!{u32}(block, 0)
        var at   = 4_u64
        for _ in 2
        {
            if at + 4 > block.count
            {
                return false
            }

            let length = Math.readBigEndian!{u32}(block, at)
            at += 4
            if length > block.count - at
            {
                return false
            }

            at += length
        }

        if at + 20 > block.count
        {
            return false
        }

        at += 16
        let length = Math.readBigEndian!{u32}(block, at)
        at += 4
        if length > block.count - at
        {
            return false
        }

        .offerPicture(cast(u8, Math.min(kind, 255)), block[at until at + length])
        return true
    }

    // Keeps `bytes` as the picture when none is kept yet, or when it is the front cover and the
    // kept one is not. A picture in a format not named here is left out.
    mtd offerPicture(kind: u8, bytes: [..] const u8)
        where ends .picture
        where ends .pictureExtension
    {
        let extension = pictureExtensionOf(bytes)
        if not extension.count
        {
            return
        }

        if not .picture.isEmpty() and (.pictureKind == 3 or kind != 3)
        {
            return
        }

        .picture.clear()
        .picture.add(bytes)
        .pictureExtension = extension
        .pictureKind      = kind
    }

    // Reads common fields and optional artwork and text from the codec's comment payload.
    mtd decodeVorbisComment(block: [..] const u8, kind: VorbisCommentKind = .Flac, flags = SoundTagReadFlags.None)->bool
        where ends .flacComments
        where ends .oggComments
        where ends .title
        where ends .artist
        where ends .albumArtist
        where ends .album
        where ends .year
        where ends .track
        where ends .disc
        where ends .genre
        where ends .picture
        where ends .pictureExtension
    {
        let withPicture      = kind != .Flac and flags.has(.Picture)
        let withOggComments  = kind != .Flac and flags.has(.OggComments)
        let withFlacComments = kind == .Flac and flags.has(.FlacComments)
        var offset           = 0_u64
        if offset + 4 > block.count
        {
            return false
        }

        let vendor = Math.readLittleEndian!{u32}(block, offset)
        offset += 4
        if vendor > block.count - offset
        {
            return false
        }

        offset += vendor

        if offset + 4 > block.count
        {
            return false
        }

        let count = Math.readLittleEndian!{u32}(block, offset)
        offset += 4

        for _ in count
        {
            if offset + 4 > block.count
            {
                return false
            }

            let length = Math.readLittleEndian!{u32}(block, offset)
            offset += 4
            if length > block.count - offset
            {
                return false
            }

            let field = cast(string, block[offset until offset + length])
            offset += length
            let equal = Utf8.indexOf(field, "=")
            if equal == Swag.U64.Max
            {
                return false
            }

            // Field names are case-insensitive ASCII.
            let key      = field[until equal]
            let rawValue = field[equal + 1 to]
            let value    = Latin1.trim(rawValue)
            if withOggComments and not addSourceComment(ref .oggComments, key, rawValue)
            {
                .skippedOggComments += 1
            }

            if withFlacComments and not addSourceComment(ref .flacComments, key, rawValue)
            {
                .skippedFlacComments += 1
            }

            if Utf8.compare(key, "TITLE", .Latin1NoCase) == 0
            {
                .title = String.from(value)
            }
            else if Utf8.compare(key, "ARTIST", .Latin1NoCase) == 0
            {
                .artist = String.from(value)
            }
            else if Utf8.compare(key, "ALBUMARTIST", .Latin1NoCase) == 0 or Utf8.compare(key, "ALBUM ARTIST", .Latin1NoCase) == 0
            {
                .albumArtist = String.from(value)
            }
            else if Utf8.compare(key, "ALBUM", .Latin1NoCase) == 0
            {
                .album = String.from(value)
            }
            else if Utf8.compare(key, "DATE", .Latin1NoCase) == 0
            {
                .year = yearOf(String.from(value))
            }
            else if Utf8.compare(key, "TRACKNUMBER", .Latin1NoCase) == 0
            {
                .track = String.from(value)
            }
            else if Utf8.compare(key, "DISCNUMBER", .Latin1NoCase) == 0
            {
                .disc = String.from(value)
            }
            else if Utf8.compare(key, "GENRE", .Latin1NoCase) == 0
            {
                .genre = String.from(value)
            }
            else if withPicture and Utf8.compare(key, "METADATA_BLOCK_PICTURE", .Latin1NoCase) == 0
            {
                let picture = catch Base64.decode(value, TagSizeLimit) { continue }
                discard .decodeFlacPicture(picture.toSlice())
            }
        }

        switch #complete kind
        {
        case .Flac:
            return offset == block.count

        case .Vorbis:
            return offset + 1 == block.count and (block[offset] & 1) != 0

        case .Opus:
            return true     // Trailing bytes are opaque under RFC 7845.
        }
    }
}

// Retains one literal comment. Encoded pictures are handled separately from text omissions.
private func addSourceComment(comments: *Array!{SoundTagComment}, name, value: string)->bool
{
    if Utf8.compare(name, "METADATA_BLOCK_PICTURE", .Latin1NoCase) == 0 or Utf8.compare(name, "COVERART", .Latin1NoCase) == 0
    {
        return true
    }

    if comments.count >= SourceCommentLimit or
       not name.count or
       name.count > SourceCommentNameLimit or
       value.count > SourceCommentValueLimit or
       not Utf8.isValid(value) or
       Utf8.contains(value, 0_u8)
    {
        return false
    }

    for byte in name
    {
        if byte < 0x20 or byte > 0x7D
        {
            return false
        }
    }

    comments.add({name: String.from(name), value: String.from(value)})
    return true
}

// Returns the value of an ID3 text frame: its first string, in the encoding its first byte names.
private func textFrame(frame: [..] const u8)->String
{
    // The text is decoded into its own string and trimmed into the result: trimming a view of
    // the return slot into that same slot would read the bytes it is overwriting.
    var result: String
    if not frame.count
    {
        return result
    }

    let body = frame[1 to]
    switch frame[0]
    {
    case 1, 2:

        // UTF-16, with a byte-order mark for encoding 1 and big-endian without one for 2.
        var bigEndianUnits = frame[0] == 2
        var start = 0_u64
        if frame[0] == 1 and body.count >= 2
        {
            bigEndianUnits = body[0] == 0xFE and body[1] == 0xFF
            start = 2
        }

        var units: Array!{u16}
        var index = start
        while index + 1 < body.count
        {
            let unit = bigEndianUnits ? (cast(u16, body[index]) << 8) | cast(u16, body[index + 1]) : (cast(u16, body[index + 1]) << 8) | cast(u16, body[index])
            if unit == 0
            {
                break
            }

            units.add(unit)
            index += 2
        }

        result = Utf8.fromUtf16(units.toSlice())

    case 3:
        var end = 0_u64
        while end < body.count and body[end] != 0
        {
            end += 1
        }

        result = String.from(cast(string, body[until end]))

    default:

        // ISO-8859-1, whose code points are its byte values.
        for byte in body
        {
            if byte == 0
            {
                break
            }

            result += cast(rune, byte)
        }
    }

    return String.from(Latin1.trim(result.toString()))
}

// Returns the file extension of the image format `bytes` start with, or an empty string. The
// signature decides rather than the declared MIME type, which taggers often get wrong.
private func pictureExtensionOf(bytes: [..] const u8)->string
{
    if bytes.count >= 3 and bytes[0] == 0xFF and bytes[1] == 0xD8 and bytes[2] == 0xFF
    {
        return ".jpg"
    }

    if bytes.count >= 8 and
       bytes[0] == 0x89 and
       bytes[1] == 'P' and
       bytes[2] == 'N' and
       bytes[3] == 'G'
    {
        return ".png"
    }

    if bytes.count >= 4 and bytes[0] == 'G' and bytes[1] == 'I' and bytes[2] == 'F' and bytes[3] == '8'
    {
        return ".gif"
    }

    if bytes.count >= 12 and
       bytes[0] == 'R' and
       bytes[1] == 'I' and
       bytes[2] == 'F' and
       bytes[3] == 'F' and
       bytes[8] == 'W' and
       bytes[9] == 'E' and
       bytes[10] == 'B' and
       bytes[11] == 'P'
    {
        return ".webp"
    }

    if bytes.count >= 2 and bytes[0] == 'B' and bytes[1] == 'M'
    {
        return ".bmp"
    }

    return ""
}

// Returns the year a date field starts with, or the whole field when it does not start with one.
// Returns a genre the way a reader names it. ID3v2.3 may lead the name with a numeric ID3v1
// reference in parentheses, `(17)Rock`; the reference goes, and a reference alone, which only a
// table would name, says nothing.
private func genreOf(value: String)->String
{
    let text = value.toString()
    var at   = 0_u64
    while at < text.count and text[at] == '('
    {
        let close = Utf8.indexOf(text[at to], ")")
        if close == Swag.U64.Max
        {
            break
        }

        var numeric = close > 1
        for digit in text[at + 1 until at + close] where digit < '0' or digit > '9'
        {
            numeric = false
        }

        if not numeric
        {
            break
        }

        at += close + 1
    }

    let rest    = Latin1.trim(text[at to])
    var numeric = rest.count != 0
    for c in rest where not Latin1.isDigit(c)
    {
        numeric = false
    }

    if numeric
    {
        return {}
    }

    return String.from(rest)
}

private func yearOf(date: String)->String
{
    if date.count >= 4
    {
        var digits = true
        for index in 4 where date[index] < '0' or date[index] > '9'
        {
            digits = false
        }

        if digits
        {
            return String.from(date.toString()[until 4])
        }
    }

    return date
}

private func isSyncSafe(bytes: [..] const u8)->bool
{
    if bytes.count != 4
    {
        return false
    }

    for byte in bytes where (byte & 0x80) != 0
    {
        return false
    }

    return true
}

private func syncSafe(bytes: [..] const u8)->u64 => (cast(u64, bytes[0]) << 21) |
                                                    (cast(u64, bytes[1]) << 14) |
                                                    (cast(u64, bytes[2]) << 7) |
                                                    cast(u64, bytes[3])
