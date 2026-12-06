#global export
#global namespace Serialization

using Swag, Core.Errors

// Selects how the values of a section are framed.
enum SectionKind
{
    Raw           // Unkeyed values, read back in the order they were written
    Unordered     // Keyed values a reader finds in any order, so fields can be added or removed
    Ordered       // Keyed values, read back in the order they were written
}

// Writes serialized values, as seen from [[Core.Serialization.ISerialize]] and [[Core.Serialization.Serializer]].
interface IEncoder
{
    // Returns whether the format is textual, such as JSON, rather than binary.
    mtd isTextual()->bool

    // Starts writing the document to `result`.
    mtd start(result: *ConcatBuffer) fail

    // Finishes writing the document and reports errors detected during finalization.
    //
    // XML rejects unsupported value shapes and XML 1.0 forbidden characters here.
    mtd end() fail

    // Opens the field `val`.
    mtd beginField(val: Swag.TypeValue) fail

    // Closes a field that [[Core.Serialization.IEncoder.beginField]] opened.
    mtd endField(val: Swag.TypeValue) fail

    // Opens a section of kind `kind`.
    mtd beginSection(kind: SectionKind) fail

    // Closes the current section.
    mtd endSection() fail

    // Writes the value of type `type` stored at `data`.
    mtd write(data: [*] const void, type: typeinfo) fail

    // Writes the `count` bytes at `data` as one byte sequence.
    //
    // `data` can be null only when `count` is zero.
    mtd writeBufferU8(data: maybe [*] const u8, count: u64) fail

    // Writes a `bool`.
    mtd writeBool(value: bool)

    // Writes an `s8`.
    mtd writeS8(value: s8)

    // Writes an `s16`.
    mtd writeS16(value: s16)

    // Writes an `s32`.
    mtd writeS32(value: s32)

    // Writes an `s64`.
    mtd writeS64(value: s64)

    // Writes a `u8`.
    mtd writeU8(value: u8)

    // Writes a `u16`.
    mtd writeU16(value: u16)

    // Writes a `u32`.
    mtd writeU32(value: u32)

    // Writes a `u64`.
    mtd writeU64(value: u64)

    // Writes an `f32`.
    mtd writeF32(value: f32)

    // Writes an `f64`.
    mtd writeF64(value: f64)

    // Writes a string.
    mtd writeString(value: maybe string)
}

/*
Encodes reflected Swag values through a format backend such as [[Core.Serialization.Write.TagBin]] or [[Core.Serialization.Write.Json]].

```swag
var buf:     ConcatBuffer
var encoder: Encoder!{Write.TagBin}
try encoder.writeAll(ref buf, myStruct)
try File.writeAllBytes(file, buf)
```

Can be serialized:
- All simple types: `bool/u8/u16/u32/u64/s8/s16/s32/s64/rune/f32/f64`
- A type value 'typeinfo', which will be saved as a CRC.
- An interface. TagBin stores the concrete struct's stable [[Core.Serialization.TypeKey]] and value.
- A struct.
- A `Core.String`.
- A `Core.Array` of valid values.
- A static array of valid values.

> NOTE:
> Type 'string' is not supported. Consider using [[Core.String]] instead.

A struct can implement [[Core.Serialization.ISerialize]] to drive its own serialization. Otherwise it is saved field by field.
*/
struct Encoder!{T}
{
    public
    {
        serializer:     T        // Serializer associated with this value.
        errorIfUnknown: bool     // Whether a value of an unsupported type fails the write instead of being skipped
    }
}

impl Encoder
{
    // Starts writing the document to `result`.
    mtd start(result: *ConcatBuffer) fail
    {
        .serializer.startWrite(result)
        .serializer.beginRoot()
    }

    // Starts serialization with a reflected root type.
    //
    // TagBin derives its document schema from [[Core.Serialization.Schema]] on `rootType`.
    // JSON ignores the type information; XML uses it to reject unsupported root shapes.
    mtd start(result: *ConcatBuffer, rootType: typeinfo) fail
    {
        #static if T == Write.TagBin
        {
            .serializer.setRootType(rootType)
        }

        #static if T == Write.TagBin2 or T == Write.Xml
        {
            try .serializer.setRootType(rootType)
        }

        try .start(result)
    }

    // Finishes writing the document and reports errors detected during finalization.
    //
    // JSON rejects invalid UTF-8; XML rejects unsupported value shapes and XML 1.0 forbidden characters here.
    mtd end() fail
    {
        #static if T == Write.Xml or T == Write.Json or T == Write.TagBin2
        {
            try .serializer.endRoot()
        }
        else
        {
            .serializer.endRoot()
        }
    }

    // Writes the field or element `typeVal`, whose value is stored at `data`.
    mtd writeTypeValue(typeVal: TypeValue, data: maybe [*] const void) fail
    {
        if not typeVal.pointedType
        {
            fail SerializationError{"missing type value pointed type"}
        }

        if not data
        {
            fail SerializationError{"missing data for type value"}
        }

        #static if T == Write.TagBin or T == Write.TagBin2
        {
            try .serializer.beginElement(typeVal)
        }
        else
        {
            .serializer.beginElement(typeVal)
        }

        try .writeValue(data, typeVal.pointedType)
        .serializer.endElement(typeVal)
    }

    // Writes the value of type `dataType` stored at `data`.
    mtd writeValue(data: [*] const void, dataType: maybe typeinfo) fail
    {
        if not dataType
        {
            fail SerializationError{"missing data type"}
        }

        let declaredType = Reflection.resolveAliases(dataType)
        let type         = Reflection.enumUnderlyingType(declaredType)

        // Validate dynamic identity before opening any TagBin section. A failure here is
        // an ordinary serialization error; unwinding a half-open section would otherwise
        // ask the binary writer to finalize framing that was never completed.
        #static if T == Write.TagBin
        {
            if Reflection.isInterface(type)
            {
                let itf = cast(*const Swag.Interface, data)
                if not itf.itable and type.flags & .Nullable == 0
                {
                    fail SerializationError{"non-null interface value is missing"}
                }

                let objType = itf.itable ? cast(maybe *const Swag.TypeInfo, deref itf.itable) : null
                discard try .serializer.interfaceTypeKey(objType)
            }
        }

        .serializer.beginValue()
        defer #nofail .serializer.endValue()

        // Native
        if type.kind == .Native
        {
            let typeNative = assume cast(*const TypeInfoNative, type)
            switch typeNative.nativeKind
            {
            case .Bool:
                .serializer.writeNative(deref cast(*const bool, data))

            case .U8:
                .serializer.writeNative(deref cast(*const u8, data))

            case .U16:
                .serializer.writeNative(deref cast(*const u16, data))

            case .U32:
                .serializer.writeNative(deref cast(*const u32, data))

            case .Rune:
                #static if T == Write.TagBin2
                {
                    .serializer.writeRune(deref cast(*const rune, data))
                }
                else
                {
                    .serializer.writeNative(deref cast(*const u32, data))
                }

            case .U64:
                .serializer.writeNative(deref cast(*const u64, data))

            case .S8:
                .serializer.writeNative(deref cast(*const s8, data))

            case .S16:
                .serializer.writeNative(deref cast(*const s16, data))

            case .S32:
                .serializer.writeNative(deref cast(*const s32, data))

            case .S64:
                .serializer.writeNative(deref cast(*const s64, data))

            case .F32:
                .serializer.writeNative(deref cast(*const f32, data))

            case .F64:
                .serializer.writeNative(deref cast(*const f64, data))

            case .String:
                if Reflection.isEnum(declaredType)
                {
                    .serializer.writeNative(deref cast(*const maybe string, data))
                }
                else
                {
                    #static if T == Write.TagBin2
                    {
                        if type.flags & .Nullable
                        {
                            .serializer.writeString(deref cast(*const maybe string, data))
                        }
                        else
                        {
                            .serializer.writeText(deref cast(*const string, data))
                        }
                    }
                }

            default:
                break
            }

            return
        }

        if Reflection.isType(type)
        {
            #static if T == Write.TagBin2
            {
                fail UnsupportedFormatError{"TagBin v2 type values need a registered stable type identity"}
            }
            else
            {
                let typeType = deref cast(*const maybe typeinfo, unwrap data)
                .serializer.writeNative(typeType ? .serializer.typeCrcOf(typeType) : 0_u32)
                return
            }
        }

        if Reflection.isInterface(type)
        {
            #static if T == Write.TagBin2
            {
                fail UnsupportedFormatError{"TagBin v2 interface values need a registered stable type identity"}
            }
            else
            {
                let itf = cast(*const Swag.Interface, data)

                .serializer.beginSection(.Raw)
                defer #nofail .serializer.endSection()

                var objType, itfType: maybe typeinfo
                if itf.itable
                {
                    objType = cast(maybe *const Swag.TypeInfo, deref unwrap itf.itable)
                    itfType = type
                }

                #static if T == Write.TagBin
                {
                    try .serializer.writeInterfaceType(objType)
                    if objType
                    {
                        if not itf.obj
                        {
                            fail SerializationError{"interface object is missing"}
                        }

                        var objValue: TypeValue
                        objValue.pointedType = objType
                        try .writeTypeValue(objValue, itf.obj)
                    }

                    return
                }

                var typeVal: TypeValue
                typeVal.pointedType = #typeof(maybe typeinfo)
                try .writeTypeValue(typeVal, ref objType)

                if objType
                {
                    try .writeTypeValue(typeVal, ref itfType)
                    typeVal.pointedType = objType
                    if not itf.obj
                    {
                        fail SerializationError{"missing interface object"}
                    }

                    try .writeTypeValue(typeVal, itf.obj)
                }

                return
            }
        }

        if Reflection.isStruct(type)
        {
            if Reflection.isTuple(type)
            {
                #static if T == Write.TagBin2
                {
                    fail UnsupportedFormatError{"TagBin v2 anonymous tuple records are unsupported"}
                }

                if .errorIfUnknown
                {
                    fail UnsupportedFormatError{"cannot serialize an anonymous struct"}
                }

                return
            }

            // Core.String
            if type == Core.String
            {
                let strBuf = cast(*const String, data)
                .serializer.writeNative(strBuf.toString())
                return
            }

            // Core.Array
            let valueType = Reflection.dynamicArrayElementType(type)
            if valueType
            {
                let ptrArr = cast(*const Array!{u8}, data)

                #static if T == Write.TagBin2
                {
                    if Reflection.isString(valueType) and not Reflection.isEnum(valueType)
                    {
                        fail UnsupportedFormatError{"TagBin v2 borrowed string arrays are unsupported; use Array!{Core.String}"}
                    }

                    if valueType == #typeof(u8)
                    {
                        try .serializer.writeBufferU8(ptrArr.buffer, ptrArr.count)
                        return
                    }
                }

                #static if T == Write.TagBin2
                {
                    let treated = try .serializer.beginSequence(type, data, ptrArr.count)
                    defer .serializer.endSequence()

                    if not treated
                    {
                        var bufArr = cast(maybe [*] const u8, ptrArr.buffer)
                        for ptrArr.count
                        {
                            try .writeValue(unwrap bufArr, valueType)
                            bufArr += valueType.sizeof
                        }
                    }

                    return
                }
                else
                {
                    let treated = .serializer.beginSequence(type, data, ptrArr.count)
                    defer .serializer.endSequence()

                    if not treated
                    {
                        var bufArr = cast(maybe [*] const u8, ptrArr.buffer)
                        for ptrArr.count
                        {
                            try .writeValue(unwrap bufArr, valueType)
                            bufArr += valueType.sizeof
                        }
                    }

                    return
                }
            }

            // Start a fields section
            let structType = assume cast(*const TypeInfoStruct, type)

            #static if T == Write.TagBin2
            {
                let cachedPlan = .serializer.planIfCached(structType)
                if not cachedPlan or (unwrap cachedPlan).hasISerialize
                {
                    // A structure with an implementation of ISerialize. On a plan-cache
                    // miss, preserve the original callback-before-schema-validation order.
                    let itf = Swag.makeInterface(data, type, ISerialize)
                    if itf != null
                    {
                        if try itf.write(me)
                        {
                            return
                        }
                    }
                }

                var plan: *const TagBin2Plan
                if cachedPlan
                {
                    plan = unwrap cachedPlan
                }
                else
                {
                    plan = try .serializer.planFor(structType)
                }

                let treated = try .serializer.beginStructWithPlan(data, plan)
                defer .serializer.endStruct()
                if treated
                {
                    return
                }

                for ref field in plan.fields
                {
                    if field.compressed
                    {
                        fail UnsupportedFormatError{"TagBin v2 field compression is not implemented"}
                    }

                    let fieldData = cast(maybe [*] const u8, data) + field.value.offset
                    if not fieldData
                    {
                        fail SerializationError{"missing data for type value"}
                    }

                    if try .serializer.preparePlannedField(field.id, field.writeKind)
                    {
                        var handled = false
                        .serializer.beginValue()
                        scope
                        {
                            defer #nofail .serializer.endValue()
                            handled = try .serializer.writePlannedField(field.id, field.writeKind, unwrap fieldData)
                        }

                        if handled
                        {
                            continue
                        }

                        // The generic writer opens its own value; undo this attempt's node
                        // accounting before falling back.
                        .serializer.cancelValueNode()
                    }

                    try .serializer.beginElementId(field.id)
                    try .writeValue(cast([*] const void, unwrap fieldData), field.value.pointedType)
                    .serializer.endElementId()
                }

                return
            }
            else
            {
                // A structure with an implementation of ISerialize
                let itf = Swag.makeInterface(data, type, ISerialize)
                if itf != null
                {
                    if try itf.write(me)
                    {
                        return
                    }
                }

                var treated: bool
                #static if T == Write.TagBin
                {
                    treated = try .serializer.beginStruct(structType, data)
                }
                else
                {
                    treated = .serializer.beginStruct(structType, data)
                }

                defer #nofail .serializer.endStruct()
                if treated
                {
                    return
                }

                // Generic structure save, driven by the shared per-type plan: the field
                // filter, the crcs and the compression policy are computed once per type
                // instead of once per instance.
                let plan = try planFor(structType)
                for ref field in plan.fields
                {
                    if not itf or
                       not (try itf.writeElement(field.value,
                                                 cast(maybe [*] const u8, data) + field.value.offset,
                                                 me))
                    {
                        try .writeTypeValue(field.value, cast(maybe [*] const u8, data) + field.value.offset)
                    }
                }

                return
            }
        }

        // A static array
        if Reflection.isStaticArray(type)
        {
            let typeArr  = assume cast(*const TypeInfoArray, type)
            let elemType = typeArr.pointedType

            #static if T == Write.TagBin2
            {
                if Reflection.isString(elemType) and not Reflection.isEnum(elemType)
                {
                    fail UnsupportedFormatError{"TagBin v2 borrowed string arrays are unsupported; use Array!{Core.String}"}
                }

                if elemType == #typeof(u8)
                {
                    try .serializer.writeBufferU8(cast([*] const u8, data), typeArr.count)
                    return
                }
            }

            #static if T == Write.TagBin2
            {
                let treated = try .serializer.beginSequence(elemType, data, typeArr.count)
                defer .serializer.endSequence()
                if treated
                {
                    return
                }

                var bufArr = cast([*] const u8, data)
                for typeArr.count
                {
                    try .writeValue(bufArr, elemType)
                    bufArr += elemType.sizeof
                }

                return
            }
            else
            {
                let treated = .serializer.beginSequence(elemType, data, typeArr.count)
                defer .serializer.endSequence()
                if treated
                {
                    return
                }

                var bufArr = cast([*] const u8, data)
                for typeArr.count
                {
                    try .writeValue(bufArr, elemType)
                    bufArr += elemType.sizeof
                }

                return
            }
        }

        #static if T == Write.TagBin2
        {
            fail UnsupportedFormatError{Errors.mkString(Format.toString("TagBin v2 cannot serialize type [[%]]", type.name))}
        }

        if .errorIfUnknown
        {
            fail UnsupportedFormatError{Errors.mkString(Format.toString("cannot serialize type [[%]]", type.name))}
        }
    }

    // Writes the struct `value` as a complete document to `result`.
    //
    // This is [[Core.Serialization.Encoder.start]], [[Core.Serialization.Encoder.writeValue]],
    // then [[Core.Serialization.Encoder.end]]. When appending, a returned error leaves the
    // existing bytes and cursor intact.
    mtd writeAll(result: *ConcatBuffer, value: any) fail
    {
        Swag.assert(Reflection.isStruct(Swag.kindOf(value)))
        let start     = result.position()
        let appending = ConcatBuffer.offsetOf(start) == result.count()
        defer #fail
        {
            if appending
            {
                result.truncate(start)
            }

            #static if T == Write.Xml
            {
                .serializer.abortWrite()
            }
        }

        #static if T == Write.TagBin2
        {
            // A plain record writes straight from its flat plan, with the same bytes.
            let rootType = assume cast(*const TypeInfoStruct, Swag.kindOf(value))
            // Tuples stay unsupported here, as on the general path.
            let fastPlan = try Serialization.TagBin2.fastPlanFor(rootType)
            if fastPlan and not fastPlan.usesValueNodes
            {
                var writer: Serialization.TagBin2.FastWriter
                let document = try writer.encode(fastPlan, cast([*] const u8, value.buffer))
                result.addBytes(document.toSlice())
                return
            }
        }

        try .start(result, Swag.kindOf(value))
        try .writeValue(value.buffer, Swag.kindOf(value))
        try .end()
    }
}

impl IEncoder for Encoder
{
    mtd impl isTextual()->bool => .serializer.isTextual()

    mtd impl start(result: *ConcatBuffer) fail
    {
        .serializer.startWrite(result)
        #static if T == Write.TagBin2
        {
            .serializer.beginRoot()
        }
        else
        {
            .serializer.beginRoot()
        }
    }

    mtd impl end() fail
    {
        #static if T == Write.Xml or T == Write.Json or T == Write.TagBin2
        {
            try .serializer.endRoot()
        }
        else
        {
            .serializer.endRoot()
        }
    }

    mtd impl beginField(val: Swag.TypeValue) fail
    {
        #static if T == Write.TagBin or T == Write.TagBin2
        {
            try .serializer.beginElement(val)
        }
        else
        {
            .serializer.beginElement(val)
        }

        .serializer.beginValue()
    }

    mtd impl endField(val: Swag.TypeValue) fail
    {
        .serializer.endValue()
        .serializer.endElement(val)
    }

    mtd impl beginSection(kind: SectionKind) fail
    {
        #static if T == Write.TagBin2
        {
            try .serializer.beginSection(kind)
        }
        else
        {
            .serializer.beginSection(kind)
        }
    }

    mtd impl endSection() fail
    {
        .serializer.endSection()
    }

    mtd impl write(data: [*] const void, type: typeinfo) fail
    {
        try .writeValue(data, type)
    }

    mtd impl writeBufferU8(data: maybe [*] const u8, count: u64) fail
    {
        #static if T == Write.TagBin2
        {
            try .serializer.writeBufferU8(data, count)
            return
        }
        else
        {
            if not data
            {
                if count
                {
                    fail SerializationError{"cannot write a null u8 buffer"}
                }

                return
            }

            let safeData = data
            let treated  = .serializer.beginSequence(u8, safeData, count)
            defer #nofail .serializer.endSequence()

            if not treated
            {
                var ptr = safeData
                for count
                {
                    .serializer.beginValue()
                    .serializer.writeNative(deref ptr)
                    .serializer.endValue()
                    ptr += 1
                }
            }
        }
    }

    mtd impl writeBool(value: bool)
    {
        #static if T == Write.TagBin2 { .serializer.writeBool(value) }
        else
        {
            .serializer.writeNative(value)
        }
    }

    mtd impl writeS8(value: s8)
    {
        #static if T == Write.TagBin2 { .serializer.writeS8(value) }
        else
        {
            .serializer.writeNative(value)
        }
    }

    mtd impl writeS16(value: s16)
    {
        #static if T == Write.TagBin2 { .serializer.writeS16(value) }
        else
        {
            .serializer.writeNative(value)
        }
    }

    mtd impl writeS32(value: s32)
    {
        #static if T == Write.TagBin2 { .serializer.writeS32(value) }
        else
        {
            .serializer.writeNative(value)
        }
    }

    mtd impl writeS64(value: s64)
    {
        #static if T == Write.TagBin2 { .serializer.writeS64(value) }
        else
        {
            .serializer.writeNative(value)
        }
    }

    mtd impl writeU8(value: u8)
    {
        #static if T == Write.TagBin2 { .serializer.writeU8(value) }
        else
        {
            .serializer.writeNative(value)
        }
    }

    mtd impl writeU16(value: u16)
    {
        #static if T == Write.TagBin2 { .serializer.writeU16(value) }
        else
        {
            .serializer.writeNative(value)
        }
    }

    mtd impl writeU32(value: u32)
    {
        #static if T == Write.TagBin2 { .serializer.writeU32(value) }
        else
        {
            .serializer.writeNative(value)
        }
    }

    mtd impl writeU64(value: u64)
    {
        #static if T == Write.TagBin2 { .serializer.writeU64(value) }
        else
        {
            .serializer.writeNative(value)
        }
    }

    mtd impl writeF32(value: f32)
    {
        #static if T == Write.TagBin2 { .serializer.writeF32(value) }
        else
        {
            .serializer.writeNative(value)
        }
    }

    mtd impl writeF64(value: f64)
    {
        #static if T == Write.TagBin2 { .serializer.writeF64(value) }
        else
        {
            .serializer.writeNative(value)
        }
    }

    mtd impl writeString(value: maybe string)
    {
        #static if T == Write.TagBin2 { .serializer.writeString(value) }
        else
        {
            .serializer.writeNative(value)
        }
    }
}
