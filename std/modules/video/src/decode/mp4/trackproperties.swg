#global #[Swag.StrictSafety]
//! Format: ISO Base Media File Format (MP4/M4V/MOV) track descriptions.
//! Supported: The enabled flag, packed ISO 639-2 and classic Macintosh language codes, extended language tags, track titles, the forced role, and chapter references of a track.
//! Role: This file reads what a track says about itself apart from its samples. All of it is optional: a malformed box leaves its property unset.
//
#global namespace Mp4
#global internal

using Core, Core.Errors, Audio, Audio.Mp4

const TrackReferenceId   = fourCc('t'_u32, 'r'_u32, 'e'_u32, 'f'_u32)
const ChapterReferenceId = fourCc('c'_u32, 'h'_u32, 'a'_u32, 'p'_u32)
const UserDataId         = fourCc('u'_u32, 'd'_u32, 't'_u32, 'a'_u32)
const TrackTitleId       = fourCc('n'_u32, 'a'_u32, 'm'_u32, 'e'_u32)
const ExtendedLanguageId = fourCc('e'_u32, 'l'_u32, 'n'_u32, 'g'_u32)
const TrackRoleId        = fourCc('k'_u32, 'i'_u32, 'n'_u32, 'd'_u32)

// The longest title, language tag, and chapter reference list kept from a track.
private const MaxTitleBytes        = 1024_u64
private const MaxLanguageBytes     = 64_u64
private const MaxChapterReferences = 16_u64
private const MaxRoleBytes         = 256_u64

// The scheme and value of a track whose text shows even when no subtitle is selected.
private const RoleScheme = "urn:mpeg:dash:role:2011"
private const ForcedRole = "forced-subtitle"

// What a track says about itself, whatever it carries.
struct TrackProperties
{
    isEnabled:       bool = true     // The track belongs to the default presentation.
    isForced:        bool            // The text shows even when no subtitle is selected.
    language:        String          // ISO 639-2 code or BCP 47 tag, empty when unspecified.
    title:           String
    chapterTrackIds: Array!{u32}     // Tracks that hold the chapters of this one.
    hasExtendedTag:  bool            // `language` comes from an `elng` box, which outranks `mdhd`.
}

// Names a Macintosh language code, which `.mov` writers still store in the media header.
//
// Codes outside the table, including the unspecified code 0x7FFF, have no name.
private func macintoshLanguage(code: u32)->string
{
    const CodeLength = 3_u32
    const LateCode   = 128_u32
    const Early      = #stringof(
        "engfradeuitanldswespadanpornorhebjpnarafinellislmltturhrvzho",
        "urdhinthakorlitpolhunestlavsmefaofasruszhonldglesqironcesslk",
        "slvyidsrpmkdbulukrbeluzbkazazeazehyekatronkirtgktukmonmonpus",
        "kurkassndbodnepsanmarbenasmgujpanorimalkantamtelsinmyakhmlao",
        "vieindtglmsamsaamhtirormsomswakinrunnyamlgepo")
    const Late = "cymeuscatlatquegrnaymtatuigdzojav"

    let table = code < LateCode ? Early : Late
    let index = (code < LateCode ? code : code - LateCode) * CodeLength
    return index < table.count ? table[index until index + CodeLength] : ""
}

// Names the language code of a media header, or returns nothing when it states none.
//
// The code packs three letters in five bits each. Values too small to hold three letters are
// Macintosh language codes.
func mediaLanguage(code: u32)->String
{
    const FirstPackedCode = 0x400_u32
    if code < FirstPackedCode
    {
        return String.from(macintoshLanguage(code))
    }

    var result: #returntype
    for shift in [10_u32, 5, 0]
    {
        let letter = (code >> shift) & 0x1F
        if not letter or letter > 26
        {
            return {}
        }

        result.append(cast(u8, letter + 'a' - 1))
    }

    return result == "und" ? String{} : result
}

// Reads at most `limit` bytes of a text payload, which ends at `end` or at its first zero byte.
private func readText(source: *ByteSource, end, limit: u64)->String fail
{
    var bytes: Array!{u8}
    bytes.resize(Math.min(end - source.position(), limit))
    try source.readExact(bytes.toSlice())
    let terminator = Slice.findLinear(bytes.toSlice(), 0_u8)
    let length     = terminator == Swag.U64.Max ? bytes.count : terminator
    return Text.decode(bytes.toSlice()[until length], .Utf8)
}

impl TrackProperties
{
    // Records what `box`, a child of a track or media box, states, and leaves the source on its data.
    mtd observe(source: *ByteSource, box: Box) fail
        where ends .chapterTrackIds
        where ends .language
        where ends .title
        where ends source.window
    {
        discard catch .read(source, box)
        try source.seek(box.data)
    }

    private mtd read(source: *ByteSource, box: Box) fail
    {
        switch box.kind
        {
        case TrackHeaderId:
            .isEnabled = (try source.readBigEndian!{u32}()) & 1 != 0

        case MediaHeaderId:
            try .readMediaLanguage(source)

        case TrackReferenceId:
            try .readReferences(source, box.end)

        case UserDataId:
            try .readUserData(source, box.end)

        case ExtendedLanguageId:
            try source.skip(FullBoxSize)
            let tag = try readText(source, box.end, MaxLanguageBytes)
            if not tag.isEmpty()
            {
                .language       = #move tag
                .hasExtendedTag = true
            }
        }
    }

    private mtd readMediaLanguage(source: *ByteSource) fail
    {
        // The dates, the timescale and the duration come first, as 32- or 64-bit fields.
        let version = (try source.readBigEndian!{u32}()) >> 24
        try source.skip(version == 1 ? 28 : 16)
        let code = try source.readBigEndian!{u16}()
        if not .hasExtendedTag
        {
            .language = mediaLanguage(code)
        }
    }

    private mtd readReferences(source: *ByteSource, end: u64) fail
    {
        while source.position() + BoxHeaderSize <= end
        {
            let box = try readBox(source, end)
            if box.kind == ChapterReferenceId
            {
                while source.position() + #sizeof(u32) <= box.end and .chapterTrackIds.count < MaxChapterReferences
                {
                    .chapterTrackIds.add(try source.readBigEndian!{u32}())
                }
            }

            try source.seek(box.end)
        }
    }

    private mtd readUserData(source: *ByteSource, end: u64) fail
    {
        while source.position() + BoxHeaderSize <= end
        {
            let box = try readBox(source, end)
            switch box.kind
            {
            case TrackTitleId:
                .title = try readText(source, box.end, MaxTitleBytes)

            case TrackRoleId:
                try source.skip(FullBoxSize)
                let start  = source.position()
                let scheme = try readText(source, box.end, MaxRoleBytes)
                if scheme == RoleScheme and scheme.length < box.end - start
                {
                    try source.seek(start + scheme.length + 1)
                    let role = try readText(source, box.end, MaxRoleBytes)
                    .isForced = .isForced or role == ForcedRole
                }
            }

            try source.seek(box.end)
        }
    }
}
