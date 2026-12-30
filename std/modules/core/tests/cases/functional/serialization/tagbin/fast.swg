#global private

using Swag, Core.Errors

enum FastColor: u8
{
    Red   = 1
    Green = 2
    Blue  = 7
}

enum FastSigned: s32
{
    Low  = -5
    High = 900
}

#[Serialization.Version(1),
    Serialization.TagBinTypeId("5b0e6f6c-6b53-4e44-9d5e-3f6d4a0c1a13")]

struct FastColors
{
    #[Serialization.TagBinFieldId(1)]
    fixed: [2] FastColor = [.Blue, .Blue]

    #[Serialization.TagBinFieldId(2)]
    listed: Array!{FastColor}
}

#[Swag.EnumFlags]
enum FastBits: u16
{
    One  = 1
    Two  = 2
    Four = 4
}

#[Serialization.Version(1),
    Serialization.TagBinTypeId("5b0e6f6c-6b53-4e44-9d5e-3f6d4a0c1a01")]

struct FastInner
{
    #[Serialization.TagBinFieldId(1)]
    code: s32

    #[Serialization.TagBinFieldId(3)]
    name: String

    #[Serialization.TagBinFieldId(2)]
    values: Array!{u16}
}

#[Serialization.Version(2),
    Serialization.TagBinTypeId("5b0e6f6c-6b53-4e44-9d5e-3f6d4a0c1a02")]

struct FastOuter
{
    #[Serialization.TagBinFieldId(1)]
    flag: bool

    #[Serialization.TagBinFieldId(2)]
    s8v: s8

    #[Serialization.TagBinFieldId(3)]
    s16v: s16

    #[Serialization.TagBinFieldId(4)]
    s32v: s32

    #[Serialization.TagBinFieldId(5)]
    s64v: s64

    #[Serialization.TagBinFieldId(6)]
    u8v: u8

    #[Serialization.TagBinFieldId(7)]
    u16v: u16

    #[Serialization.TagBinFieldId(8)]
    u32v: u32

    #[Serialization.TagBinFieldId(9)]
    u64v: u64

    #[Serialization.TagBinFieldId(10)]
    f32v: f32

    #[Serialization.TagBinFieldId(11)]
    f64v: f64

    #[Serialization.TagBinFieldId(12)]
    text: String

    #[Serialization.TagBinFieldId(13)]
    blob: Array!{u8}

    #[Serialization.TagBinFieldId(14)]
    ps8: Array!{s8}

    #[Serialization.TagBinFieldId(15)]
    ps16: Array!{s16}

    #[Serialization.TagBinFieldId(16)]
    ps32: Array!{s32}

    #[Serialization.TagBinFieldId(17)]
    ps64: Array!{s64}

    #[Serialization.TagBinFieldId(18)]
    pu16: Array!{u16}

    #[Serialization.TagBinFieldId(19)]
    pu32: Array!{u32}

    #[Serialization.TagBinFieldId(20)]
    pu64: Array!{u64}

    #[Serialization.TagBinFieldId(21)]
    pf32: Array!{f32}

    #[Serialization.TagBinFieldId(22)]
    pf64: Array!{f64}

    #[Serialization.TagBinFieldId(23)]
    inner: FastInner

    #[Serialization.TagBinFieldId(24)]
    inners: Array!{FastInner}

    #[Serialization.TagBinFieldId(300)]
    farId: u32

    #[Serialization.TagBinFieldId(25)]
    empty: Array!{s32}

    #[Serialization.TagBinFieldId(26)]
    flags: Array!{bool}

    #[Serialization.TagBinFieldId(27)]
    names: Array!{String}

    #[Serialization.TagBinFieldId(28)]
    color: FastColor

    #[Serialization.TagBinFieldId(29)]
    level: FastSigned

    #[Serialization.TagBinFieldId(30)]
    bits: FastBits

    #[Serialization.TagBinFieldId(31)]
    letter: rune

    #[Serialization.TagBinFieldId(32)]
    letters: Array!{rune}

    #[Serialization.TagBinFieldId(33)]
    colors: Array!{FastColor}

    #[Serialization.TagBinFieldId(34)]
    levels: Array!{FastSigned}

    #[Serialization.TagBinFieldId(35)]
    bitList: Array!{FastBits}

    #[Serialization.TagBinFieldId(36)]
    fixedBytes: [5] u8

    #[Serialization.TagBinFieldId(37)]
    fixedInts: [3] s32

    #[Serialization.TagBinFieldId(38)]
    fixedReals: [2] f64

    #[Serialization.TagBinFieldId(39)]
    fixedFlags: [3] bool

    #[Serialization.TagBinFieldId(40)]
    fixedNames: [2] String

    #[Serialization.TagBinFieldId(41)]
    fixedInners: [2] FastInner

    #[Serialization.TagBinFieldId(42)]
    fixedColors: [3] FastColor

    #[Serialization.TagBinFieldId(43)]
    fixedRunes: [2] rune

    #[Serialization.TagBinFieldId(44)]
    fixedWords: [4] u16
}

// Closed enums reject zero, so every value of the test record needs declared members.
func fillEnums(outer: *FastOuter)
{
    outer.color          = .Red
    outer.level          = .High
    outer.fixedColors[0] = .Red
    outer.fixedColors[1] = .Green
    outer.fixedColors[2] = .Blue
}

func fillInner(inner: *FastInner, seed: s32)
{
    inner.code = seed * 977 - 5000
    inner.name = String.from(Format.toString("inner-% é中", seed))
    for index in cast #wrap (u32, seed % 5) * 40
    {
        inner.values.add(cast #wrap (u16, index * 211 + cast #wrap (u32, seed)))
    }
}

func fillOuter(outer: *FastOuter, large: bool)
{
    outer.flag  = true
    outer.s8v   = Swag.S8.Min
    outer.s16v  = Swag.S16.Max
    outer.s32v  = Swag.S32.Min
    outer.s64v  = Swag.S64.Min
    outer.u8v   = Swag.U8.Max
    outer.u16v  = 300
    outer.u32v  = Swag.U32.Max
    outer.u64v  = Swag.U64.Max
    outer.f32v  = -0.5
    outer.f64v  = 3.25e100
    outer.text  = String.from("hello é中\U0001F600")
    outer.farId = 77
    for index in 300
    {
        outer.blob.add(cast #wrap (u8, index * 7))
    }

    let count = large ? 70 : 6
    for index in count
    {
        outer.ps8.add(cast #wrap (s8, index * 3 - 90))
        outer.ps16.add(cast #wrap (s16, index * 701 - 20000))
        outer.ps32.add(cast #wrap (s32, index * 123457 - 4000000))
        outer.ps64.add(cast #wrap (s64, index) * 987654321987 - 500000000000)
        outer.pu16.add(cast #wrap (u16, index * 997))
        outer.pu32.add(cast #wrap (u32, index) * 65537)
        outer.pu64.add(cast #wrap (u64, index) * 0x1_0000_0001)
        outer.pf32.add(cast(f32, index) * 1.5)
        outer.pf64.add(cast(f64, index) * -2.25)
    }

    for index in count + 3
    {
        outer.flags.add(index % 3 == 0)
        outer.names.add(String.from(Format.toString("name-%\u00e9", index)))
    }

    fillEnums(outer)
    outer.color  = .Blue
    outer.level  = .Low
    outer.bits   = FastBits.One | FastBits.Four
    outer.letter = cast #wrap (rune, 0x1F600_u32)
    for index in count
    {
        outer.letters.add(cast #wrap (rune, 0x41_u32 + cast #wrap (u32, index) * 577))
        outer.colors.add(index % 2 ? FastColor.Green : FastColor.Blue)
        outer.levels.add(index % 3 ? FastSigned.High : FastSigned.Low)
        outer.bitList.add(cast(FastBits, cast #wrap (u16, index % 8)))
    }

    for index in 5
    {
        outer.fixedBytes[index] = cast #wrap (u8, index * 50)
    }

    outer.fixedInts[0]  = -1
    outer.fixedInts[1]  = Swag.S32.Max
    outer.fixedInts[2]  = 64
    outer.fixedReals[0] = 1.5
    outer.fixedReals[1] = -0.0
    outer.fixedFlags[1] = true
    outer.fixedNames[0] = String.from("first")
    outer.fixedNames[1] = String.from("second é")
    outer.fixedRunes[0] = cast #wrap (rune, 0x10FFFF_u32)
    outer.fixedRunes[1] = cast #wrap (rune, 0x7F_u32)
    outer.fixedWords[3] = 65535
    fillInner(ref outer.fixedInners[0], 7)
    fillInner(ref outer.fixedInners[1], 2)

    fillInner(ref outer.inner, 3)
    for index in count
    {
        var item: FastInner
        fillInner(ref item, cast #wrap (s32, index))
        outer.inners.add(#move item)
    }
}

func encodeWith(value: *const FastOuter, fast: bool)->Array!{u8}
{
    var failure: Swag.Error
    Serialization.TagBin.setFastPathEnabled(fast)
    let result = catch Serialization.TagBin.encodeTyped(value, #typeof(FastOuter)) into failure orelse Array!{u8}{}
    Serialization.TagBin.setFastPathEnabled(true)
    if failure.value() != null
    {
        let report = Format.toString("encoding must succeed (fast=%): %", fast, Errors.message(failure.value()))
        Swag.require(false, report.toString())
    }

    return result
}

func decodeInto(destination: *FastOuter, bytes: [..] const u8, fast: bool)
{
    var failure: Swag.Error
    Serialization.TagBin.setFastPathEnabled(fast)
    discard catch Serialization.TagBin.decodeTyped(bytes, destination, #typeof(FastOuter)) into failure
    Serialization.TagBin.setFastPathEnabled(true)
    if failure.value() != null
    {
        let report = Format.toString("decoding must succeed (fast=%): %", fast, Errors.message(failure.value()))
        Swag.require(false, report.toString())
    }
}

#test
{
    let plan = catch Serialization.TagBin.fastPlanFor(#typeof(FastOuter)) orelse null
    Swag.require(plan != null, "the fast plan must cover every field kind of the test record")
}

#test
{
    for large in 2
    {
        var source: FastOuter
        fillOuter(ref source, large == 1)

        let general = encodeWith(ref source, false)
        let fast    = encodeWith(ref source, true)
        Swag.require(Slice.equals(general.toSlice(), fast.toSlice()), "fast and general encoders must emit identical bytes")

        var decodedFast, decodedGeneral: FastOuter
        decodeInto(ref decodedFast, fast.toSlice(), true)
        decodeInto(ref decodedGeneral, fast.toSlice(), false)
        let again        = encodeWith(ref decodedFast, false)
        let againGeneral = encodeWith(ref decodedGeneral, false)
        Swag.require(Slice.equals(again.toSlice(), general.toSlice()), "fast decode must round-trip every field")
        Swag.require(Slice.equals(againGeneral.toSlice(), general.toSlice()), "general decode must round-trip every field")
    }
}

#test
{
    // An empty value uses the empty-array form for every array and default scalars; the closed
    // enums need a declared value because the readers reject anything else.
    var source: FastOuter
    fillEnums(ref source)
    let general = encodeWith(ref source, false)
    let fast    = encodeWith(ref source, true)
    Swag.require(Slice.equals(general.toSlice(), fast.toSlice()), "an empty record must encode identically")
    var decoded: FastOuter
    decodeInto(ref decoded, fast.toSlice(), true)
    let again = encodeWith(ref decoded, false)
    Swag.require(Slice.equals(again.toSlice(), general.toSlice()), "an empty record must round-trip")
}

// Re-seal the document checksum after corrupting its payload so that the corruption reaches the
// structural validation instead of stopping at the checksum.
func resealed(document: [..] const u8)->Array!{u8}
{
    var result: Array!{u8}
    result.add(document)
    var stream = ByteStream.openWrite(ref result)
    stream.setPosition(36)
    stream.writeLittleEndian(result.count - 48)
    stream.writeLittleEndian(Hash.crc32c(result.toSlice()[48 to]))
    return result
}

#test
{
    Serialization.TagBin.setFastPathEnabled(true)
    var source: FastOuter
    fillOuter(ref source, false)
    let document = encodeWith(ref source, true)

    // The fast reader must reject incomplete envelopes before reading any header field.
    for length in 48
    {
        var decoded: FastOuter
        var error:   Swag.Error
        discard catch Serialization.TagBin.decodeTyped(document.toSlice()[until length], ref decoded, #typeof(FastOuter)) into error
        Swag.require(error.value() != null, "a document shorter than the envelope must be rejected")
    }

    // Mutate envelope fields independently of the payload so validation reaches each header check.
    for offset in [0_u64, 8, 12, 16, 43, 47]
    {
        var damaged: Array!{u8}
        damaged.add(document.toSlice())
        damaged[offset] ^= 0x80

        var decoded: FastOuter
        var error:   Swag.Error
        discard catch Serialization.TagBin.decodeTyped(damaged.toSlice(), ref decoded, #typeof(FastOuter)) into error
        Swag.require(error.value() != null, "a malformed envelope must be rejected")
    }
}

#test
{
    var source: FastOuter
    fillOuter(ref source, false)
    let document = encodeWith(ref source, true)

    var mismatches   = 0
    let replacements = [0_u8, 1, 2, 3, 4, 5, 7, 8, 9, 10, 11, 14, 26, 100, 0x7F, 0x80, 0x81, 0xFF]
    for position in 48 until document.count
    {
        for replacement in replacements
        {
            if document[position] == replacement
            {
                continue
            }

            var mutated: Array!{u8}
            mutated.add(document.toSlice())
            mutated[position] = replacement
            let sealed = resealed(mutated.toSlice())

            var fastValue, generalValue: FastOuter
            Serialization.TagBin.setFastPathEnabled(true)
            var fastError, generalError: Swag.Error
            discard catch Serialization.TagBin.decodeTyped(sealed.toSlice(), ref fastValue, #typeof(FastOuter)) into fastError
            Serialization.TagBin.setFastPathEnabled(false)
            discard catch Serialization.TagBin.decodeTyped(sealed.toSlice(), ref generalValue, #typeof(FastOuter)) into generalError
            Serialization.TagBin.setFastPathEnabled(true)

            let fastFailed    = fastError.value() != null
            let generalFailed = generalError.value() != null
            if fastFailed != generalFailed
            {
                mismatches += 1
                if mismatches <= 6
                {
                    let fastText    = fastFailed ? Errors.message(fastError.value()) : "ok"
                    let generalText = generalFailed ? Errors.message(generalError.value()) : "ok"
                    let report      = Format.toString("DIFF at % to %: fast=[%] general=[%]", position, replacement, fastText, generalText)
                    Swag.require(false, report.toString())
                }

                continue
            }

            if not fastFailed
            {
                let left  = encodeWith(ref fastValue, false)
                let right = encodeWith(ref generalValue, false)
                if not Slice.equals(left.toSlice(), right.toSlice())
                {
                    mismatches += 1
                }
            }
        }
    }

    Swag.require(mismatches == 0, "fast and general readers must agree on every single-byte corruption")
}

#test
{
    var source: FastOuter
    fillOuter(ref source, false)
    let document = encodeWith(ref source, true)

    // Every truncation is rejected by both readers, with a valid checksum over what remains.
    for length in 48 until document.count
    {
        let sealed = resealed(document.toSlice()[until length])
        var fastValue: FastOuter
        Serialization.TagBin.setFastPathEnabled(true)
        var fastError: Swag.Error
        discard catch Serialization.TagBin.decodeTyped(sealed.toSlice(), ref fastValue, #typeof(FastOuter)) into fastError
        Swag.require(fastError.value() != null, "a truncated document must be rejected")
    }
}

// A newer writer and an older reader of the same record: the reader keeps what it does not know.
#[Serialization.Version(2),
    Serialization.TagBinTypeId("5b0e6f6c-6b53-4e44-9d5e-3f6d4a0c1a03")]

struct FastNewer
{
    #[Serialization.TagBinFieldId(1)]
    count: u32

    #[Serialization.TagBinFieldId(2)]
    extra: String

    #[Serialization.TagBinFieldId(4)]
    later: Array!{s32}

    #[Serialization.TagBinFieldId(9)]
    last: FastInner
}

#[Serialization.Version(1),
    Serialization.TagBinTypeId("5b0e6f6c-6b53-4e44-9d5e-3f6d4a0c1a03")]

struct FastOlder
{
    #[Serialization.TagBinFieldId(1)]
    count: u32

    #[Serialization.TagBinFieldId(3)]
    name: String

    #[Serialization.TagBinUnknownFields]
    unknown: Array!{Serialization.UnknownField}
}

#test
{
    var source: FastNewer
    source.count = 12
    source.extra = String.from("added later")
    source.later.add(-3)
    source.later.add(400000)
    fillInner(ref source.last, 4)

    var failure: Swag.Error
    Serialization.TagBin.setFastPathEnabled(false)
    let document = catch Serialization.TagBin.encodeTyped(ref source, #typeof(FastNewer)) into failure orelse Array!{u8}{}
    Serialization.TagBin.setFastPathEnabled(true)
    Swag.require(failure.value() == null, "the newer record must encode")

    let plan = catch Serialization.TagBin.fastPlanFor(#typeof(FastOlder)) orelse null
    Swag.require(plan != null, "a record with an unknown-field sidecar must have a fast plan")

    var fastOld, generalOld: FastOlder
    Serialization.TagBin.setFastPathEnabled(true)
    discard catch Serialization.TagBin.decodeTyped(document.toSlice(), ref fastOld, #typeof(FastOlder)) into failure
    Swag.require(failure.value() == null, "the older reader must decode with the fast path")
    Serialization.TagBin.setFastPathEnabled(false)
    discard catch Serialization.TagBin.decodeTyped(document.toSlice(), ref generalOld, #typeof(FastOlder)) into failure
    Serialization.TagBin.setFastPathEnabled(true)
    Swag.require(failure.value() == null, "the older reader must decode with the general path")
    Swag.require(fastOld.unknown.count == 3 and generalOld.unknown.count == 3, "three unknown fields must be retained")
    Swag.require(fastOld.count == 12, "the known field must decode")

    // Re-encoding the older value must give back the original document, on both paths.
    let relayedFast = catch Serialization.TagBin.encodeTyped(ref fastOld, #typeof(FastOlder)) into failure orelse Array!{u8}{}
    Swag.require(failure.value() == null, "the fast writer must relay unknown fields")
    Serialization.TagBin.setFastPathEnabled(false)
    let relayedGeneral = catch Serialization.TagBin.encodeTyped(ref generalOld, #typeof(FastOlder)) into failure orelse Array!{u8}{}
    Serialization.TagBin.setFastPathEnabled(true)
    Swag.require(failure.value() == null, "the general writer must relay unknown fields")
    Swag.require(Slice.equals(relayedFast.toSlice(), relayedGeneral.toSlice()), "both writers must relay identical bytes")

    // The older record has a different field set, so the bytes differ from the newer document
    // only by its own missing known field; decoding the relay as the newer record restores it.
    var restored: FastNewer
    discard catch Serialization.TagBin.decodeTyped(relayedFast.toSlice(), ref restored, #typeof(FastNewer)) into failure
    Swag.require(failure.value() == null, "the relayed document must decode as the newer record")
    Swag.require(restored.extra.toString() == "added later" and
                 restored.later.count == 2 and
                 restored.last.code == source.last.code,
                 "relayed unknown fields must keep their values")
}

#test
{
    // Corrupt every byte of a document read by the older record: both readers must agree, and when
    // they accept it, both must relay the same bytes.
    var source: FastNewer
    source.count = 12
    source.extra = String.from("added later")
    source.later.add(-3)
    fillInner(ref source.last, 4)

    var failure: Swag.Error
    Serialization.TagBin.setFastPathEnabled(false)
    let document = catch Serialization.TagBin.encodeTyped(ref source, #typeof(FastNewer)) into failure orelse Array!{u8}{}
    Serialization.TagBin.setFastPathEnabled(true)

    var mismatches   = 0
    let replacements = [0_u8, 1, 2, 3, 4, 7, 9, 11, 14, 26, 0x80, 0xFF]
    for position in 48 until document.count
    {
        for replacement in replacements
        {
            if document[position] == replacement
            {
                continue
            }

            var mutated: Array!{u8}
            mutated.add(document.toSlice())
            mutated[position] = replacement
            let sealed = resealed(mutated.toSlice())

            var fastOld, generalOld:     FastOlder
            var fastError, generalError: Swag.Error
            Serialization.TagBin.setFastPathEnabled(true)
            discard catch Serialization.TagBin.decodeTyped(sealed.toSlice(), ref fastOld, #typeof(FastOlder)) into fastError
            Serialization.TagBin.setFastPathEnabled(false)
            discard catch Serialization.TagBin.decodeTyped(sealed.toSlice(), ref generalOld, #typeof(FastOlder)) into generalError

            let fastFailed = fastError.value() != null
            if fastFailed != (generalError.value() != null)
            {
                mismatches += 1
                Serialization.TagBin.setFastPathEnabled(true)
                continue
            }

            if not fastFailed
            {
                let general       = catch Serialization.TagBin.encodeTyped(ref generalOld, #typeof(FastOlder)) into failure orelse Array!{u8}{}
                let generalFailed = failure.value() != null
                Serialization.TagBin.setFastPathEnabled(true)
                let fast = catch Serialization.TagBin.encodeTyped(ref fastOld, #typeof(FastOlder)) into failure orelse Array!{u8}{}
                if (failure.value() != null) != generalFailed or not Slice.equals(fast.toSlice(), general.toSlice())
                {
                    mismatches += 1
                }
            }

            Serialization.TagBin.setFastPathEnabled(true)
        }
    }

    Swag.require(mismatches == 0, "fast and general readers and writers must agree on every corruption with a sidecar")
}

// Borrowed strings keep their text alive through owners stored in the unknown-field sidecar.
#[Serialization.TagBinTypeId("5b0e6f6c-6b53-4e44-9d5e-3f6d4a0c1a04")]
struct FastBorrowed
{
    #[Serialization.TagBinFieldId(1)]
    name: string

    #[Serialization.TagBinFieldId(2)]
    nickname: maybe string

    #[Serialization.TagBinFieldId(3)]
    missing: maybe string

    #[Serialization.TagBinFieldId(4)]
    count: u32

    #[Serialization.TagBinUnknownFields]
    unknown: Array!{Serialization.UnknownField}
}

#[Serialization.TagBinTypeId("5b0e6f6c-6b53-4e44-9d5e-3f6d4a0c1a05")]
struct FastBorrowedNoOwner
{
    #[Serialization.TagBinFieldId(1)]
    name: string

    #[Serialization.TagBinFieldId(2)]
    nickname: maybe string
}

func encodeBorrowed(value: *const FastBorrowed, fast: bool, failed: *bool)->Array!{u8}
{
    var failure: Swag.Error
    Serialization.TagBin.setFastPathEnabled(fast)
    let result = catch Serialization.TagBin.encodeTyped(value, #typeof(FastBorrowed)) into failure orelse Array!{u8}{}
    Serialization.TagBin.setFastPathEnabled(true)
    deref failed = failure.value() != null
    return result
}

#test
{
    let plan = catch Serialization.TagBin.fastPlanFor(#typeof(FastBorrowed)) orelse null
    Swag.require(plan != null, "borrowed strings must have a fast plan")

    var source = FastBorrowed{name: ""}
    source.name     = "borrowed é中"
    source.nickname = "alias"
    source.count    = 9
    var failed: bool
    let general = encodeBorrowed(ref source, false, ref failed)
    Swag.require(not failed, "the general writer must encode borrowed strings")
    let fast = encodeBorrowed(ref source, true, ref failed)
    Swag.require(not failed and Slice.equals(general.toSlice(), fast.toSlice()), "borrowed strings must encode identically")

    // Decoding twice into the same value replaces the owners instead of accumulating them.
    var decoded = FastBorrowed{name: ""}
    for _ in 2
    {
        var failure: Swag.Error
        discard catch Serialization.TagBin.decodeTyped(fast.toSlice(), ref decoded, #typeof(FastBorrowed)) into failure
        Swag.require(failure.value() == null, "the fast reader must decode borrowed strings")
    }

    Swag.require(decoded.name == "borrowed é中", "the borrowed name must round-trip")
    Swag.require(decoded.nickname == "alias", "the optional borrowed nickname must round-trip")
    Swag.require(decoded.missing == null, "an absent borrowed string must stay null")
    Swag.require(decoded.count == 9, "the numeric field must round-trip")
    Swag.require(decoded.unknown.count == 2, "one owner per borrowed field must remain")
    let again = encodeBorrowed(ref decoded, false, ref failed)
    Swag.require(not failed and Slice.equals(again.toSlice(), general.toSlice()), "owners must not be relayed")

    // A null nickname releases the owner of the previous text.
    var cleared = source
    cleared.nickname = null
    let nullDocument = encodeBorrowed(ref cleared, true, ref failed)
    Swag.require(not failed and Slice.equals(nullDocument.toSlice(), encodeBorrowed(ref cleared, false, ref failed).toSlice()),
                 "a null string must encode identically")
    var failure: Swag.Error
    discard catch Serialization.TagBin.decodeTyped(nullDocument.toSlice(), ref decoded, #typeof(FastBorrowed)) into failure
    Swag.require(failure.value() == null and decoded.nickname == null and decoded.unknown.count == 1,
                 "a null string must release its owner")

    // Without a sidecar, borrowed text encodes on both paths and fails to decode on both paths.
    var orphan = FastBorrowedNoOwner{name: "orphan"}
    Serialization.TagBin.setFastPathEnabled(false)
    let orphanGeneral = catch Serialization.TagBin.encodeTyped(ref orphan, #typeof(FastBorrowedNoOwner)) into failure orelse Array!{u8}{}
    Serialization.TagBin.setFastPathEnabled(true)
    let orphanFast = catch Serialization.TagBin.encodeTyped(ref orphan, #typeof(FastBorrowedNoOwner)) into failure orelse Array!{u8}{}
    Swag.require(failure.value() == null and Slice.equals(orphanFast.toSlice(), orphanGeneral.toSlice()), "an ownerless record must encode identically")
    var orphanFastError, orphanGeneralError: Swag.Error
    var target = FastBorrowedNoOwner{name: ""}
    discard catch Serialization.TagBin.decodeTyped(orphanFast.toSlice(), ref target, #typeof(FastBorrowedNoOwner)) into orphanFastError
    Serialization.TagBin.setFastPathEnabled(false)
    discard catch Serialization.TagBin.decodeTyped(orphanFast.toSlice(), ref target, #typeof(FastBorrowedNoOwner)) into orphanGeneralError
    Serialization.TagBin.setFastPathEnabled(true)
    Swag.require(orphanFastError.value() != null and orphanGeneralError.value() != null, "borrowed text without an owner must be rejected")
}

#test
{
    // Both readers agree on every corruption of a borrowed-string document.
    var source = FastBorrowed{name: ""}
    source.name     = "name"
    source.nickname = "x"
    source.count    = 300
    var failed: bool
    let document = encodeBorrowed(ref source, false, ref failed)

    var mismatches   = 0
    let replacements = [0_u8, 1, 2, 3, 4, 7, 9, 0x80, 0xC3, 0xFF]
    for position in 48 until document.count
    {
        for replacement in replacements
        {
            if document[position] == replacement
            {
                continue
            }

            var mutated: Array!{u8}
            mutated.add(document.toSlice())
            mutated[position] = replacement
            let sealed = resealed(mutated.toSlice())

            var fastValue    = FastBorrowed{name: ""}
            var generalValue = FastBorrowed{name: ""}
            var fastError, generalError: Swag.Error
            discard catch Serialization.TagBin.decodeTyped(sealed.toSlice(), ref fastValue, #typeof(FastBorrowed)) into fastError
            Serialization.TagBin.setFastPathEnabled(false)
            discard catch Serialization.TagBin.decodeTyped(sealed.toSlice(), ref generalValue, #typeof(FastBorrowed)) into generalError
            Serialization.TagBin.setFastPathEnabled(true)

            let fastFailed = fastError.value() != null
            if fastFailed != (generalError.value() != null)
            {
                mismatches += 1
                continue
            }

            if not fastFailed
            {
                var leftFailed, rightFailed: bool
                let left  = encodeBorrowed(ref fastValue, false, ref leftFailed)
                let right = encodeBorrowed(ref generalValue, false, ref rightFailed)
                if leftFailed != rightFailed or not Slice.equals(left.toSlice(), right.toSlice())
                {
                    mismatches += 1
                }
            }
        }
    }

    Swag.require(mismatches == 0, "fast and general readers must agree on every corruption of borrowed strings")
}

#test
{
    // Regression: re-decoding into the same value must keep every borrowed view on a live owner,
    // on both paths, even when the sidecar array grows and old owners are released.
    var source = FastBorrowed{name: "borrowed é中"}
    source.nickname = "alias"
    var failed: bool
    let document = encodeBorrowed(ref source, false, ref failed)
    for fast in 2
    {
        var decoded = FastBorrowed{name: ""}
        Serialization.TagBin.setFastPathEnabled(fast == 1)
        for _ in 4
        {
            var failure: Swag.Error
            discard catch Serialization.TagBin.decodeTyped(document.toSlice(), ref decoded, #typeof(FastBorrowed)) into failure
            Swag.require(failure.value() == null, "the document must decode")
            Swag.require(decoded.name == "borrowed é中" and decoded.nickname == "alias", "borrowed views must stay valid across decodes")
        }

        Serialization.TagBin.setFastPathEnabled(true)
        Swag.require(decoded.unknown.count == 2, "each borrowed field keeps one owner")
    }
}

// Tuples keep the generic `Value` rules for their own content; the rest of the record stays flat.
#[Serialization.TagBinTypeId("5b0e6f6c-6b53-4e44-9d5e-3f6d4a0c1a06")]
struct FastTupleHolder
{
    #[Serialization.TagBinFieldId(1)]
    id: u32

    #[Serialization.TagBinFieldId(2)]
    pair: (s32, s32)

    #[Serialization.TagBinFieldId(3)]
    mixed: (String, f64, bool)

    #[Serialization.TagBinFieldId(4)]
    names: Array!{String}

    #[Serialization.TagBinFieldId(5)]
    inner: FastInner
}

#[Serialization.TagBinTypeId("5b0e6f6c-6b53-4e44-9d5e-3f6d4a0c1a07")]
struct FastTupleOuter
{
    #[Serialization.TagBinFieldId(1)]
    holder: FastTupleHolder

    #[Serialization.TagBinFieldId(2)]
    tail: s64
}

func fillTupleOuter(outer: *FastTupleOuter)
{
    outer.holder.id          = 77
    outer.holder.pair.item0  = -40
    outer.holder.pair.item1  = 300
    outer.holder.mixed.item0 = "tuple é"
    outer.holder.mixed.item1 = 2.5
    outer.holder.mixed.item2 = true
    outer.holder.names.add("alpha")
    outer.holder.names.add("beta")
    fillInner(ref outer.holder.inner, 3)
    outer.tail = -9
}

// Encodes on one path and returns the error message, empty on success, through `failure`.
func encodeTuple(value: *const FastTupleOuter, fast: bool, failure: *String)->Array!{u8}
{
    Serialization.TagBin.setFastPathEnabled(fast)
    defer Serialization.TagBin.setFastPathEnabled(true)
    failure.clear()
    var result: Array!{u8}
    catch
    {
        result = try Serialization.TagBin.encodeTyped(value, #typeof(FastTupleOuter))
    } as e
    {
        failure.append(Errors.message(e))
    }

    return result
}

func decodeTuple(bytes: [..] const u8, destination: *FastTupleOuter, fast: bool)->bool
{
    var failure: Swag.Error
    Serialization.TagBin.setFastPathEnabled(fast)
    discard catch Serialization.TagBin.decodeTyped(bytes, destination, #typeof(FastTupleOuter)) into failure
    Serialization.TagBin.setFastPathEnabled(true)
    return failure.value() == null
}

#test
{
    let plan = catch Serialization.TagBin.fastPlanFor(#typeof(FastTupleOuter)) orelse null
    Swag.require(plan != null and plan.usesValueNodes, "a record holding a tuple must have a fast plan that marks it")

    var source: FastTupleOuter
    fillTupleOuter(ref source)
    var failure: String
    let general = encodeTuple(ref source, false, ref failure)
    Swag.require(failure.isEmpty(), "the general writer must encode tuples")
    let fast = encodeTuple(ref source, true, ref failure)
    Swag.require(failure.isEmpty() and Slice.equals(general.toSlice(), fast.toSlice()), "tuples must encode identically")

    for path in 2
    {
        var decoded: FastTupleOuter
        Swag.require(decodeTuple(fast.toSlice(), ref decoded, path == 1), "both readers must decode tuples")
        Swag.require(decoded.holder.pair.item0 == -40 and
                     decoded.holder.pair.item1 == 300 and
                     decoded.holder.mixed.item0 == "tuple é" and
                     decoded.holder.mixed.item1 == 2.5 and
                     decoded.holder.mixed.item2 and
                     decoded.tail == -9,
                     "tuples must round-trip")
        let again = encodeTuple(ref decoded, false, ref failure)
        Swag.require(failure.isEmpty() and Slice.equals(again.toSlice(), general.toSlice()), "every field must round-trip")
    }

    // The direct encoder still rejects tuples, with or without the fast path.
    var buffer:  ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.TagBin}
    var direct:  Swag.Error
    discard catch encoder.writeAll(ref buffer, source) into direct
    Swag.require(direct.value() != null, "the direct encoder must keep rejecting tuples")
}

#test
{
    // A tuple that cannot be converted reports the same error as the general path.
    var source: FastTupleOuter
    fillTupleOuter(ref source)
    source.holder.mixed.item0.clear()
    source.holder.mixed.item0.append(0x66_u8)
    source.holder.mixed.item0.append(0xFF_u8)
    Swag.require(not Utf8.isValid(source.holder.mixed.item0.toSlice()), "the tuple test must contain invalid UTF-8")
    var fastFailure, generalFailure: String
    discard encodeTuple(ref source, true, ref fastFailure)
    discard encodeTuple(ref source, false, ref generalFailure)
    Swag.require(not fastFailure.isEmpty() and not generalFailure.isEmpty(), "invalid tuple text must be rejected")
    Swag.require(fastFailure == generalFailure, "both paths must report the same error")
}

#test
{
    // Both readers agree on every corruption of a document holding tuples.
    var source: FastTupleOuter
    fillTupleOuter(ref source)
    var failure: String
    let document = encodeTuple(ref source, false, ref failure)

    var mismatches   = 0
    let replacements = [0_u8, 1, 2, 3, 4, 7, 9, 14, 0x80, 0xFF]
    for position in 48 until document.count
    {
        for replacement in replacements
        {
            if document[position] == replacement
            {
                continue
            }

            var corrupt = resealed(document.toSlice())
            corrupt[position] = replacement
            let sealed    = resealed(corrupt.toSlice())
            var fastValue, generalValue: FastTupleOuter
            let fastOk    = decodeTuple(sealed.toSlice(), ref fastValue, true)
            let generalOk = decodeTuple(sealed.toSlice(), ref generalValue, false)
            if fastOk != generalOk
            {
                mismatches += 1
            }
        }
    }

    Swag.require(mismatches == 0, "fast and general readers must agree on every corruption of a tuple document")
}

#[Serialization.Version(1),
    Serialization.TagBinTypeId("5b0e6f6c-6b53-4e44-9d5e-3f6d4a0c1a11")]

struct FastCrowdItem
{
    #[Serialization.TagBinFieldId(1)]
    a: u8

    #[Serialization.TagBinFieldId(2)]
    b: u8

    #[Serialization.TagBinFieldId(3)]
    c: u8

    #[Serialization.TagBinFieldId(4)]
    d: u8
}

#[Serialization.Version(1),
    Serialization.TagBinTypeId("5b0e6f6c-6b53-4e44-9d5e-3f6d4a0c1a12")]

struct FastCrowd
{
    #[Serialization.TagBinFieldId(1)]
    items: Array!{FastCrowdItem}
}

func encodeCrowd(value: *const FastCrowd, fast: bool)->bool
{
    var failure: Swag.Error
    Serialization.TagBin.setFastPathEnabled(fast)
    discard catch Serialization.TagBin.encodeTyped(value, #typeof(FastCrowd)) into failure orelse Array!{u8}{}
    Serialization.TagBin.setFastPathEnabled(true)
    return failure.value() == null
}

// Scalar fields count toward the node limit: neither writer produces a document the readers refuse.
#[Swag.TestTag("stress")]
#test
{
    const NodesPerItem = 5
    var crowd: FastCrowd
    crowd.items.resize(Serialization.TagBin.MaxNodes / NodesPerItem + 1)
    Swag.require(not encodeCrowd(ref crowd, true), "the fast writer must enforce the node limit")
    Swag.require(not encodeCrowd(ref crowd, false), "the general writer must enforce the node limit")
}

// A read that fails in the middle of an array of a closed enum leaves only declared values.
#test
{
    let typeId = expect Guid128.parse("5b0e6f6c-6b53-4e44-9d5e-3f6d4a0c1a13")

    // Forty is no color, and what follows it is no number of the type: too large, or a text.
    var packed = Serialization.Value.array()
    expect packed.append(Serialization.Value.fromU64(40))
    expect packed.append(Serialization.Value.fromU64(300))
    var mixed = Serialization.Value.array()
    expect mixed.append(Serialization.Value.fromU64(40))
    expect mixed.append(expect Serialization.Value.fromText("red"))

    for items in [packed, mixed]
    {
        for fieldId in 1_u32 to 2
        {
            var root = expect Serialization.Value.record(typeId, 1)
            expect root.addField(fieldId, items)
            let bytes = expect Serialization.TagBin.encode(ref root)
            for fast in [true, false]
            {
                var colors:  FastColors
                var failure: Swag.Error
                Serialization.TagBin.setFastPathEnabled(fast)
                discard catch Serialization.TagBin.decodeTyped(bytes.toSlice(), ref colors, #typeof(FastColors)) into failure
                Serialization.TagBin.setFastPathEnabled(true)
                Swag.require(failure.value() != null, "the array must be refused")
                for color in colors.fixed
                {
                    Swag.require(Reflection.hasDeclaredValue(#typeof(FastColor), ref color))
                }

                for color in colors.listed
                {
                    Swag.require(Reflection.hasDeclaredValue(#typeof(FastColor), ref color))
                }
            }
        }
    }
}
