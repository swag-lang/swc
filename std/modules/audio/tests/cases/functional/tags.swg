#global #[Swag.StrictSafety]
using Swag, Core

// Appends one ID3v2.3 frame: its identifier, big-endian size, two flag bytes, and body.
func appendId3Frame(tag: *Array!{u8}, id: string, body: [..] const u8)
    where ends tag.buffer
{
    for byte in id
    {
        tag.add(byte)
    }

    tag.add(cast(u8, (body.count >> 24) & 0xFF))
    tag.add(cast(u8, (body.count >> 16) & 0xFF))
    tag.add(cast(u8, (body.count >> 8) & 0xFF))
    tag.add(cast(u8, body.count & 0xFF))
    tag.add(0_u8)
    tag.add(0_u8)
    for byte in body
    {
        tag.add(byte)
    }
}

// Appends one ID3v2.2 frame: its three-byte identifier, 24-bit size, and body.
func appendId3v22Frame(tag: *Array!{u8}, id: string, body: [..] const u8)
    where ends tag.buffer
{
    for byte in id
    {
        tag.add(byte)
    }

    tag.add(cast(u8, (body.count >> 16) & 0xFF))
    tag.add(cast(u8, (body.count >> 8) & 0xFF))
    tag.add(cast(u8, body.count & 0xFF))
    for byte in body
    {
        tag.add(byte)
    }
}

// Appends one ID3v2.4 frame: its identifier, syncsafe size, and two flag bytes.
func appendId3v24Frame(tag: *Array!{u8}, id: string, body: [..] const u8)
    where ends tag.buffer
{
    for byte in id
    {
        tag.add(byte)
    }

    tag.add(cast(u8, (body.count >> 21) & 0x7F))
    tag.add(cast(u8, (body.count >> 14) & 0x7F))
    tag.add(cast(u8, (body.count >> 7) & 0x7F))
    tag.add(cast(u8, body.count & 0x7F))
    tag.add(0_u8)
    tag.add(0_u8)
    for byte in body
    {
        tag.add(byte)
    }
}

// Appends a little-endian 32-bit length, as a Vorbis comment block spells every count.
func appendLittle32(block: *Array!{u8}, value: u64)
    where ends block.buffer
{
    for shift in 4
    {
        block.add(cast(u8, (value >> (shift * 8)) & 0xFF))
    }
}

// An MP3 file names its recording in an ID3v2 tag, in Latin-1 or UTF-16 text frames.
#test
{
    var frames: Array!{u8}
    var title:  Array!{u8}
    title.add(3_u8)
    for byte in "Gymnopédie No. 1"
    {
        title.add(byte)
    }

    appendId3Frame(ref frames, "TIT2", title.toSlice())

    // "Trois Gymnopédies" in ISO-8859-1, where é is the single byte 0xE9.
    var album: Array!{u8}
    album.add(0_u8)
    for byte in "Trois Gymnop"
    {
        album.add(byte)
    }

    album.add(0xE9_u8)
    for byte in "dies"
    {
        album.add(byte)
    }

    appendId3Frame(ref frames, "TALB", album.toSlice())

    // "Satie" in UTF-16 with a little-endian byte-order mark.
    var artist: Array!{u8}
    artist.add(1_u8)
    artist.add(0xFF_u8)
    artist.add(0xFE_u8)
    for byte in "Satie"
    {
        artist.add(byte)
        artist.add(0_u8)
    }

    appendId3Frame(ref frames, "TPE1", artist.toSlice())
    var albumArtist: Array!{u8}
    albumArtist.add(3_u8)
    for byte in "Various Artists"
    {
        albumArtist.add(byte)
    }

    appendId3Frame(ref frames, "TPE2", albumArtist.toSlice())
    var year: Array!{u8}
    year.add(0_u8)
    for byte in "1888"
    {
        year.add(byte)
    }

    appendId3Frame(ref frames, "TYER", year.toSlice())
    for frame in [{id: "TRCK", text: "1/3"}, {id: "TPOS", text: "1/1"}, {id: "TCON", text: "(32)Classical"}]
    {
        var body: Array!{u8}
        body.add(0_u8)
        for byte in frame.text
        {
            body.add(byte)
        }

        appendId3Frame(ref frames, frame.id, body.toSlice())
    }

    var file: Array!{u8}
    for byte in "ID3"
    {
        file.add(byte)
    }

    file.add(3_u8)
    file.add(0_u8)
    file.add(0_u8)
    let size = frames.count
    file.add(cast(u8, (size >> 21) & 0x7F))
    file.add(cast(u8, (size >> 14) & 0x7F))
    file.add(cast(u8, (size >> 7) & 0x7F))
    file.add(cast(u8, size & 0x7F))
    for byte in frames
    {
        file.add(byte)
    }

    file.add(0xFF_u8)
    file.add(0xFB_u8)

    let fileName = audioTempPath("tags", "mp3")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllBytes(fileName, file.toSlice())

    let tags = SoundTags.read(fileName)
    Swag.require(tags.title == "Gymnopédie No. 1" and tags.artist == "Satie" and tags.year == "1888")
    Swag.require(tags.album == "Trois Gymnopédies")
    Swag.require(tags.albumArtist == "Various Artists")
    Swag.require(tags.track == "1/3" and tags.disc == "1/1" and tags.genre == "Classical", tags.genre)
}

// ID3v2.2 uses three-byte frame identifiers and a 24-bit body size.
#test
{
    var frames: Array!{u8}
    var title:  Array!{u8}
    title.add(0_u8)
    for byte in "Aria"
    {
        title.add(byte)
    }

    appendId3v22Frame(ref frames, "TT2", title.toSlice())

    var artist: Array!{u8}
    artist.add(3_u8)
    for byte in "Bach"
    {
        artist.add(byte)
    }

    appendId3v22Frame(ref frames, "TP1", artist.toSlice())

    var file: Array!{u8}
    for byte in "ID3"
    {
        file.add(byte)
    }

    file.add(2_u8)
    file.add(0_u8)
    file.add(0_u8)
    let size = frames.count
    file.add(cast(u8, (size >> 21) & 0x7F))
    file.add(cast(u8, (size >> 14) & 0x7F))
    file.add(cast(u8, (size >> 7) & 0x7F))
    file.add(cast(u8, size & 0x7F))
    file.add(frames.toSlice())
    file.add(0xFF_u8)
    file.add(0xFB_u8)

    let fileName = audioTempPath("tags", "mp3")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllBytes(fileName, file.toSlice())

    let tags = SoundTags.read(fileName)
    Swag.require(tags.title == "Aria" and tags.artist == "Bach")
}

// ID3v2.4 frame sizes are syncsafe, unlike the big-endian sizes in v2.3.
#test
{
    var body: Array!{u8}
    body.add(3_u8)
    for byte in "2024-"
    {
        body.add(byte)
    }

    for _ in 124
    {
        body.add('x')
    }

    Swag.require(body.count == 130)

    var frames: Array!{u8}
    appendId3v24Frame(ref frames, "TDRC", body.toSlice())

    var file: Array!{u8}
    for byte in "ID3"
    {
        file.add(byte)
    }

    file.add(4_u8)
    file.add(0_u8)
    file.add(0_u8)
    let size = frames.count
    file.add(cast(u8, (size >> 21) & 0x7F))
    file.add(cast(u8, (size >> 14) & 0x7F))
    file.add(cast(u8, (size >> 7) & 0x7F))
    file.add(cast(u8, size & 0x7F))
    file.add(frames.toSlice())

    let fileName = audioTempPath("tags", "mp3")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllBytes(fileName, file.toSlice())

    let tags = SoundTags.read(fileName)
    Swag.require(tags.year == "2024", tags.year)
}

// ID3v2.4 syncsafe size bytes with their high bit set do not decode as a tag.
#test
{
    var body: Array!{u8}
    body.add(3_u8)
    for byte in "2024"
    {
        body.add(byte)
    }

    var frames: Array!{u8}
    appendId3v24Frame(ref frames, "TDRC", body.toSlice())

    var file: Array!{u8}
    for byte in "ID3"
    {
        file.add(byte)
    }

    file.add(4_u8)
    file.add(0_u8)
    file.add(0_u8)
    let size = frames.count
    file.add(cast(u8, (size >> 21) & 0x7F))
    file.add(cast(u8, (size >> 14) & 0x7F))
    file.add(cast(u8, (size >> 7) & 0x7F))
    file.add(cast(u8, size & 0x7F))
    file.add(frames.toSlice())

    var invalidHeader = file
    invalidHeader[6] |= 0x80
    let headerPath = audioTempPath("tags-bad-header", "mp3")
    defer discard catch File.delete(headerPath)
    discard expect File.writeAllBytes(headerPath, invalidHeader.toSlice())
    Swag.require(SoundTags.read(headerPath).isEmpty())

    var invalidFrame = file
    invalidFrame[14] |= 0x80     // Frame size, after the ten-byte ID3 header and four-byte frame id.
    let framePath = audioTempPath("tags-bad-frame", "mp3")
    defer discard catch File.delete(framePath)
    discard expect File.writeAllBytes(framePath, invalidFrame.toSlice())
    Swag.require(SoundTags.read(framePath).isEmpty())

    var invalidExtended: Array!{u8}
    for byte in "ID3"
    {
        invalidExtended.add(byte)
    }

    invalidExtended.add(4_u8)
    invalidExtended.add(0_u8)
    invalidExtended.add(0x40_u8)     // Extended header.
    let extendedTagSize = frames.count + 6
    invalidExtended.add(cast(u8, (extendedTagSize >> 21) & 0x7F))
    invalidExtended.add(cast(u8, (extendedTagSize >> 14) & 0x7F))
    invalidExtended.add(cast(u8, (extendedTagSize >> 7) & 0x7F))
    invalidExtended.add(cast(u8, extendedTagSize & 0x7F))
    for byte in [0x80_u8, 0, 0, 6, 1, 0]
    {
        // Extended size has a forbidden high bit.
        invalidExtended.add(byte)
    }

    invalidExtended.add(frames.toSlice())
    let extendedPath = audioTempPath("tags-bad-extended", "mp3")
    defer discard catch File.delete(extendedPath)
    discard expect File.writeAllBytes(extendedPath, invalidExtended.toSlice())
    Swag.require(SoundTags.read(extendedPath).isEmpty())
}

func flacWithComments(fields: [..] const string)->Array!{u8}
{
    var comment: Array!{u8}
    appendLittle32(ref comment, 4)
    for byte in "swag"
    {
        comment.add(byte)
    }

    appendLittle32(ref comment, fields.count)
    for field in fields
    {
        appendLittle32(ref comment, field.count)
        for byte in field
        {
            comment.add(byte)
        }
    }

    var file: #returntype
    for byte in "fLaC"
    {
        file.add(byte)
    }

    // A STREAMINFO block of 34 bytes, then the comment as the last block.
    file.add(0_u8)
    file.add(0_u8)
    file.add(0_u8)
    file.add(34_u8)
    for _ in 34
    {
        file.add(0_u8)
    }

    file.add(0x84_u8)
    file.add(cast(u8, (comment.count >> 16) & 0xFF))
    file.add(cast(u8, (comment.count >> 8) & 0xFF))
    file.add(cast(u8, comment.count & 0xFF))
    for byte in comment
    {
        file.add(byte)
    }

    return file
}

// A FLAC file names its recording in a Vorbis comment block, whatever the case of its field names.
#test
{
    let file     = flacWithComments(["title=Clair de lune", "ARTIST=Debussy", "Album=Suite bergamasque", "DATE=1905-01-01", "albumartist=Various Artists", "TRACKNUMBER=3", "genre=Impressionism"])
    let fileName = audioTempPath("tags", "flac")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllBytes(fileName, file.toSlice())

    let tags = SoundTags.read(fileName)
    Swag.require(tags.title == "Clair de lune" and tags.artist == "Debussy")
    Swag.require(tags.album == "Suite bergamasque" and tags.year == "1905")
    Swag.require(tags.albumArtist == "Various Artists")
    Swag.require(tags.track == "3" and tags.genre == "Impressionism" and tags.disc.isEmpty())
}

// Returns `prefix` followed by `length` letters.
private func longField(prefix: string, length: u32)->String
{
    var result = String.from(prefix)
    for _ in length
    {
        result += "x"
    }

    return result
}

// Native FLAC fields are opt-in, literal and separate from the original Ogg fields.
#test
{
    let longValue = longField("Comment=", 2049)
    let file = flacWithComments(["Title= Percussion loop ", "Software=Edison", "COMMENTS=Recorded on 11/25/2014 in Edison.",
                                 "SOFTWARE=Second", "Note=", "=Invalid name", longValue.toString(), "COVERART=ignored"])
    let path = audioTempPath("flac-comments", "flac")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, file.toSlice())

    let usual = SoundTags.read(path, SoundTagReadFlags.OggComments)
    Swag.require(usual.title == "Percussion loop" and
                 usual.flacComments.isEmpty() and
                 not usual.skippedFlacComments)
    let tags = SoundTags.read(path, SoundTagReadFlags.FlacComments)
    Swag.require(tags.title == usual.title and tags.picture.isEmpty() and tags.oggComments.isEmpty())
    Swag.require(tags.flacComments.count == 5 and tags.skippedFlacComments == 2)
    Swag.require(tags.flacComments[0].name == "Title" and tags.flacComments[0].value == " Percussion loop ")
    Swag.require(tags.flacComments[1].name == "Software" and tags.flacComments[1].value == "Edison")
    Swag.require(tags.flacComments[2].name == "COMMENTS" and tags.flacComments[2].value == "Recorded on 11/25/2014 in Edison.")
    Swag.require(tags.flacComments[3].name == "SOFTWARE" and tags.flacComments[3].value == "Second")
    Swag.require(tags.flacComments[4].name == "Note" and tags.flacComments[4].value.isEmpty())
}

// A file without tags, or one this reader does not know, simply names nothing.
#test
{
    Swag.require(SoundTags.read("this-file-does-not-exist.mp3").isEmpty())
    let albumOnly = SoundTags{albumArtist: "Various Artists"}
    Swag.require(not albumOnly.isEmpty())
}

// Writes `tag` as the whole ID3v2.3 tag of an MP3 file, frames only, and returns its name.
func writeId3File(frames: [..] const u8)->String
{
    var file: Array!{u8}
    for byte in "ID3"
    {
        file.add(byte)
    }

    file.add(3_u8)
    file.add(0_u8)
    file.add(0_u8)
    let size = frames.count
    file.add(cast(u8, (size >> 21) & 0x7F))
    file.add(cast(u8, (size >> 14) & 0x7F))
    file.add(cast(u8, (size >> 7) & 0x7F))
    file.add(cast(u8, size & 0x7F))
    for byte in frames
    {
        file.add(byte)
    }

    file.add(0xFF_u8)
    file.add(0xFB_u8)
    let fileName = audioTempPath("picture", "mp3")
    discard expect File.writeAllBytes(fileName, file.toSlice())
    return fileName
}

// A parenthesized genre prefix is removed only when it contains a numeric ID3v1 reference.
#test
{
    var frames: Array!{u8}
    var genre:  Array!{u8}
    genre.add(3_u8)
    for byte in "(Live)Rock"
    {
        genre.add(byte)
    }

    appendId3Frame(ref frames, "TCON", genre.toSlice())

    let fileName = writeId3File(frames.toSlice())
    defer discard catch File.delete(fileName)
    Swag.require(SoundTags.read(fileName).genre == "(Live)Rock")
}

// A malformed field after a valid title discards the whole tag instead of returning partial tags.
#test
{
    var frames: Array!{u8}
    var title:  Array!{u8}
    title.add(3_u8)
    for byte in "Before malformed text"
    {
        title.add(byte)
    }

    appendId3Frame(ref frames, "TIT2", title.toSlice())

    var artist: Array!{u8}
    artist.add(4_u8)
    artist.add('X')
    appendId3Frame(ref frames, "TPE1", artist.toSlice())

    let fileName = writeId3File(frames.toSlice())
    defer discard catch File.delete(fileName)
    Swag.require(SoundTags.read(fileName).isEmpty())
}

// An MP3 file embeds its sleeve in a picture frame; the front cover wins over another picture,
// past a UTF-16 description, and a reader that does not ask for it gets no picture.
#test
{
    var frames: Array!{u8}
    var back:   Array!{u8}
    back.add(0_u8)
    for byte in "image/png"
    {
        back.add(byte)
    }

    back.add(0_u8)
    back.add(4_u8)
    back.add(0_u8)
    for byte in [0x89_u8, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2]
    {
        back.add(byte)
    }

    appendId3Frame(ref frames, "APIC", back.toSlice())

    var front: Array!{u8}
    front.add(1_u8)
    for byte in "image/jpeg"
    {
        front.add(byte)
    }

    front.add(0_u8)
    front.add(3_u8)
    for byte in [0xFF_u8, 0xFE, 0x46, 0, 0, 0, 0xFF, 0xD8, 0xFF, 0xE0, 7, 7]
    {
        front.add(byte)
    }

    appendId3Frame(ref frames, "APIC", front.toSlice())

    let fileName = writeId3File(frames.toSlice())
    defer discard catch File.delete(fileName)
    Swag.require(SoundTags.read(fileName).picture.isEmpty())
    let tags = SoundTags.read(fileName, withPicture: true)
    Swag.require(tags.isEmpty())
    Swag.require(tags.pictureExtension == ".jpg" and tags.picture.count == 6 and tags.picture[5] == 7)
}

// A FLAC file embeds its sleeve in a picture block after the comment.
#test
{
    var picture: Array!{u8}

    func appendBig32(block: *Array!{u8}, value: u64)
    {
        for shift in 4
        {
            block.add(cast(u8, (value >> ((3 - shift) * 8)) & 0xFF))
        }
    }

    appendBig32(ref picture, 3)
    appendBig32(ref picture, 9)
    for byte in "image/png"
    {
        picture.add(byte)
    }

    appendBig32(ref picture, 0)
    for _ in 16
    {
        picture.add(0_u8)
    }

    let png = [0x89_u8, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 42]
    appendBig32(ref picture, png.count)
    for byte in png
    {
        picture.add(byte)
    }

    var comment: Array!{u8}
    appendLittle32(ref comment, 0)
    appendLittle32(ref comment, 0)

    var file: Array!{u8}
    for byte in "fLaC"
    {
        file.add(byte)
    }

    for byte in [4_u8, 0, 0, cast(u8, comment.count)]
    {
        file.add(byte)
    }

    for byte in comment
    {
        file.add(byte)
    }

    for byte in [0x86_u8, 0, 0, cast(u8, picture.count)]
    {
        file.add(byte)
    }

    for byte in picture
    {
        file.add(byte)
    }

    let fileName = audioTempPath("picture", "flac")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllBytes(fileName, file.toSlice())
    let tags = SoundTags.read(fileName, withPicture: true)
    Swag.require(tags.pictureExtension == ".png" and tags.picture.count == png.count and tags.picture[8] == 42)
}

// Writes a checked Ogg page for a header-only metadata fixture.
private func appendTaggedOggPage(file: *Array!{u8}, serial, sequence: u32, flags: u8, segments, body: [..] const u8)
{
    let at = file.count
    file.add(cast([..] const u8, "OggS"))
    file.add([0_u8, flags])
    for _ in 8
    {
        file.add(0_u8)
    }

    appendLittle32(file, serial)
    appendLittle32(file, sequence)
    appendLittle32(file, 0)
    file.add(cast(u8, segments.count))
    file.add(segments)
    file.add(body)
    let checksum = Ogg.pageChecksum(file.toSlice()[at to])
    for index in 4_u32
    {
        file[at + 22 + index] = cast(u8, (checksum >> cast(u32, index * 8)) & 0xFF)
    }
}

private func oggPictureComment(kind, marker: u8)->String
{
    // FLAC picture block with a JPEG signature. These tests read the encoded bytes only.
    var block: Array!{u8}
    block.add([0_u8, 0, 0, kind, 0, 0, 0, 10])
    block.add(cast([..] const u8, "image/jpeg"))
    for _ in 20
    {
        block.add(0_u8)
    }

    block.add([0_u8, 0, 0, 4, 0xFF, 0xD8, 0xFF, marker])
    return Format.toString("METADATA_BLOCK_PICTURE=%", Base64.encode(block.toSlice()))
}

private func taggedOgg(opus: bool, finalFlags = Ogg.LastPage | Ogg.ContinuedPacket, framing = 1_u8)->Array!{u8}
{
    var packet: Array!{u8}
    packet.add(cast([..] const u8, opus ? "OpusTags" : "\x03vorbis"))
    appendLittle32(ref packet, 0)
    appendLittle32(ref packet, 12)
    let back  = oggPictureComment(4, 42)
    let front = oggPictureComment(3, 43)
    for field in ["title=An Ogg recording", "ARTIST=An artist", "METADATA_BLOCK_PICTURE=!",
                  back.toString(), front.toString(), "CoMpOsEr=  Éva = Doe  ", "COMPOSER=Second",
                  "Note=", "COVERART=AA==", "Cômp=Invalid name", "Bad=A\x00B", "GENRE=Jazz"]
    {
        appendLittle32(ref packet, field.count)
        packet.add(cast([..] const u8, field))
    }

    if opus
    {
        packet.add([0x81_u8, 17])     // Optional trailing Opus comment data.
    }
    else
    {
        packet.add(framing)
    }

    var result: #returntype
    const VorbisHead: [30] u8 = [1, 'v', 'o', 'r', 'b', 'i', 's', 0, 0, 0, 0, 2, 0x44, 0xAC, 0, 0,
                                 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xB8, 1]
    const OpusHead: [19] u8 = ['O', 'p', 'u', 's', 'H', 'e', 'a', 'd', 1, 2, 0, 0, 0x80, 0xBB, 0, 0, 0, 0, 0]
    let head = opus ? cast([..] const u8, OpusHead) : cast([..] const u8, VorbisHead)
    appendTaggedOggPage(ref result, 17, 0, Ogg.FirstPage, [cast(u8, head.count)], head)
    appendTaggedOggPage(ref result, 23, 0, Ogg.FirstPage, [3_u8], cast([..] const u8, "mux"))
    appendTaggedOggPage(ref result, 17, 1, 0, [255_u8], packet.toSlice()[until 255])
    appendTaggedOggPage(ref result, 23, 1, Ogg.LastPage, [3_u8], cast([..] const u8, "mux"))
    appendTaggedOggPage(ref result, 17, 2, finalFlags, [cast(u8, packet.count - 255)], packet.toSlice()[255 to])
    return result
}

// Ogg text and front covers survive multiplexed pages, continuation, and a bad picture comment.
#test
{
    let path = audioTempPath("ogg-tags", "ogg")
    defer discard catch File.delete(path)
    for opus in [false, true]
    {
        let file = taggedOgg(opus)
        discard expect File.writeAllBytes(path, file.toSlice())
        let text = SoundTags.read(path)
        Swag.require(text.title == "An Ogg recording" and text.artist == "An artist" and text.genre == "Jazz")
        Swag.require(text.picture.isEmpty() and text.oggComments.isEmpty() and text.skippedOggComments == 0)
        let tags = SoundTags.read(path, SoundTagReadFlags.Picture | .OggComments)
        Swag.require(tags.title == text.title and tags.artist == text.artist and tags.genre == text.genre)
        Swag.require(tags.pictureExtension == ".jpg" and tags.picture.count == 4 and tags.picture[3] == 43)
        Swag.require(tags.oggComments.count == 6 and tags.skippedOggComments == 2)
        Swag.require(tags.oggComments[0].name == "title" and tags.oggComments[0].value == text.title)
        Swag.require(tags.oggComments[2].name == "CoMpOsEr" and tags.oggComments[2].value == "  Éva = Doe  ")
        Swag.require(tags.oggComments[3].name == "COMPOSER" and tags.oggComments[3].value == "Second")
        Swag.require(tags.oggComments[4].name == "Note" and tags.oggComments[4].value.isEmpty())
        Swag.require(tags.oggComments[5].name == "GENRE" and tags.oggComments[5].value == "Jazz")
    }
}

// Limits source-level display data without interrupting the normalized parser.
#test
{
    var payload: Array!{u8}
    appendLittle32(ref payload, 0)
    appendLittle32(ref payload, 66)
    var longValue = String.from("COMMENT=")
    for _ in 2049
    {
        longValue += "x"
    }

    appendLittle32(ref payload, longValue.length)
    payload.add(cast([..] const u8, longValue.toString()))
    for index in 65
    {
        let value = Format.toString("TITLE=Recording %", index)
        appendLittle32(ref payload, value.length)
        payload.add(cast([..] const u8, value.toString()))
    }

    var tags: SoundTags
    Swag.require(tags.decodeVorbisComment(payload.toSlice(), .Opus, .OggComments))
    Swag.require(tags.oggComments.count == 64 and tags.skippedOggComments == 2)
    Swag.require(tags.oggComments[0].value == "Recording 0" and tags.oggComments[63].value == "Recording 63")
    Swag.require(tags.title == "Recording 64")
}

// An invalid continuation or Vorbis framing bit never publishes a partial comment.
#test
{
    let path = audioTempPath("ogg-tags-bad", "ogg")
    defer discard catch File.delete(path)
    let missingContinuation = taggedOgg(false, finalFlags: Ogg.LastPage)
    discard expect File.writeAllBytes(path, missingContinuation.toSlice())
    Swag.require(SoundTags.read(path, withPicture: true).isEmpty())
    let missingFraming = taggedOgg(false, framing: 0)
    discard expect File.writeAllBytes(path, missingFraming.toSlice())
    let tags = SoundTags.read(path, SoundTagReadFlags.Picture | .OggComments)
    Swag.require(tags.isEmpty() and tags.picture.isEmpty() and tags.oggComments.isEmpty())
}

// The ID3v1 trailer of an MP3 file names what its ID3v2 tag does not, in Latin-1.
#test
{
    var trailer: [128] u8
    func put(trailer: [..] u8, at: u64, text: string)
    {
        for byte, index in text
        {
            trailer[at + index] = byte
        }
    }

    put(trailer, 0, "TAG")
    put(trailer, 3, "Syst")
    trailer[7] = 0xE8     // è in ISO-8859-1.
    put(trailer, 8, "me   ")
    put(trailer, 33, "Skizofonik")
    put(trailer, 63, "Demo")
    put(trailer, 93, "2006")
    trailer[126] = 7

    // Without any ID3v2 tag, then after one that only names the artist.
    for tagged in [false, true]
    {
        var file: Array!{u8}
        if tagged
        {
            var frames: Array!{u8}
            var artist: Array!{u8}
            artist.add(3_u8)
            artist.add(cast([..] const u8, "Satie"))
            appendId3Frame(ref frames, "TPE1", artist.toSlice())
            file.add(cast([..] const u8, "ID3"))
            file.add([3_u8, 0, 0, 0, 0, 0, cast(u8, frames.count)])
            file.add(frames.toSlice())
        }

        file.add([0xFF_u8, 0xFB, 0x90, 0x00])
        file.add(trailer)

        let fileName = audioTempPath("tags-v1", "mp3")
        defer discard catch File.delete(fileName)
        discard expect File.writeAllBytes(fileName, file.toSlice())

        let tags = SoundTags.read(fileName)
        Swag.require(tags.title == "Système" and tags.album == "Demo", tags.title)
        Swag.require(tags.artist == (tagged ? "Satie" : "Skizofonik"), tags.artist)
        Swag.require(tags.year == "2006" and tags.track == "7")
    }
}

// Appends one RIFF chunk, with the padding byte of an odd size.
private func appendRiffChunk(file: *Array!{u8}, id: string, body: [..] const u8)
    where ends file.buffer
{
    for byte in id
    {
        file.add(byte)
    }

    for shift in 4_u32
    {
        file.add(cast(u8, (body.count >> (shift * 8)) & 0xFF))
    }

    for byte in body
    {
        file.add(byte)
    }

    if body.count & 1
    {
        file.add(0_u8)
    }
}

// The LIST/INFO chunk of a WAVE file names the recording; a field overrunning its list is left out.
#test
{
    var info: Array!{u8}
    for byte in "INFO"
    {
        info.add(byte)
    }

    appendRiffChunk(ref info, "INAM", cast([..] const u8, "Café piece\0"))
    var latin: Array!{u8}
    for byte in [cast(u8, 'R'), 'e', 'n', 0xE9, 0]
    {
        latin.add(byte)
    }

    appendRiffChunk(ref info, "IART", latin.toSlice())
    appendRiffChunk(ref info, "ICMT", cast([..] const u8, "comment"))
    appendRiffChunk(ref info, "IPRD", cast([..] const u8, "Field notes"))

    var format: Array!{u8}
    for byte in [1_u8, 0, 1, 0, 0x40, 0x1F, 0, 0, 0x80, 0x3E, 0, 0, 2, 0, 16, 0]
    {
        format.add(byte)
    }

    var body: Array!{u8}
    for byte in "WAVE"
    {
        body.add(byte)
    }

    appendRiffChunk(ref body, "fmt ", format.toSlice())
    appendRiffChunk(ref body, "data", cast([..] const u8, "\0\0\0\0"))
    appendRiffChunk(ref body, "LIST", info.toSlice())

    func save(riffBody: [..] const u8)->String
    {
        var file: Array!{u8}
        appendRiffChunk(ref file, "RIFF", riffBody)
        let path = audioTempPath("info", "wav")
        discard expect File.writeAllBytes(path, file.toSlice())
        return path
    }

    let path = save(body.toSlice())
    defer discard catch File.delete(path)
    let tags = SoundTags.read(path)
    Swag.require(tags.title == "Café piece" and tags.artist == "René" and tags.album == "Field notes")
    Swag.require(SoundTags.read(path, SoundTagReadFlags.BroadcastWave).title == "Café piece")

    // The last field states more bytes than the list holds.
    var broken: Array!{u8}
    for byte in "INFO"
    {
        broken.add(byte)
    }

    for byte in [cast(u8, 'I'), 'N', 'A', 'M', 0xFF, 0xFF, 0xFF, 0x7F, 'x']
    {
        broken.add(byte)
    }

    body.resize(4)
    appendRiffChunk(ref body, "fmt ", format.toSlice())
    appendRiffChunk(ref body, "data", cast([..] const u8, "\0\0\0\0"))
    appendRiffChunk(ref body, "LIST", broken.toSlice())
    let brokenPath = save(body.toSlice())
    defer discard catch File.delete(brokenPath)
    Swag.require(SoundTags.read(brokenPath).isEmpty())
}
