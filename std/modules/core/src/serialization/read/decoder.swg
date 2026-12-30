#global export
#global namespace Serialization

using Swag, Core.Errors

// Checks a decoded Boolean or closed enum. Values of any other type always pass.
private func validateDecodedScalar(type: maybe typeinfo, data: [*] const void) fail
{
    if Reflection.isBool(type)
    {
        if deref cast(*const u8, data) > 1
        {
            fail SerializationError{"serialized boolean is not 0 or 1"}
        }

        return
    }

    if not Reflection.isEnum(type) or
       Reflection.hasAttribute(type, EnumFlags) or
       Reflection.hasAttribute(type, Incomplete)
    {
        return
    }

    if not Reflection.hasDeclaredValue(type, data)
    {
        fail SerializationError{"serialized value is not a member of the requested enum"}
    }
}

// Checks the Booleans and closed enums anywhere inside a value filled outside the regular field path.
private func validateDecodedValue(dataType: maybe typeinfo, data: [*] const u8) fail
{
    if not dataType
    {
        return
    }

    let type = Reflection.resolveAliases(dataType)
    try validateDecodedScalar(type, data)

    let elementType = Reflection.dynamicArrayElementType(type)
    if elementType
    {
        let array = cast(*const Array!{u8}, data)
        if array.count
        {
            try validateDecodedItems(elementType, unwrap array.buffer, array.count)
        }
    }
    else if Reflection.isStaticArray(type)
    {
        let arrayType = assume cast(*const TypeInfoArray, type)
        try validateDecodedItems(arrayType.pointedType, data, arrayType.count)
    }
    else if Reflection.isStruct(type) and type != String
    {
        let structType = assume cast(*const TypeInfoStruct, type)
        for ref field in structType.fields where field.pointedType() and not isExcludedField(field)
        {
            try validateDecodedValue(field.pointedType(), data + field.offset)
        }
    }
}

private func validateDecodedItems(elementType: typeinfo, items: [*] const u8, count: u64) fail
{
    for index in count
    {
        try validateDecodedValue(elementType, items + index * elementType.sizeof)
    }
}

// Holds the document that a decoder reads, which is the only view of it that the decoder keeps.
struct DocumentSource
{
    internal
    {
        stream: ByteStream     // Input cursor.
        input:  maybe [..] const u8     // The bytes of the stream, for a decoder that reads them directly.
    }
}

// Reads serialized values, as seen from [[Core.Serialization.ISerialize]] and [[Core.Serialization.Serializer]].
interface IDecoder
{
    // Returns the version of the struct being read, or zero when the format records none.
    mtd version()->u32

    // Returns whether the format is textual, such as JSON, rather than binary.
    mtd isTextual()->bool

    // Starts reading `input`, which stays borrowed until [[Core.Serialization.IDecoder.end]].
    mtd start(input: [..] const u8) fail
        where me keeps input
        where ends me

    // Finishes reading the document and applies the decoder's error policy.
    mtd end() fail

    // Opens the field `val` and returns whether the input contains it.
    mtd beginField(val: Swag.TypeValue)->bool fail
        where ends me
        where ends any Array!{UnknownField}.buffer

    // Closes a field that [[Core.Serialization.IDecoder.beginField]] opened.
    mtd endField(val: Swag.TypeValue) fail
        where ends me

    // Opens a section of kind `kind`.
    mtd beginSection(kind: SectionKind) fail
        where me keeps me
        where ends me

    // Closes the current section.
    mtd endSection() fail
        where ends me

    // Reads one value of type `dataType` into `data`.
    #[Swag.NeedsTrust("nothing says that the address shows a value of the type that the description states")]
    mtd read(data: *void, dataType: typeinfo) fail
        where me keeps me
        where ends me
        where ends data
        where ends any Array!{UnknownField}

    // Reads `count` bytes into a new block and returns it, or null when `count` is zero.
    //
    // The caller owns the block and releases it with `Memory.free(block, count)`.
    mtd readBufferU8(count: u64)->maybe *u8 fail
        where ends me

    // Reads a `bool`.
    mtd readBool()->bool fail
        where ends me

    // Reads an `s8`.
    mtd readS8()->s8 fail
        where ends me

    // Reads an `s16`.
    mtd readS16()->s16 fail
        where ends me

    // Reads an `s32`.
    mtd readS32()->s32 fail
        where ends me

    // Reads an `s64`.
    mtd readS64()->s64 fail
        where ends me

    // Reads a `u8`.
    mtd readU8()->u8 fail
        where ends me

    // Reads a `u16`.
    mtd readU16()->u16 fail
        where ends me

    // Reads a `u32`.
    mtd readU32()->u32 fail
        where ends me

    // Reads a `u64`.
    mtd readU64()->u64 fail
        where ends me

    // Reads an `f32`.
    mtd readF32()->f32 fail
        where ends me

    // Reads an `f64`.
    mtd readF64()->f64 fail
        where ends me

    // Reads a string and returns an owned copy.
    mtd readString()->String fail
        where ends me
}

// Relaxes how a [[Core.Serialization.Decoder]] treats input that does not decode.
#[Swag.EnumFlags]
enum DecoderFlags
{
    None = 0     // No optional decoding behavior.
    // A malformed field resets to its type default. A required string enum keeps its previous
    // value. If neither recovery is available, the field error propagates.
    IgnoreStructFieldError
}

// Save and restore only the descriptor of a required string enum. Its text belongs to the
// original value and the snapshot is used exclusively to restore the same field.
private func isStringEnum(type: typeinfo)->bool
{
    let enumType = Reflection.resolveAliases(type)
    return Reflection.isEnum(enumType) and Reflection.isString(Reflection.enumUnderlyingType(enumType))
}

private func restoreFailedField(data: [*] u8, type: maybe typeinfo, savedEnum: maybe [*] const u8)->bool
{
    if savedEnum
    {
        Memory.copy(data, savedEnum, #sizeof(string))
        return true
    }

    if not Reflection.canDefaultInit(type)
    {
        return false
    }

    Reflection.reset(data, type)
    return true
}

private struct DecodedInterfaceAllocation
{
    ptr:  *void
    type: typeinfo
}

// One recently used struct plan. Plans never move once built.
private struct DecoderPlanSlot
{
    structType: maybe *const TypeInfoStruct
    plan:       maybe *const Plan
}

// Decodes reflected Swag values through a format backend such as [[Core.Serialization.Read.TagBin]] or [[Core.Serialization.Read.Json]].
//
// [[Core.Serialization.Decoder.readAll]] returns a new value that the caller releases:
//
// ```swag
// using Core.Serialization
//
// let bytes   = try File.readAllBytes(fileName)
// var decoder: Decoder!{Read.TagBin}
// let value   = try decoder.readAll!{MyStruct}(bytes.toSlice())
// defer Memory.delete(value)
// ```
struct Decoder!{T}
{
    public
    {
        serializer: T     // Format backend.
        flags:      DecoderFlags = None     // Optional decoding behavior.
    }

    internal
    {
        readAllAllocations:      Array!{DecodedInterfaceAllocation}
        trackReadAllAllocations: bool
        planSlots: [16] DecoderPlanSlot     // Recent plans, by struct type address.
    }
}

impl Decoder
{
    #[Swag.Inline]
    private mtd endStructField(value: TypeValue) fail
    {
        #static if T == Read.Xml
        {
            if .flags & .IgnoreStructFieldError
            {
                try .serializer.endElementPermissive(value)
                return
            }
        }

        try .serializer.endElement(value)
    }

    // Reads a framed type value into caller-owned storage described by its runtime type.
    #[Swag.NeedsTrust("nothing says that the address shows a value of the type that the description states")]
    mtd readTypeValue(typedVal: TypeValue, data: maybe [*] void) fail
        where ends data
        where data apart from typedVal
        where me apart from data
        where ends me
        where ends any Array!{UnknownField}
    {
        if not typedVal.pointedType
        {
            fail SerializationError{"missing type value pointed type"}
        }

        if not data
        {
            fail SerializationError{"missing data for type value"}
        }

        let found = try .serializer.beginElement(typedVal)
        scope
        {
            defer #fail catch .serializer.endElement(typedVal)
            if not found
            {
                fail SerializationError{"serialized type value is missing"}
            }

            try .readTypedContent(data, typedVal.pointedType)
        }

        try .serializer.endElement(typedVal)
    }

    // Returns the plan of `structType`, without the shared table and its lock for a recent type.
    private mtd cachedPlanFor(structType: *const TypeInfoStruct)->*const Plan fail
    {
        let address = cast(u64, structType)
        let slot    = ref .planSlots[((address >> 4) ^ (address >> 10)) % (.planSlots).count]
        if slot.structType == structType
        {
            return unwrap slot.plan
        }

        let plan = try planFor(structType)
        slot.structType = structType
        slot.plan       = plan
        return plan
    }

    // Reads the fields of a struct without recovery. A field error propagates unchanged, so the
    // common path needs no error handler around each field.
    private mtd readStructFields(plan: *const Plan, data: [*] u8, itf: maybe ISerialize) fail
    {
        // JSON resolves the properties of the object once, then finds each field by its index.
        #static if T == Read.Json
        {
            .serializer.matchPlanFields(plan)
        }

        let idecoder: IDecoder = me
        for ref field, index in plan.fields
        {
            let fieldType = field.value.pointedType
            let fieldData = data + field.value.offset
            if itf and (try itf.readElement(field.value, fieldData, idecoder))
            {
                try validateDecodedValue(fieldType, fieldData)
                continue
            }

            #static if T == Read.Json
            {
                // A JSON property needs no closing, even after a failure.
                if try .serializer.beginPlanField(index)
                {
                    try .readTypedContent(fieldData, fieldType)
                }
            }
            else
            {
                if try .serializer.beginElement(field.value)
                {
                    defer #fail catch .endStructField(field.value)
                    try .readTypedContent(fieldData, fieldType)
                }

                try .endStructField(field.value)
            }
        }
    }

    // Reads the fields of a struct for [[DecoderFlags.IgnoreStructFieldError]]: a field that fails
    // goes back to its default value, and the others are still read.
    private mtd readStructFieldsPermissive(plan: *const Plan, data: [*] u8, itf: maybe ISerialize) fail
    {
        let idecoder: IDecoder = me
        for ref field in plan.fields
        {
            let fieldType = field.value.pointedType
            let fieldData = data + field.value.offset

            // A string enum has no default value, so it goes back to what the caller put there.
            var enumStorage: [#sizeof(string)] u8
            var savedEnum:   maybe [*] const u8
            if fieldType and
               (fieldType.flags & TypeInfoFlags.RequiresExplicitInit) and
               isStringEnum(fieldType)
            {
                Memory.copy(enumStorage.buffer, fieldData, enumStorage.count)
                savedEnum = enumStorage.buffer
            }

            if itf and (try itf.readElement(field.value, fieldData, idecoder))
            {
                catch validateDecodedValue(fieldType, fieldData) as e
                {
                    if not restoreFailedField(fieldData, fieldType, savedEnum)
                    {
                        fail e
                    }
                }

                continue
            }

            // A failed beginElement has already unwound itself. Pair it with endElement only after
            // it has returned successfully.
            var failure: Swag.Error
            let found = catch .serializer.beginElement(field.value) into failure orelse false
            if not failure.isEmpty()
            {
                continue
            }

            if not found
            {
                try .endStructField(field.value)
                continue
            }

            catch
            {
                scope
                {
                    defer #fail catch .endStructField(field.value)
                    try .readTypedContent(fieldData, fieldType)
                }

                try .endStructField(field.value)
            } as e
            {
                if not restoreFailedField(fieldData, fieldType, savedEnum)
                {
                    fail e
                }
            }
        }
    }

    // Reads one value into caller-owned storage large and aligned enough for `dataType`.
    #[Swag.NeedsTrust("nothing says that the address shows a value of the type that the description states")]
    mtd readTypedContent(data: [*] void, dataType: maybe typeinfo) fail
        where ends data
        where ends me
        where ends any Array!{UnknownField}
        where me apart from data
    {
        if not dataType
        {
            fail SerializationError{"missing data type"}
        }

        try .serializer.beginValue()
        #static if T == Read.Json
        {
            // A JSON value needs no closing, even after a failure.
            try .readValueContent(data, unwrap dataType)
        }
        else
        {
            // The success path closes the value itself, so only a failure needs a handler.
            defer #fail catch .serializer.endValue()
            try .readValueContent(data, unwrap dataType)
        }

        try .serializer.endValue()
    }

    // Reads the content of a value that readTypedContent has opened.
    private mtd readValueContent(data: [*] void, dataType: typeinfo) fail
    {
        let declaredType = Reflection.resolveAliases(dataType)
        let type         = Reflection.enumUnderlyingType(declaredType)
        if type.kind == .Native
        {
            try .readNativeValue(data, declaredType, type)
        }
        else if Reflection.isType(type)
        {
            let crc = try .serializer.readNative!{u32}()
            deref cast(*maybe typeinfo, data) = Reflection.typeFromCrc(crc)
        }
        else if Reflection.isInterface(type)
        {
            try .readInterface(data, type)
            return
        }
        else if type == String
        {
            var decoded     = try .serializer.readNative!{String}()
            let destination = cast(*String, data)
            Swag.drop(destination, 1)
            deref destination = #nodrop #move decoded
        }
        else if Reflection.isStaticArray(type)
        {
            try .readStaticArray(data, assume cast(*const TypeInfoArray, type))
        }
        else if Reflection.isStruct(type)
        {
            let elementType = Reflection.dynamicArrayElementType(type)
            if not elementType
            {
                try .readStruct(cast([*] u8, data), assume cast(*const TypeInfoStruct, type))
                return
            }

            try .readDynamicArray(data, type, elementType)
        }
        else
        {
            return
        }

        catch validateDecodedScalar(declaredType, data) as e
        {
            // What was read is none of the values of the type, and the caller keeps its storage after a failure.
            Memory.defaultInit(data, declaredType)
            fail e
        }
    }

    // Reads a native value. `type` is the underlying type of `declaredType` when that one is an enum.
    private mtd readNativeValue(data: [*] void, declaredType, type: typeinfo) fail
    {
        let typeNative = assume cast(*const TypeInfoNative, type)
        switch typeNative.nativeKind
        {
        case .Bool:
            deref cast(*bool, data) = try .serializer.readNative!{bool}()

        case .U8:
            deref cast(*u8, data) = try .serializer.readNative!{u8}()

        case .U16:
            deref cast(*u16, data) = try .serializer.readNative!{u16}()

        case .U64:
            deref cast(*u64, data) = try .serializer.readNative!{u64}()

        case .S8:
            deref cast(*s8, data) = try .serializer.readNative!{s8}()

        case .S16:
            deref cast(*s16, data) = try .serializer.readNative!{s16}()

        case .S32:
            deref cast(*s32, data) = try .serializer.readNative!{s32}()

        case .S64:
            deref cast(*s64, data) = try .serializer.readNative!{s64}()

        case .F32:
            deref cast(*f32, data) = try .serializer.readNative!{f32}()

        case .F64:
            deref cast(*f64, data) = try .serializer.readNative!{f64}()

        case .U32, .Rune:
            let value = try .serializer.readNative!{u32}()
            #static if T == Read.TagBin
            {
                if type == #typeof(rune) and not Utf8.isValidRune(cast(rune, value))
                {
                    fail SerializationError{"TagBin rune is not a Unicode scalar value"}
                }
            }

            deref cast(*u32, data) = value

        case .String:
            if Reflection.isEnum(declaredType)
            {
                try .readStringEnum(data, assume cast(*const TypeInfoEnum, declaredType))
                return
            }

            #static if T == Read.TagBin
            {
                try .serializer.readBorrowedString(cast([*] u8, data), type.flags & .Nullable != 0)
            }
            else
            {
                fail SerializationError{"deserializing a borrowed string is unsupported"}
            }

        default:
            break
        }
    }

    // Reads the value of a string enum, storing the declared constant rather than the parsed text.
    private mtd readStringEnum(data: [*] void, enumType: *const TypeInfoEnum) fail
    {
        let text = try .serializer.readNative!{Core.String}()
        for ref member in enumType.values where member.value
        {
            let declared = deref cast(*const maybe string, unwrap member.value)
            if declared and unwrap declared == text.toString()
            {
                deref cast(*string, data) = unwrap declared
                return
            }
        }

        fail SerializationError{"serialized value is not a member of the requested enum"}
    }

    // Reads an interface value into a new object, or leaves the interface alone when the document
    // holds a null type.
    private mtd readInterface(data: [*] void, type: typeinfo) fail
    {
        #static if T == Read.TagBin
        {
            fail SerializationError{"TagBin interfaces are unsupported"}
        }
        else
        {
            try .serializer.beginSection(.Raw)
            defer #nofail try .serializer.endSection()
            defer #fail catch .serializer.endSection()

            var typeVal: TypeValue
            typeVal.pointedType = #typeof(maybe typeinfo)
            var objType, itfType: maybe typeinfo
            try .readTypeValue(typeVal, ref objType)
            if not objType
            {
                return
            }

            try .readTypeValue(typeVal, ref itfType)
            if not itfType
            {
                fail SerializationError{"serialized interface type is missing"}
            }

            if not Swag.typeCmp(itfType, type, .Strict)
            {
                fail SerializationError{"serialized interface type does not match the requested interface"}
            }

            if not Reflection.hasInterface(objType, type)
            {
                fail SerializationError{"interface object type does not implement the requested interface"}
            }

            let obj = Memory.new(unwrap objType)
            typeVal.pointedType = objType
            scope
            {
                defer #fail Memory.delete(obj, unwrap objType)
                try .readTypeValue(typeVal, obj)
            }

            if .trackReadAllAllocations
            {
                .readAllAllocations.add({ptr: obj, type: unwrap objType})
            }

            let itf = cast(*Swag.Interface, data)
            itf.itable = Swag.tableOf(objType, itfType)
            itf.obj    = obj
        }
    }

    private mtd readDynamicArray(data: [*] void, type, elementType: typeinfo) fail
    {
        #static if T == Read.TagBin
        {
            try TagBin.requireTagBinSequenceElement(elementType)
        }

        var count: u64
        let treated = try .serializer.beginSequence(type, data, ref count)
        defer #nofail try .serializer.endSequence()
        defer #fail catch .serializer.endSequence()
        if treated
        {
            return
        }

        Reflection.clearDynamicArray(data, elementType)
        let initialize = Reflection.canDefaultInit(elementType)
        while .serializer.toNextSequenceElement(ref count)
        {
            let element = Reflection.appendDynamicArrayElement(data, elementType, initialize)
            try .readTypedContent(element, elementType)
        }
    }

    private mtd readStaticArray(data: [*] void, type: *const TypeInfoArray) fail
    {
        let elementType = type.pointedType
        #static if T == Read.TagBin
        {
            try TagBin.requireTagBinSequenceElement(elementType)
        }

        var count       = type.count
        let treated     = try .serializer.beginSequence(elementType, data, ref count)
        defer #nofail try .serializer.endSequence()
        defer #fail catch .serializer.endSequence()
        if treated
        {
            return
        }

        var element = cast([*] u8, data)
        #static if T == Read.TagBin
        {
            while .serializer.toNextSequenceElement(ref count)
            {
                try .readTypedContent(element, elementType)
                element += elementType.sizeof
            }
        }
        else
        {
            for _ in count
            {
                try .readTypedContent(element, elementType)
                element += elementType.sizeof
            }
        }
    }

    #[Swag.Trusted("The record that 'beginStruct' adds for 'data' goes away on each path: 'endStruct' takes it out first")]
    private mtd readStruct(data: [*] u8, type: *const TypeInfoStruct) fail
        where ends data
        where ends me
        where ends any Array!{UnknownField}
    {
        #static if T == Read.TagBin
        {
            if TagBin.isTagBinTaggedUnion(type)
            {
                fail UnsupportedFormatError{"TagBin tagged unions require reflected typed or named serialization"}
            }
        }

        let idecoder: IDecoder = me
        let itf = Swag.makeInterface(data, type, ISerialize)
        if itf != null and (try itf.read(idecoder))
        {
            try validateDecodedValue(type, data)
            return
        }

        let treated = try .serializer.beginStruct(type, data)
        defer #nofail try .serializer.endStruct()
        defer #fail catch .serializer.endStruct()
        if treated
        {
            if itf
            {
                try itf.postRead(data, idecoder)
            }

            try validateDecodedValue(type, data)
            return
        }

        #static if T == Read.TagBin
        {
            try .readRecordFields(data)
        }
        else
        {
            let plan = try .cachedPlanFor(type)
            if .flags & .IgnoreStructFieldError
            {
                try .readStructFieldsPermissive(plan, data, itf)
            }
            else
            {
                try .readStructFields(plan, data, itf)
            }
        }

        // Rebuild derived state after all fields have been read.
        if itf
        {
            try itf.postRead(data, idecoder)
            try validateDecodedValue(type, data)
        }
    }

    // Reads the fields of the current TagBin record, which it finds by numeric ID.
    private mtd readRecordFields(data: [*] u8) fail
    {
        #static if T == Read.TagBin
        {
            let plan = try .serializer.currentPlan()
            for ref planned in plan.fields
            {
                if not (try .serializer.beginElementId(planned.id))
                {
                    try .serializer.endElementId()
                    continue
                }

                scope
                {
                    defer #fail catch .serializer.endElementId()
                    try .readTypedContent(data + planned.value.offset, planned.value.pointedType)
                }

                try .serializer.endElementId()
            }

            try .serializer.finishStruct()
        }
    }

    // Starts reading `input`, which stays borrowed until [[Core.Serialization.Decoder.end]].
    mtd start(input: [..] const u8) fail
        where .serializer.source keeps input
        where ends .serializer
    {
        try .serializer.startRead(input)
        try .serializer.beginRoot()
    }

    // Starts deserialization with a reflected root type.
    //
    // TagBin validates the stable type identity on `rootType`. Textual decoders read their own framing.
    mtd start(input: [..] const u8, rootType: typeinfo) fail
        where .serializer.source keeps input
        where ends .serializer
    {
        #static if T == Read.TagBin
        {
            try .serializer.startRead(input)
            try .serializer.setExpectedRootType(rootType)
            try .serializer.beginRoot()
            return
        }
        else
        {
            try .start(input)
        }
    }

    // Finishes reading and validates the end of the document.
    mtd end()->void fail => try .finishDocument()

    private mtd finishDocument() fail
    {
        try .serializer.endRoot()
    }

    // Reads a whole document whose root is a `TR` struct and returns it in a new allocation.
    //
    // Success returns a non-null pointer. The caller owns it and releases it with [[Core.Memory.delete]].
    mtd readAll!{TR}(input: [..] const u8)->*TR fail
        where result from nothing
        where .serializer keeps input
        where ends me
        where ends any Array!{UnknownField}
        where drops TR
    {
        Swag.assert(Reflection.isStruct(TR))

        .readAllAllocations.clear()
        .trackReadAllAllocations = true
        var decoded = false
        defer
        {
            .trackReadAllAllocations = false
            if not decoded
            {
                for ref allocation in .readAllAllocations
                {
                    Memory.delete(allocation.ptr, allocation.type)
                }
            }

            .readAllAllocations.clear()
        }

        #static if T == Read.TagBin
        {
            // A plain record reads through its flat plan, with the same validation.
            // Tuples stay unsupported here, as on the general path.
            let fastPlan = try Serialization.TagBin.fastPlanFor(assume cast(*const TypeInfoStruct, #typeof(TR)))
            if fastPlan and not fastPlan.usesValueNodes
            {
                let record = Memory.new!{TR}()
                defer #fail Memory.delete(record)

                var reader = Serialization.TagBin.FastReader{input: input}
                try reader.decode(fastPlan, cast([*]u8, record))
                decoded = true
                return record
            }
        }

        try .start(input, TR)

        let val = Memory.new!{TR}()
        defer #fail Memory.delete(val)

        try .readTypedContent(val, TR)

        try .end()
        decoded = true
        return val
    }
}

impl IDecoder for Decoder
{
    mtd impl start(input: [..] const u8) fail
        where .serializer.source keeps input
        where ends .serializer
    {
        try .serializer.startRead(input)
        try .serializer.beginRoot()
    }

    mtd impl end()->void fail => try .finishDocument()

    mtd impl beginField(val: Swag.TypeValue)->bool fail
        where ends .serializer
        where ends any Array!{UnknownField}.buffer
    {
        if not (try .serializer.beginElement(val))
        {
            try .serializer.endElement(val)
            return false
        }

        defer #fail catch .serializer.endElement(val)
        try .serializer.beginValue()
        return true
    }

    mtd impl endField(val: Swag.TypeValue) fail
        where ends .serializer
    {
        try .serializer.endValue()
        try .serializer.endElement(val)
    }

    mtd impl beginSection(kind: SectionKind) fail
        where ends .serializer
    {
        try .serializer.beginSection(kind)
    }

    mtd impl endSection() fail
        where ends .serializer
    {
        try .serializer.endSection()
    }

    mtd impl version()->u32 => .serializer.version()

    mtd impl isTextual()->bool => .serializer.isTextual()

    #[Swag.NeedsTrust("nothing says that the address shows a value of the type that the description states")]
    mtd impl read(data: *void, dataType: typeinfo) fail
        where ends data
        where ends me
        where ends any Array!{UnknownField}
        where me apart from data
    {
        try .readTypedContent(data, dataType)
    }

    mtd impl readBufferU8(count: u64)->maybe *u8 fail
        where ends .serializer
    {
        if not count
        {
            return null
        }

        #static if T == Read.TagBin
        {
            try .serializer.chargeReadAllocation(count)
        }

        let safeData = cast([*] u8, Memory.alloc(count))
        Memory.clear(safeData, count)
        var decoded = false
        defer if not decoded
        {
            Memory.free(safeData, count)
        }

        var cpt     = count
        let treated = try .serializer.beginSequence(u8, safeData, ref cpt)
        defer #nofail try .serializer.endSequence()

        if not treated
        {
            var ptr = safeData
            for _ in Math.min(cpt, count)
            {
                try .serializer.beginValue()
                deref ptr = try .serializer.readNative!{u8}()
                try .serializer.endValue()
                ptr += 1
            }
        }

        decoded = true
        return safeData
    }

    mtd impl readBool()->bool fail
        where ends .serializer => try .serializer.readNative!{bool}()
    mtd impl readS8()->s8 fail
        where ends .serializer => try .serializer.readNative!{s8}()
    mtd impl readS16()->s16 fail
        where ends .serializer => try .serializer.readNative!{s16}()
    mtd impl readS32()->s32 fail
        where ends .serializer => try .serializer.readNative!{s32}()
    mtd impl readS64()->s64 fail
        where ends .serializer => try .serializer.readNative!{s64}()
    mtd impl readU8()->u8 fail
        where ends .serializer => try .serializer.readNative!{u8}()
    mtd impl readU16()->u16 fail
        where ends .serializer => try .serializer.readNative!{u16}()
    mtd impl readU32()->u32 fail
        where ends .serializer => try .serializer.readNative!{u32}()
    mtd impl readU64()->u64 fail
        where ends .serializer => try .serializer.readNative!{u64}()
    mtd impl readF32()->f32 fail
        where ends .serializer => try .serializer.readNative!{f32}()
    mtd impl readF64()->f64 fail
        where ends .serializer => try .serializer.readNative!{f64}()
    mtd impl readString()->String fail
        where ends .serializer => try .serializer.readNative!{String}()
}
