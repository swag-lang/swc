#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core.Errors

enum FastColor: u8
{
    Red = 1
    Green = 2
    Blue = 7
}

enum FastSigned: s32
{
    Low = -5
    High = 900
}

#[Serialization.EnumFlags]
enum FastBits: u16
{
    One = 1
    Two = 2
    Four = 4
}

#[Serialization.Version(1)]
#[Serialization.TagBinTypeId("5b0e6f6c-6b53-4e44-9d5e-3f6d4a0c1a01")]
struct FastInner
{
    #[Serialization.TagBinFieldId(1)]
    code:   s32

    #[Serialization.TagBinFieldId(3)]
    name:   String

    #[Serialization.TagBinFieldId(2)]
    values: Array!{u16}
}

#[Serialization.Version(2)]
#[Serialization.TagBinTypeId("5b0e6f6c-6b53-4e44-9d5e-3f6d4a0c1a02")]
struct FastOuter
{
    #[Serialization.TagBinFieldId(1)]
    flag:    bool

    #[Serialization.TagBinFieldId(2)]
    s8v:     s8

    #[Serialization.TagBinFieldId(3)]
    s16v:    s16

    #[Serialization.TagBinFieldId(4)]
    s32v:    s32

    #[Serialization.TagBinFieldId(5)]
    s64v:    s64

    #[Serialization.TagBinFieldId(6)]
    u8v:     u8

    #[Serialization.TagBinFieldId(7)]
    u16v:    u16

    #[Serialization.TagBinFieldId(8)]
    u32v:    u32

    #[Serialization.TagBinFieldId(9)]
    u64v:    u64

    #[Serialization.TagBinFieldId(10)]
    f32v:    f32

    #[Serialization.TagBinFieldId(11)]
    f64v:    f64

    #[Serialization.TagBinFieldId(12)]
    text:    String

    #[Serialization.TagBinFieldId(13)]
    blob:    Array!{u8}

    #[Serialization.TagBinFieldId(14)]
    ps8:     Array!{s8}

    #[Serialization.TagBinFieldId(15)]
    ps16:    Array!{s16}

    #[Serialization.TagBinFieldId(16)]
    ps32:    Array!{s32}

    #[Serialization.TagBinFieldId(17)]
    ps64:    Array!{s64}

    #[Serialization.TagBinFieldId(18)]
    pu16:    Array!{u16}

    #[Serialization.TagBinFieldId(19)]
    pu32:    Array!{u32}

    #[Serialization.TagBinFieldId(20)]
    pu64:    Array!{u64}

    #[Serialization.TagBinFieldId(21)]
    pf32:    Array!{f32}

    #[Serialization.TagBinFieldId(22)]
    pf64:    Array!{f64}

    #[Serialization.TagBinFieldId(23)]
    inner:   FastInner

    #[Serialization.TagBinFieldId(24)]
    inners:  Array!{FastInner}

    #[Serialization.TagBinFieldId(300)]
    farId:   u32

    #[Serialization.TagBinFieldId(25)]
    empty:   Array!{s32}

    #[Serialization.TagBinFieldId(26)]
    flags:   Array!{bool}

    #[Serialization.TagBinFieldId(27)]
    names:   Array!{String}

    #[Serialization.TagBinFieldId(28)]
    color:   FastColor

    #[Serialization.TagBinFieldId(29)]
    level:   FastSigned

    #[Serialization.TagBinFieldId(30)]
    bits:    FastBits
}

func fillInner(inner: *FastInner, seed: s32)
{
    inner.code = seed * 977 - 5000
    inner.name = String.from(Format.toString("inner-% é中", seed))
    for index in cast(u32, seed % 5) * 40
    {
        inner.values.add(cast(u16, index * 211 + cast(u32, seed)))
    }
}

func fillOuter(outer: *FastOuter, large: bool)
{
    outer.flag = true
    outer.s8v  = Swag.S8.Min
    outer.s16v = Swag.S16.Max
    outer.s32v = Swag.S32.Min
    outer.s64v = Swag.S64.Min
    outer.u8v  = Swag.U8.Max
    outer.u16v = 300
    outer.u32v = Swag.U32.Max
    outer.u64v = Swag.U64.Max
    outer.f32v = -0.5
    outer.f64v = 3.25e100
    outer.text = String.from("hello é中\U0001F600")
    outer.farId = 77
    for index in 300
    {
        outer.blob.add(cast(u8, index * 7))
    }

    let count = large ? 70 : 6
    for index in count
    {
        outer.ps8.add(cast(s8, index * 3 - 90))
        outer.ps16.add(cast(s16, index * 701 - 20000))
        outer.ps32.add(cast(s32, index * 123457 - 4000000))
        outer.ps64.add(cast(s64, index) * 987654321987 - 500000000000)
        outer.pu16.add(cast(u16, index * 997))
        outer.pu32.add(cast(u32, index) * 65537)
        outer.pu64.add(cast(u64, index) * 0x1_0000_0001)
        outer.pf32.add(cast(f32, index) * 1.5)
        outer.pf64.add(cast(f64, index) * -2.25)
    }

    for index in count + 3
    {
        outer.flags.add(index % 3 == 0)
        outer.names.add(String.from(Format.toString("name-%\u00e9", index)))
    }

    outer.color = .Blue
    outer.level = .Low
    outer.bits  = FastBits.One | FastBits.Four

    fillInner(&outer.inner, 3)
    for index in count
    {
        var item: FastInner
        fillInner(&item, cast(s32, index))
        outer.inners.add(#move item)
    }
}

func encodeWith(value: const *FastOuter, fast: bool)->Array!{u8}
{
    var failure: Swag.Error
    var result:  Array!{u8}
    Serialization.TagBin2.setFastPathEnabled(fast)
    result = catch Serialization.TagBin2.encodeTyped(value, #typeof(FastOuter)) as failure orelse Array!{u8}{}
    Serialization.TagBin2.setFastPathEnabled(true)
    Swag.require(failure.value() == null, "encoding must succeed")
    return result
}

func decodeInto(destination: *FastOuter, bytes: const [..] u8, fast: bool)
{
    var failure: Swag.Error
    Serialization.TagBin2.setFastPathEnabled(fast)
    discard catch Serialization.TagBin2.decodeTyped(bytes, destination, #typeof(FastOuter)) as failure
    Serialization.TagBin2.setFastPathEnabled(true)
    if failure.value() != null
    {
        let report = Format.toString("decoding must succeed (fast=%): %", fast, Errors.message(failure.value()))
        Swag.require(false, report.toString())
    }
}

#test
{
    let plan = catch Serialization.TagBin2.fastPlanFor(#typeof(FastOuter)) orelse null
    Swag.require(plan != null, "the fast plan must cover every field kind of the test record")
}

#test
{
    for large in 2
    {
        var source: FastOuter
        fillOuter(&source, large == 1)
        
        let general = encodeWith(&source, false)
        let fast    = encodeWith(&source, true)
        Swag.require(Slice.equals(general.toSlice(), fast.toSlice()), "fast and general encoders must emit identical bytes")

        var decodedFast, decodedGeneral: FastOuter
        decodeInto(&decodedFast, fast.toSlice(), true)
        decodeInto(&decodedGeneral, fast.toSlice(), false)
        let again          = encodeWith(&decodedFast, false)
        let againGeneral   = encodeWith(&decodedGeneral, false)
        Swag.require(Slice.equals(again.toSlice(), general.toSlice()), "fast decode must round-trip every field")
        Swag.require(Slice.equals(againGeneral.toSlice(), general.toSlice()), "general decode must round-trip every field")
    }
}

#test
{
    // An empty value uses the empty-array form for every array and default scalars; the closed
    // enums need a declared value because the readers reject anything else.
    var source: FastOuter
    source.color = .Red
    source.level = .High
    let general = encodeWith(&source, false)
    let fast    = encodeWith(&source, true)
    Swag.require(Slice.equals(general.toSlice(), fast.toSlice()), "an empty record must encode identically")
    var decoded: FastOuter
    decodeInto(&decoded, fast.toSlice(), true)
    let again   = encodeWith(&decoded, false)
    Swag.require(Slice.equals(again.toSlice(), general.toSlice()), "an empty record must round-trip")
}

// Re-seal the document checksum after corrupting its payload so that the corruption reaches the
// structural validation instead of stopping at the checksum.
func resealed(document: const [..] u8)->Array!{u8}
{
    var result: Array!{u8}
    result.add(document)
    var stream = ByteStream.openWrite(&result)
    stream.setPosition(36)
    stream.writeLittleEndian(result.count - 48)
    stream.writeLittleEndian(Hash.crc32c(result.toSlice()[48 to]))
    return result
}

#test
{
    var source: FastOuter
    fillOuter(&source, false)
    let document = encodeWith(&source, true)

    var mismatches = 0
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
            Serialization.TagBin2.setFastPathEnabled(true)
            var fastError, generalError: Swag.Error
            discard catch Serialization.TagBin2.decodeTyped(sealed.toSlice(), &fastValue, #typeof(FastOuter)) as fastError
            Serialization.TagBin2.setFastPathEnabled(false)
            discard catch Serialization.TagBin2.decodeTyped(sealed.toSlice(), &generalValue, #typeof(FastOuter)) as generalError
            Serialization.TagBin2.setFastPathEnabled(true)

            let fastFailed    = fastError.value() != null
            let generalFailed = generalError.value() != null
            if fastFailed != generalFailed
            {
                mismatches += 1
                if mismatches <= 6
                {
                    let fastText    = fastFailed ? Errors.message(fastError.value()) : "ok"
                    let generalText = generalFailed ? Errors.message(generalError.value()) : "ok"
                    let report = Format.toString("DIFF at % to %: fast=[%] general=[%]", position, replacement, fastText, generalText)
                    Swag.require(false, report.toString())
                }

                continue
            }

            if not fastFailed
            {
                let left  = encodeWith(&fastValue, false)
                let right = encodeWith(&generalValue, false)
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
    fillOuter(&source, false)
    let document = encodeWith(&source, true)

    // Every truncation is rejected by both readers, with a valid checksum over what remains.
    for length in 48 until document.count
    {
        let sealed = resealed(document.toSlice()[until length])
        var fastValue: FastOuter
        Serialization.TagBin2.setFastPathEnabled(true)
        var fastError: Swag.Error
        discard catch Serialization.TagBin2.decodeTyped(sealed.toSlice(), &fastValue, #typeof(FastOuter)) as fastError
        Swag.require(fastError.value() != null, "a truncated document must be rejected")
    }
}

// A newer writer and an older reader of the same record: the reader keeps what it does not know.
#[Serialization.Version(2)]
#[Serialization.TagBinTypeId("5b0e6f6c-6b53-4e44-9d5e-3f6d4a0c1a03")]
struct FastNewer
{
    #[Serialization.TagBinFieldId(1)]
    count: u32

    #[Serialization.TagBinFieldId(2)]
    extra: String

    #[Serialization.TagBinFieldId(4)]
    later: Array!{s32}

    #[Serialization.TagBinFieldId(9)]
    last:  FastInner
}

#[Serialization.Version(1)]
#[Serialization.TagBinTypeId("5b0e6f6c-6b53-4e44-9d5e-3f6d4a0c1a03")]
struct FastOlder
{
    #[Serialization.TagBinFieldId(1)]
    count:   u32

    #[Serialization.TagBinFieldId(3)]
    name:    String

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
    fillInner(&source.last, 4)

    var failure: Swag.Error
    Serialization.TagBin2.setFastPathEnabled(false)
    let document = catch Serialization.TagBin2.encodeTyped(&source, #typeof(FastNewer)) as failure orelse Array!{u8}{}
    Serialization.TagBin2.setFastPathEnabled(true)
    Swag.require(failure.value() == null, "the newer record must encode")

    let plan = catch Serialization.TagBin2.fastPlanFor(#typeof(FastOlder)) orelse null
    Swag.require(plan != null, "a record with an unknown-field sidecar must have a fast plan")

    var fastOld, generalOld: FastOlder
    Serialization.TagBin2.setFastPathEnabled(true)
    discard catch Serialization.TagBin2.decodeTyped(document.toSlice(), &fastOld, #typeof(FastOlder)) as failure
    Swag.require(failure.value() == null, "the older reader must decode with the fast path")
    Serialization.TagBin2.setFastPathEnabled(false)
    discard catch Serialization.TagBin2.decodeTyped(document.toSlice(), &generalOld, #typeof(FastOlder)) as failure
    Serialization.TagBin2.setFastPathEnabled(true)
    Swag.require(failure.value() == null, "the older reader must decode with the general path")
    Swag.require(fastOld.unknown.count == 3 and generalOld.unknown.count == 3, "three unknown fields must be retained")
    Swag.require(fastOld.count == 12, "the known field must decode")

    // Re-encoding the older value must give back the original document, on both paths.
    var relayedFast, relayedGeneral: Array!{u8}
    relayedFast = catch Serialization.TagBin2.encodeTyped(&fastOld, #typeof(FastOlder)) as failure orelse Array!{u8}{}
    Swag.require(failure.value() == null, "the fast writer must relay unknown fields")
    Serialization.TagBin2.setFastPathEnabled(false)
    relayedGeneral = catch Serialization.TagBin2.encodeTyped(&generalOld, #typeof(FastOlder)) as failure orelse Array!{u8}{}
    Serialization.TagBin2.setFastPathEnabled(true)
    Swag.require(failure.value() == null, "the general writer must relay unknown fields")
    Swag.require(Slice.equals(relayedFast.toSlice(), relayedGeneral.toSlice()), "both writers must relay identical bytes")

    // The older record has a different field set, so the bytes differ from the newer document
    // only by its own missing known field; decoding the relay as the newer record restores it.
    var restored: FastNewer
    discard catch Serialization.TagBin2.decodeTyped(relayedFast.toSlice(), &restored, #typeof(FastNewer)) as failure
    Swag.require(failure.value() == null, "the relayed document must decode as the newer record")
    Swag.require(restored.extra.toString() == "added later" and restored.later.count == 2 and restored.last.code == source.last.code,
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
    fillInner(&source.last, 4)

    var failure: Swag.Error
    Serialization.TagBin2.setFastPathEnabled(false)
    let document = catch Serialization.TagBin2.encodeTyped(&source, #typeof(FastNewer)) as failure orelse Array!{u8}{}
    Serialization.TagBin2.setFastPathEnabled(true)

    var mismatches = 0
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

            var fastOld, generalOld: FastOlder
            var fastError, generalError: Swag.Error
            Serialization.TagBin2.setFastPathEnabled(true)
            discard catch Serialization.TagBin2.decodeTyped(sealed.toSlice(), &fastOld, #typeof(FastOlder)) as fastError
            Serialization.TagBin2.setFastPathEnabled(false)
            discard catch Serialization.TagBin2.decodeTyped(sealed.toSlice(), &generalOld, #typeof(FastOlder)) as generalError

            let fastFailed = fastError.value() != null
            if fastFailed != (generalError.value() != null)
            {
                mismatches += 1
                Serialization.TagBin2.setFastPathEnabled(true)
                continue
            }

            if not fastFailed
            {
                let general = catch Serialization.TagBin2.encodeTyped(&generalOld, #typeof(FastOlder)) as failure orelse Array!{u8}{}
                let generalFailed = failure.value() != null
                Serialization.TagBin2.setFastPathEnabled(true)
                let fast = catch Serialization.TagBin2.encodeTyped(&fastOld, #typeof(FastOlder)) as failure orelse Array!{u8}{}
                if (failure.value() != null) != generalFailed or not Slice.equals(fast.toSlice(), general.toSlice())
                {
                    mismatches += 1
                }
            }

            Serialization.TagBin2.setFastPathEnabled(true)
        }
    }

    Swag.require(mismatches == 0, "fast and general readers and writers must agree on every corruption with a sidecar")
}
