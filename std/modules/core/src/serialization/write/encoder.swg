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
        where me keeps result
        where ends me

    // Finishes writing the document and reports errors detected during finalization.
    //
    // XML rejects unsupported value shapes and XML 1.0 forbidden characters here.
    mtd end() fail
        where ends me
        where ends any ConcatBuffer.firstBucket

    // Opens the field `val`.
    mtd beginField(val: Swag.TypeValue) fail
        where ends me
        where ends any ConcatBuffer.firstBucket

    // Closes a field that [[Core.Serialization.IEncoder.beginField]] opened.
    mtd endField(val: Swag.TypeValue) fail
        where ends me
        where ends any ConcatBuffer.firstBucket

    // Opens a section of kind `kind`.
    mtd beginSection(kind: SectionKind) fail
        where ends me
        where ends any ConcatBuffer.firstBucket

    // Closes the current section.
    mtd endSection() fail
        where ends me
        where ends any ConcatBuffer.firstBucket

    // Writes the value of type `type` stored at `data`.
    #[Swag.NeedsTrust("nothing says that the address shows a value of the type that the description states")]
    mtd write(data: [*] const void, type: typeinfo) fail
        where ends me
        where ends any ConcatBuffer.firstBucket

    // Writes the `count` bytes at `data` as one byte sequence.
    //
    // `data` can be null only when `count` is zero.
    #[Swag.NeedsTrust("nothing says how many bytes the address has")]
    mtd writeBufferU8(data: maybe [*] const u8, count: u64) fail
        where ends me
        where ends any ConcatBuffer.firstBucket

    // Writes a `bool`.
    mtd writeBool(value: bool)
        where ends me
        where ends any ConcatBuffer.firstBucket

    // Writes an `s8`.
    mtd writeS8(value: s8)
        where ends me
        where ends any ConcatBuffer.firstBucket

    // Writes an `s16`.
    mtd writeS16(value: s16)
        where ends me
        where ends any ConcatBuffer.firstBucket

    // Writes an `s32`.
    mtd writeS32(value: s32)
        where ends me
        where ends any ConcatBuffer.firstBucket

    // Writes an `s64`.
    mtd writeS64(value: s64)
        where ends me
        where ends any ConcatBuffer.firstBucket

    // Writes a `u8`.
    mtd writeU8(value: u8)
        where ends me
        where ends any ConcatBuffer.firstBucket

    // Writes a `u16`.
    mtd writeU16(value: u16)
        where ends me
        where ends any ConcatBuffer.firstBucket

    // Writes a `u32`.
    mtd writeU32(value: u32)
        where ends me
        where ends any ConcatBuffer.firstBucket

    // Writes a `u64`.
    mtd writeU64(value: u64)
        where ends me
        where ends any ConcatBuffer.firstBucket

    // Writes an `f32`.
    mtd writeF32(value: f32)
        where ends me
        where ends any ConcatBuffer.firstBucket

    // Writes an `f64`.
    mtd writeF64(value: f64)
        where ends me
        where ends any ConcatBuffer.firstBucket

    // Writes a string.
    mtd writeString(value: maybe string)
        where ends me
        where ends any ConcatBuffer.firstBucket
}

// Encodes reflected Swag values through a format backend such as [[Core.Serialization.Write.TagBin]] or [[Core.Serialization.Write.Json]].
//
// ```swag
// using Core.Serialization
//
// var buf:     ConcatBuffer
// var encoder: Encoder!{Write.TagBin}
// try encoder.writeAll(ref buf, myStruct)
// try File.writeAllBytes(file, buf)
// ```
//
// Can be serialized:
// - All simple types: `bool/u8/u16/u32/u64/s8/s16/s32/s64/rune/f32/f64`
// - A type value `typeinfo`, which will be saved as a CRC.
// - An interface. TagBin stores the concrete struct's stable [[Core.Serialization.TypeKey]] and value.
// - A struct.
// - A [[Core.String]].
// - A [[Core.Array]] of valid values.
// - A static array of valid values.
//
// > NOTE:
// > JSON can write borrowed `string` fields. Use [[Core.String]] for text that must also be read back from JSON.
//
// A struct can implement [[Core.Serialization.ISerialize]] to drive its own serialization. Otherwise it is saved field by field.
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
        where .serializer keeps result
        where ends .serializer
        where .serializer.output keeps result
    {
        .serializer.startWrite(result)
        .serializer.beginRoot()
    }

    // Starts serialization with a reflected root type.
    //
    // TagBin takes the stable record identity from `rootType`.
    // JSON ignores the type information; XML uses it to reject unsupported root shapes.
    mtd start(result: *ConcatBuffer, rootType: typeinfo) fail
        where .serializer keeps result
        where ends .serializer
        where .serializer.output keeps result
    {
        #static if T == Write.TagBin or T == Write.Xml
        {
            try .serializer.setRootType(rootType)
        }

        try .start(result)
    }

    // Finishes writing the document and reports errors detected during finalization.
    //
    // JSON rejects invalid UTF-8; XML rejects unsupported value shapes and XML 1.0 forbidden characters here.
    mtd end() fail
        where ends .serializer
        where ends .serializer.output
    {
        try .serializer.endRoot()
    }

    // Writes the field or element `typeVal`, whose value is stored at `data`.
    mtd writeTypeValue(typeVal: TypeValue, data: maybe [*] const void) fail
        where ends me
        where ends .serializer.output
        where ends any ConcatBuffer.firstBucket
    {
        if not typeVal.pointedType
        {
            fail SerializationError{"missing type value pointed type"}
        }

        if not data
        {
            fail SerializationError{"missing data for type value"}
        }

        try .openElement(typeVal)

        try .writeValue(data, typeVal.pointedType)
        .serializer.endElement(typeVal)
    }

    // Opens the element `typeVal`. Only TagBin can refuse one.
    #[Swag.Inline]
    private mtd openElement(typeVal: TypeValue) fail
    {
        #static if T == Write.TagBin
        {
            try .serializer.beginElement(typeVal)
        }
        else
        {
            .serializer.beginElement(typeVal)
        }
    }

    // Opens a sequence of `count` elements. Returns whether the backend wrote all of them at once.
    // Only TagBin can refuse one.
    #[Swag.Inline]
    private mtd openSequence(sequenceType: typeinfo, data: maybe [*] const void, count: u64)->bool fail
    {
        #static if T == Write.TagBin
        {
            return try .serializer.beginSequence(sequenceType, data, count)
        }
        else
        {
            return .serializer.beginSequence(sequenceType, data, count)
        }
    }

    // Writes the value of type `dataType` stored at `data`.
    mtd writeValue(data: [*] const void, dataType: maybe typeinfo) fail
        where ends me
        where ends .serializer.output
        where ends any ConcatBuffer.firstBucket
    {
        if not dataType
        {
            fail SerializationError{"missing data type"}
        }

        let declaredType = Reflection.resolveAliases(dataType)
        let type         = Reflection.enumUnderlyingType(declaredType)

        .serializer.beginValue()
        defer #nofail .serializer.endValue()

        if type.kind == .Native
        {
            .writeNativeValue(data, type, isEnum: Reflection.isEnum(declaredType))
            return
        }

        if Reflection.isType(type)
        {
            try .writeTypeReference(data)
            return
        }

        if Reflection.isInterface(type)
        {
            try .writeInterface(data, type)
            return
        }

        if type == Core.String
        {
            let text = cast(*const String, data)
            .serializer.writeNative(text.toString())
            return
        }

        let elementType = Reflection.dynamicArrayElementType(type)
        if elementType
        {
            let array = cast(*const Array!{u8}, data)
            try .writeItems(type, data, array.buffer, elementType, array.count)
            return
        }

        if Reflection.isStaticArray(type)
        {
            let arrayType = assume cast(*const TypeInfoArray, type)
            let items     = cast([*] const u8, data)
            try .writeItems(arrayType.pointedType, data, items, arrayType.pointedType, arrayType.count)
            return
        }

        if Reflection.isStruct(type) and not Reflection.isTuple(type)
        {
            let structType = assume cast(*const TypeInfoStruct, type)
            #static if T == Write.TagBin
            {
                try .writeTagBinRecord(data, structType)
            }
            else
            {
                try .writeStruct(data, structType)
            }

            return
        }

        #static if T == Write.TagBin
        {
            if Reflection.isTuple(type)
            {
                fail UnsupportedFormatError{"TagBin anonymous tuple records are unsupported"}
            }

            fail UnsupportedFormatError{Errors.mkString(Format.toString("TagBin cannot serialize type [[%]]", type.name))}
        }

        if not .errorIfUnknown
        {
            return
        }

        if Reflection.isTuple(type)
        {
            fail UnsupportedFormatError{"cannot serialize an anonymous struct"}
        }

        fail UnsupportedFormatError{Errors.mkString(Format.toString("cannot serialize type [[%]]", type.name))}
    }

    // Writes a native value. `type` is the underlying type when the value is an enum.
    private mtd writeNativeValue(data: [*] const void, type: typeinfo, isEnum: bool)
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

        case .Rune:
            #static if T == Write.TagBin
            {
                .serializer.writeRune(deref cast(*const rune, data))
            }
            else
            {
                .serializer.writeNative(deref cast(*const u32, data))
            }

        case .String:
            if isEnum
            {
                .serializer.writeNative(deref cast(*const maybe string, data))
                return
            }

            #static if T == Write.Json
            {
                .serializer.writeString(deref cast(*const maybe string, data))
            }
            else if T == Write.TagBin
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

        default:
            break
        }
    }

    // Writes a type value as the CRC of its name, or zero when it is null.
    private mtd writeTypeReference(data: [*] const void) fail
    {
        #static if T == Write.TagBin
        {
            fail UnsupportedFormatError{"TagBin type values need a registered stable type identity"}
        }
        else
        {
            let referred = deref cast(*const maybe typeinfo, data)
            .serializer.writeNative(referred ? .serializer.typeCrcOf(referred) : 0_u32)
        }
    }

    // Writes an interface value as the type of its object, the interface type, then the object.
    // An empty interface is a single null type.
    private mtd writeInterface(data: [*] const void, type: typeinfo) fail
    {
        #static if T == Write.TagBin
        {
            fail UnsupportedFormatError{"TagBin interface values need a registered stable type identity"}
        }
        else
        {
            let itf = cast(*const Swag.Interface, data)
            .serializer.beginSection(.Raw)
            defer #nofail .serializer.endSection()

            var objType: maybe typeinfo
            if itf.itable
            {
                objType = cast(maybe *const Swag.TypeInfo, deref itf.itable)
            }

            var typeVal: TypeValue
            typeVal.pointedType = #typeof(maybe typeinfo)
            try .writeTypeValue(typeVal, ref objType)
            if objType
            {
                var itfType: maybe typeinfo = type
                try .writeTypeValue(typeVal, ref itfType)
                if not itf.obj
                {
                    fail SerializationError{"missing interface object"}
                }

                typeVal.pointedType = objType
                try .writeTypeValue(typeVal, itf.obj)
            }
        }
    }

    // Writes the `count` elements at `items`. `sequenceType` and `data` are what the backend sees: the
    // array itself when it is dynamic, or the element type and the first element when it is static.
    private mtd writeItems(sequenceType: typeinfo,
                           data:        [*] const void,
                           items:       maybe [*] const u8,
                           elementType: typeinfo,
                           count:       u64) fail
    {
        #static if T == Write.TagBin
        {
            if Reflection.isString(elementType) and not Reflection.isEnum(elementType)
            {
                fail UnsupportedFormatError{"TagBin borrowed string arrays are unsupported; use Array!{Core.String}"}
            }

            if elementType == #typeof(u8)
            {
                try .serializer.writeBufferU8(items, count)
                return
            }
        }

        let treated = try .openSequence(sequenceType, data, count)
        defer .serializer.endSequence()
        if treated or not count
        {
            return
        }

        var item = unwrap items
        for _ in count
        {
            try .writeValue(item, elementType)
            item += elementType.sizeof
        }
    }

    // Writes a struct for a textual format, field by field unless it writes itself.
    private mtd writeStruct(data: [*] const void, type: *const TypeInfoStruct) fail
    {
        let itf = Swag.makeInterface(data, type, ISerialize)
        if itf != null and (try itf.write(me))
        {
            return
        }

        let treated = .serializer.beginStruct(type, data)
        defer #nofail .serializer.endStruct()
        if treated
        {
            return
        }

        // The plan computes the field filter and the keys once per type instead of once per value.
        let plan = try planFor(type)
        for ref field in plan.fields
        {
            let fieldData = cast([*] const u8, data) + field.value.offset
            if not itf or not (try itf.writeElement(field.value, fieldData, me))
            {
                try .writeTypeValue(field.value, fieldData)
            }
        }
    }

    // Writes a struct as a TagBin record, whose fields travel under their numeric IDs.
    private mtd writeTagBinRecord(data: [*] const void, type: *const TypeInfoStruct) fail
    {
        #static if T == Write.TagBin
        {
            if TagBin.isTagBinTaggedUnion(type)
            {
                fail UnsupportedFormatError{"TagBin tagged unions require reflected typed or named serialization"}
            }

            // A type that writes itself needs no valid schema, so it is asked before the plan is built.
            var plan = .serializer.planIfCached(type)
            if not plan or plan.hasISerialize
            {
                let itf = Swag.makeInterface(data, type, ISerialize)
                if itf != null and (try itf.write(me))
                {
                    return
                }
            }

            if not plan
            {
                plan = try .serializer.planFor(type)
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
                    fail UnsupportedFormatError{"TagBin field compression is not implemented"}
                }

                let fieldData = cast([*] const u8, data) + field.value.offset
                if try .writePlannedField(field, fieldData)
                {
                    continue
                }

                try .serializer.beginElementId(field.id)
                try .writeValue(fieldData, field.value.pointedType)
                .serializer.endElementId()
            }
        }
    }

    // Writes a TagBin field straight from its plan. Returns false when it needs the general path.
    private mtd writePlannedField(field: *const TagBinPlanField, data: [*] const u8)->bool fail
    {
        #static if T == Write.TagBin
        {
            if not (try .serializer.preparePlannedField(field.id, field.writeKind))
            {
                return false
            }

            .serializer.beginValue()
            scope
            {
                defer #nofail .serializer.endValue()
                if try .serializer.writePlannedField(field.id, field.writeKind, data)
                {
                    return true
                }
            }

            // The general path opens its own value: undo the node this attempt counted.
            .serializer.cancelValueNode()
        }

        return false
    }

    // Writes the struct `value` as a complete document to `result`.
    //
    // This is [[Core.Serialization.Encoder.start]], [[Core.Serialization.Encoder.writeValue]],
    // then [[Core.Serialization.Encoder.end]]. When appending, a returned error leaves the
    // existing bytes and cursor intact.
    mtd writeAll(result: *ConcatBuffer, value: const any) fail
        where .serializer keeps result
        where ends me
        where ends .serializer.output
        where ends result
        where ends any ConcatBuffer.firstBucket
        where .serializer.output keeps result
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

        #static if T == Write.TagBin
        {
            // A plain record writes straight from its flat plan, with the same bytes.
            let rootType = assume cast(*const TypeInfoStruct, Swag.kindOf(value))

            // Tuples stay unsupported here, as on the general path.
            let fastPlan = try Serialization.TagBin.fastPlanFor(rootType)
            if fastPlan and not fastPlan.usesValueNodes
            {
                var writer: Serialization.TagBin.FastWriter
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
        where .serializer keeps result
        where ends .serializer
        where .serializer.output keeps result
    {
        .serializer.startWrite(result)
        .serializer.beginRoot()
    }

    mtd impl end() fail
        where ends .serializer
        where ends .serializer.output
    {
        try .serializer.endRoot()
    }

    mtd impl beginField(val: Swag.TypeValue) fail
        where ends .serializer
        where ends .serializer.output
    {
        try .openElement(val)

        .serializer.beginValue()
    }

    mtd impl endField(val: Swag.TypeValue) fail
        where ends .serializer
        where ends .serializer.output
    {
        .serializer.endValue()
        .serializer.endElement(val)
    }

    mtd impl beginSection(kind: SectionKind) fail
        where ends .serializer
        where ends .serializer.output
    {
        #static if T == Write.TagBin
        {
            try .serializer.beginSection(kind)
        }
        else
        {
            .serializer.beginSection(kind)
        }
    }

    mtd impl endSection() fail
        where ends .serializer
        where ends .serializer.output
    {
        .serializer.endSection()
    }

    #[Swag.NeedsTrust("nothing says that the address shows a value of the type that the description states")]
    mtd impl write(data: [*] const void, type: typeinfo) fail
        where ends me
        where ends .serializer.output
        where ends any ConcatBuffer.firstBucket
    {
        try .writeValue(data, type)
    }

    #[Swag.NeedsTrust("nothing says how many bytes the address has")]
    mtd impl writeBufferU8(data: maybe [*] const u8, count: u64) fail
        where ends .serializer
        where ends .serializer.output
    {
        #static if T == Write.TagBin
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

            let treated = .serializer.beginSequence(u8, data, count)
            defer #nofail .serializer.endSequence()
            if not treated
            {
                for index in count
                {
                    .serializer.beginValue()
                    .serializer.writeNative(data[index])
                    .serializer.endValue()
                }
            }
        }
    }

    mtd impl writeBool(value: bool)->void
        where ends .serializer
        where ends .serializer.output => .serializer.writeNative(value)
    mtd impl writeS8(value: s8)->void
        where ends .serializer
        where ends .serializer.output => .serializer.writeNative(value)
    mtd impl writeS16(value: s16)->void
        where ends .serializer
        where ends .serializer.output => .serializer.writeNative(value)
    mtd impl writeS32(value: s32)->void
        where ends .serializer
        where ends .serializer.output => .serializer.writeNative(value)
    mtd impl writeS64(value: s64)->void
        where ends .serializer
        where ends .serializer.output => .serializer.writeNative(value)
    mtd impl writeU8(value: u8)->void
        where ends .serializer
        where ends .serializer.output => .serializer.writeNative(value)
    mtd impl writeU16(value: u16)->void
        where ends .serializer
        where ends .serializer.output => .serializer.writeNative(value)
    mtd impl writeU32(value: u32)->void
        where ends .serializer
        where ends .serializer.output => .serializer.writeNative(value)
    mtd impl writeU64(value: u64)->void
        where ends .serializer
        where ends .serializer.output => .serializer.writeNative(value)
    mtd impl writeF32(value: f32)->void
        where ends .serializer
        where ends .serializer.output => .serializer.writeNative(value)
    mtd impl writeF64(value: f64)->void
        where ends .serializer
        where ends .serializer.output => .serializer.writeNative(value)

    mtd impl writeString(value: maybe string)
        where ends .serializer
        where ends .serializer.output
    {
        #static if T == Write.TagBin
        {
            .serializer.writeString(value)
        }
        else
        {
            .serializer.writeNative(value)
        }
    }
}
