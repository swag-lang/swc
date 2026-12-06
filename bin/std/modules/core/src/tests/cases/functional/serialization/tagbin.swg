#global if #command == Swag.CompilerCommand.Test
#global private

using Swag

#[Serialization.Final]
struct TagBinFinalPoint
{
    x: s16
    y: s16
}

#[Serialization.Final]
struct TagBinEmptyFinal {}

struct TagBinEmptyArray
{
    values: Array!{TagBinEmptyFinal}
}

struct TagBinRawArrayPayload
{
    values: Array!{u32}
}

#[Serialization.Final]
struct TagBinFinalBoolean
{
    value: bool
}

struct TagBinBooleanPayload
{
    scalar:  bool
    values:  Array!{bool}
    records: Array!{TagBinFinalBoolean}
}

struct TagBinArrayReallocProbe
{
    oldSize:      u64
    newSize:      u64
    rejectGrowth: bool
    #[Swag.Align(16)]
    storage: [64] u8
}

impl Swag.IAllocator for TagBinArrayReallocProbe
{
    mtd impl alloc(request: *Swag.AllocatorRequest)
    {
        request.address = ref .storage[0]
    }

    mtd impl realloc(request: *Swag.AllocatorRequest)
    {
        .oldSize        = request.oldSize
        .newSize        = request.size
        request.address = .rejectGrowth ? null : ref .storage[0]
    }

    mtd impl free(_: *Swag.AllocatorRequest) {}
}

struct TagBinPair
{
    x: s32
    y: s32
}

#[Serialization.Version(1)]
struct TagBinNumericRow
{
    signed:   s64
    unsigned: u64
    weight:   f64
    count:    u32
    delta:    s32
}

struct TagBinNumberRows
{
    values: Array!{TagBinNumericRow}
    fixed:  [2] TagBinNumericRow
    tail:   u32
}

var g_TagBinNumericDrops: u64

struct TagBinOwnedNumber
{
    value: u64
}

impl TagBinOwnedNumber
{
    mtd opDrop()
    {
        if .value == 97
        {
            g_TagBinNumericDrops += 1
        }
    }
}

struct TagBinOwnedNumbers
{
    values: Array!{TagBinOwnedNumber}
}

#[Serialization.Schema("core.test.schema-a")]
struct TagBinSchemaA
{
    value: s32
}

#[Serialization.Schema("core.test.schema-b")]
struct TagBinSchemaB
{
    value: s32
}

struct TagBinFieldWisePoint
{
    x: s16
    y: s16
}

#[Serialization.Final]
struct TagBinFinalMigrationPoint
{
    x: s16
    y: s16
}

struct TagBinPayload
{
    id:         u32
    active:     bool
    name:       String
    counts:     Array!{s32}
    pair:       TagBinPair
    fixed:      [3] u8
    finalPoint: TagBinFinalPoint

    #[Serialization.Compress]
    blob: Array!{u8}

    #[Serialization.NoSerialize]
    transient: s32
}

struct TagBinFieldBounds
{
    label:  String
    marker: u8
    check:  u8
}

#[Serialization.Version(1)]
struct TagBinLegacyPayload
{
    removed:    s32
    value:      s32
    legacyName: s32
    numbers:    [3] u8
    single:     s32
}

#[Serialization.Version(2)]
struct TagBinCurrentPayload
{
    single: s32

    #[Serialization.Key("legacyName")]
    renamed: s32

    value:   s32
    numbers: [3] u8
}

#[Serialization.Version(3)]
struct TagBinFuturePayload
{
    value: s32
}

#[Serialization.Version(2)]
struct TagBinOlderPayload
{
    value: s32
}

struct TagBinLegacyNested
{
    left:  s16
    right: s16
}

struct TagBinCurrentNested
{
    left:  s32
    right: s32
}

struct TagBinConversionSource
{
    small:          s16
    floating:       f32
    staticToStatic: [3] u8
    staticToArray:  [3] s16
    arrayToStatic:  Array!{s8}
    singleToStatic: s16
    singleToArray:  u8
    arrayToSingle:  Array!{s16}
    nested:         TagBinLegacyNested
}

struct TagBinConversionTarget
{
    small:          s64
    floating:       f64
    staticToStatic: [5] u16
    staticToArray:  Array!{s32}
    arrayToStatic:  [4] s32
    singleToStatic: [3] s32
    singleToArray:  Array!{u32}
    arrayToSingle:  s64
    nested:         TagBinCurrentNested
}

struct TagBinTypeInfoPayload
{
    primitive:   maybe typeinfo
    staticArray: maybe typeinfo
    payload:     maybe typeinfo
}

enum TagBinModeU8: u8
{
    Off
    Fast
    Precise
}

enum TagBinModeU32: u32
{
    Off
    Fast
    Precise
}

#[Serialization.Final]
struct TagBinEnumRecord
{
    mode:  TagBinModeU8
    extra: [2] TagBinModeU8
}

struct TagBinEnumSource
{
    mode: TagBinModeU8 = .Off
    tail: s32
}

struct TagBinEnumTarget
{
    mode: TagBinModeU32 = .Off
    tail: s32
}

struct TagBinEnumArrays
{
    fixed:        [3] TagBinModeU8
    values:       Array!{TagBinModeU8}
    records:      [2] TagBinEnumRecord
    recordValues: Array!{TagBinEnumRecord}
}

struct TagBinLongText
{
    name: String
}

struct TagBinInterruptedField
{
    value: u32
    tail:  u32
}

impl Serialization.ISerialize for TagBinInterruptedField
{
    mtd impl write(_: Serialization.IEncoder)->bool fail => false
    mtd impl writeElement(_: TypeValue, _: maybe *const void, _: Serialization.IEncoder)->bool fail => false
    mtd impl read(_: Serialization.IDecoder)->bool fail  => false
    mtd impl postRead(_: maybe *void, _: Serialization.IDecoder) fail {}

    mtd impl readElement(field: TypeValue, _: maybe *void, decoder: Serialization.IDecoder)->bool fail
    {
        if field.name == "value" and (try decoder.beginField(field))
        {
            discard try decoder.readU64()
            try decoder.endField(field)
            return true
        }

        return false
    }
}

struct TagBinReadableKeyCollision
{
    #[Serialization.Key("7MhoTAnbgQsL")]
    first: s32

    #[Serialization.Key("6WMZ2VaaUabd")]
    second: s32
}

public interface ITagBinScore
{
    mtd score()->s32
    mtd labelText()->string
}

#[Serialization.TypeKey("core.test.tagbin-score")]
public struct TagBinInterfaceProbe
{
    public
    {
        value: s32
        label: String
    }
}

var g_TagBinFailedInterfaceDrops = 0

public interface ITagBinFailingScore
{
    mtd score()->s32
}

#[Serialization.TypeKey("core.test.tagbin-failing-score")]
struct TagBinFailingInterfaceProbe
{
    value: s32
}

#[Serialization.TypeKey("core.test.tagbin-earlier-score")]
struct TagBinEarlierInterfaceProbe
{
    value: s32
}

impl ITagBinFailingScore for TagBinFailingInterfaceProbe
{
    mtd impl score()->s32 => .value
}

impl ITagBinFailingScore for TagBinEarlierInterfaceProbe
{
    mtd impl score()->s32 => .value
}

impl TagBinEarlierInterfaceProbe
{
    mtd opDrop() { g_TagBinFailedInterfaceDrops += 1 }
}

impl TagBinFailingInterfaceProbe
{
    mtd opDrop() { g_TagBinFailedInterfaceDrops += 1 }
}

public impl Serialization.ISerialize for TagBinFailingInterfaceProbe
{
    mtd impl read(_: Serialization.IDecoder)->bool fail
    {
        fail SerializationError{"intentional interface decode failure"}
    }

    mtd impl write(_: Serialization.IEncoder)->bool fail => false

    mtd impl readElement(_: TypeValue, _: maybe *void, _: Serialization.IDecoder)->bool fail => false

    mtd impl writeElement(_: TypeValue, _: maybe *const void, _: Serialization.IEncoder)->bool fail => false

    mtd impl postRead(_: maybe *void, _: Serialization.IDecoder) fail {}
}

struct TagBinFailingInterfacePayload
{
    value: maybe ITagBinFailingScore
}

struct TagBinLaterFailurePayload
{
    earlier: maybe ITagBinFailingScore
    failing: maybe ITagBinFailingScore
}

public impl ITagBinScore for TagBinInterfaceProbe
{
    mtd impl score()->s32        => .value + 5
    mtd impl labelText()->string => .label.toString()
}

struct TagBinInterfacePayload
{
    score: maybe ITagBinScore
    other: s32
}

public struct TagBinHookPayload
{
    public
    {
        direct:     s32
        remapped:   s32
        customEnum: TagBinModeU8
        bytes:      Array!{u8}

        #[Serialization.NoSerialize]
        postReadSeen: bool
    }
}

public impl Serialization.ISerialize for TagBinHookPayload
{
    mtd impl read(_: Serialization.IDecoder)->bool fail  => false
    mtd impl write(_: Serialization.IEncoder)->bool fail => false

    mtd impl readElement(type: TypeValue, data: maybe *void, decoder: Serialization.IDecoder)->bool fail
    {
        if type.name == "customEnum"
        {
            if not (try decoder.beginField(type))
            {
                return true
            }

            defer #nofail try decoder.endField(type)

            let value = try decoder.readU8()

            // Exercise the post-hook validation path with a forged closed enum.
            deref cast(*u8, unwrap data) = value == cast(u8, TagBinModeU8.Precise) ? 0xFF_u8 : value
            return true
        }

        if type.name == "remapped"
        {
            if not (try decoder.beginField(type))
            {
                return true
            }

            defer #nofail try decoder.endField(type)

            deref cast(*s32, unwrap data) = try decoder.readS32() - 6
            return true
        }

        if type.name == "bytes"
        {
            if not (try decoder.beginField(type))
            {
                return true
            }

            defer #nofail try decoder.endField(type)

            let raw = try decoder.readBufferU8(4)
            defer Memory.free(raw, 4)

            let values = cast(*Array!{u8}, unwrap data)
            let rawPtr = cast([*] u8, unwrap raw)
            values.clear()
            for i in 4
            {
                values.add(rawPtr[3 - i])
            }

            return true
        }

        return false
    }

    mtd impl writeElement(type: TypeValue, data: maybe *const void, encoder: Serialization.IEncoder)->bool fail
    {
        if type.name == "remapped"
        {
            try encoder.beginField(type)
            defer #nofail try encoder.endField(type)

            encoder.writeS32(deref cast(*const s32, unwrap data) + 10)
            return true
        }

        if type.name == "bytes"
        {
            try encoder.beginField(type)
            defer #nofail try encoder.endField(type)

            let values = cast(*const Array!{u8}, unwrap data)
            try encoder.writeBufferU8(values.buffer, values.count)
            return true
        }

        return false
    }

    mtd impl postRead(data: maybe *void, _: Serialization.IDecoder) fail
    {
        let value = cast(*TagBinHookPayload, unwrap data)
        value.postReadSeen = true
        value.direct       += 1
    }
}

// Captures the stream version a struct decode observes, so the version plumbing is
// testable from user code.
#[Serialization.Version(5)]
public struct TagBinVersionProbe
{
    public
    {
        value: s32

        #[Serialization.NoSerialize]
        seenVersion: u32
    }
}

public impl Serialization.ISerialize for TagBinVersionProbe
{
    mtd impl read(_: Serialization.IDecoder)->bool fail  => false
    mtd impl write(_: Serialization.IEncoder)->bool fail => false

    mtd impl readElement(_: TypeValue, _: maybe *void, _: Serialization.IDecoder)->bool fail => false

    mtd impl writeElement(_: TypeValue, _: maybe *const void, _: Serialization.IEncoder)->bool fail => false

    mtd impl postRead(data: maybe *void, decoder: Serialization.IDecoder) fail
    {
        let value = cast(*TagBinVersionProbe, unwrap data)
        value.seenVersion = decoder.version()
    }
}

func makeTagBinPayload()->TagBinPayload
{
    var result: #returntype

    let seed: [4] s32 = [-8, 0, 7, 42]
    result.id     = 17
    result.active = true
    result.name   = "tagbin"
    result.counts.add(seed)
    result.pair       = {x: -3, y: 11}
    result.fixed      = [9, 8, 7]
    result.finalPoint = {x: -2, y: 5}
    result.transient  = 123

    for i in 512
    {
        result.blob.add(cast(u8, (i % 4)))
    }

    return result
}

func encodeTagBin!{T}(value: T)->String
{
    var buffer:  ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.TagBin}

    expect encoder.writeAll(ref buffer, value)
    return buffer.toString()
}

func encodeCompressedTagBin!{T}(value: T)->String
{
    var buffer:  ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.TagBin}
    encoder.serializer.compressStream = true
    expect encoder.writeAll(ref buffer, value)
    return buffer.toString()
}

func insertTagBinBodyByteBeforeShapeDir(bytes: String)->Array!{u8}
{
    let data   = bytes.toSlice()
    var reader = ByteStream.openRead(data)
    discard expect reader.readNative!{u32}()
    discard expect reader.readNative!{u32}()
    let schemaLength = expect reader.readVarint()
    reader.advance(schemaLength)
    discard expect reader.readNative!{u32}()
    let shapeOffsetSeek = reader.position()
    let shapeDirOffset  = expect reader.readNative!{u64}()
    let bodyStart       = reader.position()
    let insertAt        = bodyStart + shapeDirOffset

    var result: Array!{u8}
    result.add(data[0 until insertAt])
    result.add(0xEE_u8)
    result.add(data[insertAt until data.count])

    var writer = ByteStream.openWrite(ref result)
    writer.setPosition(shapeOffsetSeek)
    writer.writeNative(shapeDirOffset + 1)
    return result
}

func requireTagBinRejected(input: [..] const u8)
{
    var decoder:      Serialization.Decoder!{Serialization.Read.TagBin}
    var errorOutcome: Swag.Error
    discard catch decoder.readAll!{TagBinPayload}(input) into errorOutcome
    Swag.require(errorOutcome.value() is Errors.SerializationError)
}

// Where a field of the root struct sits inside a version 1 stream, plus the location
// of its shape metadata.
struct TagBinV1Field
{
    seek:           u64     // Absolute file position of the field payload.
    fatEntrySeek:   u64     // Absolute file position of the field's relative offset.
    fatStartOffset: u32     // Relative offset of the fat table from the payload start.
    shapeFlags:     u8      // Shape flags of the field.
    shapeFlagsSeek: u64     // Absolute file position of the shape flags.
    shapeTypeSeek:  u64     // Absolute file position of the crcType word of its shape entry.
}

// Walks the version 1 header, the root section header, its fat and the shape
// directory to locate one field of the root struct.
func findTagBinV1Field(bytes: [..] const u8, fieldName: string)->TagBinV1Field
{
    var result: #returntype
    var stream = ByteStream.openRead(bytes)
    Swag.require((expect stream.readNative!{u32}()) == Serialization.Write.TagBinSignature.Root)
    Swag.require((expect stream.readNative!{u32}()) == cast(u32, Serialization.Write.TagBinVersion1))
    let schemaLength = expect stream.readVarint()
    Swag.require(schemaLength == 0)
    Swag.require((expect stream.readNative!{u32}()) == 0)
    let shapeDirOffset = expect stream.readNative!{u64}()
    let bodyStart      = stream.position()

    // Root struct section header.
    Swag.require((expect stream.readNative!{u32}()) == Serialization.Write.TagBinSignature.Version)
    discard expect stream.readNative!{u32}()
    Swag.require((expect stream.readNative!{u32}()) == Serialization.Write.TagBinSignature.Fat)
    let shapeId = expect stream.readNative!{u32}()
    Swag.require(shapeId != Serialization.Write.TagBinAdHocShape)
    let fatOffset    = expect stream.readNative!{u64}()
    let payloadStart = stream.position() - bodyStart
    result.fatStartOffset = cast(u32, fatOffset - payloadStart)

    // Walk the shape directory up to the field entry.
    stream.setPosition(bodyStart + shapeDirOffset)
    Swag.require((expect stream.readNative!{u32}()) == Serialization.Write.TagBinSignature.ShapeDir)
    let shapeCount = expect stream.readVarint()
    Swag.require(shapeId < shapeCount)

    for s in shapeCount
    {
        let fieldCount = expect stream.readVarint()
        for i in fieldCount
        {
            let keyLength = expect stream.readVarint()
            var key: String
            key.reserve(keyLength)
            expect stream.readBytes(unwrap key.buffer, keyLength)
            key.length = keyLength
            let typeSeek = stream.position()
            discard expect stream.readNative!{u32}()
            let flagsSeek = stream.position()
            let flags     = expect stream.readNative!{u8}()
            if s == shapeId and key == fieldName
            {
                result.shapeFlags     = flags
                result.shapeFlagsSeek = flagsSeek
                result.shapeTypeSeek  = typeSeek

                // The matching fat entry holds the payload offset of the field.
                stream.setPosition(bodyStart + fatOffset + i * #sizeof(u32))
                result.fatEntrySeek = stream.position()
                let rel = expect stream.readNative!{u32}()
                result.seek = bodyStart + payloadStart + rel
                return result
            }
        }
    }

    Swag.require(false)
    return result
}

func corruptTagBinShapeFlags(bytes: String, fieldName: string, flags: u8)->Array!{u8}
{
    var result: #returntype
    result.add(bytes.toSlice())

    let field  = findTagBinV1Field(result.toSlice(), fieldName)
    var writer = ByteStream.openWrite(ref result)
    writer.setPosition(field.shapeFlagsSeek)
    writer.writeNative(flags)
    return result
}

func corruptTagBinHeaderFlags(bytes: String, flags: u32)->Array!{u8}
{
    var result: Array!{u8}
    result.add(bytes.toSlice())
    var reader = ByteStream.openRead(result.toSlice())
    discard expect reader.readNative!{u32}()
    discard expect reader.readNative!{u32}()
    let schemaLength = expect reader.readVarint()
    reader.advance(schemaLength)
    let flagsSeek = reader.position()

    var writer = ByteStream.openWrite(ref result)
    writer.setPosition(flagsSeek)
    writer.writeNative(flags)
    return result
}

func corruptTagBinFieldType(bytes: String, fieldName: string, typeCrc: u32)->Array!{u8}
{
    var result: #returntype
    result.add(bytes.toSlice())

    let field  = findTagBinV1Field(result.toSlice(), fieldName)
    var writer = ByteStream.openWrite(ref result)
    writer.setPosition(field.shapeTypeSeek)
    writer.writeNative(typeCrc)
    return result
}

// An interface payload is a raw section: its byte length, then the readable object key.
func corruptTagBinInterfaceObjectKey(bytes: String, fieldName, replacement: string)->Array!{u8}
{
    var result: #returntype
    result.add(bytes.toSlice())

    let field  = findTagBinV1Field(result.toSlice(), fieldName)
    var reader = ByteStream.openRead(result.toSlice())
    reader.setPosition(field.seek + #sizeof(u64))
    let keyLength = expect reader.readVarint()
    Swag.require(keyLength == replacement.count)

    var writer = ByteStream.openWrite(ref result)
    writer.setPosition(reader.position())
    writer.writeBytes(cast([..] const u8, replacement))
    return result
}

// A nested final struct is a raw signature followed by the raw byte length.
func corruptTagBinRawLen(bytes: String, fieldName: string, newLen: u64)->Array!{u8}
{
    var result: #returntype
    result.add(bytes.toSlice())

    let field  = findTagBinV1Field(result.toSlice(), fieldName)
    var writer = ByteStream.openWrite(ref result)
    writer.setPosition(field.seek + #sizeof(u32))
    writer.writeNative(newLen)
    return result
}

func corruptTagBinRootFatSeek(bytes: String, fatSeek: u64)->Array!{u8}
{
    var result: #returntype
    result.add(bytes.toSlice())

    var stream = ByteStream.openRead(result.toSlice())
    discard expect stream.readNative!{u32}()
    discard expect stream.readNative!{u32}()
    let schemaLength = expect stream.readVarint()
    stream.advance(schemaLength)
    discard expect stream.readNative!{u32}()
    discard expect stream.readNative!{u64}()
    discard expect stream.readNative!{u32}()     // Root section version signature.
    discard expect stream.readNative!{u32}()     // Struct version.
    discard expect stream.readNative!{u32}()     // Fat signature.
    discard expect stream.readNative!{u32}()     // Shape id.
    let fatSeekPosition = stream.position()

    var writer = ByteStream.openWrite(ref result)
    writer.setPosition(fatSeekPosition)
    writer.writeNative(fatSeek)
    return result
}

func corruptTagBinFieldOffset(bytes: String, fieldName: string, offset: u32)->Array!{u8}
{
    var result: #returntype
    result.add(bytes.toSlice())

    let field  = findTagBinV1Field(result.toSlice(), fieldName)
    var writer = ByteStream.openWrite(ref result)
    writer.setPosition(field.fatEntrySeek)
    writer.writeNative(offset)
    return result
}

func corruptTagBinBoolean(bytes: String, fieldName: string)->Array!{u8}
{
    var result: #returntype
    result.add(bytes.toSlice())

    let field     = findTagBinV1Field(result.toSlice(), fieldName)
    var valueSeek = field.seek
    if fieldName != "scalar"
    {
        var reader = ByteStream.openRead(result.toSlice())
        reader.setPosition(field.seek)
        Swag.require((expect reader.readNative!{u32}()) == Serialization.Write.TagBinSignature.Sequence)
        discard expect reader.readVarint()
        Swag.require((expect reader.readNative!{u32}()) == Serialization.Write.TagBinSignature.Raw)
        discard expect reader.readVarint()
        valueSeek = reader.position()
    }

    var writer = ByteStream.openWrite(ref result)
    writer.setPosition(valueSeek)
    writer.writeNative(2_u8)
    return result
}

func corruptTagBinAdHocFlags(bytes: String, fieldName: string, flags: u8)->Array!{u8}
{
    var result: #returntype
    result.add(bytes.toSlice())

    var reader = ByteStream.openRead(result.toSlice())
    discard expect reader.readNative!{u32}()
    discard expect reader.readNative!{u32}()
    let schemaLength = expect reader.readVarint()
    reader.advance(schemaLength)
    discard expect reader.readNative!{u32}()
    discard expect reader.readNative!{u64}()
    let bodyStart = reader.position()

    Swag.require((expect reader.readNative!{u32}()) == Serialization.Write.TagBinSignature.Version)
    discard expect reader.readNative!{u32}()
    Swag.require((expect reader.readNative!{u32}()) == Serialization.Write.TagBinSignature.Fat)
    Swag.require((expect reader.readNative!{u32}()) == Serialization.Write.TagBinAdHocShape)
    let fatSeek  = expect reader.readNative!{u64}()
    let fatCount = expect reader.readNative!{u64}()

    reader.setPosition(bodyStart + fatSeek)
    Swag.require((expect reader.readNative!{u32}()) == Serialization.Write.TagBinSignature.Fat)
    var valueSeek: u64
    var found = false
    for fatCount
    {
        let keyLength = expect reader.readVarint()
        var key: String
        key.reserve(keyLength)
        expect reader.readBytes(unwrap key.buffer, keyLength)
        key.length = keyLength
        let offset = expect reader.readNative!{u64}()
        if key == fieldName
        {
            valueSeek = bodyStart + offset
            found     = true
        }
    }

    Swag.require(found)

    reader.setPosition(valueSeek)
    let valueKeyLength = expect reader.readVarint()
    reader.advance(valueKeyLength)
    discard expect reader.readNative!{u32}()
    let flagsSeek = reader.position()

    var writer = ByteStream.openWrite(ref result)
    writer.setPosition(flagsSeek)
    writer.writeNative(flags)
    return result
}

func assertCompressedBlob(values: Array!{u8})->bool
{
    if values.count != 512
    {
        return false
    }

    for index in values.count
    {
        if values[index] != cast(u8, (index % 4))
        {
            return false
        }
    }

    return true
}

func releaseTagBinInterface(value: *maybe ITagBinScore)
{
    let runtime = cast(*Swag.Interface, value)
    if runtime.obj
    {
        Memory.delete(runtime.obj, #typeof(TagBinInterfaceProbe))
        runtime.obj    = null
        runtime.itable = null
    }
}

#test
{
    var writer: Serialization.Write.TagBin
    var reader: Serialization.Read.TagBin
    let {raw, sizeof} = Serialization.isPodFinal(#typeof(TagBinFinalPoint))

    Swag.require(not writer.isTextual())
    Swag.require(not reader.isTextual())
    Swag.require(raw)
    Swag.require(sizeof == #sizeof(TagBinFinalPoint))
    Swag.require(Reflection.hasAttribute(#typeof(TagBinFinalPoint), Serialization.Final))
    Swag.require(not Reflection.hasAttribute(#typeof(TagBinFinalPoint), Serialization.NoSerialize))

    let blobField = Reflection.findField(#typeof(TagBinPayload), "blob")
    Swag.require(blobField != null)
    Swag.require(Reflection.hasAttribute(blobField, Serialization.Compress))
    Swag.require(not Reflection.hasAttribute(blobField, Serialization.NoSerialize))
}

#test
{
    let oldPoint = TagBinFieldWisePoint{x: -9, y: 12}
    let oldBytes = encodeTagBin(oldPoint)

    var finalDecoder: Serialization.Decoder!{Serialization.Read.TagBin}
    let finalPoint = expect finalDecoder.readAll!{TagBinFinalMigrationPoint}(oldBytes.toSlice())
    defer Memory.delete(finalPoint)
    Swag.require(finalPoint.x == -9)
    Swag.require(finalPoint.y == 12)

    let rawBytes = encodeTagBin(TagBinFinalMigrationPoint{x: 3, y: 4})

    var fieldWiseDecoder: Serialization.Decoder!{Serialization.Read.TagBin}
    var errfwOutcome:     Swag.Error
    catch CoreTests.readAndDelete!{TagBinFieldWisePoint, Serialization.Read.TagBin}(ref fieldWiseDecoder, rawBytes.toSlice()) into errfwOutcome
    let errfw = errfwOutcome.value()
    Swag.require(errfw != null)
}

#test
{
    let payload = makeTagBinPayload()
    Swag.require(payload.finalPoint.x == -2)
    Swag.require(payload.finalPoint.y == 5)

    var buffer:  ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.TagBin}
    expect encoder.writeAll(ref buffer, payload)
    let bytes     = buffer.toString()
    let byteSlice = bytes.toSlice()

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    let decoded = expect decoder.readAll!{TagBinPayload}(byteSlice)
    defer Memory.delete(decoded)
    Swag.require(decoded.id == 17)
    Swag.require(decoded.active)
    Swag.require(decoded.name == "tagbin")
    decoded.name = "decoded"
    Swag.require(decoded.name == "decoded")
    Swag.require(Slice.equals(decoded.counts.toSlice(), [-8, 0, 7, 42]))
    Swag.require(decoded.pair.x == -3)
    Swag.require(decoded.pair.y == 11)
    Swag.require(decoded.fixed[0] == 9)
    Swag.require(decoded.fixed[1] == 8)
    Swag.require(decoded.fixed[2] == 7)
    Swag.require(decoded.finalPoint.x == -2)
    Swag.require(decoded.finalPoint.y == 5)
    Swag.require(assertCompressedBlob(decoded.blob))
    Swag.require(decoded.transient == 0)

    // A stream produced and consumed by the same types decodes without a single
    // diagnostic: this is the positional fast path.
    Swag.require(decoder.serializer.diag.fieldErrors == 0)
    Swag.require(decoder.serializer.diag.droppedStreamFields == 0)
    Swag.require(decoder.serializer.diag.unknownTypes == 0)
    Swag.require(decoder.serializer.diag.recoveredFields == 0)
    Swag.require(decoder.serializer.diag.corruptPayloads == 0)
    Swag.require(decoder.serializer.diag.lostCount() == 0)
}

// Appending across buckets keeps every document byte and its offsets independent of the prefix.
#test
{
    const Prefix = "existing bytes"
    let payload   = makeTagBinPayload()
    let reference = encodeTagBin(payload)
    var output: ConcatBuffer
    output.setBucketSize(7)
    output.addBytes(Prefix, contiguous: false)

    var encoder: Serialization.Encoder!{Serialization.Write.TagBin}
    for 2
    {
        expect encoder.writeAll(ref output, payload)
    }

    let bytes = output.moveToArray()
    Swag.require(bytes.count == Prefix.count + 2 * reference.count)
    Swag.require(Slice.equals(bytes.toSlice()[until Prefix.count], Prefix))
    for index in 2
    {
        let start    = Prefix.count + index * reference.count
        let document = bytes.toSlice()[start until start + reference.count]
        Swag.require(Slice.equals(document, reference.toSlice()))

        var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
        let decoded = expect decoder.readAll!{TagBinPayload}(document)
        defer Memory.delete(decoded)
        Swag.require(decoded.id == 17 and decoded.name == "tagbin")
        Swag.require(assertCompressedBlob(decoded.blob))
    }
}

// A numeric record has the same wire bytes whether or not its memory layout qualifies.
#test
{
    #[Serialization.Version(1)]
    struct FieldWiseRow
    {
        signed:   s64
        unsigned: u64
        weight:   f64
        count:    u32
        delta:    s32

        #[Serialization.NoSerialize]
        extra: u64
    }

    let direct    = TagBinNumericRow{signed: Swag.S64.Min, unsigned: Swag.U64.Max, weight: -0.75, count: 53, delta: -11}
    let fieldWise = FieldWiseRow{signed: direct.signed, unsigned: direct.unsigned, weight: direct.weight, count: direct.count, delta: direct.delta, extra: 7}
    Swag.require(encodeTagBin(direct) == encodeTagBin(fieldWise))
}

// Padded records have the exact field-wise representation on their own and in arrays.
#test
{
    struct PaddedRow
    {
        tag:    u8
        wide:   u64
        narrow: s16
        weight: f32
    }

    struct PaddedRows
    {
        single: PaddedRow
        values: Array!{PaddedRow}
        fixed:  [2] PaddedRow
    }

    func writePaddedRow(encoder: *Serialization.Encoder!{Serialization.Write.TagBin}, row: *const PaddedRow)
    {
        let rowType = assume cast(*const TypeInfoStruct, PaddedRow)
        Swag.require(not (expect encoder.serializer.beginStruct(rowType, null)))
        for ref member in rowType.fields
        {
            expect encoder.writeTypeValue(member, cast([*] const u8, row) + member.offset)
        }

        encoder.serializer.endStruct()
    }

    #assert(#sizeof(PaddedRow) > #sizeof(u8) + #sizeof(u64) + #sizeof(s16) + #sizeof(f32))
    let first   = PaddedRow{tag: Swag.U8.Max, wide: Swag.U64.Max, narrow: Swag.S16.Min, weight: -0.75}
    let second  = PaddedRow{tag: 0, wide: 0, narrow: Swag.S16.Max, weight: 1.25}
    var payload = PaddedRows{single: {tag: 17, wide: 99, narrow: -19, weight: 0.5}}
    payload.values.add([first, second])
    payload.fixed = [second, first]

    let bytes = encodeTagBin(payload)

    // Omit the bulk data pointer so the reference writes each field through the same shape.
    var reference: ConcatBuffer
    var encoder:   Serialization.Encoder!{Serialization.Write.TagBin}
    let rootType = assume cast(*const TypeInfoStruct, PaddedRows)
    expect encoder.start(ref reference, rootType)
    Swag.require(not (expect encoder.serializer.beginStruct(rootType, null)))

    let single = rootType.fields[0]
    expect encoder.serializer.beginElement(single)
    writePaddedRow(ref encoder, ref payload.single)
    encoder.serializer.endElement(single)
    for ref field, index in rootType.fields[1 to]
    {
        let rows         = index ? payload.fixed[until payload.fixed.count] : payload.values.toSlice()
        let sequenceType = index ? #typeof(PaddedRow) : #typeof(payload.values)
        expect encoder.serializer.beginElement(field)
        Swag.require(not encoder.serializer.beginSequence(sequenceType, null, rows.count))
        for ref row in rows
        {
            writePaddedRow(ref encoder, row)
        }

        encoder.serializer.endSequence()
        encoder.serializer.endElement(field)
    }

    encoder.serializer.endStruct()
    expect encoder.end()
    Swag.require(bytes == reference.toString())

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    let decoded = expect decoder.readAll!{PaddedRows}(bytes.toSlice())
    defer Memory.delete(decoded)
    Swag.require(decoded.single.tag == 17 and decoded.single.wide == 99)
    Swag.require(decoded.single.narrow == -19 and decoded.single.weight == 0.5)
    Swag.require(decoded.values.count == payload.values.count)
    for ref expected, index in payload.fixed
    {
        for ref actual in [decoded.fixed[index], decoded.values[payload.fixed.count - 1 - index]]
        {
            Swag.require(actual.tag == expected.tag and actual.wide == expected.wide)
            Swag.require(actual.narrow == expected.narrow and actual.weight == expected.weight)
        }
    }

    Swag.require(decoder.serializer.diag.lostCount() == 0)
}

// Both sequence forms retain their numeric values through the normal and indexed readers.
#test
{
    let first  = TagBinNumericRow{signed: Swag.S64.Min, unsigned: Swag.U64.Max, weight: -0.75, count: 53, delta: -11}
    let second = TagBinNumericRow{signed: -1, unsigned: 43, weight: 5.25, count: 7, delta: 31}
    var payload: TagBinNumberRows
    for 33
    {
        payload.values.add(first)
        payload.values.add(second)
    }

    payload.fixed[0] = second
    payload.fixed[1] = first
    payload.tail     = 97

    let bytes = encodeTagBin(payload)
    for indexed in [false, true]
    {
        var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
        if indexed
        {
            decoder.serializer.ignoreElements.add("count")
        }

        let decoded = expect decoder.readAll!{TagBinNumberRows}(bytes.toSlice())
        defer Memory.delete(decoded)
        Swag.require(decoded.values.count == 66 and decoded.tail == 97)
        for ref row, index in decoded.values
        {
            let expected = index % 2 ? second : first
            Swag.require(row.signed == expected.signed and row.unsigned == expected.unsigned)
            Swag.require(row.weight == expected.weight and row.delta == expected.delta)
            Swag.require(row.count == (indexed ? 0 : expected.count))
        }

        Swag.require(decoded.fixed[0].weight == second.weight and decoded.fixed[1].weight == first.weight)
        Swag.require(decoder.serializer.diag.fieldErrors == 0)
        Swag.require(decoder.serializer.diag.droppedStreamFields == (indexed ? 68 : 0))
    }
}

// One newer record in a numeric array still follows the reader's version policy.
#test
{
    var payload: TagBinNumberRows
    payload.values.add({signed: -11, count: 21})
    payload.values.add({signed: -13, count: 23})
    payload.tail = 97

    let bytes  = encodeTagBin(payload)
    let field  = findTagBinV1Field(bytes.toSlice(), "values")
    var stream = ByteStream.openRead(bytes.toSlice())
    stream.setPosition(field.seek)
    let signature = expect stream.readNative!{u32}()
    let count     = expect stream.readVarint()
    let layout    = expect stream.readNative!{u32}()
    Swag.require(signature == Serialization.Write.TagBinSignature.Sequence and count == 2)
    Swag.require(layout == Serialization.Write.TagBinSignature.UnRaw)

    const RowBytes = 24 + #sizeof(TagBinNumericRow) + 5 * #sizeof(u32)
    let secondVersion = stream.position() + RowBytes + #sizeof(u32)
    var updated: Array!{u8}
    updated.add(bytes.toSlice())
    var patch = ByteStream.openWrite(ref updated)
    patch.setPosition(secondVersion)
    patch.writeNative(2_u32)

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    var outcome: Swag.Error
    catch CoreTests.readAndDelete!{TagBinNumberRows, Serialization.Read.TagBin}(ref decoder, updated.toSlice()) into outcome
    Swag.require(outcome.value() is Errors.InvalidVersion)

    decoder.serializer.options.tryForward = true
    let decoded = expect decoder.readAll!{TagBinNumberRows}(updated.toSlice())
    defer Memory.delete(decoded)
    Swag.require(decoded.values.count == 2 and decoded.tail == 97)
    Swag.require(decoded.values[0].signed == -11 and decoded.values[1].signed == -13)
}

// A numeric field layout with a drop hook still follows the ordinary element lifecycle.
#test
{
    var payload: TagBinOwnedNumbers
    payload.values.resize(2)
    payload.values[0].value = 7
    payload.values[1].value = 11
    let bytes = encodeTagBin(payload)

    var target: TagBinOwnedNumbers
    target.values.resize(1)
    target.values[0].value = 97
    let previousDrops = g_TagBinNumericDrops

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    expect decoder.start(bytes.toSlice())
    expect decoder.readTypedContent(ref target, TagBinOwnedNumbers)
    expect decoder.end()
    Swag.require(g_TagBinNumericDrops == previousDrops + 1)
    Swag.require(target.values.count == 2)
    Swag.require(target.values[0].value == 7 and target.values[1].value == 11)
}

// The root schema is readable in the header and prevents decoding a document through
// an unrelated type that happens to have the same shape.
#test
{
    let bytes = encodeTagBin(TagBinSchemaA{value: 42})
    Swag.require(bytes.contains("core.test.schema-a"))

    var decoder:    Serialization.Decoder!{Serialization.Read.TagBin}
    var errOutcome: Swag.Error
    catch CoreTests.readAndDelete!{TagBinSchemaB, Serialization.Read.TagBin}(ref decoder, bytes.toSlice()) into errOutcome
    let err = errOutcome.value()
    Swag.require(err != null)
    Swag.require(Utf8.contains(Errors.message(err), "document schema"))
}

// A failed positional value read leaves later fields recoverable through their offsets.
#test
{
    var payload = makeTagBinPayload()
    payload.name = "a longer TagBin name"
    let bytes = encodeTagBin(payload)
    let field = findTagBinV1Field(bytes.toSlice(), "name")
    var patched: Array!{u8}
    patched.add(bytes.toSlice())
    for i in 9
    {
        patched[field.seek + i] = 0xFF
    }

    patched[field.seek + 9] = 1

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    var error:   Swag.Error
    catch CoreTests.readAndDelete!{TagBinPayload, Serialization.Read.TagBin}(ref decoder, patched.toSlice()) into error
    Swag.require(error.value() != null)

    decoder.flags |= .IgnoreStructFieldError
    let decoded = expect decoder.readAll!{TagBinPayload}(patched.toSlice())
    defer Memory.delete(decoded)
    Swag.require(decoded.id == 17 and decoded.active and decoded.name.isEmpty())
    Swag.require(Slice.equals(decoded.counts.toSlice(), [-8, 0, 7, 42]))
    Swag.require(decoded.pair.x == -3 and decoded.pair.y == 11)
    Swag.require(assertCompressedBlob(decoded.blob))
    Swag.require(decoder.serializer.diag.fieldErrors == 1)
    Swag.require(decoder.serializer.diag.recoveredFields == 1)
    Swag.require(decoder.serializer.diag.droppedStreamFields == 0)
}

// A field stored without deflating still uses offsets relative to its own payload.
#test
{
    struct StoredNestedPayload
    {
        #[Serialization.Compress]
        pair: TagBinPair
        tail: u32
    }

    let payload = StoredNestedPayload{pair: {x: 41, y: -17}, tail: 73}
    var output:  ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.TagBin}
    encoder.serializer.compressionLevel = .NoCompression
    expect encoder.writeAll(ref output, payload)

    let bytes = output.moveToArray()
    let sizes = readTagBinCompressedSizes(bytes.toSlice(), "pair")
    Swag.require(sizes.compressed == sizes.uncompressed)

    for indexed in [false, true]
    {
        var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
        if indexed
        {
            decoder.serializer.ignoreElements.add("unused")
        }

        let decoded = expect decoder.readAll!{StoredNestedPayload}(bytes.toSlice())
        defer Memory.delete(decoded)
        Swag.require(decoded.pair.x == 41 and decoded.pair.y == -17 and decoded.tail == 73)
        Swag.require(decoder.serializer.diag.lostCount() == 0)
    }
}

// A length inside one field cannot consume the next field or leave trailing bytes before it.
#test
{
    let bytes = encodeTagBin(TagBinFieldBounds{label: "abc", marker: 53, check: 44})
    let field = findTagBinV1Field(bytes.toSlice(), "label")
    var damaged: Array!{u8}
    damaged.add(bytes.toSlice())

    for indexed in [false, true]
    {
        for length in [2_u8, 4]
        {
            damaged[field.seek] = length
            var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
            if indexed
            {
                decoder.serializer.ignoreElements.add("unused")
            }

            var error: Swag.Error
            catch CoreTests.readAndDelete!{TagBinFieldBounds, Serialization.Read.TagBin}(ref decoder, damaged.toSlice()) into error
            Swag.require(error.value() != null)

            decoder.flags |= .IgnoreStructFieldError
            let decoded = expect decoder.readAll!{TagBinFieldBounds}(damaged.toSlice())
            defer Memory.delete(decoded)
            Swag.require(decoded.label.isEmpty() and decoded.marker == 53 and decoded.check == 44)
            Swag.require(decoder.serializer.diag.fieldErrors == 1)
        }
    }
}

// A failed custom read can leave an opened field. Leaving the struct restores its enclosing view.
#test
{
    struct Stored
    {
        #[Serialization.Compress]
        value: u32
        tail:  u32
    }

    let bytes = encodeTagBin(Stored{value: 41, tail: 83})
    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    var failure: Swag.Error
    catch CoreTests.readAndDelete!{TagBinInterruptedField, Serialization.Read.TagBin}(ref decoder, bytes.toSlice()) into failure
    Swag.require(failure.value() is Errors.SerializationError)
    Swag.require(decoder.serializer.diag.corruptPayloads == 1)

    let decoded = expect decoder.readAll!{Stored}(bytes.toSlice())
    defer Memory.delete(decoded)
    Swag.require(decoded.value == 41 and decoded.tail == 83)
    Swag.require(decoder.serializer.diag.lostCount() == 0)
}

// A type the writer skips can share an offset with the next field in a positional section.
#test
{
    struct WithSkippedPointer
    {
        pointer: maybe *u32
        marker:  u8
    }

    let bytes   = encodeTagBin(WithSkippedPointer{marker: 71})
    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    let decoded = expect decoder.readAll!{WithSkippedPointer}(bytes.toSlice())
    defer Memory.delete(decoded)
    Swag.require(decoded.pointer == null and decoded.marker == 71)
}

// Indexed decoding keeps empty fields separate from the scalars at the same offsets.
#test
{
    struct Written
    {
        leading:  maybe *u32
        first:    u32
        middle:   maybe *u32
        second:   u32
        trailing: maybe *u32
    }

    struct Reordered
    {
        second:   u32
        trailing: maybe *u32
        middle:   maybe *u32
        first:    u32
        leading:  maybe *u32
    }

    let bytes    = encodeTagBin(Written{first: 41, second: 73})
    let leading  = findTagBinV1Field(bytes.toSlice(), "leading")
    let first    = findTagBinV1Field(bytes.toSlice(), "first")
    let middle   = findTagBinV1Field(bytes.toSlice(), "middle")
    let second   = findTagBinV1Field(bytes.toSlice(), "second")
    let trailing = findTagBinV1Field(bytes.toSlice(), "trailing")
    Swag.require(leading.seek == first.seek)
    Swag.require(middle.seek == second.seek and second.seek == first.seek + #sizeof(u32))
    Swag.require(trailing.seek == second.seek + #sizeof(u32))
    Swag.require(trailing.seek == first.seek + first.fatStartOffset)

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    for ignoreMiddle in [false, true]
    {
        if ignoreMiddle
        {
            decoder.serializer.ignoreElements.add("middle")
        }

        let decoded = expect decoder.readAll!{Reordered}(bytes.toSlice())
        defer Memory.delete(decoded)
        Swag.require(decoded.first == 41 and decoded.second == 73)
        Swag.require(decoded.leading == null and decoded.middle == null and decoded.trailing == null)
        Swag.require(decoder.serializer.diag.fieldErrors == 0)
        Swag.require(decoder.serializer.diag.droppedStreamFields == (ignoreMiddle ? 1 : 0))
        Swag.require(decoder.serializer.diag.lostCount() == (ignoreMiddle ? 1 : 0))
    }
}

// A scalar whose stream type crc resolves to nothing has no self-validating framing,
// so a strict decode refuses it rather than reading garbage; a tolerant one resets the
// field and says so in the diagnostics.
#test
{
    let payload = makeTagBinPayload()
    let bytes   = encodeTagBin(payload)
    let patched = corruptTagBinFieldType(bytes, "id", 0xDEADBEEF)

    var strictDecoder: Serialization.Decoder!{Serialization.Read.TagBin}
    var errstOutcome:  Swag.Error
    catch CoreTests.readAndDelete!{TagBinPayload, Serialization.Read.TagBin}(ref strictDecoder, patched.toSlice()) into errstOutcome
    let errst = errstOutcome.value()
    Swag.require(errst != null)

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    decoder.flags |= .IgnoreStructFieldError
    let decoded = expect decoder.readAll!{TagBinPayload}(patched.toSlice())
    defer Memory.delete(decoded)
    Swag.require(decoded.id == 0)
    Swag.require(decoded.name == "tagbin")
    Swag.require(assertCompressedBlob(decoded.blob))
    Swag.require(decoder.serializer.diag.unknownTypes >= 1)
    Swag.require(decoder.serializer.diag.fieldErrors >= 1)
}

#test
{
    let payload = makeTagBinPayload()
    let bytes   = encodeTagBin(payload)

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    decoder.serializer.ignoreElements.add("name")
    let decoded = expect decoder.readAll!{TagBinPayload}(bytes.toSlice())
    defer Memory.delete(decoded)
    Swag.require(decoded.id == 17)
    Swag.require(decoded.name.isNullOrEmpty())
    Swag.require(assertCompressedBlob(decoded.blob))
}

#test
{
    let legacy = TagBinLegacyPayload{
        removed: 100,
        value: 21,
        legacyName: -6,
        numbers: [4, 5, 6],
        single: 33}
    let bytes = encodeTagBin(legacy)

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    let decoded = expect decoder.readAll!{TagBinCurrentPayload}(bytes.toSlice())
    defer Memory.delete(decoded)
    Swag.require(decoded.renamed == -6)
    Swag.require(decoded.value == 21)
    Swag.require(decoded.numbers[0] == 4)
    Swag.require(decoded.numbers[1] == 5)
    Swag.require(decoded.numbers[2] == 6)
    Swag.require(decoded.single == 33)

    // The stream field 'removed' is data the current type no longer requests, and the
    // diagnostics say so.
    Swag.require(decoder.serializer.diag.droppedStreamFields == 1)
    Swag.require(decoder.serializer.diag.fieldErrors == 0)
    Swag.require(decoder.serializer.diag.lostCount() == 1)
}

// Three instances of one writer shape use the first, second, then first reader again.
#test
{
    struct WrittenRow
    {
        id:       u32
        delta:    s32
        ignored:  u32
        obsolete: u32
    }

    struct FirstReader
    {
        delta: s32
        added: u32 = 77

        #[Serialization.Key("id")]
        identity: u32
        ignored:  u32 = 91
    }

    struct SecondReader
    {
        obsolete: u32
        ignored:  u32  = 92
        added:    bool = true
        id:       u32

        #[Serialization.Key("delta")]
        shift: s32
    }

    struct Written
    {
        first:  WrittenRow
        middle: WrittenRow
        last:   WrittenRow
    }

    struct ReadBack
    {
        first:  FirstReader
        middle: SecondReader
        last:   FirstReader
    }

    let bytes = encodeTagBin(Written{
        first: {id: 11, delta: -7, ignored: 101, obsolete: 501},
        middle: {id: 22, delta: -8, ignored: 102, obsolete: 502},
        last: {id: 33, delta: -9, ignored: 103, obsolete: 503}})

    // The row headers have the same shape directory entry.
    var shapeIds: [3] u32
    var stream = ByteStream.openRead(bytes.toSlice())
    for key, index in ["first", "middle", "last"]
    {
        let field = findTagBinV1Field(bytes.toSlice(), key)
        stream.setPosition(field.seek + 3 * #sizeof(u32))
        shapeIds[index] = expect stream.readNative!{u32}()
    }

    Swag.require(shapeIds[0] != Serialization.Write.TagBinAdHocShape)
    Swag.require(shapeIds[0] == shapeIds[1] and shapeIds[1] == shapeIds[2])

    for ignoreStreamField in [false, true]
    {
        var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
        if ignoreStreamField
        {
            decoder.serializer.ignoreElements.add("ignored")
        }

        let decoded = expect decoder.readAll!{ReadBack}(bytes.toSlice())
        defer Memory.delete(decoded)
        Swag.require(decoded.first.identity == 11 and decoded.first.delta == -7 and decoded.first.added == 77)
        Swag.require(decoded.middle.id == 22 and decoded.middle.shift == -8 and decoded.middle.added)
        Swag.require(decoded.middle.obsolete == 502)
        Swag.require(decoded.last.identity == 33 and decoded.last.delta == -9 and decoded.last.added == 77)
        Swag.require(decoded.first.ignored == (ignoreStreamField ? 91 : 101))
        Swag.require(decoded.middle.ignored == (ignoreStreamField ? 92 : 102))
        Swag.require(decoded.last.ignored == (ignoreStreamField ? 91 : 103))

        let dropped = ignoreStreamField ? 5_u32 : 2_u32
        Swag.require(decoder.serializer.diag.droppedStreamFields == dropped)
        Swag.require(decoder.serializer.diag.lostCount() == dropped)
    }
}

#test
{
    let future = TagBinFuturePayload{value: 44}
    let bytes  = encodeTagBin(future)

    var strictDecoder: Serialization.Decoder!{Serialization.Read.TagBin}
    var errsvOutcome:  Swag.Error
    catch CoreTests.readAndDelete!{TagBinOlderPayload, Serialization.Read.TagBin}(ref strictDecoder, bytes.toSlice()) into errsvOutcome
    let errsv = errsvOutcome.value()
    Swag.require(errsv != null)

    var forwardDecoder: Serialization.Decoder!{Serialization.Read.TagBin}
    forwardDecoder.serializer.options.tryForward = true
    let forwardValue = expect forwardDecoder.readAll!{TagBinOlderPayload}(bytes.toSlice())
    defer Memory.delete(forwardValue)
    Swag.require(forwardValue.value == 44)
}

#test
{
    Reflection.registerType(#typeof(TagBinPayload))
    Reflection.registerType(#typeof(#type [3] u8))

    let payload = TagBinTypeInfoPayload{
        primitive: #typeof(s32),
        staticArray: #typeof(#type [3] u8),
        payload: #typeof(TagBinPayload)}
    let bytes = encodeTagBin(payload)

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    let decoded = expect decoder.readAll!{TagBinTypeInfoPayload}(bytes.toSlice())
    defer Memory.delete(decoded)
    Swag.require(decoded.primitive == s32)
    Swag.require(decoded.staticArray == #typeof(#type [3] u8))
    Swag.require(decoded.payload == TagBinPayload)
}

#test
{
    var concrete = TagBinInterfaceProbe{value: 32}
    concrete.label = "iface"

    let payload = TagBinInterfacePayload{
        score: cast(ITagBinScore, concrete),
        other: -11}

    Reflection.registerType(#typeof(TagBinInterfaceProbe))
    Reflection.registerType(#typeof(TagBinInterfacePayload))
    Swag.require(Reflection.hasInterface(#typeof(TagBinInterfaceProbe), ITagBinScore))
    Swag.require(payload.score!.score() == 37)

    let bytes = encodeTagBin(payload)

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    let decoded = expect decoder.readAll!{TagBinInterfacePayload}(bytes.toSlice())
    defer
    {
        releaseTagBinInterface(ref decoded.score)
        Memory.delete(decoded)
    }

    Swag.require(decoded.other == -11)
    let score = unwrap decoded.score
    Swag.require(score.score() == 37)
    Swag.require(score.labelText() == "iface")
}

#test
{
    var concrete = TagBinFailingInterfaceProbe{value: 23}
    let payload  = TagBinFailingInterfacePayload{value: cast(ITagBinFailingScore, concrete)}

    Reflection.registerType(#typeof(TagBinFailingInterfaceProbe))
    Reflection.registerType(#typeof(TagBinFailingInterfacePayload))

    let bytes = encodeTagBin(payload)
    g_TagBinFailedInterfaceDrops = 0

    var decoder:    Serialization.Decoder!{Serialization.Read.TagBin}
    var errOutcome: Swag.Error
    discard catch decoder.readAll!{TagBinFailingInterfacePayload}(bytes.toSlice()) into errOutcome
    let err = errOutcome.value()

    Swag.require(err != null)
    Swag.require(g_TagBinFailedInterfaceDrops == 1)
}

#test
{
    var earlier = TagBinEarlierInterfaceProbe{value: 11}
    var failing = TagBinFailingInterfaceProbe{value: 23}
    let payload = TagBinLaterFailurePayload{
        earlier: cast(ITagBinFailingScore, earlier),
        failing: cast(ITagBinFailingScore, failing)}

    Reflection.registerType(#typeof(TagBinEarlierInterfaceProbe))
    Reflection.registerType(#typeof(TagBinFailingInterfaceProbe))
    Reflection.registerType(#typeof(TagBinLaterFailurePayload))

    let bytes = encodeTagBin(payload)
    g_TagBinFailedInterfaceDrops = 0

    var decoder:    Serialization.Decoder!{Serialization.Read.TagBin}
    var errOutcome: Swag.Error
    discard catch decoder.readAll!{TagBinLaterFailurePayload}(bytes.toSlice()) into errOutcome
    let err = errOutcome.value()

    Swag.require(err != null)
    Swag.require(g_TagBinFailedInterfaceDrops == 2)
}

#test
{
    var concrete = TagBinInterfaceProbe{value: 41}
    concrete.label = "inferred"

    let payload = TagBinInterfacePayload{
        score: cast(ITagBinScore, concrete),
        other: 12}

    let bytes   = encodeTagBin(payload)
    let patched = corruptTagBinInterfaceObjectKey(bytes, "score", "core.test.unknown-type")

    var decoder:    Serialization.Decoder!{Serialization.Read.TagBin}
    var errOutcome: Swag.Error
    catch CoreTests.readAndDelete!{TagBinInterfacePayload, Serialization.Read.TagBin}(ref decoder, patched.toSlice()) into errOutcome
    let err = errOutcome.value()
    Swag.require(err != null)
    Swag.require(Utf8.contains(Errors.message(err), "cannot resolve interface object key"))
}

#test
{
    let payload = TagBinInterfacePayload{other: 19}
    let bytes   = encodeTagBin(payload)

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    let decoded = expect decoder.readAll!{TagBinInterfacePayload}(bytes.toSlice())
    defer Memory.delete(decoded)
    Swag.require(decoded.other == 19)

    let runtime = cast(*Swag.Interface, ref decoded.score)
    Swag.require(runtime.obj == null)
    Swag.require(runtime.itable == null)
}

#test
{
    var payload:  TagBinHookPayload
    let rawBytes: [4] u8 = [1, 3, 5, 7]

    payload.direct   = 20
    payload.remapped = 30
    payload.bytes.add(rawBytes)

    Reflection.registerType(#typeof(TagBinHookPayload))
    Swag.require(Reflection.hasInterface(#typeof(TagBinHookPayload), Serialization.ISerialize))
    let hookItf: Serialization.ISerialize = ref payload
    Swag.require(hookItf != null)

    let bytes = encodeTagBin(payload)

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    let decoded = expect decoder.readAll!{TagBinHookPayload}(bytes.toSlice())
    defer Memory.delete(decoded)
    Swag.require(decoded.direct == 21)
    Swag.require(decoded.remapped == 34)
    Swag.require(decoded.customEnum == .Off)
    Swag.require(decoded.bytes.count == 4)
    Swag.require(decoded.bytes[0] == 7)
    Swag.require(decoded.bytes[1] == 5)
    Swag.require(decoded.bytes[2] == 3)
    Swag.require(decoded.bytes[3] == 1)
    Swag.require(decoded.postReadSeen)
}

#test
{
    var payload: TagBinHookPayload
    payload.customEnum = .Precise

    Reflection.registerType(#typeof(TagBinHookPayload))
    let bytes = encodeTagBin(payload)

    var decoder:    Serialization.Decoder!{Serialization.Read.TagBin}
    var errOutcome: Swag.Error
    discard catch decoder.readAll!{TagBinHookPayload}(bytes.toSlice()) into errOutcome
    let err = errOutcome.value()
    Swag.require(err != null)
    Swag.require(Utf8.contains(Errors.message(err), "not a member of the requested enum"))
}

#test
{
    var source:        TagBinConversionSource
    let staticToArray: [3] s16 = [-7, 8, 19]
    let arrayToStatic: [3] s8  = [-2, 4, 9]
    let arrayToSingle: [2] s16 = [55, 66]

    source.small          = -123
    source.floating       = 1.5
    source.staticToStatic = [5, 6, 7]
    source.staticToArray  = staticToArray
    source.arrayToStatic.add(arrayToStatic)
    source.singleToStatic = 42
    source.singleToArray  = 12
    source.arrayToSingle.add(arrayToSingle)
    source.nested = {left: -5, right: 23}

    Reflection.registerType(#typeof(TagBinConversionSource))
    Swag.require(Reflection.typeFromCrc(#typeof(#type [3] u8).crc) == #typeof(#type [3] u8))

    let bytes = encodeTagBin(source)

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    let decoded = expect decoder.readAll!{TagBinConversionTarget}(bytes.toSlice())
    defer Memory.delete(decoded)
    Swag.require(decoded.small == -123)
    Swag.require(decoded.floating == 1.5)
    Swag.require(decoded.staticToStatic[0] == 5)
    Swag.require(decoded.staticToStatic[1] == 6)
    Swag.require(decoded.staticToStatic[2] == 7)
    Swag.require(decoded.staticToStatic[3] == 0)
    Swag.require(decoded.staticToStatic[4] == 0)
    Swag.require(Slice.equals(decoded.staticToArray.toSlice(), [-7, 8, 19]))
    Swag.require(decoded.arrayToStatic[0] == -2)
    Swag.require(decoded.arrayToStatic[1] == 4)
    Swag.require(decoded.arrayToStatic[2] == 9)
    Swag.require(decoded.arrayToStatic[3] == 0)
    Swag.require(decoded.singleToStatic[0] == 42)
    Swag.require(decoded.singleToStatic[1] == 0)
    Swag.require(decoded.singleToStatic[2] == 0)
    Swag.require(Slice.equals(decoded.singleToArray.toSlice(), [12_u32]))
    Swag.require(decoded.arrayToSingle == 55)
    Swag.require(decoded.nested.left == -5)
    Swag.require(decoded.nested.right == 23)
}

// An enum travels as its underlying type: widening that type between the write and the
// read is an ordinary native conversion, and renaming the enum costs nothing.
#test
{
    var source: TagBinEnumSource
    source.mode = .Precise
    source.tail = -9

    let bytes = encodeTagBin(source)

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    let decoded = expect decoder.readAll!{TagBinEnumTarget}(bytes.toSlice())
    defer Memory.delete(decoded)
    Swag.require(decoded.mode == .Precise)
    Swag.require(decoded.tail == -9)
}

// Raw enum arrays still reject values that are not declared by a closed enum.
#test
{
    var source: TagBinEnumArrays
    source.fixed = [.Off, .Fast, .Precise]
    source.values.add([TagBinModeU8.Off, .Fast, .Precise])
    source.records[0] = {mode: .Off, extra: [.Fast, .Precise]}
    source.records[1] = {mode: .Fast, extra: [.Off, .Precise]}
    source.recordValues.add(source.records)
    let bytes = encodeTagBin(source)

    for fieldName in ["fixed", "values", "records", "recordValues"]
    {
        var patched: Array!{u8}
        patched.add(bytes.toSlice())
        let field  = findTagBinV1Field(patched.toSlice(), fieldName)
        var reader = ByteStream.openRead(patched.toSlice())
        reader.setPosition(field.seek)
        Swag.require((expect reader.readNative!{u32}()) == Serialization.Write.TagBinSignature.Sequence)
        discard expect reader.readVarint()
        Swag.require((expect reader.readNative!{u32}()) == Serialization.Write.TagBinSignature.Raw)
        discard expect reader.readVarint()
        let valuesSeek = reader.position()

        var writer = ByteStream.openWrite(ref patched)
        writer.setPosition(valuesSeek + 1)
        writer.writeNative(0x7F_u8)

        var decoder:      Serialization.Decoder!{Serialization.Read.TagBin}
        var errorOutcome: Swag.Error
        catch CoreTests.readAndDelete!{TagBinEnumArrays, Serialization.Read.TagBin}(ref decoder, patched.toSlice()) into errorOutcome
        Swag.require(errorOutcome.value() != null)
    }
}

// TagBin rejects invalid Boolean representations in both scalar and raw-array payloads.
#test
{
    var source: TagBinBooleanPayload
    source.scalar = true
    source.values.add([true, false])
    source.records.add(TagBinFinalBoolean{true})
    let bytes = encodeTagBin(source)

    for fieldName in ["scalar", "values", "records"]
    {
        let patched = corruptTagBinBoolean(bytes, fieldName)
        var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
        var error:   Swag.Error
        discard catch decoder.readAll!{TagBinBooleanPayload}(patched.toSlice()) into error
        Swag.require(error.value() is Errors.SerializationError)
    }
}

func locateTagBinRawSequence(input: [..] const u8, fieldName: string)->{start: u64, body: u64, length: u64}
{
    let field  = findTagBinV1Field(input, fieldName)
    var stream = ByteStream.openRead(input)
    stream.setPosition(field.seek)
    Swag.require((expect stream.readNative!{u32}()) == Serialization.Write.TagBinSignature.Sequence)
    discard expect stream.readVarint()
    Swag.require((expect stream.readNative!{u32}()) == Serialization.Write.TagBinSignature.Raw)
    let length = expect stream.readVarint()
    return {start: field.seek, body: stream.position(), length: length}
}

func rejectTagBinRawLoad(input: [..] const u8, fieldName: string, elementType: typeinfo, destination: *u8, originalCount, retainedBytes: u64, message: string)
{
    let range = locateTagBinRawSequence(input, fieldName)
    Swag.require(retainedBytes <= range.length)
    var reader: Serialization.Read.TagBin
    expect reader.startRead(input)
    reader.stream.setPosition(range.start)
    var count = originalCount
    var outcome: Swag.Error
    discard catch reader.beginSequence(elementType, destination, ref count) into outcome
    let error = outcome.value()
    Swag.require(error is Errors.SerializationError and Errors.message(error) == message)
    Swag.check(count == originalCount)
    Swag.check(reader.stream.position() == range.body + retainedBytes)
}

// Rejected raw loads preserve the destination and count while consuming the retained bytes.
#test
{
    const Initial: [3] bool = [false, true, true]
    const BooleanError      = "serialized boolean is not 0 or 1"
    let before = cast([*] const u8, Initial.buffer)
    var source: TagBinBooleanPayload
    source.values.add([true, false])
    let invalid = corruptTagBinBoolean(encodeTagBin(source), "values")
    let input   = invalid.toSlice()

    // Compare storage, since a regression puts an invalid bool representation there.
    var fixed = Initial
    rejectTagBinRawLoad(input, "values", #typeof(bool), cast(*u8, ref fixed[0]), fixed.count, 2 * #sizeof(bool), BooleanError)
    Swag.check(Memory.compare(cast([*] const u8, fixed.buffer), before, #sizeof(Initial)) == 0)

    var short: [1] bool = [Initial[0]]
    rejectTagBinRawLoad(input, "values", #typeof(bool), cast(*u8, ref short[0]), short.count, #sizeof(short), BooleanError)
    Swag.check(Memory.compare(cast([*] const u8, short.buffer), before, #sizeof(short)) == 0)

    var dynamic: Array!{bool}
    dynamic.add(Initial)
    rejectTagBinRawLoad(input, "values", #typeof(dynamic), cast(*u8, ref dynamic), dynamic.count, 2 * #sizeof(bool), BooleanError)
    Swag.require(dynamic.count == Initial.count)
    Swag.check(Memory.compare(cast([*] const u8, dynamic.storage()), before, #sizeof(Initial)) == 0)

    const InitialModes: [4] TagBinModeU8 = [.Precise, .Fast, .Off, .Precise]
    var enumSource: TagBinEnumArrays
    enumSource.fixed = [.Off, .Fast, .Precise]
    let encoded = encodeTagBin(enumSource)
    var invalidEnum: Array!{u8}
    invalidEnum.add(encoded.toSlice())
    let enumRange = locateTagBinRawSequence(invalidEnum.toSlice(), "fixed")
    invalidEnum[enumRange.body + 1] = 0x7F
    var modes = InitialModes
    rejectTagBinRawLoad(invalidEnum.toSlice(),
                        "fixed",
                        #typeof(TagBinModeU8),
                        cast(*u8, ref modes[0]),
                        modes.count,
                        enumRange.length,
                        "serialized value is not a member of the requested enum")
    Swag.check(Memory.compare(cast([*] const u8, modes.buffer), cast([*] const u8, InitialModes.buffer), #sizeof(InitialModes)) == 0)
}

enum TagBinByteEnumRange: u8
{
    First  = 17
    Second = 18
    Third  = 19
    Last   = 20
    Alias  = 19
}

enum TagBinByteEnumSmallSet: u8
{
    Zero     = 0
    Forward  = 64
    Backward = 128
    Last     = 255
}

enum TagBinByteEnumLargeSet: u8
{
    Zero = 0
    A    = 63
    B    = 64
    C    = 127
    D    = 128
    E    = 191
    F    = 192
    Last = 255
}

struct TagBinByteEnumSequence!{E}
{
    values: Array!{E}
}

func checkTagBinByteEnumSequence!{E}(cases: [..] const E, invalid: u8)
{
    for length in [31_u64, 32, 33, 65]
    {
        var source: TagBinByteEnumSequence!{E}
        for index in length
        {
            source.values.add(cases[index % cases.count])
        }

        let input   = encodeTagBin(source)
        var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
        let decoded = expect decoder.readAll!{TagBinByteEnumSequence!{E}}(input.toSlice())
        Swag.require(Slice.equals(decoded.values.toSlice(), source.values.toSlice()))
        Memory.delete(decoded)

        let range = locateTagBinRawSequence(input.toSlice(), "values")
        for invalidIndex in [15_u64, length - 1]
        {
            var patched: Array!{u8}
            patched.add(input.toSlice())
            patched[range.body + invalidIndex] = invalid
            var error: Swag.Error
            discard catch CoreTests.readAndDelete!{TagBinByteEnumSequence!{E}, Serialization.Read.TagBin}(ref decoder, patched.toSlice()) into error
            Swag.require(error.value() is Errors.SerializationError)
            Swag.require(Errors.message(error.value()) == "serialized value is not a member of the requested enum")
        }
    }
}

// Closed byte enums validate exact membership around vector and scalar boundaries.
#test
{
    checkTagBinByteEnumSequence!{TagBinByteEnumRange}([.First, .Second, .Third, .Last, .Alias], 16)
    checkTagBinByteEnumSequence!{TagBinByteEnumSmallSet}([.Zero, .Forward, .Backward, .Last], 63)
    checkTagBinByteEnumSequence!{TagBinByteEnumLargeSet}([.Zero, .A, .B, .C, .D, .E, .F, .Last], 65)
}

#[Serialization.Final]
struct TagBinByteEnumRecord
{
    stamp: u64
    mode:  TagBinByteEnumSmallSet = .Zero
}

// A byte enum in a record uses the record's stride for membership validation.
#test
{
    struct Payload
    {
        rows: [33] TagBinByteEnumRecord
    }

    var source: Payload
    for ref row, index in source.rows
    {
        row.stamp = index * 257
        row.mode  = index & 1 ? .Forward : .Last
    }

    let input   = encodeTagBin(source)
    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    let decoded = expect decoder.readAll!{Payload}(input.toSlice())
    Swag.require(decoded.rows[32].stamp == 32 * 257 and decoded.rows[32].mode == .Last)
    Memory.delete(decoded)

    let range = locateTagBinRawSequence(input.toSlice(), "rows")
    var invalid: Array!{u8}
    invalid.add(input.toSlice())
    invalid[range.body + 32 * #sizeof(TagBinByteEnumRecord) + #offsetof(TagBinByteEnumRecord.mode)] = 127
    var error: Swag.Error
    discard catch CoreTests.readAndDelete!{Payload, Serialization.Read.TagBin}(ref decoder, invalid.toSlice()) into error
    Swag.require(error.value() is Errors.SerializationError)
    Swag.require(Errors.message(error.value()) == "serialized value is not a member of the requested enum")
}

enum TagBinTextLabel: string
{
    Ready = "ready"
    Done  = "done & checked"
}

#[Serialization.Final]
struct TagBinFinalLabel
{
    id:    u64
    label: TagBinTextLabel = .Ready
}

// A final record with a text enum writes its values through the structured array layout.
#test
{
    struct Payload
    {
        rows: Array!{TagBinFinalLabel}
        tail: u32
    }

    var source = Payload{tail: 77}
    source.rows.add([TagBinFinalLabel{12, .Done}, TagBinFinalLabel{23, .Ready}])
    let encoded = encodeTagBin(source)
    let input   = encoded.toSlice()
    let field   = findTagBinV1Field(input, "rows")
    var frame   = ByteStream.openRead(input)
    frame.setPosition(field.seek)
    Swag.require((expect frame.readNative!{u32}()) == Serialization.Write.TagBinSignature.Sequence)
    Swag.require((expect frame.readVarint()) == 2)
    Swag.require((expect frame.readNative!{u32}()) == Serialization.Write.TagBinSignature.UnRaw)

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    let decoded = expect decoder.readAll!{Payload}(input)
    defer Memory.delete(decoded)
    Swag.require(decoded.rows.count == 2 and decoded.tail == 77)
    Swag.require(decoded.rows[0].id == 12 and decoded.rows[0].label == .Done)
    Swag.require(decoded.rows[1].id == 23 and decoded.rows[1].label == .Ready)

    // A numeric raw sequence cannot be used to populate a struct with a text enum.
    var numeric: TagBinRawArrayPayload
    numeric.values.add([1_u32, 2, 3])
    let archive = encodeTagBin(numeric)
    let raw     = locateTagBinRawSequence(archive.toSlice(), "values")
    var direct: Serialization.Read.TagBin
    expect direct.startRead(archive.toSlice())
    direct.stream.setPosition(raw.start)
    var requested = 1_u64
    var target    = TagBinFinalLabel{91, .Done}
    var outcome: Swag.Error
    discard catch direct.beginSequence(#typeof(TagBinFinalLabel), cast(*u8, ref target), ref requested) into outcome
    let error = outcome.value()
    Swag.require(error is Errors.SerializationError)
    Swag.require(Errors.message(error) == "raw array element has no self-contained byte layout")
    Swag.require(requested == 1 and target.id == 91 and target.label == .Done)
}

struct TagBinRawNestedFields
{
    flags: [2][9] bool
    modes: [2][2] TagBinModeU8
}

#[Serialization.Final]
struct TagBinRawNestedRecord
{
    serial: u32
    fields: TagBinRawNestedFields
    marker: u64
}

// Nested raw arrays keep their bounds when the surrounding records have a wider stride.
#test
{
    struct Payload
    {
        records: [3] TagBinRawNestedRecord
        tail:    u32
    }

    var source: Payload
    for ref record, index in source.records
    {
        record.serial = cast(u32, 71 + index)
        record.marker = 0xDEAD_BEEF_F00D_9870_u64 + index
        for row in record.fields.flags.count
        {
            for column in record.fields.flags[row].count
            {
                record.fields.flags[row][column] = ((index + row + column) & 1) != 0
            }

            record.fields.modes[row][0] = row ? .Precise : .Off
            record.fields.modes[row][1] = index ? .Off : .Fast
        }
    }

    source.tail = 97
    let encoded = encodeTagBin(source)
    let range   = locateTagBinRawSequence(encoded.toSlice(), "records")
    Swag.require(range.length == #sizeof(source.records))
    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    let decoded = expect decoder.readAll!{Payload}(encoded.toSlice())
    defer Memory.delete(decoded)
    for ref record, index in source.records
    {
        let actual = ref decoded.records[index]
        Swag.require(actual.serial == record.serial and actual.marker == record.marker)
        for row in record.fields.flags.count
        {
            Swag.require(Slice.equals(actual.fields.flags[row], record.fields.flags[row]))
            Swag.require(Slice.equals(actual.fields.modes[row], record.fields.modes[row]))
        }
    }

    Swag.require(decoded.tail == 97)

    struct Corruption
    {
        offset:  u64
        value:   u8
        message: string
    }

    // Both corruptions are in the third record, in the second row of their nested array.
    const LastFields  = 2 * #sizeof(TagBinRawNestedRecord) + #offsetof(TagBinRawNestedRecord.fields)
    const BadFlag     = LastFields + #offsetof(TagBinRawNestedFields.flags) + 15 * #sizeof(bool)
    const BadMode     = LastFields + #offsetof(TagBinRawNestedFields.modes) + 3 * #sizeof(TagBinModeU8)
    const Corruptions = [Corruption{BadFlag, 2, "serialized boolean is not 0 or 1"},
                         Corruption{BadMode, 0x7F, "serialized value is not a member of the requested enum"}]
    var destination = source.records
    let storage     = Swag.makeSlice(cast([*] const u8, destination.buffer), #sizeof(destination))
    var snapshot: Array!{u8}
    snapshot.add(storage)
    for item in Corruptions
    {
        var invalid: Array!{u8}
        invalid.add(encoded.toSlice())
        invalid[range.body + item.offset] = item.value
        rejectTagBinRawLoad(invalid.toSlice(),
                            "records",
                            #typeof(TagBinRawNestedRecord),
                            cast(*u8, ref destination[0]),
                            destination.count,
                            range.length,
                            item.message)
        Swag.require(Slice.equals(storage, snapshot.toSlice()))
    }
}

// The stream version of a struct is visible from user code during the decode, which is
// what a deliberate data migration keys on.
#test
{
    var probe: TagBinVersionProbe
    probe.value = 3

    let bytes = encodeTagBin(probe)

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    let decoded = expect decoder.readAll!{TagBinVersionProbe}(bytes.toSlice())
    defer Memory.delete(decoded)
    Swag.require(decoded.value == 3)
    Swag.require(decoded.seenVersion == 5)
}

// Compressing the whole stream is a writer option: the header says so, and the decode
// is unchanged for the caller.
#test
{
    let payload = makeTagBinPayload()

    var buffer:  ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.TagBin}
    encoder.serializer.compressStream = true
    expect encoder.writeAll(ref buffer, payload)
    let bytes = buffer.toString()

    var stream = ByteStream.openRead(bytes.toSlice())
    discard expect stream.readNative!{u32}()
    Swag.require((expect stream.readNative!{u32}()) == cast(u32, Serialization.Write.TagBinVersion1))
    Swag.require((expect stream.readVarint()) == 0)
    Swag.require((expect stream.readNative!{u32}()) == 1)

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    let decoded = expect decoder.readAll!{TagBinPayload}(bytes.toSlice())
    defer Memory.delete(decoded)
    Swag.require(decoded.id == 17)
    Swag.require(decoded.name == "tagbin")
    Swag.require(Slice.equals(decoded.counts.toSlice(), [-8, 0, 7, 42]))
    Swag.require(assertCompressedBlob(decoded.blob))
}

// The value and shape flags of a version 1 stream are on-disk format, so their
// sizes and values are pinned.
#test
{
    Swag.require(#sizeof(Serialization.Write.TagBinValueFlags) == 1)
    Swag.require(cast(u8, Serialization.Write.TagBinValueFlags.None) == 1)
    Swag.require(cast(u8, Serialization.Write.TagBinValueFlags.Compressed) == 2)
    Swag.require(#sizeof(Serialization.Write.TagBinShapeFlags) == 1)
    Swag.require(cast(u8, Serialization.Write.TagBinShapeFlags.Zero) == 0)
    Swag.require(cast(u8, Serialization.Write.TagBinShapeFlags.Compressed) == 1)

    let payload = makeTagBinPayload()
    let bytes   = encodeTagBin(payload)
    Swag.require(findTagBinV1Field(bytes.toSlice(), "id").shapeFlags == 0)
    Swag.require(findTagBinV1Field(bytes.toSlice(), "blob").shapeFlags == 1)
}

// Version 1 has no meaning for unknown shape flags, so malformed bits are rejected.
#test
{
    let bytes   = encodeTagBin(makeTagBinPayload())
    let patched = corruptTagBinShapeFlags(bytes, "id", 2)

    var decoder:      Serialization.Decoder!{Serialization.Read.TagBin}
    var errorOutcome: Swag.Error
    catch CoreTests.readAndDelete!{TagBinPayload, Serialization.Read.TagBin}(ref decoder, patched.toSlice()) into errorOutcome
    Swag.require(errorOutcome.value() is Errors.SerializationError)
}

// Version 1 rejects header flags whose meaning it does not define.
#test
{
    let bytes   = encodeTagBin(makeTagBinPayload())
    let patched = corruptTagBinHeaderFlags(bytes, 2)

    var decoder:      Serialization.Decoder!{Serialization.Read.TagBin}
    var errorOutcome: Swag.Error
    catch CoreTests.readAndDelete!{TagBinPayload, Serialization.Read.TagBin}(ref decoder, patched.toSlice()) into errorOutcome
    Swag.require(errorOutcome.value() is Errors.SerializationError)
}

// A TagBin document rejects bytes after the body or either directory.
#test
{
    let payload = makeTagBinPayload()
    let bytes   = encodeTagBin(payload)

    var trailingInput: Array!{u8}
    trailingInput.add(cast([..] const u8, bytes))
    trailingInput.add(0xEE_u8)
    let bodyGap = insertTagBinBodyByteBeforeShapeDir(bytes)

    requireTagBinRejected(trailingInput.toSlice())
    requireTagBinRejected(bodyGap.toSlice())

    let compressed = encodeCompressedTagBin(payload)
    var trailingCompressed: Array!{u8}
    trailingCompressed.add(cast([..] const u8, compressed))
    trailingCompressed.add(0xEE_u8)
    requireTagBinRejected(trailingCompressed.toSlice())
}

// Ad-hoc value flags require the None bit and reject bits with no version 1 meaning.
#test
{
    var payload: TagBinHookPayload
    payload.direct = 42
    let bytes = encodeTagBin(payload)

    for flags in [0_u8, 2, 4, 5]
    {
        let patched = corruptTagBinAdHocFlags(bytes, "direct", flags)
        var decoder:      Serialization.Decoder!{Serialization.Read.TagBin}
        var errorOutcome: Swag.Error
        discard catch decoder.readAll!{TagBinHookPayload}(patched.toSlice()) into errorOutcome
        Swag.require(errorOutcome.value() is Errors.SerializationError)
    }
}

// Earlier experimental markers are rejected instead of being guessed from their layout.
#test
{
    let bytes = encodeTagBin(makeTagBinPayload())
    var patched: Array!{u8}
    patched.add(bytes.toSlice())

    var writer = ByteStream.openWrite(ref patched)
    writer.setPosition(#sizeof(u32))
    writer.writeNative(0xFAFAFAFA_u32)

    var decoder:    Serialization.Decoder!{Serialization.Read.TagBin}
    var errOutcome: Swag.Error
    catch CoreTests.readAndDelete!{TagBinPayload, Serialization.Read.TagBin}(ref decoder, patched.toSlice()) into errOutcome
    let err = errOutcome.value()
    Swag.require(err != null)
    Swag.require(Utf8.contains(Errors.message(err), "unsupported TagBin format version"))
}

// A stream with the wrong first four bytes is rejected before its version or body is read.
#test
{
    let bytes = encodeTagBin(makeTagBinPayload())
    var patched: Array!{u8}
    patched.add(bytes.toSlice())

    var writer = ByteStream.openWrite(ref patched)
    writer.setPosition(0)
    writer.writeNative(0_u32)

    var decoder:      Serialization.Decoder!{Serialization.Read.TagBin}
    var errorOutcome: Swag.Error
    catch CoreTests.readAndDelete!{TagBinPayload, Serialization.Read.TagBin}(ref decoder, patched.toSlice()) into errorOutcome
    let error = errorOutcome.value()
    Swag.require(error is Errors.SerializationError)
    Swag.require(Errors.message(error) == "invalid root signature")
}

// Field keys are compared as text. These two deliberately share one CRC32, so a
// hash-only format would silently conflate them.
#test
{
    const FirstKey  = "7MhoTAnbgQsL"
    const SecondKey = "6WMZ2VaaUabd"
    Swag.require(Hash.Crc32.compute(FirstKey) == Hash.Crc32.compute(SecondKey))

    let bytes = encodeTagBin(TagBinReadableKeyCollision{first: 1130, second: 1138})
    Swag.require(bytes.contains(FirstKey))
    Swag.require(bytes.contains(SecondKey))

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    let decoded = expect decoder.readAll!{TagBinReadableKeyCollision}(bytes.toSlice())
    defer Memory.delete(decoded)

    Swag.require(decoded.first == 1130)
    Swag.require(decoded.second == 1138)
}

// An indexed shaped stream cannot point two fields at the same payload bytes.
#test
{
    let bytes  = encodeTagBin(makeTagBinPayload())
    let first  = findTagBinV1Field(bytes.toSlice(), "id")
    let second = findTagBinV1Field(bytes.toSlice(), "name")

    var patched: Array!{u8}
    patched.add(bytes.toSlice())
    var reader = ByteStream.openRead(bytes.toSlice())
    reader.setPosition(first.fatEntrySeek)
    let duplicateOffset = expect reader.readNative!{u32}()
    var writer = ByteStream.openWrite(ref patched)
    writer.setPosition(second.fatEntrySeek)
    writer.writeNative(duplicateOffset)

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    decoder.serializer.ignoreElements.add("doesNotExist")
    var errorOutcome: Swag.Error
    catch CoreTests.readAndDelete!{TagBinPayload, Serialization.Read.TagBin}(
        ref decoder, patched.toSlice()) into errorOutcome
    Swag.require(errorOutcome.value() != null)
}

// The FAT may describe a different physical field order from the shape directory.
#test
{
    struct Fields
    {
        first:  u32
        middle: u32
        last:   u32
    }

    let values = Fields{first: 41, middle: 53, last: 83}
    let bytes  = encodeTagBin(values)
    let first  = findTagBinV1Field(bytes.toSlice(), "first")
    let last   = findTagBinV1Field(bytes.toSlice(), "last")
    var reader = ByteStream.openRead(bytes.toSlice())
    reader.setPosition(first.fatEntrySeek)
    let firstOffset = expect reader.readNative!{u32}()
    reader.setPosition(last.fatEntrySeek)
    let lastOffset = expect reader.readNative!{u32}()
    Swag.require(firstOffset < lastOffset)

    // Exchange both the payload words and their offsets, keeping each key's original value.
    var patched: Array!{u8}
    patched.add(bytes.toSlice())
    var writer = ByteStream.openWrite(ref patched)
    writer.setPosition(first.seek)
    writer.writeNative(values.last)
    writer.setPosition(last.seek)
    writer.writeNative(values.first)
    writer.setPosition(first.fatEntrySeek)
    writer.writeNative(lastOffset)
    writer.setPosition(last.fatEntrySeek)
    writer.writeNative(firstOffset)

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    decoder.serializer.ignoreElements.add("unused")
    let decoded = expect decoder.readAll!{Fields}(patched.toSlice())
    defer Memory.delete(decoded)
    Swag.require(decoded.first == values.first and
                 decoded.middle == values.middle and
                 decoded.last == values.last)
    Swag.require(decoder.serializer.diag.lostCount() == 0)
}

// Even an ignored native scalar needs payload bytes in a monotone FAT.
#test
{
    struct WithEmptyField
    {
        first:  maybe *u32
        second: u32
    }

    struct Scalars
    {
        first:  u32
        second: u32
    }

    // Both FAT offsets are zero. Changing the first field's type alone makes the range invalid.
    let bytes  = encodeTagBin(WithEmptyField{second: 73})
    let first  = findTagBinV1Field(bytes.toSlice(), "first")
    let second = findTagBinV1Field(bytes.toSlice(), "second")
    Swag.require(first.seek == second.seek and second.fatStartOffset == #sizeof(u32))

    var reader = ByteStream.openRead(bytes.toSlice())
    reader.setPosition(second.shapeTypeSeek)
    let nativeCrc = expect reader.readNative!{u32}()
    let damaged   = corruptTagBinFieldType(bytes, "first", nativeCrc)

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    decoder.serializer.ignoreElements.add("first")
    var outcome: Swag.Error
    catch CoreTests.readAndDelete!{Scalars, Serialization.Read.TagBin}(ref decoder, damaged.toSlice()) into outcome
    Swag.require(outcome.value() is Errors.SerializationError)
}

#test
{
    var payload: TagBinEmptyArray
    payload.values.resize(128)

    let bytes   = encodeTagBin(payload)
    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    let decoded = expect decoder.readAll!{TagBinEmptyArray}(bytes.toSlice())
    defer Memory.delete(decoded)

    Swag.require(decoded.values.count == 128)
}

func readTagBinCompressedSizes(bytes: [..] const u8, fieldName: string)->{ uncompressed: u64, compressed: u64 }
{
    let field  = findTagBinV1Field(bytes, fieldName)
    var stream = ByteStream.openRead(bytes)
    stream.setPosition(field.seek)

    var result: #returntype
    result.uncompressed = expect stream.readNative!{u64}()
    result.compressed   = expect stream.readNative!{u64}()
    return result
}

func corruptTagBinCompressedSizes(bytes: String, fieldName: string, uncompressed, compressed: u64)->Array!{u8}
{
    var result: #returntype
    result.add(bytes.toSlice())

    let field  = findTagBinV1Field(result.toSlice(), fieldName)
    var writer = ByteStream.openWrite(ref result)
    writer.setPosition(field.seek)
    writer.writeNative(uncompressed)
    writer.writeNative(compressed)
    return result
}

// A compressed run that claims more bytes than the stream holds is refused before
// anything is reserved for it.
#test
{
    let payload = makeTagBinPayload()
    let bytes   = encodeTagBin(payload)
    let sizes   = readTagBinCompressedSizes(bytes.toSlice(), "blob")
    let patched = corruptTagBinCompressedSizes(bytes, "blob", sizes.uncompressed, bytes.length + 1)

    var decoder:      Serialization.Decoder!{Serialization.Read.TagBin}
    var err24Outcome: Swag.Error
    catch CoreTests.readAndDelete!{TagBinPayload, Serialization.Read.TagBin}(ref decoder, patched.toSlice()) into err24Outcome
    let err24 = err24Outcome.value()
    Swag.require(err24 != null)
}

// The announced sizes must describe the payload truthfully: a lying uncompressed size
// is refused instead of decoding to something else than what was written.
#test
{
    let payload = makeTagBinPayload()
    let bytes   = encodeTagBin(payload)
    let sizes   = readTagBinCompressedSizes(bytes.toSlice(), "blob")
    let patched = corruptTagBinCompressedSizes(bytes, "blob", sizes.uncompressed + 1, sizes.compressed)

    var decoder:      Serialization.Decoder!{Serialization.Read.TagBin}
    var errszOutcome: Swag.Error
    catch CoreTests.readAndDelete!{TagBinPayload, Serialization.Read.TagBin}(ref decoder, patched.toSlice()) into errszOutcome
    let errsz = errszOutcome.value()
    Swag.require(errsz != null)
}

// A compressed field cannot announce an expansion beyond Deflate's format bound.
#test
{
    let payload = makeTagBinPayload()
    let bytes   = encodeTagBin(payload)
    let sizes   = readTagBinCompressedSizes(bytes.toSlice(), "blob")
    let patched = corruptTagBinCompressedSizes(bytes, "blob", Swag.U64.Max, sizes.compressed)

    var decoder:      Serialization.Decoder!{Serialization.Read.TagBin}
    var errorOutcome: Swag.Error
    catch CoreTests.readAndDelete!{TagBinPayload, Serialization.Read.TagBin}(ref decoder, patched.toSlice()) into errorOutcome
    Swag.require(errorOutcome.value() != null)
}

// A field whose header does not decode is skipped without unbalancing the element
// stack, so the fields around it still read back.
#test
{
    let payload = makeTagBinPayload()
    let bytes   = encodeTagBin(payload)
    let sizes   = readTagBinCompressedSizes(bytes.toSlice(), "blob")
    let patched = corruptTagBinCompressedSizes(bytes, "blob", sizes.uncompressed, bytes.length + 1)

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    decoder.flags |= .IgnoreStructFieldError

    let decoded = expect decoder.readAll!{TagBinPayload}(patched.toSlice())
    defer Memory.delete(decoded)
    Swag.require(decoded.id == 17)
    Swag.require(decoded.name == "tagbin")
    Swag.require(Slice.equals(decoded.counts.toSlice(), [-8, 0, 7, 42]))
    Swag.require(decoded.blob.isEmpty())
    Swag.require(decoder.serializer.diag.fieldErrors >= 1)
}

// A raw payload records its byte length, so a final struct whose layout drifted away
// from the stream is detected instead of silently misread: a strict decode refuses the
// stream, a tolerant one reports through the diagnostics.
#test
{
    let payload = makeTagBinPayload()
    let bytes   = encodeTagBin(payload)
    let patched = corruptTagBinRawLen(bytes, "finalPoint", 6)

    var strictDecoder: Serialization.Decoder!{Serialization.Read.TagBin}
    var errrlOutcome:  Swag.Error
    catch CoreTests.readAndDelete!{TagBinPayload, Serialization.Read.TagBin}(ref strictDecoder, patched.toSlice()) into errrlOutcome
    let errrl = errrlOutcome.value()
    Swag.require(errrl != null)

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    decoder.flags |= .IgnoreStructFieldError
    let decoded = expect decoder.readAll!{TagBinPayload}(patched.toSlice())
    defer Memory.delete(decoded)
    Swag.require(decoded.id == 17)
    Swag.require(decoded.name == "tagbin")
    Swag.require(Slice.equals(decoded.counts.toSlice(), [-8, 0, 7, 42]))
    Swag.require(decoder.serializer.diag.corruptPayloads >= 1)
}

// Direct reads apply the declared error policy to an incompletely consumed raw section.
#test
{
    var output:  ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.TagBin}
    let writer:  Serialization.IEncoder = ref encoder
    expect writer.start(ref output)
    expect writer.beginSection(.Raw)
    writer.writeU8(11)
    writer.writeU8(42)
    expect writer.endSection()
    expect writer.end()
    let bytes = output.moveToArray()

    for tolerant in [false, true]
    {
        var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
        if tolerant
        {
            decoder.flags |= .IgnoreStructFieldError
        }

        let reader: Serialization.IDecoder = ref decoder
        expect reader.start(bytes.toSlice())
        expect reader.beginSection(.Raw)
        let first = expect reader.readU8()
        expect reader.endSection()
        Swag.require(first == 11 and decoder.serializer.diag.corruptPayloads == 1)

        var outcome: Swag.Error
        catch reader.end() into outcome
        if tolerant
        {
            Swag.require(outcome.isEmpty())
        }
        else
        {
            Swag.require(outcome.value() is Errors.SerializationError)
        }

        expect reader.start(bytes.toSlice())
        expect reader.beginSection(.Raw)
        let firstOnRetry  = expect reader.readU8()
        let secondOnRetry = expect reader.readU8()
        expect reader.endSection()
        expect reader.end()
        Swag.require(firstOnRetry == 11 and secondOnRetry == 42)
        Swag.require(decoder.serializer.diag.corruptPayloads == 0)
    }
}

// A sequence count is validated against the bytes that remain, and a raw payload
// against its written byte length, before any allocation happens.
#test
{
    let payload = makeTagBinPayload()
    let bytes   = encodeTagBin(payload)

    var patched: Array!{u8}
    patched.add(bytes.toSlice())
    let field  = findTagBinV1Field(patched.toSlice(), "counts")
    var writer = ByteStream.openWrite(ref patched)
    writer.setPosition(field.seek + #sizeof(u32))
    writer.writeNative(0x7F_u8)

    var decoder:      Serialization.Decoder!{Serialization.Read.TagBin}
    var errsqOutcome: Swag.Error
    catch CoreTests.readAndDelete!{TagBinPayload, Serialization.Read.TagBin}(ref decoder, patched.toSlice()) into errsqOutcome
    let errsq = errsqOutcome.value()
    Swag.require(errsq != null)
}

// A failed raw array growth leaves the caller-owned array header and allocation intact.
#test
{
    var source: TagBinRawArrayPayload
    const SourceValues: [6] u32 = [10, 20, 30, 40, 50, 60]
    source.values.add(SourceValues)

    var bytes = encodeTagBin(source)
    var probe:  TagBinArrayReallocProbe
    var target: TagBinRawArrayPayload
    target.values.allocator = ref probe
    target.values.add([1_u32, 2, 3])
    let oldCount    = target.values.count
    let oldCapacity = target.values.capacity
    probe.rejectGrowth = true

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    let reader:  Serialization.IDecoder = ref decoder
    let failed = Swag.catchPanic(func|reader, ref bytes, ref target|()
    {
        expect reader.start(bytes.toSlice())
        expect reader.read(ref target, #typeof(target))
        expect reader.end()
    })

    Swag.require(failed.raised)
    Swag.require(target.values.count == oldCount and target.values.capacity == oldCapacity)
    Swag.require(target.values[0] == 1 and target.values[1] == 2 and target.values[2] == 3)
    Swag.require(probe.oldSize == oldCapacity * #sizeof(u32))
}

// A string length beyond the remaining bytes is refused before reserving anything.
#test
{
    var payload: TagBinLongText
    for 200
    {
        payload.name += "x"
    }

    let bytes = encodeTagBin(payload)

    var patched: Array!{u8}
    patched.add(bytes.toSlice())
    let field  = findTagBinV1Field(patched.toSlice(), "name")
    var writer = ByteStream.openWrite(ref patched)
    writer.setPosition(field.seek)
    writer.writeNative(0xFF_u8)
    writer.writeNative(0x7F_u8)

    var decoder:      Serialization.Decoder!{Serialization.Read.TagBin}
    var errlnOutcome: Swag.Error
    catch CoreTests.readAndDelete!{TagBinLongText, Serialization.Read.TagBin}(ref decoder, patched.toSlice()) into errlnOutcome
    let errln = errlnOutcome.value()
    Swag.require(errln != null)
}

// Valid string lengths on both sides of the one-byte LEB128 limit round-trip unchanged.
#test
{
    const Lengths: [2] u32 = [127, 128]
    for length in Lengths
    {
        var payload: TagBinLongText
        for length
        {
            payload.name += "x"
        }

        let bytes   = encodeTagBin(payload)
        var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
        let decoded = expect decoder.readAll!{TagBinLongText}(bytes.toSlice())
        defer Memory.delete(decoded)
        Swag.require(decoded.name.count == length)
        Swag.require(decoded.name == payload.name)
        Swag.require(decoded.name.capacity > length and decoded.name.buffer![length] == 0)
    }
}

// Unsigned LEB128 uses one byte for 127 and spills to a second byte at 128.
#test
{
    var writer: Serialization.Write.TagBin
    var output: ConcatBuffer
    writer.writeVarintTo(ref output, 127)
    writer.writeVarintTo(ref output, 128)

    const Expected: [3] u8 = [0x7F, 0x80, 0x01]
    Swag.require(Slice.equals(unwrap output.toSlice(), Expected))
}

// A fat offset near U64.Max is rejected without wrapping the computed table end.
#test
{
    let payload = makeTagBinPayload()
    let bytes   = encodeTagBin(payload)
    let patched = corruptTagBinRootFatSeek(bytes, Swag.U64.Max)

    var decoder:      Serialization.Decoder!{Serialization.Read.TagBin}
    var errorOutcome: Swag.Error
    catch CoreTests.readAndDelete!{TagBinPayload, Serialization.Read.TagBin}(ref decoder, patched.toSlice()) into errorOutcome
    Swag.require(errorOutcome.value() != null)
}

// An indexed shaped field offset cannot point into the fat table itself.
#test
{
    let payload = makeTagBinPayload()
    let bytes   = encodeTagBin(payload)
    let field   = findTagBinV1Field(bytes.toSlice(), "id")
    let patched = corruptTagBinFieldOffset(bytes, "id", field.fatStartOffset)

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    decoder.serializer.ignoreElements.add("name")
    var errorOutcome: Swag.Error
    catch CoreTests.readAndDelete!{TagBinPayload, Serialization.Read.TagBin}(ref decoder, patched.toSlice()) into errorOutcome
    Swag.require(errorOutcome.value() != null)
}
