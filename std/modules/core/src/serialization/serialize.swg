#global export
#global namespace Serialization

using Swag

// Defines the version number written with a serialized struct.
#[AttrUsage(AttributeUsage.Struct)]
attr Version(v: u32)

// Defines the stable, human-readable wire name of a field.
//
// A field without this attribute uses its source name.
#[AttrUsage(AttributeUsage.StructVariable)]
attr Key(name: string)

// Defines the stable, human-readable wire identity of a serialized struct type.
//
// A concrete struct stored through an interface always needs this attribute so its
// identity does not depend on a Swag type or module name.
#[AttrUsage(AttributeUsage.Struct)]
attr TypeKey(name: string)

// Defines the stable UUID identity used by TagBin for a record type.
//
// Keep this value unchanged when the Swag type or module is renamed.
#[AttrUsage(AttributeUsage.Struct)]
attr TagBinTypeId(value: string)

// Defines the stable numeric identity used by TagBin for a serialized field.
//
// Field IDs are nonzero and unique within their containing struct.
#[AttrUsage(AttributeUsage.StructVariable)]
attr TagBinFieldId(value: u32)

// Marks the single sidecar field that retains TagBin fields unknown to this schema.
//
// The field type must be Array!{Serialization.UnknownField} and is excluded from the wire schema.
#[AttrUsage(AttributeUsage.StructVariable)]
attr TagBinUnknownFields()

// Excludes a struct or field from serialization.
#[AttrUsage(AttributeUsage.Struct | AttributeUsage.StructVariable)]
attr NoSerialize()

// Compresses the serialized payload of a struct or field.
#[AttrUsage(AttributeUsage.Struct | AttributeUsage.StructVariable)]
attr Compress()

// Lets a struct take over part or all of its own serialization.
//
// A struct that implements it is asked first: returning false from a method hands the work
// back to the reflected field-by-field path.
interface ISerialize
{
    // Reads the whole value from `decoder` and returns true, or returns false to have the decoder read it field by field.
    mtd read(decoder: IDecoder)->bool fail
        where ends decoder

    // Writes the whole value to `encoder` and returns true, or returns false to have the encoder write it field by field.
    mtd write(encoder: IEncoder)->bool fail
        where ends encoder
        where ends any ConcatBuffer.firstBucket

    // Reads the field `type` into `data` and returns true, or returns false to have the decoder read it.
    mtd readElement(type: TypeValue, data: maybe *void, decoder: IDecoder)->bool fail
        where ends data
        where ends decoder

    // Writes the field `type` from `data` and returns true, or returns false to have the encoder write it.
    mtd writeElement(type: TypeValue, data: maybe *const void, encoder: IEncoder)->bool fail
        where ends encoder

    // Runs after the decoder has read every field of the value at `data`, so derived state can be rebuilt.
    mtd postRead(data: maybe *void, decoder: IDecoder) fail
}

// Drives a read or a write through one code path, so a single function can both save and load a value.
//
// ```swag
// func serializeSettings(serializer: *Serialization.Serializer, settings: *Settings) fail
// {
//     try serializer.beginSection()
//     try serializer.serialize("width", ref settings.width)
//     try serializer.serialize("height", ref settings.height)
//     try serializer.endSection()
// }
// ```
struct Serializer
{
    // Which direction the serializer runs in. Established by 'startWrite' or 'startRead'.
    public readonly isWrite: bool

    // The backend the serializer drives. It is chosen by 'startWrite' and 'startRead', which
    // also pair it with the matching 'end'.

    internal
    {
        encode:      maybe IEncoder     // Encoder used while writing.
        decode:      maybe IDecoder     // Decoder used while reading.
        named:       maybe *Value       // Borrowed map used by the TagBin migration pilot.
        namedFailed: bool
        namedEncode: maybe TagBin.NamedValueEncoder
        namedDecode: maybe TagBin.NamedValueDecoder
    }
}

impl Serializer
{
    // Returns whether the serializer writes.
    #[Swag.Inline]
    mtd isWriting()->bool => .isWrite

    // Returns whether the serializer reads.
    #[Swag.Inline]
    mtd isReading()->bool => not .isWrite

    // Starts writing to `output` through `encoder`.
    mtd startWrite(encoder: IEncoder, output: *ConcatBuffer) fail
        where .encode keeps encoder
        where encoder keeps output
        where ends encoder
        where ends .encode
    {
        .named   = null
        .encode  = encoder
        .isWrite = true
        try .encode.start(output)
    }

    // Starts reading the borrowed `input` through `decoder`.
    mtd startRead(decoder: IDecoder, input: [..] const u8) fail
        where .decode keeps decoder
        where decoder keeps input
        where ends decoder
        where ends .decode
    {
        .named   = null
        .decode  = decoder
        .isWrite = false
        try .decode.start(input)
    }

    // Starts a single named section over a borrowed TagBin map.
    //
    // A write replaces `fields` with an empty map. A read leaves absent fields unchanged.
    // Optional substitution callbacks are borrowed until [[Core.Serialization.Serializer.end]].
    mtd startNamed(fields: *Value, writing: bool, encode: maybe TagBin.NamedValueEncoder = null, decode: maybe TagBin.NamedValueDecoder = null) fail
        where .named keeps fields
        where .namedDecode keeps decode
        where .namedEncode keeps encode
        where ends fields
    {
        if writing
        {
            deref fields = Value.map()
        }
        else if fields.valueKind() != .Map
        {
            fail Core.Errors.SerializationError{"named serialization requires a map"}
        }

        .named       = fields
        .namedFailed = false
        .namedEncode = encode
        .namedDecode = decode
        .isWrite     = writing
    }

    // Finishes the write or the read.
    mtd end() fail
        where ends .encode
        where ends any ConcatBuffer.firstBucket
    {
        if .named
        {
            .named       = null
            .namedEncode = null
            .namedDecode = null
            if .namedFailed
            {
                fail Core.Errors.SerializationError{"named serialization could not process every field"}
            }

            return
        }

        if .isWrite
        {
            try .encode!.end()
        }
        else
        {
            try .decode!.end()
        }
    }

    // Opens a section of kind `kind`.
    mtd beginSection(kind = SectionKind.Unordered) fail
        where ends .decode
        where ends .encode
        where ends any ConcatBuffer.firstBucket
    {
        if .named
        {
            if kind != .Unordered
            {
                .namedFailed = true
                fail Core.Errors.SerializationError{"named serialization requires an unordered section"}
            }

            return
        }

        if .isWrite
        {
            try .encode!.beginSection(kind)
        }
        else
        {
            try .decode!.beginSection(kind)
        }
    }

    // Closes the current section.
    mtd endSection() fail
        where ends .decode
        where ends .encode
        where ends any ConcatBuffer.firstBucket
    {
        if .named
        {
            return
        }

        if .isWrite
        {
            try .encode!.endSection()
        }
        else
        {
            try .decode!.endSection()
        }
    }

    // Writes `res` as the field `name`, or reads that field into `res`.
    //
    // `crc` identifies the field on the wire. When reading, a field the input does not contain
    // leaves `res` unchanged.
    #[Swag.Optimize(false)]
    mtd serialize!{MT}(name: string, crc: u32, res: *MT) fail
    {
        if .named
        {
            try .serializeNamed(name, #typeof(MT), res)
            return
        }

        with var value: Swag.TypeValue
        {
            .name        = name
            .crc         = crc
            .pointedType = #typeof(MT)
        }

        if .isWrite
        {
            let encode = unwrap .encode
            try encode.beginField(value)
            defer #nofail try encode.endField(value)

            #static switch MT
            {
            case s8:        encode.writeS8(deref res)
            case s16:       encode.writeS16(deref res)
            case s32:       encode.writeS32(deref res)
            case s64:       encode.writeS64(deref res)
            case u8:        encode.writeU8(deref res)
            case u16:       encode.writeU16(deref res)
            case u32, rune: encode.writeU32(deref res)
            case u64:       encode.writeU64(deref res)
            case bool:      encode.writeBool(deref res)
            case f32:       encode.writeF32(deref res)
            case f64:       encode.writeF64(deref res)
            default:        try encode.write(res, #typeof(MT))
            }
        }
        else
        {
            let decode = unwrap .decode
            if not (try decode.beginField(value))
            {
                return
            }

            defer #nofail try decode.endField(value)

            #static switch MT
            {
            case s8:        deref res = try decode.readS8()
            case s16:       deref res = try decode.readS16()
            case s32:       deref res = try decode.readS32()
            case s64:       deref res = try decode.readS64()
            case u8:        deref res = try decode.readU8()
            case u16:       deref res = try decode.readU16()
            case u32, rune: deref res = try decode.readU32()
            case u64:       deref res = try decode.readU64()
            case bool:      deref res = try decode.readBool()
            case f32:       deref res = try decode.readF32()
            case f64:       deref res = try decode.readF64()
            default:        try decode.read(res, #typeof(MT))
            }
        }
    }

    // Serializes `res` as the field `name`, identified by the CRC-32 of `name`.
    #[Swag.Mixin]
    mtd serialize!{MT}(name: string, res: *MT) fail
    {
        try .serialize(name, Hash.Crc32.compute(name), res)
    }
}
