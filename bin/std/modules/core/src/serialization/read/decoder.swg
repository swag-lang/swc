#global export
#global namespace Serialization

using Swag, Core.Errors

private func validateDecodedEnumOrBoolean(enumType: maybe typeinfo, data: [*] void) fail
{
    if Reflection.isBool(enumType)
    {
        if deref cast(*const u8, data) > 1
        {
            fail SerializationError{"serialized boolean is not 0 or 1"}
        }

        return
    }

    if not Reflection.isEnum(enumType) or
       Reflection.hasAttribute(enumType, EnumFlags) or
       Reflection.hasAttribute(enumType, Incomplete)
    {
        return
    }

    if not Reflection.hasDeclaredValue(enumType, data)
    {
        fail SerializationError{"serialized value is not a member of the requested enum"}
    }
}

// Checks closed enums inside values filled outside the regular field path.
private func validateDecodedEnumOrBooleans(dataType: maybe typeinfo, data: [*] u8) fail
{
    if not dataType
    {
        return
    }

    let type = Reflection.resolveAliases(dataType)
    if Reflection.isBool(type)
    {
        try validateDecodedEnumOrBoolean(type, data)
        return
    }

    if Reflection.isEnum(type)
    {
        try validateDecodedEnumOrBoolean(type, data)
        return
    }

    let elementType = Reflection.dynamicArrayElementType(type)
    if elementType
    {
        let array = cast(*Array!{u8}, data)
        if not array.count
        {
            return
        }

        var element = unwrap array.buffer
        for array.count
        {
            try validateDecodedEnumOrBooleans(elementType, element)
            element += elementType.sizeof
        }

        return
    }

    if Reflection.isStaticArray(type)
    {
        let arrayType = assume cast(*const TypeInfoArray, type)
        var element   = data
        for arrayType.count
        {
            try validateDecodedEnumOrBooleans(arrayType.pointedType, element)
            element += arrayType.pointedType.sizeof
        }

        return
    }

    if Reflection.isStruct(type) and type != String
    {
        let structType = assume cast(*const TypeInfoStruct, type)
        for ref field in structType.fields where field.pointedType()
        {
            if Reflection.hasAttribute(field, NoSerialize) or
               Reflection.hasAttribute(field.pointedType(), NoSerialize)
            {
                continue
            }

            try validateDecodedEnumOrBooleans(field.pointedType(),
                                              data + field.offset)
        }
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

    // Finishes reading the document and applies the decoder's error policy.
    mtd end() fail

    // Opens the field `val` and returns whether the input contains it.
    mtd beginField(val: Swag.TypeValue)->bool fail

    // Closes a field that [[Core.Serialization.IDecoder.beginField]] opened.
    mtd endField(val: Swag.TypeValue) fail

    // Opens a section of kind `kind`.
    mtd beginSection(kind: SectionKind) fail

    // Closes the current section.
    mtd endSection() fail

    // Reads one value of type `dataType` into `data`.
    mtd read(data: *void, dataType: typeinfo) fail

    // Reads `count` bytes into a new block and returns it, or null when `count` is zero.
    //
    // The caller owns the block and releases it with `Memory.free(block, count)`.
    mtd readBufferU8(count: u64)->maybe *u8 fail

    // Reads a `bool`.
    mtd readBool()->bool fail

    // Reads an `s8`.
    mtd readS8()->s8 fail

    // Reads an `s16`.
    mtd readS16()->s16 fail

    // Reads an `s32`.
    mtd readS32()->s32 fail

    // Reads an `s64`.
    mtd readS64()->s64 fail

    // Reads a `u8`.
    mtd readU8()->u8 fail

    // Reads a `u16`.
    mtd readU16()->u16 fail

    // Reads a `u32`.
    mtd readU32()->u32 fail

    // Reads a `u64`.
    mtd readU64()->u64 fail

    // Reads an `f32`.
    mtd readF32()->f32 fail

    // Reads an `f64`.
    mtd readF64()->f64 fail

    // Reads a string and returns an owned copy.
    mtd readString()->String fail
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

/*
Decodes reflected Swag values through a format backend such as [[Core.Serialization.Read.TagBin]] or [[Core.Serialization.Read.Json]].

[[Core.Serialization.Decoder.readAll]] returns a new value that the caller releases:

```swag
using Core.Serialization

let bytes   = try File.readAllBytes(fileName)
var decoder: Decoder!{Read.TagBin}
let value   = try decoder.readAll!{MyStruct}(bytes.toSlice())
defer Memory.delete(value)
```
*/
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
    mtd readTypeValue(typedVal: TypeValue, data: maybe [*] void) fail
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
                try validateDecodedEnumOrBooleans(fieldType, fieldData)
                continue
            }

            #static if T == Read.Json
            {
                // A JSON property needs no closing, even after a failure.
                if try .serializer.beginPlanField(index)
                {
                    try .readTypedContent(fieldData, fieldType)
                }

                continue
            }
            else
            {
                if not (try .serializer.beginElement(field.value))
                {
                    try .endStructField(field.value)
                    continue
                }

                scope
                {
                    defer #fail catch .endStructField(field.value)
                    try .readTypedContent(fieldData, fieldType)
                }

                try .endStructField(field.value)
            }
        }

        // Rebuild derived state after all fields have been read.
        if itf
        {
            try itf.postRead(data, idecoder)
            try validateDecodedEnumOrBooleans(plan.structType, data)
        }
    }

    // Reads one value into caller-owned storage large and aligned enough for `dataType`.
    mtd readTypedContent(data: [*] void, dataType: maybe typeinfo) fail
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
        let enumType = Reflection.resolveAliases(dataType)
        let isEnum   = Reflection.isEnum(enumType)
        var type     = Reflection.resolveAliases(dataType)
        type = Reflection.enumUnderlyingType(type)

        // Native
        if type.kind == .Native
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

            case .U32, .Rune:
                let value = try .serializer.readNative!{u32}()
                #static if T == Read.TagBin
                {
                    if type == #typeof(rune) and
                       (value > 0x10FFFF or (value >= 0xD800 and value <= 0xDFFF))
                    {
                        fail SerializationError{"TagBin rune is not a Unicode scalar value"}
                    }
                }

                deref cast(*u32, data) = value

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

            case .String:
                if not isEnum
                {
                    #static if T == Read.TagBin
                    {
                        try .serializer.readBorrowedString(cast([*]u8, data), type.flags & .Nullable != 0)
                        return
                    }
                    else
                    {
                        fail SerializationError{"deserializing a borrowed string is unsupported"}
                    }
                }

                // Store a declared enum constant rather than borrowing the temporary parser text.
                let text     = try .serializer.readNative!{Core.String}()
                let typeEnum = assume cast(*const TypeInfoEnum, enumType)
                var found    = false
                for ref caseInfo in typeEnum.values where caseInfo.value
                {
                    let caseValue = deref cast(*const maybe string, unwrap caseInfo.value)
                    if caseValue and unwrap caseValue == text.toString()
                    {
                        deref cast(*string, data) = unwrap caseValue
                        found = true
                        break
                    }
                }

                if not found
                {
                    fail SerializationError{"serialized value is not a member of the requested enum"}
                }

            default:
                break
            }

            try validateDecodedEnumOrBoolean(enumType, data)

            return
        }

        if Reflection.isType(type)
        {
            let crc      = try .serializer.readNative!{u32}()
            let typeType = Reflection.typeFromCrc(crc)
            deref cast(*maybe typeinfo, data) = typeType
            try validateDecodedEnumOrBoolean(enumType, data)
            return
        }

        if Reflection.isInterface(type)
        {
            #static if T == Read.TagBin
            {
                fail SerializationError{"TagBin interfaces are unsupported"}
            }
            else
            {
                let itf = cast(*Swag.Interface, data)

                try .serializer.beginSection(.Raw)
                defer #nofail try .serializer.endSection()
                defer #fail catch .serializer.endSection()

                var objType, itfType: maybe typeinfo
                var typeVal: TypeValue
                typeVal.pointedType = #typeof(maybe typeinfo)

                try .readTypeValue(typeVal, ref objType)
                if objType
                {
                    try .readTypeValue(typeVal, ref itfType)
                }

                if objType
                {
                    let dynamicType = unwrap objType
                    if not itfType
                    {
                        fail SerializationError{"serialized interface type is missing"}
                    }

                    if not Swag.typeCmp(unwrap itfType, type, .Strict)
                    {
                        fail SerializationError{"serialized interface type does not match the requested interface"}
                    }

                    if not Reflection.hasInterface(dynamicType, type)
                    {
                        fail SerializationError{"interface object type does not implement the requested interface"}
                    }

                    typeVal.pointedType = dynamicType
                    let obj = Memory.new(dynamicType)

                    var decoded = false
                    defer #fail if not decoded
                    {
                        Memory.delete(obj, dynamicType)
                    }

                    try .readTypeValue(typeVal, obj)
                    if .trackReadAllAllocations
                    {
                        .readAllAllocations.add({ptr: obj, type: dynamicType})
                    }

                    itf.itable = Swag.tableOf(dynamicType, itfType)
                    itf.obj    = obj
                    decoded    = true
                }

                return
            }
        }

        if Reflection.isStruct(type)
        {
            // Core.String
            if type == String
            {
                var decoded     = try .serializer.readNative!{String}()
                let destination = cast(*String, data)
                Swag.drop(destination, 1)
                deref destination = #nodrop #move decoded

                try validateDecodedEnumOrBoolean(enumType, data)
                return
            }

            // Core.Array
            let valueType = Reflection.dynamicArrayElementType(type)
            if valueType
            {
                var count   = 0_u64
                let treated = try .serializer.beginSequence(type, data, ref count)
                defer #nofail try .serializer.endSequence()
                defer #fail catch .serializer.endSequence()

                if not treated
                {
                    Reflection.clearDynamicArray(data, valueType)
                    let initialize = Reflection.canDefaultInit(valueType)
                    while .serializer.toNextSequenceElement(ref count)
                    {
                        let bufArr = Reflection.appendDynamicArrayElement(data, valueType, initialize)
                        try .readTypedContent(bufArr, valueType)
                    }
                }

                try validateDecodedEnumOrBoolean(enumType, data)
                return
            }

            // A structure with an implementation of ISerialize
            let idecoder: IDecoder = me
            let itf = Swag.makeInterface(data, type, ISerialize)
            if itf != null
            {
                if try itf.read(idecoder)
                {
                    try validateDecodedEnumOrBooleans(type, cast([*] u8, data))
                    return
                }
            }

            // Generic struct load, driven by the shared per-type plan.
            let structType = assume cast(*const TypeInfoStruct, type)
            let treated    = try .serializer.beginStruct(structType, data)
            defer #nofail try .serializer.endStruct()
            defer #fail catch .serializer.endStruct()
            if treated
            {
                if itf
                {
                    try itf.postRead(data, idecoder)
                }

                try validateDecodedEnumOrBooleans(type, cast([*] u8, data))

                return
            }

            #static if T == Read.TagBin
            {
                let plan = try .serializer.currentPlan()
                for ref planned in plan.fields
                {
                    let field     = planned.value
                    let fieldData = cast([*]u8, data) + field.offset
                    if not (try .serializer.beginElementId(planned.id))
                    {
                        try .serializer.endElementId()
                        continue
                    }

                    scope
                    {
                        defer #fail catch .serializer.endElementId()
                        try .readTypedContent(fieldData, field.pointedType)
                    }

                    try .serializer.endElementId()
                }

                try .serializer.finishStruct()

                if itf
                {
                    try itf.postRead(data, idecoder)
                    try validateDecodedEnumOrBooleans(type, cast([*]u8, data))
                }

                return
            }
            else
            {
                let plan = try .cachedPlanFor(structType)
                if not (.flags & .IgnoreStructFieldError)
                {
                    try .readStructFields(plan, cast([*] u8, data), itf)
                    return
                }

                for ref field, index in plan.fields
                {
                    let fieldType = field.value.pointedType
                    let fieldData = cast([*] u8, data) + field.value.offset
                    var enumStorage: [#sizeof(string)] u8
                    var savedEnum:   maybe [*] const u8
                    if (.flags & .IgnoreStructFieldError) and
                       fieldType and
                       (fieldType.flags & TypeInfoFlags.RequiresExplicitInit) and
                       isStringEnum(unwrap fieldType)
                    {
                        Memory.copy(enumStorage.buffer, fieldData, enumStorage.count)
                        savedEnum = enumStorage.buffer
                    }

                    if itf and
                       (try itf.readElement(field.value, fieldData, idecoder))
                    {
                        catch validateDecodedEnumOrBooleans(fieldType, fieldData) as e
                        {
                            if not (.flags & .IgnoreStructFieldError) or not restoreFailedField(fieldData, fieldType, savedEnum)
                            {
                                fail e
                            }
                        }

                        continue
                    }

                    // A failed beginElement has already unwound itself. Pair it with
                    // endElement only after it has returned successfully.
                    var readField: bool
                    catch
                    {
                        readField = try .serializer.beginElement(field.value)
                    } as e
                    {
                        if not (.flags & .IgnoreStructFieldError)
                        {
                            fail e
                        }

                        continue
                    }

                    if not readField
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
                        if not (.flags & .IgnoreStructFieldError) or not restoreFailedField(fieldData, fieldType, savedEnum)
                        {
                            fail e
                        }

                        continue
                    }
                }

                // Rebuild derived state after all fields have been read.
                if itf
                {
                    try itf.postRead(data, idecoder)
                    try validateDecodedEnumOrBooleans(type, cast([*] u8, data))
                }

                return
            }
        }

        // Static array
        if Reflection.isStaticArray(type)
        {
            let typeArr  = assume cast(*const TypeInfoArray, type)
            let elemType = typeArr.pointedType
            var count    = typeArr.count
            let treated  = try .serializer.beginSequence(elemType, data, ref count)
            defer #nofail try .serializer.endSequence()
            defer #fail catch .serializer.endSequence()
            if treated
            {
                try validateDecodedEnumOrBoolean(enumType, data)
                return
            }

            var bufArr = cast([*] u8, data)
            #static if T == Read.TagBin
            {
                while .serializer.toNextSequenceElement(ref count)
                {
                    try .readTypedContent(bufArr, elemType)
                    bufArr += elemType.sizeof
                }
            }
            else
            {
                for count
                {
                    try .readTypedContent(bufArr, elemType)
                    bufArr += elemType.sizeof
                }
            }

            try validateDecodedEnumOrBoolean(enumType, data)
            return
        }
    }

    // Starts reading `input`, which stays borrowed until [[Core.Serialization.Decoder.end]].
    mtd start(input: [..] const u8) fail
    {
        try .serializer.startRead(input)
        try .serializer.beginRoot()
    }

    // Starts deserialization with a reflected root type.
    //
    // TagBin validates the stable type identity on `rootType`. Textual decoders read their own framing.
    mtd start(input: [..] const u8, rootType: typeinfo) fail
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
    mtd end() fail => try .finishDocument()

    private mtd finishDocument() fail
    {
        try .serializer.endRoot()
    }

    // Reads a whole document whose root is a `TR` struct and returns it in a new allocation.
    //
    // Success returns a non-null pointer. The caller owns it and releases it with [[Core.Memory.delete]].
    mtd readAll!{TR}(input: [..] const u8)->*TR fail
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
    {
        try .serializer.startRead(input)
        try .serializer.beginRoot()
    }

    mtd impl end() fail => try .finishDocument()

    mtd impl beginField(val: Swag.TypeValue)->bool fail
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
    {
        try .serializer.endValue()
        try .serializer.endElement(val)
    }

    mtd impl beginSection(kind: SectionKind) fail
    {
        try .serializer.beginSection(kind)
    }

    mtd impl endSection() fail
    {
        try .serializer.endSection()
    }

    mtd impl version()->u32 => .serializer.version()

    mtd impl isTextual()->bool => .serializer.isTextual()

    mtd impl read(data: *void, dataType: typeinfo) fail
    {
        try .readTypedContent(data, dataType)
    }

    mtd impl readBufferU8(count: u64)->maybe *u8 fail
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
            for Math.min(cpt, count)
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

    mtd impl readBool()->bool fail     => try .serializer.readNative!{bool}()
    mtd impl readS8()->s8 fail         => try .serializer.readNative!{s8}()
    mtd impl readS16()->s16 fail       => try .serializer.readNative!{s16}()
    mtd impl readS32()->s32 fail       => try .serializer.readNative!{s32}()
    mtd impl readS64()->s64 fail       => try .serializer.readNative!{s64}()
    mtd impl readU8()->u8 fail         => try .serializer.readNative!{u8}()
    mtd impl readU16()->u16 fail       => try .serializer.readNative!{u16}()
    mtd impl readU32()->u32 fail       => try .serializer.readNative!{u32}()
    mtd impl readU64()->u64 fail       => try .serializer.readNative!{u64}()
    mtd impl readF32()->f32 fail       => try .serializer.readNative!{f32}()
    mtd impl readF64()->f64 fail       => try .serializer.readNative!{f64}()
    mtd impl readString()->String fail => try .serializer.readNative!{String}()
}
