//! Format: Header objects of an Advanced Systems Format (ASF) file.
//! Supported: File and stream properties, extended stream properties, languages, and the shape of the samples.
//! Not supported: Scripts, markers, bit rates, and descriptions of the content.
//! Role: This file reads what an ASF file states about its streams before their packets.
//
#global #[Swag.StrictSafety]
#global namespace Asf
#global internal

using Core, Core.Errors

// Every object starts with its identifier and its size.
const ObjectHeaderSize = 24_u64

// Identifiers of the objects, whose bytes are read most significant first.
const HeaderObject             = [0x3026B275_8E66CF11_u64, 0xA6D900AA_0062CE6C_u64]
private const DataObject       = [0x3626B275_8E66CF11_u64, 0xA6D900AA_0062CE6C_u64]
private const FileProperties   = [0xA1DCAB8C_47A9CF11_u64, 0x8EE400C0_0C205365_u64]
private const StreamProperties = [0x9107DCB7_B7A9CF11_u64, 0x8EE600C0_0C205365_u64]
private const HeaderExtension  = [0xB503BF5F_2EA9CF11_u64, 0x8EE300C0_0C205365_u64]
private const ExtendedStream   = [0xCBA5E614_72C63243_u64, 0x8399A969_52065B5A_u64]
private const LanguageList     = [0xA946437C_E0EFFC4B_u64, 0xB229393E_DE415C85_u64]
private const MetadataObject   = [0xEACBF8C5_AF5B7748_u64, 0x8467AA8C_44FA4CCA_u64]

// The three objects that describe how the packets are encrypted.
private const ContentEncryption  = [0xFBB31122_23BDD211_u64, 0xB4B700A0_C955FC6E_u64]
private const ExtendedEncryption = [0x14E68A29_2226174C_u64, 0xB935DAE0_7EE9289C_u64]
private const AdvancedEncryption = [0x33850543_8169E649_u64, 0x9B74AD12_CB86D58C_u64]

// Types of a stream, and the correction of errors that spreads the bytes of sound over packets.
private const PictureStreamType = [0xC0EF19BC_4D5BCF11_u64, 0xA8FD0080_5F5C442B_u64]
private const SoundStreamType   = [0x409E69F8_4D5BCF11_u64, 0xA8FD0080_5F5C442B_u64]
private const SpreadSound       = [0x50CDC3BF_8F61CF11_u64, 0x8BB200AA_00B4E220_u64]

private const MaxStreams = 127_u64

// Reads little-endian fields of a header, and keeps an error until the end of a group of fields.
struct FieldReader
{
    bytes:   [..] const u8 = []
    at:      u64
    isShort: bool     // A field ran past the end.
}

impl FieldReader
{
    mtd const left()->u64 => .bytes.count - .at

    // Returns the next bytes, or none when there are fewer.
    mtd take(count: u64)->[..] const u8
    {
        if count > .left()
        {
            .isShort = true
            .at      = .bytes.count
            return []
        }

        let start = .at
        .at += count
        return .bytes[start until .at]
    }

    // Reads an integer of one to eight bytes.
    mtd readInteger(size: u64)->u64
    {
        var result = 0_u64
        for value, index in .take(size)
        {
            result |= cast(u64, value) << cast(u32, index * 8)
        }

        return result
    }

    mtd read16()->u32 => cast(u32, .readInteger(2))
    mtd read32()->u32 => cast(u32, .readInteger(4))

    mtd check() fail
    {
        if .isShort
        {
            fail InvalidFormatError{"ASF header object is truncated"}
        }
    }
}

enum StreamKind
{
    Other
    Picture
    Sound
}

struct Stream
{
    number:       u32
    kind:         StreamKind
    isEncrypted:  bool
    language:     u32 = Swag.U32.Max     // Index in the list of the file.
    frameTime:    u64     // Average time of a picture in units of 100 nanoseconds, or zero.
    aspectWidth:  u32
    aspectHeight: u32
    compression:  u32     // Four characters that name the codec of the pictures.
    width:        s32
    height:       s32
    formatTag:    u32     // Code of the sound codec.
    channels:     u32
    sampleRate:   u32
    blockAlign:   u32
    sampleBits:   u32
    span:         u32 = 1        // Packets that the bytes of a sound are spread over.
    config:       Array!{u8}     // What follows the format in the header.
}

#[Swag.NoCopy]
struct Header
{
    streams:     Array!{Stream}
    languages:   Array!{String}
    packetSize:  u64     // Every packet of the file has this size.
    packetCount: u64     // Packets that the file states, or zero when it was not finished.
    preroll:     u64     // Milliseconds added to every time.
    firstPacket: u64     // Position in the file.
    dataEnd:     u64
    isProtected: bool     // Its packets are encrypted.
}

func isObject(bytes: [..] const u8, id: [2] u64)->bool
{
    return bytes.count >= 16 and
           Math.readBigEndian!{u64}(bytes, 0) == id[0] and
           Math.readBigEndian!{u64}(bytes, 8) == id[1]
}

// Returns the text of UTF-16 characters, up to a zero.
private func readText(bytes: [..] const u8)->String
{
    var result: String
    for index in bytes.count / 2
    {
        let code = Math.make16(bytes[index * 2 + 1], bytes[index * 2])
        if not code
        {
            break
        }

        // Names of languages and of properties are plain letters.
        result.append(code < 0x80 ? cast(rune, code) : '?'_rune)
    }

    return result
}

impl Header
{
    // Returns the language at `index` of the list that streams refer to, or nothing past its end.
    mtd const languageOf(index: u32)->String => index < .languages.count ? .languages[index] : String{}

    // Returns the stream of that number, which several objects describe.
    private mtd streamOf(number: u32)->*Stream fail
    {
        for ref stream in .streams where stream.number == number
        {
            return stream
        }

        if .streams.count == MaxStreams
        {
            fail InvalidFormatError{"ASF file states more than 127 streams"}
        }

        .streams.add(Stream{number: number})
        return ref .streams[.streams.count - 1]
    }

    // Reads every object up to the first packet.
    mtd read(source: *ByteSource) fail
        where ends me
        where me apart from source
        where ends source.window
        where source.window apart from me
    {
        const MaxHeaderSize = 64 * 1024 * 1024_u64
        const OwnSize       = 30_u64
        const DataSize      = 50_u64
        if source.size() < OwnSize
        {
            fail InvalidFormatError{"ASF file has no header"}
        }

        try source.seek(0)
        var start = FieldReader{(try source.peek(OwnSize))[until OwnSize]}
        let isAsf = isObject(start.take(16), HeaderObject)
        let size  = start.readInteger(8)
        if not isAsf or size < OwnSize or size > source.size() or size > MaxHeaderSize
        {
            fail InvalidFormatError{"ASF file has no valid header"}
        }

        var bytes: Array!{u8}
        bytes.resize(size - OwnSize)
        try source.readStored(OwnSize, bytes.toSlice())
        try .readObjects(bytes.toSlice(), 0)
        if not .packetSize
        {
            fail InvalidFormatError{"ASF file does not state the size of its packets"}
        }

        // The packets normally follow the header. An unfinished file states no size for them.
        var position = size
        while source.size() - position >= DataSize
        {
            var data = FieldReader{}
            var head: [DataSize] u8
            try source.readStored(position, head)
            data.bytes = head
            let isData  = isObject(data.take(16), DataObject)
            let length  = data.readInteger(8)
            let isKnown = length >= ObjectHeaderSize and length <= source.size() - position
            if isData
            {
                discard data.take(16)
                .packetCount = data.readInteger(8)
                .firstPacket = position + DataSize
                .dataEnd     = isKnown and length > DataSize ? position + length : source.size()
                return
            }

            if not isKnown
            {
                break
            }

            position += length
        }

        fail InvalidFormatError{"ASF file has no packets"}
    }

    private mtd readObjects(bytes: [..] const u8, depth: u32) fail
        where ends .languages
        where ends .streams
    {
        var position = 0_u64
        while bytes.count - position >= ObjectHeaderSize
        {
            var start = FieldReader{bytes[position until bytes.count]}
            let id    = start.take(16)
            let size  = start.readInteger(8)
            if size < ObjectHeaderSize or size > bytes.count - position
            {
                fail InvalidFormatError{"ASF header object has an invalid size"}
            }

            var fields = FieldReader{bytes[position + ObjectHeaderSize until position + size]}
            position += size
            if isObject(id, FileProperties)
            {
                try .readFile(ref fields)
            }
            else if isObject(id, StreamProperties)
            {
                try .readStream(ref fields)
            }
            else if isObject(id, HeaderExtension) and not depth
            {
                discard fields.take(18)
                let count = cast(u64, fields.read32())
                let inner = fields.take(Math.min(count, fields.left()))
                try .readObjects(inner, depth + 1)
            }
            else if isObject(id, ExtendedStream)
            {
                try .readExtendedStream(ref fields)
            }
            else if isObject(id, LanguageList)
            {
                for _ in fields.read16()
                {
                    let text = readText(fields.take(fields.readInteger(1)))
                    if fields.isShort
                    {
                        break
                    }

                    .languages.add(text)
                }
            }
            else if isObject(id, MetadataObject)
            {
                try .readMetadata(ref fields)
            }
            else if isObject(id, ContentEncryption) or
                    isObject(id, ExtendedEncryption) or
                    isObject(id, AdvancedEncryption)
            {
                .isProtected = true
            }
        }
    }

    private mtd readFile(fields: *FieldReader) fail
    {
        const MinPacketSize = 12_u32
        discard fields.take(16 + 8 + 8)
        .packetCount = fields.readInteger(8)
        discard fields.take(8 + 8)
        .preroll = fields.readInteger(8)
        discard fields.take(4)
        let smallest = fields.read32()
        let largest  = fields.read32()
        try fields.check()
        if smallest != largest
        {
            fail UnsupportedFormatError{"ASF file has packets of different sizes"}
        }

        if smallest < MinPacketSize
        {
            fail InvalidFormatError{"ASF file states an invalid packet size"}
        }

        .packetSize = smallest
    }

    private mtd readStream(fields: *FieldReader) fail
    {
        let type       = fields.take(16)
        let correction = fields.take(16)
        discard fields.take(8)
        let formatSize = cast(u64, fields.read32())
        let spreadSize = cast(u64, fields.read32())
        let flags      = fields.read16()
        discard fields.take(4)
        var format = FieldReader{fields.take(formatSize)}
        var spread = FieldReader{fields.take(Math.min(spreadSize, fields.left()))}
        try fields.check()

        let stream = try .streamOf(flags & 0x7F)
        stream.isEncrypted = (flags & 0x8000) != 0
        if isObject(type, PictureStreamType)
        {
            discard format.take(9)
            let size   = Math.min(format.readInteger(2), format.left())
            let bitmap = format.take(size)
            try format.check()
            if bitmap.count < Video.BitmapInfoHeaderSize
            {
                fail InvalidFormatError{"ASF picture stream has no bitmap header"}
            }

            var fieldsOf = FieldReader{bitmap[4 to]}
            stream.kind        = .Picture
            stream.width       = cast #bit(s32, fieldsOf.read32())
            stream.height      = cast #bit(s32, fieldsOf.read32())
            stream.compression = Video.bitmapCompression(bitmap)
            stream.config.clear()
            stream.config.add(bitmap[Video.BitmapInfoHeaderSize until bitmap.count])
            if stream.height < 0 and stream.height != Swag.S32.Min
            {
                stream.height = -stream.height
            }
        }
        else if isObject(type, SoundStreamType)
        {
            stream.kind       = .Sound
            stream.formatTag  = format.read16()
            stream.channels   = format.read16()
            stream.sampleRate = format.read32()
            discard format.take(4)
            stream.blockAlign = format.read16()
            stream.sampleBits = format.read16()
            try format.check()
            stream.config.clear()
            if format.left() >= 2
            {
                let size = format.readInteger(2)
                stream.config.add(format.take(Math.min(size, format.left())))
            }

            if isObject(correction, SpreadSound)
            {
                stream.span = Math.max(cast(u32, spread.readInteger(1)), 1)
            }
        }
    }

    private mtd readExtendedStream(fields: *FieldReader) fail
    {
        discard fields.take(8 + 8 + 4 * 8)
        let number    = fields.read16()
        let language  = fields.read16()
        let frameTime = fields.readInteger(8)
        let names     = fields.read16()
        let systems   = fields.read16()
        for _ in names where not fields.isShort
        {
            discard fields.take(2)
            discard fields.take(fields.readInteger(2))
        }

        for _ in systems where not fields.isShort
        {
            discard fields.take(18)
            discard fields.take(fields.readInteger(4))
        }

        try fields.check()
        let stream = try .streamOf(number)
        stream.language  = language
        stream.frameTime = frameTime
        try .readObjects(fields.take(fields.left()), 1)
    }

    // Reads the shape of the samples, the only property that this object gives.
    private mtd readMetadata(fields: *FieldReader) fail
    {
        for _ in fields.read16() where not fields.isShort
        {
            discard fields.take(2)
            let number   = fields.read16()
            let nameSize = fields.readInteger(2)
            discard fields.take(2)
            let size  = fields.readInteger(4)
            let name  = readText(fields.take(nameSize))
            var value = FieldReader{fields.take(size)}
            if name != "AspectRatioX" and name != "AspectRatioY"
            {
                continue
            }

            let amount = cast(u32, value.readInteger(Math.min(size, 4)))
            for ref stream in .streams where stream.number == number or not number
            {
                if name == "AspectRatioX"
                {
                    stream.aspectWidth = amount
                }
                else
                {
                    stream.aspectHeight = amount
                }
            }
        }
    }
}
