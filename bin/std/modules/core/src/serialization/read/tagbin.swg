#global namespace Serialization
#global namespace Read
#global public

using Swag, Core.Errors

// Byte array that holds a decompressed payload.
alias Buffer = Array!{u8}

// Highest ratio deflate can reach, one stored bit per output byte plus block
// overhead. A payload announcing more expansion than this is corrupt.
private const DeflateMaxExpansion = 1032_u64

// Checks the format's maximum Deflate expansion without overflowing a multiplication.
private func deflateExpansionFits(uncompressedSize, compressedSize: u64)->bool
{
    let requiredCompressed = uncompressedSize / DeflateMaxExpansion +
                             (uncompressedSize % DeflateMaxExpansion != 0 ? 1_u64 : 0)
    return compressedSize >= requiredCompressed
}

// Shape index of a field reference coming from a stream without shapes.
private const NoShapeIndex = 0xFFFFFFFF_u32

private struct TagBinElement
{
    parentInput:   const [..] u8?
    parentSection: *TagBinSection?
    resume:        u64
    tmpBuf:        *Buffer?
    rebased:       bool
    exact:         bool
}

// Raw TagBin arrays bypass per-value decoding, so validate closed enums in place,
// including enums nested in raw structs and fixed arrays.
private func hasValidClosedEnumValues(type: typeinfo, values: const [*] u8?, count: u64)->bool
{
    if count == 0
    {
        return true
    }

    let valueData    = unwrap values
    let resolvedType = Reflection.resolveAliases(type)
    let valueSize    = cast(u64, resolvedType.sizeof)

    if Reflection.isEnum(resolvedType)
    {
        if Reflection.hasAttribute(resolvedType, EnumFlags) or
           Reflection.hasAttribute(resolvedType, Incomplete)
        {
            return true
        }

        for index in count
        {
            let valueAddress = cast(const *void, valueData + index * valueSize)
            if not Reflection.hasDeclaredValue(resolvedType, valueAddress)
            {
                return false
            }
        }

        return true
    }

    if Reflection.isStruct(resolvedType)
    {
        let typeStruct = assume cast(const *TypeInfoStruct, resolvedType)
        for index in count
        {
            let value = valueData + index * valueSize
            for &field in typeStruct.fields
            {
                if not field.pointedType
                {
                    return false
                }

                if not hasValidClosedEnumValues(field.pointedType, value + field.offset, 1)
                {
                    return false
                }
            }
        }

        return true
    }

    if Reflection.isStaticArray(resolvedType)
    {
        let typeArray = assume cast(const *TypeInfoArray, resolvedType)
        for index in count
        {
            let value = valueData + index * valueSize
            if not hasValidClosedEnumValues(typeArray.pointedType, value, typeArray.count)
            {
                return false
            }
        }
    }

    return true
}

// Raw TagBin payloads bypass typed reads, so validate Boolean representations in place.
private func hasValidBooleanValues(type: typeinfo, values: const [*] u8?, count: u64)->bool
{
    if count == 0
    {
        return true
    }

    let valueData    = unwrap values
    let resolvedType = Reflection.resolveAliases(type)
    let valueSize    = cast(u64, resolvedType.sizeof)

    if Reflection.isBool(resolvedType)
    {
        for index in count
        {
            if valueData[index * valueSize] > 1
            {
                return false
            }
        }

        return true
    }

    if Reflection.isStruct(resolvedType)
    {
        let typeStruct = assume cast(const *TypeInfoStruct, resolvedType)
        for index in count
        {
            let value = valueData + index * valueSize
            for &field in typeStruct.fields
            {
                if not field.pointedType
                {
                    return false
                }

                if not hasValidBooleanValues(field.pointedType, value + field.offset, 1)
                {
                    return false
                }
            }
        }

        return true
    }

    if Reflection.isStaticArray(resolvedType)
    {
        let typeArray = assume cast(const *TypeInfoArray, resolvedType)
        for index in count
        {
            let value = valueData + index * valueSize
            if not hasValidBooleanValues(typeArray.pointedType, value, typeArray.count)
            {
                return false
            }
        }
    }

    return true
}

/*
Reads the TagBin binary format, which keys every field so a stream survives the evolution of its types.

A stream written by version V of a type reads into version V+1 after these changes:

- A new field. It keeps its default value.
- A removed field. The stored value is ignored.
- Reordered fields, as long as their names and types are the same.
- A renamed field that declares a stable [[Core.Serialization.Key]].

These type changes are supported:

- Conversion between integer, float, rune, and Boolean types.
- A new underlying type for an enum.
- A new size for a static array.
- Conversion from a static array to a [[Core.Array]], and back.
- Conversion from a single value to a static array or a [[Core.Array]], and back.
- A renamed interface implementation that declares a stable [[Core.Serialization.TypeKey]].
- An existing complex type that becomes [[Core.Serialization.Final]].

Trailing bytes after the shaped body or shape directory fail the read.

These attributes are supported:

- [[Core.Serialization.Version]]: the struct version, exposed while reading through [[Core.Serialization.Read.TagBin.version]].
- [[Core.Serialization.Schema]]: identifies and validates a root document independently from its type name.
- [[Core.Serialization.Key]]: gives one stable identity to a field.
- [[Core.Serialization.TypeKey]]: gives one stable identity to a serialized struct type.
- [[Core.Serialization.Final]]: loads and saves the struct without versioning, faster and smaller.

The persisted format is version 1. Earlier experimental layouts are not accepted.
*/
struct TagBin
{
    public
    {
        ignoreElements: Array!{String}        // Element names skipped while decoding.
        options:        TagBinOptions         // Compatibility behavior.
        diag:           TagBinDiagnostics     // What the decode had to tolerate. Inspect after reading.

        // Optionally identifies the document expected by the low-level streaming API.
        //
        // An empty value accepts any schema so generic inspectors can open a TagBin stream.
        // `readAll` always uses the root type's [[Core.Serialization.Schema]] instead.
        schema: String
    }

    stream:            ByteStream                      // Input cursor over the version 1 body.
    bodyBuffer:        Buffer                          // Owns the decompressed body of a compressed stream.
    shapes:            Array!{TagBinShape}             // Shape directory of a version 1 stream.
    freeSections:      ArrayPtr!{TagBinSection}        // Reusable section objects.
    sections:          ArrayPtr!{TagBinSection}        // Active section stack.
    convertNextNative: const *Swag.TypeInfoNative?     // Pending native conversion.
    convertValToArray: bool                            // Whether the next scalar becomes an array.
    convertArrayToVal: bool                            // Whether the next array becomes a scalar.
    elemStack:         Array!{TagBinElement}
    tmpPool:           ArrayPtr!{Buffer}
    fieldRefs:         Array!{*TagBinFieldRef}     // Scratch references used to order indexed field ranges.
    payloadSection:    *TagBinSection?             // Section bounding the current input buffer.
    expectedRootType:  typeinfo?                   // Root type supplied by [[Core.Serialization.Decoder.readAll]].
    shapeDirOffset:    u64                         // Body offset where the shape directory begins.
}

// Counters describing what a decode had to tolerate.
//
// They stay at zero for a stream that matches the current types exactly. A user of
// [[Core.Serialization.DecoderFlags.IgnoreStructFieldError]] should inspect them after
// reading: a load that silently dropped half its fields is what they exist to reveal.
struct TagBinDiagnostics
{
    public
    {
        fieldErrors:         u32     // Fields whose payload failed to decode and were reset or skipped.
        droppedStreamFields: u32     // Stream fields the current types no longer request.
        unknownTypes:        u32     // Element type crcs that resolved to no registered type.
        recoveredFields:     u32     // Sections that resumed through their field index after a positional failure.
        corruptPayloads:     u32     // Raw payload length mismatches and sections whose field index could not be used to resume.
    }
}

impl TagBinDiagnostics
{
    // Returns how many fields, element types and payloads of the stream the decoded value lacks.
    //
    // It sums field errors, dropped stream fields, unknown types and corrupt payloads.
    // Zero means the value holds everything the stream wrote.
    mtd const lostCount()->u32 => .fieldErrors + .droppedStreamFields + .unknownTypes + .corruptPayloads
}

// One field entry of a section index, locating its payload and the shape entry that describes it.
struct TagBinFieldRef
{
    public
    {
        seek:       u64      // Stream position of the field.
        shapeIndex: u32      // Index in the section shape, or 'NoShapeIndex'.
        consumed:   bool     // Whether the field was requested by the decode.
    }

    internal end: u64
}

// One field of a shape directory entry.
struct TagBinShapeField
{
    public
    {
        key:     String     // Stable, human-readable field key.
        crcType: u32        // Wire identity of the field type.
        flags:   Write.TagBinShapeFlags     // Per-field flags.
    }
}

// The field list of one struct type, stored once per version 1 stream.
struct TagBinShape
{
    public fields: Array!{TagBinShapeField}     // The fields, in written order.

    internal
    {
        fieldSlots:          HashTable!{string, u32}
        planSlots:           Array!{u32}
        mappedPlan:          const *Plan?
        slotsBuilt:          bool
        checkedPlan:         const *Plan?
        matchesPlan:         bool
        hasCompressedFields: bool
    }
}

// Tracks the decoding state of one open section.
struct TagBinSection
{
    public
    {
        mapSeek:       HashTable!{String, TagBinFieldRef}     // Field index for an ad-hoc section, keyed by readable identity.
        afterFatSeek:  u64                     // Stream position right after the section and its fat.
        fatSeek:       u64                     // Stream position of the fat table.
        fatCount:      u64                     // Number of fat entries.
        payloadStart:  u64                     // Stream position of the first payload byte.
        consumedCount: u64                     // How many indexed fields the decode requested.
        posIndex:      u64                     // Next field index in positional mode.
        version:       u32                     // Struct version stored in the stream for this section.
        kind:          SectionKind             // How the values of the section are framed.
        positional:    bool                    // Shape matches the plan, so fields are read in order.
        mapLoaded:     bool                    // Whether the section's keyed lookup is ready.
        shape:         const *TagBinShape?     // Shape describing the stream fields.
        plan:          const *Plan?            // The reader plan of the struct, when known.
    }

    internal
    {
        shapedFields:    Array!{TagBinFieldRef}
        shapeId:         u32
        elementDepth:    u64
        recoveryFailed:  bool
        previousPayload: *TagBinSection?
    }
}

// Selects how a [[Core.Serialization.Read.TagBin]] reacts to data it was not written for.
struct TagBinOptions
{
    public tryForward: bool     // Whether a struct version newer than the reader's is read anyway instead of failing with [[Core.Errors.InvalidVersion]]
}

private impl TagBin
{
    // Pushes a reset section on the stack, reusing a released one when possible.
    mtd newSection()->*TagBinSection
    {
        var ptr: *TagBinSection?
        if .freeSections.count
        {
            let recycled = unwrap .freeSections.popBack()
            recycled.mapSeek.clear()
            recycled.shapedFields.clear()
            .sections.add(recycled)
            ptr = recycled
        }
        else
        {
            ptr = .sections.addNew()
        }

        let sec = ptr
        sec.version         = 0
        sec.consumedCount   = 0
        sec.posIndex        = 0
        sec.positional      = false
        sec.mapLoaded       = false
        sec.recoveryFailed  = false
        sec.shape           = null
        sec.plan            = null
        sec.elementDepth    = .elemStack.count
        sec.previousPayload = .payloadSection
        .payloadSection     = sec
        return sec
    }

    // Pops the current section and keeps it for reuse.
    mtd releaseSection()
    {
        let sec = unwrap .sections.popBack()
        .payloadSection = sec.previousPayload
        .freeSections.add(sec)
    }

    mtd acquireTmpBuf()->*Buffer
    {
        if .tmpPool.count
        {
            let b = unwrap .tmpPool.popBack()
            b.clear()
            return b
        }

        return .tmpPool.allocate()
    }

    mtd releaseTmpBuf(b: *Buffer)
    {
        b.clear()
        .tmpPool.add(b)
    }

    // Returns the number of unread bytes.
    mtd remaining()->u64 => .stream.length() - .stream.seek

    // Returns unread payload bytes without crossing the active section's index.
    // A compressed field installs a new stream, so only sections opened inside that
    // decompressed payload use offsets relative to it.
    mtd remainingPayload()->u64
    {
        let seek = .stream.seek
        let sec  = .payloadSection
        let size = .stream.length()
        if not sec
        {
            return size - seek
        }

        // A section inherits or checks its enclosing limit when it opens.
        let sectionEnd = sec.kind == .Unordered and seek < sec.fatSeek ? sec.fatSeek : sec.afterFatSeek
        let end        = Math.min(size, sectionEnd)
        return seek < end ? end - seek : 0_u64
    }

    // Reads a varint-sized UTF-8 string from the current stream.
    mtd readWireString()->String fail
    {
        var result: #returntype
        let count = try .stream.readVarint()
        if count > .remainingPayload()
        {
            fail SerializationError{"string runs past the end of its section"}
        }

        result.reserve(count + 1)
        let buffer = unwrap result.buffer
        try .stream.readBytes(buffer, count)
        buffer[count] = 0
        result.length = count
        return result
    }

    // Returns whether a value stored as `fromType` can be read as `toType`, arming the conversion it needs.
    mtd canConvertType(toType, fromType: typeinfo?)->bool
    {
        if toType == fromType
        {
            return true
        }

        if not toType or not fromType
        {
            return false
        }

        // An enum travels as its underlying type, so conversions consider that type: a
        // changed underlying width then reads as an ordinary native conversion.
        var dstType = toType
        var srcType = fromType
        if Reflection.isEnum(dstType)
        {
            dstType = Reflection.enumUnderlyingType(dstType)
        }

        if Reflection.isEnum(srcType)
        {
            srcType = Reflection.enumUnderlyingType(srcType)
        }

        if dstType == srcType
        {
            if Reflection.isSimpleNative(dstType)
            {
                .convertNextNative = assume cast(const *Swag.TypeInfoNative?, srcType)
            }

            return true
        }

        var fromStruct: const *Swag.TypeInfoStruct?
        var toStruct:   const *Swag.TypeInfoStruct?

        if Reflection.isStruct(srcType)
        {
            fromStruct = assume cast(const *Swag.TypeInfoStruct?, srcType)
        }

        if Reflection.isStruct(dstType)
        {
            toStruct = assume cast(const *Swag.TypeInfoStruct?, dstType)
        }

        // s64/float/bool/rune to s64/float/bool/rune
        if Reflection.isSimpleNative(dstType) and Reflection.isSimpleNative(srcType)
        {
            .convertNextNative = assume cast(const *Swag.TypeInfoNative?, srcType)
            return true
        }

        if Reflection.isStaticArray(srcType)
        {
            let fromArr = assume cast(const *Swag.TypeInfoArray, srcType)

            // Array to array, this is fine, we will deal with size change
            if Reflection.isStaticArray(dstType)
            {
                let toArr = assume cast(const *Swag.TypeInfoArray, dstType)
                if .canConvertType(toArr.pointedType, fromArr.pointedType)
                {
                    return true
                }
            }

            else if toStruct
            {
                // Static array to dynamic array
                if Reflection.isDynamicArray(toStruct)
                {
                    if .canConvertType(Reflection.dynamicArrayElementType(toStruct), fromArr.pointedType)
                    {
                        return true
                    }
                }
                // Static array to single struct value
                else if .canConvertType(dstType, fromArr.pointedType)
                {
                    .convertArrayToVal = true
                    return true
                }
            }
            // Static array to single value
            else if .canConvertType(dstType, fromArr.pointedType)
            {
                .convertArrayToVal = true
                return true
            }
        }
        else if fromStruct
        {
            // Dynamic array to something...
            if Reflection.isDynamicArray(fromStruct)
            {
                // Dynamic array to Static array
                if Reflection.isStaticArray(dstType)
                {
                    let toArr = assume cast(const *Swag.TypeInfoArray, dstType)
                    if .canConvertType(toArr.pointedType, Reflection.dynamicArrayElementType(fromStruct))
                    {
                        return true
                    }
                }
                // Dynamic array to dynamic array
                else if toStruct and Reflection.isDynamicArray(toStruct)
                {
                    if .canConvertType(Reflection.dynamicArrayElementType(toStruct), Reflection.dynamicArrayElementType(fromStruct))
                    {
                        return true
                    }
                }
                // Dynamic array to single value
                else if .canConvertType(dstType, Reflection.dynamicArrayElementType(fromStruct))
                {
                    .convertArrayToVal = true
                    return true
                }
            }
        }

        if Reflection.isStaticArray(dstType)
        {
            let toArr = assume cast(const *Swag.TypeInfoArray, dstType)

            // Conversion from simple value to array
            if .canConvertType(toArr.pointedType, srcType)
            {
                .convertValToArray = true
                return true
            }
        }
        else if toStruct
        {
            // To dynamic array...
            if Reflection.isDynamicArray(toStruct)
            {
                // Conversion from simple value to Core.Array
                if (not fromStruct or not Reflection.isDynamicArray(fromStruct)) and
                   .canConvertType(Reflection.dynamicArrayElementType(toStruct), srcType)
                {
                    .convertValToArray = true
                    return true
                }
            }
            // A statically requested structured payload is self-framed. Its source type
            // name is not part of the compatibility contract.
            else if fromStruct and not Reflection.isDynamicArray(fromStruct)
            {
                return true
            }
        }

        return false
    }

    // Loads the readable key and offset pairs of an ad-hoc section into its field index.
    mtd loadSectionFat(sec: *TagBinSection) fail
    {
        let savedSeek = .stream.position()
        .stream.setPosition(sec.fatSeek)
        defer .stream.setPosition(savedSeek)

        if 4 > .remainingPayload()
        {
            fail SerializationError{"fat table runs past the end of its section"}
        }

        let sig = try .stream.readNative!{u32}()
        if sig != Write.TagBinSignature.Fat
        {
            fail SerializationError{"invalid fat signature"}
        }

        var fatCount = sec.fatCount
        while fatCount
        {
            var key = try .readWireString()
            if 8 > .remainingPayload()
            {
                fail SerializationError{"fat table runs past the end of its section"}
            }

            let seek = try .stream.readNative!{u64}()
            if seek < sec.payloadStart or seek >= sec.fatSeek
            {
                fail SerializationError{"field offset runs past the payload area"}
            }

            if sec.mapSeek.contains(key)
            {
                fail SerializationError{"serialized field key is duplicated"}
            }

            sec.mapSeek.add(#move key, {seek: seek, shapeIndex: NoShapeIndex})
            fatCount -= 1
        }

        try .setFieldEnds(sec)
        sec.mapLoaded    = true
        sec.afterFatSeek = .stream.position()
    }

    // Index records can arrive in any order. A field ends where its physical successor starts.
    mtd setFieldEnds(sec: *TagBinSection) fail
    {
        defer .fieldRefs.clear()
        .fieldRefs.reserve(sec.fatCount)
        if sec.shape
        {
            for &reference in sec.shapedFields
            {
                .fieldRefs.add(reference)
            }
        }
        else
        {
            for &key, reference in sec.mapSeek
            {
                discard key
                .fieldRefs.add(reference)
            }
        }

        .fieldRefs.sort(func||(left, right) => left.seek <=> right.seek)
        for reference, index in .fieldRefs
        {
            let next = index + 1
            let end  = next < .fieldRefs.count ? .fieldRefs[next].seek : sec.fatSeek
            if end == reference.seek
            {
                fail SerializationError{"field offsets are duplicated"}
            }

            reference.end = end
        }
    }

    // Opens a section of a version 1 stream.
    //
    // The supplied plan selects positional reads when it matches the stream shape.
    // If building the field index fails after the section is pushed, release the section
    // before control returns to its parent.
    mtd openSection(kind: SectionKind, plan: const *Plan?) fail
    {
        if kind == .Raw
        {
            // A raw section starts with its byte length, so the end of the decode can be
            // verified against what was written.
            let available = .remainingPayload()
            if #sizeof(u64) > available
            {
                fail SerializationError{"raw section header runs past the end of its section"}
            }

            let rawLen = try .stream.readNative!{u64}()
            if rawLen > available - #sizeof(u64)
            {
                .diag.corruptPayloads += 1
                fail SerializationError{"raw section runs past the end of the stream"}
            }

            let sec = .newSection()
            sec.kind         = kind
            sec.plan         = plan
            sec.payloadStart = .stream.position()
            sec.afterFatSeek = sec.payloadStart + rawLen
            return
        }

        if kind != .Unordered
        {
            let enclosingEnd = .stream.position() + .remainingPayload()
            let sec = .newSection()
            sec.kind         = kind
            sec.plan         = plan
            sec.afterFatSeek = enclosingEnd
            return
        }

        let available    = .remainingPayload()
        let enclosingEnd = .stream.position() + available
        if 2 * #sizeof(u32) + #sizeof(u64) > available
        {
            fail SerializationError{"section header runs past the end of its section"}
        }

        let sig = try .stream.readNative!{u32}()
        if sig != Write.TagBinSignature.Fat
        {
            fail SerializationError{"invalid fat signature"}
        }

        let shapeId = try .stream.readNative!{u32}()
        if shapeId == Write.TagBinAdHocShape
        {
            if 2 * #sizeof(u32) + 2 * #sizeof(u64) > available
            {
                fail SerializationError{"ad-hoc section header runs past the end of its section"}
            }

            let fatSeek      = try .stream.readNative!{u64}()
            let fatCount     = try .stream.readNative!{u64}()
            let payloadStart = .stream.position()
            if fatSeek < payloadStart or fatSeek > enclosingEnd
            {
                fail SerializationError{"fat table runs past the end of its section"}
            }

            if enclosingEnd - fatSeek < #sizeof(u32)
            {
                fail SerializationError{"fat table runs past the end of its section"}
            }

            if fatCount > (enclosingEnd - fatSeek - #sizeof(u32)) / 9
            {
                fail SerializationError{"fat table count runs past the end of its section"}
            }

            let sec = .newSection()
            sec.kind         = kind
            sec.plan         = plan
            sec.fatSeek      = fatSeek
            sec.fatCount     = fatCount
            sec.payloadStart = payloadStart

            // The enclosing boundary protects table reads until the actual end is known.
            sec.afterFatSeek = enclosingEnd

            catch .loadSectionFat(sec)
            {     // The section is already live, so hand it back before reporting.
                .releaseSection()
                fail Swag.err
            }

            return
        }

        if shapeId >= .shapes.count
        {
            fail SerializationError{"invalid shape identifier"}
        }

        let shape = .shapes.storage() + shapeId

        let fatSeek      = try .stream.readNative!{u64}()
        let payloadStart = .stream.position()
        if fatSeek < payloadStart or fatSeek > enclosingEnd
        {
            fail SerializationError{"fat table runs past the end of its section"}
        }

        if shape.fields.count > (enclosingEnd - fatSeek) / #sizeof(u32)
        {
            fail SerializationError{"fat table runs past the end of its section"}
        }

        let afterFatSeek = fatSeek + shape.fields.count * #sizeof(u32)

        let sec = .newSection()
        defer #fail .releaseSection()
        sec.kind         = kind
        sec.plan         = plan
        sec.shape        = shape
        sec.shapeId      = shapeId
        sec.fatSeek      = fatSeek
        sec.fatCount     = shape.fields.count
        sec.payloadStart = payloadStart
        sec.afterFatSeek = afterFatSeek

        // An identical shape lets each field use the next offset as its bound without
        // building a lookup table. Ignored and custom fields force keyed lookup.
        if plan and not plan.hasCustom and .ignoreElements.isEmpty()
        {
            if .matchesPlan(shape, plan)
            {
                sec.positional = true
                return
            }
        }

        try .loadShapedFat(sec)
    }

    // Repeated instances of a shape share its compatibility check.
    mtd matchesPlan(shape: *TagBinShape, plan: const *Plan)->bool
    {
        if shape.checkedPlan != plan
        {
            shape.matchesPlan = .shapeMatchesPlan(shape, plan)
            shape.checkedPlan = plan
        }

        return shape.matchesPlan
    }

    #[Swag.Inline]
    func copyNumericBody(plan: const *Plan, destination: [*] u8, source: const [*] u8)
    {
        if plan.numericRuns.isEmpty()
        {
            Memory.copyOverlapping(destination, source, plan.numericSize)
            return
        }

        var packed = source
        for &run in plan.numericRuns
        {
            Memory.copyOverlapping(destination + run.offset, packed, run.size)
            packed += run.size
        }
    }

    // Checks every record before allocating or touching storage so compatibility can retry the same input.
    mtd readNumericRecords(valueType: typeinfo?, data: *u8?, count: u64, dynamicArray: bool)->bool
    {
        if not valueType or not data or not count or not .ignoreElements.isEmpty()
        {
            return false
        }

        let type = Reflection.resolveAliases(valueType)
        if not Reflection.isStruct(type) or type == String or Reflection.isDynamicArray(type)
        {
            return false
        }

        let plan = catch planFor(assume cast(const *Swag.TypeInfoStruct, type))
        {
            return false
        }

        if not plan.numericSize
        {
            return false
        }

        const PrefixSize = #sizeof(TagBinStructPrefix)
        let offsetsSize = plan.numericOffsets.count * #sizeof(u32)
        let rowSize     = PrefixSize + plan.numericSize + offsetsSize
        if count > .remainingPayload() / rowSize or count > Swag.U64.Max / plan.numericStride
        {
            return false
        }

        let start = .stream.position()
        let input = .stream.data() + start
        var prefix: TagBinStructPrefix
        Memory.copy(&prefix, input, PrefixSize)
        if prefix.signature != .Version or
           prefix.version != plan.version or
           prefix.fat != .Fat or
           prefix.shape >= .shapes.count
        {
            return false
        }

        let shape = .shapes.storage() + prefix.shape
        if shape.hasCompressedFields or not .matchesPlan(shape, plan)
        {
            return false
        }

        prefix.fatSeek = start + PrefixSize + plan.numericSize
        let offsets = plan.numericOffsets.storage()
        var record  = input
        for count
        {
            if Memory.compare(record, &prefix, PrefixSize) != 0 or
               Memory.compare(record + PrefixSize + plan.numericSize, offsets, offsetsSize) != 0
            {
                return false
            }

            prefix.fatSeek += rowSize
            record         += rowSize
        }

        var destination = cast([*] u8, data)
        if dynamicArray
        {
            Reflection.reserveDynamicArray(data, valueType, count)
            destination = cast(*Array!{u8}, data).storage()
        }

        var source = input + PrefixSize
        for count
        {
            copyNumericBody(plan, destination, source)
            destination += plan.numericStride
            source      += rowSize
        }

        if dynamicArray
        {
            cast(*Array!{u8}, data).count = count
        }

        .stream.setPosition(start + count * rowSize)
        return true
    }

    // A repeated shape needs only one lookup table. The keys borrow its owned field names.
    mtd buildFieldSlots(shape: *TagBinShape) fail
    {
        if shape.slotsBuilt
        {
            return
        }

        shape.fieldSlots.clear()
        let count = shape.fields.count
        if count > Swag.U32.Max
        {
            fail SerializationError{"shape has too many fields"}
        }

        if count
        {
            shape.fieldSlots.reserve(count * 2)
        }

        for &field, index in shape.fields
        {
            let key = field.key.toString()
            if shape.fieldSlots.contains(key)
            {
                fail SerializationError{"serialized field key is duplicated"}
            }

            shape.fieldSlots.add(key, cast(u32, index))
        }

        shape.slotsBuilt = true
    }

    // A skipped value may have no bytes. Native values and compression framing cannot.
    mtd checkEmptyField(field: const *TagBinShapeField) fail
    {
        let type = Reflection.typeFromCrc(field.crcType)
        if field.flags.has(.Compressed) or
           Reflection.isSimpleNative(type) or
           Reflection.isType(type) or
           field.crcType == wireTypeCrc(String)
        {
            fail SerializationError{"field index leaves a known value without a payload"}
        }
    }

    // Stores instance offsets by shape slot. Writer-ordered offsets already delimit each field.
    mtd loadShapedFat(sec: *TagBinSection) fail
    {
        let shape = .shapes.storage() + sec.shapeId
        try .buildFieldSlots(shape)
        if sec.afterFatSeek > .stream.length()
        {
            fail SerializationError{"fat table runs past the end of its section"}
        }

        let payloadSize = sec.fatSeek - sec.payloadStart
        sec.shapedFields.resize(sec.fatCount)
        let ranges  = sec.shapedFields.toSlice()
        var ordered = true
        for &range, index in ranges
        {
            let offset = .shapedOffset(sec, index)
            if offset > payloadSize
            {
                fail SerializationError{"field offset runs past the payload area"}
            }

            let seek = sec.payloadStart + offset
            range[] = {seek: seek, shapeIndex: cast(u32, index), consumed: index < sec.posIndex}
            if index
            {
                let previous = &ranges[index - 1]
                if seek == previous.seek
                {
                    try .checkEmptyField(shape.fields.storage() + index - 1)
                }

                ordered      = ordered and seek >= previous.seek
                previous.end = seek
            }
        }

        if not ordered
        {
            // Older streams can store distinct payloads in a different physical order.
            try .setFieldEnds(sec)
        }
        else if ranges.count
        {
            let last = ranges.count - 1
            if ranges[last].seek == sec.fatSeek
            {
                try .checkEmptyField(shape.fields.storage() + last)
            }

            ranges[last].end = sec.fatSeek
        }

        sec.consumedCount = sec.posIndex
        sec.mapLoaded     = true
    }

    // Returns true when a stream shape lists exactly the fields of a reader plan.
    mtd shapeMatchesPlan(shape: const *TagBinShape, plan: const *Plan)->bool
    {
        if shape.fields.count != plan.fields.count
        {
            return false
        }

        for i in shape.fields.count
        {
            if shape.fields[i].key != plan.fields[i].key
            {
                return false
            }

            if shape.fields[i].crcType != plan.fields[i].wireCrc
            {
                return false
            }
        }

        return true
    }

    // Reads a shaped offset without moving the cursor. The section already checked the table range.
    mtd shapedOffset(sec: const *TagBinSection, index: u64)->u64
    {
        var offset: u32
        Memory.copy(&offset, .stream.data() + sec.fatSeek + index * #sizeof(u32), #sizeof(u32))
        return offset
    }

    // Keeps absolute offsets inside a shorter view so nested framed values keep their wire offsets.
    mtd openElement(end: u64, exact = false)
    {
        .elemStack.add({parentInput: .stream.readBuffer, resume: end, exact: exact})
        .stream.readBuffer = Swag.makeSlice(.stream.data(), end)
    }

    // Restores the preceding stream and reports whether an exact range was left unread.
    mtd closeElementView()->bool
    {
        .convertNextNative = null
        .convertValToArray = false
        .convertArrayToVal = false

        Swag.assert(not .elemStack.isEmpty())
        let ctx        = .elemStack.popBack()
        let incomplete = ctx.exact and .stream.position() != .stream.length()
        if ctx.parentInput
        {
            .stream.readBuffer = ctx.parentInput
            .stream.seek       = ctx.resume
        }

        if ctx.rebased
        {
            .payloadSection = ctx.parentSection
        }

        if ctx.tmpBuf
        {
            .releaseTmpBuf(ctx.tmpBuf)
        }

        return incomplete
    }

    // Gives a compression-framed field its own offset origin and remembers its enclosing view.
    mtd useElementPayload(bytes: const [..] u8, storedSize: u64)
    {
        let element = .elemStack.backPtr()
        if not element.parentInput
        {
            element.parentInput = .stream.readBuffer
            element.resume      = .stream.position() + storedSize
        }

        element.parentSection = .payloadSection
        element.rebased       = true
        .stream               = ByteStream.openRead(bytes)
        .payloadSection       = null
    }

    // Opens the compression-framed payload when the element's flags request it.
    mtd enterElementPayload(compressed: bool, val: TypeValue) fail
    {
        if not compressed
        {
            return
        }

        if 2 * #sizeof(u64) > .remainingPayload()
        {
            fail SerializationError{"compressed payload header runs past the end of its section", field: val}
        }

        let uncompressedSize = try .stream.readNative!{u64}()
        let compressedSize   = try .stream.readNative!{u64}()

        // Both sizes come from the stream, so a truncated or foreign payload can
        // name any value at all. The compressed run must fit in what is left,
        // otherwise the element is not readable.
        if compressedSize > .remainingPayload()
        {
            fail SerializationError{"compressed payload runs past the end of the stream", field: val}
        }

        let element = .elemStack.backPtr()
        if element.parentInput and compressedSize != .stream.length() - .stream.position()
        {
            fail SerializationError{"compressed payload does not fill its field", field: val}
        }

        if not deflateExpansionFits(uncompressedSize, compressedSize)
        {
            fail SerializationError{"corrupted compressed payload", field: val}
        }

        let input = Swag.makeSlice(.stream.remainingBytes().buffer, compressedSize)
        if uncompressedSize == compressedSize
        {
            .useElementPayload(input, compressedSize)
            return
        }

        let decompressedBuffer = .acquireTmpBuf()

        // The announced size passed the format ratio check above. Reserve it once,
        // and give the same size to the inflater as a hard output limit.
        decompressedBuffer.reserve(uncompressedSize)

        var decompressor: Core.Compress.Inflate
        var errOutcome:   Swag.Error
        catch decompressor.decompress(decompressedBuffer, input, maxOutputSize: uncompressedSize) as errOutcome
        let err = errOutcome.value()
        if err != null or decompressedBuffer.count != uncompressedSize
        {
            .releaseTmpBuf(decompressedBuffer)
            fail SerializationError{"corrupted compressed payload", field: val}
        }

        element.tmpBuf = decompressedBuffer
        .useElementPayload(decompressedBuffer.toSlice(), compressedSize)
    }

    // Matches the element type or arms a compatible conversion. Returns true for an exact match.
    mtd checkElementType(streamCrc: u32, val: TypeValue)->bool fail
    {
        let wantedCrc = wireTypeCrc(val.pointedType)
        if streamCrc == wantedCrc
        {
            return true
        }

        // We try to find a registered type with the crc from the stream.
        let streamType = Reflection.typeFromCrc(streamCrc)
        if not streamType
        {
            // A scalar has no self-validating framing, so reading an unknown type as
            // another width would silently produce garbage.
            var requested = val.pointedType orelse #typeof(u8)
            requested = Reflection.resolveAliases(requested)
            if Reflection.isEnum(requested)
            {
                requested = Reflection.enumUnderlyingType(requested)
            }

            if Reflection.isSimpleNative(requested)
            {
                .diag.unknownTypes += 1
                fail SerializationError{"unknown value type in the stream", field: val}
            }

            // Structured payloads are framed and decoded through the statically
            // requested shape. Their runtime type name is not part of the contract.
            return false
        }

        // The type exists, but we do not have a way to convert it to the requested
        // type.
        if not .canConvertType(val.pointedType, streamType)
        {
            fail SerializationError{"cannot convert field type", field: val}
        }

        // It's an array in the stream, but now we want a single value.
        // Skip the sequence header
        if .convertArrayToVal
        {
            .convertArrayToVal = false
            let sig = try .stream.readNative!{u32}()
            if sig != Write.TagBinSignature.Sequence
            {
                fail SerializationError{"stream is corrupted", field: val}
            }

            discard try .stream.readVarint()

            let arraySig = try .stream.readNative!{u32}()
            if arraySig != Write.TagBinSignature.Raw and arraySig != Write.TagBinSignature.UnRaw
            {
                fail SerializationError{"stream is corrupted", field: val}
            }

            if arraySig == Write.TagBinSignature.Raw
            {
                discard try .stream.readVarint()
            }
        }

        return false
    }

    // Remaps one reader plan to the writer's slots when the same shape is read repeatedly.
    mtd plannedSlot(sec: const *TagBinSection, plan: const *Plan, index: u64)->u32
    {
        let shape = .shapes.storage() + sec.shapeId
        if shape.mappedPlan != plan
        {
            shape.planSlots.resize(plan.fields.count)
            for &field, fieldIndex in plan.fields
            {
                let found = shape.fieldSlots.tryFind(field.key.toString())
                shape.planSlots[fieldIndex] = found ? found.value : NoShapeIndex
            }

            shape.mappedPlan = plan
        }

        return shape.planSlots[index]
    }

    // Looks up a field by its plan ordinal or its canonical key and marks it consumed.
    mtd findFieldRef(sec: *TagBinSection, val: TypeValue, plan: const *Plan? = null, index = 0_u64)->*TagBinFieldRef?
    {
        var field: *TagBinFieldRef?
        if sec.shape
        {
            var slot = NoShapeIndex
            if plan
            {
                slot = .plannedSlot(sec, plan, index)
            }
            else
            {
                let found = sec.shape.fieldSlots.tryFind(wireFieldKey(val))
                if found
                {
                    slot = found.value
                }
            }

            if slot != NoShapeIndex
            {
                field = sec.shapedFields.storage() + slot
            }
        }
        else
        {
            let entry = sec.mapSeek.tryFind(wireFieldKey(val))
            if entry
            {
                field = &entry.value
            }
        }

        if field and not field.consumed
        {
            field.consumed    = true
            sec.consumedCount += 1
        }

        return field
    }

    // Reads the stream header, re-bases the stream on the body, and loads the shape directory.
    mtd readShapedRoot(expectedRootType: typeinfo?) fail
    {
        let streamSchema = try .readWireString()
        if expectedRootType
        {
            let wantedSchema = wireSchema(expectedRootType)
            if streamSchema != wantedSchema
            {
                fail SerializationError{
                    Errors.mkString(Format.toString("document schema is [[%]], but the requested type needs [[%]]",
                                                    streamSchema,
                                                    wantedSchema))}
            }
        }
        else if not .schema.isEmpty() and streamSchema != .schema
        {
            fail SerializationError{
                Errors.mkString(Format.toString("document schema is [[%]], but the reader needs [[%]]",
                                                streamSchema,
                                                .schema))}
        }

        let flags = try .stream.readNative!{Write.TagBinHeaderFlags}()
        if cast(u32, flags) > cast(u32, Write.TagBinHeaderFlags.StreamCompressed)
        {
            fail SerializationError{"invalid TagBin header flags"}
        }

        let shapeDirOffset = try .stream.readNative!{u64}()
        .shapeDirOffset = shapeDirOffset

        if flags.has(.StreamCompressed)
        {
            let uncompressedSize = try .stream.readNative!{u64}()
            let compressedSize   = try .stream.readNative!{u64}()
            if compressedSize > .remaining()
            {
                fail SerializationError{"compressed body runs past the end of the stream"}
            }

            if compressedSize != .remaining()
            {
                fail SerializationError{"compressed body does not fill the remaining stream"}
            }

            if not deflateExpansionFits(uncompressedSize, compressedSize)
            {
                fail SerializationError{"corrupted compressed body"}
            }

            let rem = .stream.remainingBytes()
            if uncompressedSize == compressedSize
            {
                .stream = ByteStream.openRead(Swag.makeSlice(rem.buffer, compressedSize))
            }
            else
            {
                .bodyBuffer.reserve(uncompressedSize)

                var decompressor: Core.Compress.Inflate
                var errOutcome:   Swag.Error
                catch decompressor.decompress(&.bodyBuffer,
                                              Swag.makeSlice(rem.buffer, compressedSize),
                                              maxOutputSize: uncompressedSize) as errOutcome
                let err = errOutcome.value()
                if err != null or .bodyBuffer.count != uncompressedSize
                {
                    fail SerializationError{"corrupted compressed body"}
                }

                .stream = ByteStream.openRead(.bodyBuffer.toSlice())
            }
        }
        else
        {
            .stream = ByteStream.openRead(.stream.remainingBytes())
        }

        // Load the shape directory, then rewind to the first section.
        if shapeDirOffset > .stream.length()
        {
            fail SerializationError{"shape directory runs past the end of the stream"}
        }

        .stream.setPosition(shapeDirOffset)

        let sig = try .stream.readNative!{u32}()
        if sig != Write.TagBinSignature.ShapeDir
        {
            fail SerializationError{"invalid shape directory signature"}
        }

        var shapeCount = try .stream.readVarint()
        if shapeCount > .remaining()
        {
            fail SerializationError{"corrupted shape directory"}
        }

        .shapes.reserve(shapeCount)
        while shapeCount
        {
            let shape      = .shapes.emplaceInitAddress()
            var fieldCount = try .stream.readVarint()

            // Even an empty key needs a length byte, an identity and flags.
            if fieldCount > .remaining() / (1 + #sizeof(u32) + #sizeof(Write.TagBinShapeFlags))
            {
                fail SerializationError{"corrupted shape directory"}
            }

            shape.fields.reserve(fieldCount)
            while fieldCount
            {
                var sf: TagBinShapeField
                sf.key     = try .readWireString()
                sf.crcType = try .stream.readNative!{u32}()
                sf.flags   = try .stream.readNative!{Write.TagBinShapeFlags}()
                if cast(u8, sf.flags) > cast(u8, Write.TagBinShapeFlags.Compressed)
                {
                    fail SerializationError{"invalid shape field flags"}
                }

                shape.hasCompressedFields = shape.hasCompressedFields or sf.flags.has(.Compressed)
                shape.fields.add(sf)
                fieldCount -= 1
            }

            shapeCount -= 1
        }

        if .stream.position() != .stream.length()
        {
            fail SerializationError{"shape directory has trailing data"}
        }

        .stream = ByteStream.openRead(Swag.makeSlice(.stream.data(), shapeDirOffset))
    }
}

impl TagBin
{
    // Supplies the root type used to validate the document schema.
    #[Swag.NoDoc]
    mtd setExpectedRootType(type: typeinfo)
    {
        .expectedRootType = type
    }

    // Reads and resolves the stable key of a concrete interface object.
    #[Swag.NoDoc]
    mtd readInterfaceType()->typeinfo? fail
    {
        let key = try .readWireString()
        if key == ""
        {
            return null
        }

        let type = Reflection.typeFromKey(key)
        if not type
        {
            fail SerializationError{Errors.mkString(Format.toString("cannot resolve interface object key [[%]]", key))}
        }

        return type
    }

    // Starts reading the borrowed `input` and resets the diagnostics.
    mtd startRead(input: const [..] u8) fail
    {
        .stream = ByteStream.openRead(input)
        .shapes.clear()
        .bodyBuffer.clear()
        .sections.clear()
        .payloadSection = null
        for &element in .elemStack where element.tmpBuf
        {
            .releaseTmpBuf(element.tmpBuf)
        }

        .elemStack.clear()
        .convertNextNative = null
        .convertValToArray = false
        .convertArrayToVal = false
        .diag = {}
        .shapeDirOffset    = 0
    }

    // Reads the stream header.
    //
    // Validates the root signature and the only supported format marker.
    mtd beginRoot() fail
    {
        let expectedRootType = .expectedRootType
        .expectedRootType = null
        let sig = try .stream.readNative!{u32}()
        if sig != Write.TagBinSignature.Root
        {
            fail SerializationError{"invalid root signature"}
        }

        let mark = try .stream.readNative!{u32}()
        if mark != Write.TagBinVersion1
        {
            fail SerializationError{"unsupported TagBin format version"}
        }

        try .readShapedRoot(expectedRootType)
    }

    // Finishes reading the document.
    mtd endRoot() fail
    {
        if .stream.position() != .shapeDirOffset
        {
            fail SerializationError{"TagBin body does not end at its shape directory"}
        }
    }

    // Opens a section of kind `kind`.
    mtd beginSection(kind: SectionKind, _ = false) fail => try .openSection(kind, null)

    // Closes the current section and moves past its end.
    mtd endSection() fail
    {
        let sec = unwrap .sections.back()

        // A custom read can fail while a field still holds a shorter or rebased view.
        if .elemStack.count > sec.elementDepth
        {
            while .elemStack.count > sec.elementDepth
            {
                discard .closeElementView()
            }

            .diag.corruptPayloads += 1
        }

        if sec.kind == .Raw
        {
            // A raw section knows its byte length: a decode that consumed a
            // different amount read a layout that is not the one written. This runs
            // inside no-fail cleanup paths, so the mismatch is recorded and the stream
            // repositioned; [[Core.Serialization.Decoder.end]] turns it into an error
            // for a strict decode.
            if .stream.position() != sec.afterFatSeek
            {
                .diag.corruptPayloads += 1
                .stream.setPosition(sec.afterFatSeek)
            }
        }
        else if sec.kind == .Unordered
        {
            // Count the stream fields the decode never requested; they are data a
            // rewrite of the value would lose.
            if sec.mapLoaded and sec.consumedCount < sec.fatCount
            {
                .diag.droppedStreamFields += cast(u32, sec.fatCount - sec.consumedCount)
            }

            // Fat is after the datas. We need to be sure to point
            // to what's next.
            .stream.setPosition(sec.afterFatSeek)
        }

        .releaseSection()
    }

    // Opens the struct `structType` and returns whether it read all of its fields.
    //
    // Fails with [[Core.Errors.InvalidVersion]] when the stream holds a newer version of the
    // struct and `options.tryForward` is not set.
    mtd beginStruct(structType: typeinfo?, data: [*] u8?)->bool fail
    {
        var sig = try .stream.readNative!{u32}()
        if sig == Write.TagBinSignature.Raw
        {
            // A raw representation can only be loaded in place into a type that is still final.
            if not Reflection.hasAttribute(structType, Serialization.Final)
            {
                fail SerializationError{"cannot convert a type from final to non final"}
            }

            try .openSection(.Raw, null)
            return false
        }

        // Skip array in case of an array to value conversion
        if sig == Write.TagBinSignature.UnRaw
        {
            sig = try .stream.readNative!{u32}()
        }

        // Read struct version
        if sig != Write.TagBinSignature.Version
        {
            fail SerializationError{"invalid version signature"}
        }

        let streamVersion = try .stream.readNative!{u32}()

        var plan: const *Plan?
        if structType and Reflection.isStruct(structType)
        {
            plan = try planFor(assume cast(const *Swag.TypeInfoStruct, structType))
        }

        // Deal with version
        if plan and plan.hasVersion
        {
            // The stream version is more recent than the code that tries to read it.
            // Specific error, except if we want to try forward compatibility
            if not .options.tryForward and plan.version < streamVersion
            {
                fail InvalidVersion{wantedVersion: plan.version, foundVersion: streamVersion}
            }
        }

        try .openSection(.Unordered, plan)

        let section = unwrap .sections.back()
        section.version = streamVersion
        if data and
           plan and
           plan.numericSize and
           section.positional and
           not section.shape!.hasCompressedFields and
           section.fatSeek - section.payloadStart == plan.numericSize
        {
            let offsetsSize = plan.numericOffsets.count * #sizeof(u32)
            let input       = .stream.data()
            if Memory.compare(input + section.fatSeek, plan.numericOffsets.storage(), offsetsSize) == 0
            {
                copyNumericBody(plan, data, input + section.payloadStart)
                .stream.setPosition(section.fatSeek)
                return true
            }
        }

        return false
    }

    // Closes the struct that [[Core.Serialization.Read.TagBin.beginStruct]] opened.
    mtd endStruct() fail
    {
        try .endSection()
    }

    // Opens the field `val` and returns whether the stream contains it.
    mtd beginElement(val: TypeValue)->bool fail => try .beginElementImpl(val)

    // Opens a field already identified by a struct's compiled plan.
    #[Swag.NoDoc]
    mtd beginPlannedElement(plan: const *Plan, index: u64)->bool fail
    {
        let field = &plan.fields[index]
        return try .beginElementImpl(field.value, plan, index, field.wireCrc)
    }

    private mtd beginElementImpl(val: TypeValue, plan: const *Plan? = null, planIndex = 0_u64, crc = 0_u32)->bool fail
    {
        Swag.assert(not .sections.isEmpty(), "Missing a previous 'beginSection' call")

        let sec = unwrap .sections.back()
        if sec.recoveryFailed or .ignoreElements.contains(val.name)
        {
            .elemStack.add({})
            return false
        }

        // If section is raw, then we just have values without versionning
        if sec.kind == .Raw
        {
            .elemStack.add({})
            return true
        }

        // Shaped positional path: the shape is the plan, so the field is the
        // next one in the stream and carries no inline metadata.
        if sec.positional
        {
            let shape = unwrap sec.shape
            Swag.assert(sec.posIndex < shape.fields.count)
            let index = sec.posIndex
            let sf    = shape.fields.storage() + index
            Swag.assert((plan and sec.plan == plan and planIndex == index) or sf.key == wireFieldKey(val))
            sec.posIndex += 1

            catch
            {
                if not index and .shapedOffset(sec, 0) != 0
                {
                    fail SerializationError{"first field offset does not start at the section payload", field: val}
                }

                let payloadSize = sec.fatSeek - sec.payloadStart
                let next        = sec.posIndex < sec.fatCount ? .shapedOffset(sec, sec.posIndex) : payloadSize
                if next > payloadSize or sec.payloadStart + next < .stream.position()
                {
                    fail SerializationError{"field index does not delimit the next payload", field: val}
                }

                .openElement(sec.payloadStart + next, exact: true)
                defer #fail catch .endElement(val)
                try .enterElementPayload(sf.flags.has(.Compressed), val)
            }
            {
                .recoverElement()
                fail Swag.err
            }

            return true
        }

        // Shaped indexed path.
        if sec.shape
        {
            let mappedPlan = plan and sec.plan == plan and not plan.hasCustom ? plan : null
            let ent        = .findFieldRef(sec, val, mappedPlan, planIndex)
            if not ent
            {
                .elemStack.add({})
                return false
            }

            .stream.setPosition(ent.seek)
            let sf = sec.shape.fields.storage() + ent.shapeIndex

            .openElement(ent.end)
            defer #fail catch .endElement(val)
            try .enterElementPayload(sf.flags.has(.Compressed), val)

            let exact = (mappedPlan and sf.crcType == crc) or (try .checkElementType(sf.crcType, val))
            .elemStack.backPtr().exact = exact and sec.plan and not sec.plan.hasCustom
            return true
        }

        // Ad-hoc sections carry their readable key and type inline.
        let reqKey = wireFieldKey(val)
        if sec.mapLoaded
        {
            let ent = .findFieldRef(sec, val)
            if not ent
            {
                .elemStack.add({})
                return false
            }

            .stream.setPosition(ent.seek)
            .openElement(ent.end)
        }
        else
        {
            .elemStack.add({})
        }

        defer #fail catch .endElement(val)

        // Read the name signature.
        let fieldKey = try .readWireString()
        if fieldKey != reqKey
        {
            fail SerializationError{"serialized field key does not match the requested field", field: val}
        }

        // Read the type signature.
        let crcType = try .stream.readNative!{u32}()

        let flags      = try .stream.readNative!{Write.TagBinValueFlags}()
        let rawFlags   = cast(u8, flags)
        let knownFlags = cast(u8, Write.TagBinValueFlags.None | .Compressed)
        if not flags.has(.None) or (rawFlags & ~knownFlags)
        {
            fail SerializationError{"serialized value flags accept only 1 or 3", field: val}
        }

        try .enterElementPayload(flags.has(.Compressed), val)

        discard try .checkElementType(crcType, val)
        return true
    }

    // After a failed positional read, locate the remaining fields independently.
    #[Swag.NoDoc]
    mtd recoverElement()
    {
        let sec = unwrap .sections.back()
        if not sec.positional
        {
            return
        }

        sec.positional = false
        catch .loadShapedFat(sec)
        {
            sec.recoveryFailed    = true
            .diag.corruptPayloads += 1
            return
        }

        .diag.recoveredFields += 1
    }

    // Closes the current field and validates that an exact-layout value filled its payload.
    mtd endElement(val: TypeValue) fail
    {
        if .closeElementView()
        {
            fail SerializationError{"serialized value does not fill its field", field: val}
        }
    }

    // Does nothing: TagBin values need no opening mark.
    mtd beginValue() fail {}

    // Does nothing: TagBin values need no closing mark.
    mtd endValue() fail {}

    // Opens a sequence of `typeElem` values, stores its element count in `countElem`, and returns whether it read the elements in bulk.
    mtd beginSequence(typeElem: typeinfo?, data: *u8?, countElem: *u64)->bool fail
    {
        let orgCount = countElem[]
        if .convertValToArray
        {
            countElem[] = 1
        }
        else
        {
            let sig = try .stream.readNative!{u32}()
            if sig != Write.TagBinSignature.Sequence
            {
                fail SerializationError{"stream is corrupted"}
            }

            // 0 for a dynamic array, > 0 for a static array
            countElem[] = try .stream.readVarint()

            // Every element takes at least one byte, so a count beyond the remaining
            // bytes is corrupt. Checking here keeps a hostile count from driving the
            // allocations below.
            if countElem[] > .remainingPayload()
            {
                fail SerializationError{"sequence count runs past the end of the stream"}
            }
        }

        // If we need a value conversion, we must read element by element
        if .convertValToArray
        {
            .convertValToArray = false
            return false
        }

        // If we need a type conversion, we must read element by element
        if .convertNextNative
        {
            let sig = try .stream.readNative!{u32}()
            if sig != Write.TagBinSignature.Raw and sig != Write.TagBinSignature.UnRaw
            {
                fail SerializationError{"stream is corrupted"}
            }

            if sig == Write.TagBinSignature.Raw
            {
                discard try .stream.readVarint()
            }

            return false
        }

        // Dynamic array
        if Reflection.isDynamicArray(typeElem)
        {
            let valueType = Reflection.dynamicArrayElementType(typeElem)

            let sig = try .stream.readNative!{u32}()
            if sig != Write.TagBinSignature.Raw and sig != Write.TagBinSignature.UnRaw
            {
                fail SerializationError{"stream is corrupted"}
            }

            // The Raw/UnRaw signature records how the writer laid out the elements and is
            // authoritative. Honor it rather than re-deriving from this build's
            // isPodFinal(valueType): the two can legitimately disagree if the element type's
            // 'Serialization.Final' status changed since the data was written (or it resolves
            // differently across a module boundary). Trusting the local result instead would
            // read raw bytes as framed values, or the reverse, and desync the whole stream.
            if sig == Write.TagBinSignature.Raw
            {
                // Raw bytes can only be loaded in place if the element type is still a plain
                // POD (same property the writer required to emit Raw). This stays robust to a
                // 'Serialization.Final' toggle on a POD type, and fails cleanly rather than
                // corrupting memory if the type became non-POD.
                if not Reflection.isPod(valueType)
                {
                    fail SerializationError{"cannot load a raw array into a non-pod element type"}
                }

                let vt       = unwrap valueType
                let elemSize = vt.sizeof

                // Validate the payload against the remaining bytes before any
                // allocation, so a corrupt count cannot request arbitrary memory.
                if elemSize != 0 and countElem[] > .remainingPayload() / elemSize
                {
                    fail SerializationError{"raw sequence runs past the end of the stream"}
                }

                let byteCount = countElem[] * elemSize

                // The stream also records the written byte length: a different
                // one means the raw element layout changed since the write.
                let byteLen = try .stream.readVarint()
                if byteLen != byteCount
                {
                    fail SerializationError{"raw element layout changed"}
                }

                if byteCount > .remainingPayload()
                {
                    fail SerializationError{"raw sequence runs past the end of its section"}
                }

                Reflection.reserveDynamicArray(data, valueType, countElem[])
                let bufArr = cast(*Array!{u8}, unwrap data)
                if byteCount
                {
                    try .stream.readBytes(unwrap bufArr.buffer, byteCount)
                }

                if not hasValidClosedEnumValues(vt, bufArr.buffer, countElem[])
                {
                    fail SerializationError{"serialized value is not a member of the requested enum"}
                }

                if not hasValidBooleanValues(vt, bufArr.buffer, countElem[])
                {
                    fail SerializationError{"serialized boolean is not 0 or 1"}
                }

                bufArr.count = countElem[]
                return true
            }

            return .readNumericRecords(valueType, data, countElem[], dynamicArray: true)
        }
        // Static array
        else
        {
            let streamCount = countElem[]
            countElem[] = Math.min(orgCount, streamCount)

            let sig = try .stream.readNative!{u32}()
            if sig != Write.TagBinSignature.Raw and sig != Write.TagBinSignature.UnRaw
            {
                fail SerializationError{"stream is corrupted"}
            }

            // Honor the stream's layout signature (see the dynamic-array case above).
            if sig == Write.TagBinSignature.Raw
            {
                if not Reflection.isPod(typeElem)
                {
                    fail SerializationError{"cannot load a raw array into a non-pod element type"}
                }

                let te = unwrap typeElem
                if te.sizeof != 0 and streamCount > .remainingPayload() / te.sizeof
                {
                    fail SerializationError{"raw sequence runs past the end of the stream"}
                }

                let byteLen = try .stream.readVarint()
                if byteLen != streamCount * te.sizeof
                {
                    fail SerializationError{"raw element layout changed"}
                }

                if streamCount * te.sizeof > .remainingPayload()
                {
                    fail SerializationError{"raw sequence runs past the end of its section"}
                }

                if countElem[] and te.sizeof
                {
                    try .stream.readBytes(unwrap data, countElem[] * te.sizeof)
                }

                if not hasValidClosedEnumValues(te, data, countElem[])
                {
                    fail SerializationError{"serialized value is not a member of the requested enum"}
                }

                if not hasValidBooleanValues(te, data, countElem[])
                {
                    fail SerializationError{"serialized boolean is not 0 or 1"}
                }

                // The stream can hold more elements than the array does now; skip them
                // so the next value starts at the right position.
                if streamCount > countElem[]
                {
                    .stream.advance((streamCount - countElem[]) * te.sizeof)
                }

                return true
            }

            if orgCount == streamCount
            {
                return .readNumericRecords(typeElem, data, streamCount, dynamicArray: false)
            }
        }

        return false
    }

    // Does nothing: a TagBin sequence needs no closing mark.
    mtd endSequence() fail {}

    // Returns whether another element remains, consuming one from `countElem`.
    mtd toNextSequenceElement(countElem: *u64)->bool
    {
        if countElem[] == 0
        {
            return false
        }

        countElem[] -= 1
        return true
    }

    // Returns false, because TagBin is a binary format.
    mtd isTextual()->bool => false

    // Returns the version stored for the innermost struct being read, or zero outside any struct.
    mtd version()->u32
    {
        if .sections.isEmpty()
        {
            return 0
        }

        return .sections.back()!.version
    }

    /////////////////////////////////
    // VALUES
    /////////////////////////////////

    // Reads a value of type `NT`, converting it from the stored type when a conversion is armed.
    mtd(NT) readNative()->NT fail
    {
        #static if NT == Core.String
        {
            return try .readWireString()
        }

        else
        {
            let nativeSize = .convertNextNative ? .convertNextNative.sizeof : #sizeof(NT)
            if nativeSize > .remainingPayload()
            {
                fail Core.Errors.SerializationError{"value runs past the end of its section"}
            }

            if .convertNextNative
            {
                #[Swag.Safety(.All, false)]
                switch .convertNextNative.nativeKind
                {
                case .Bool: let value = try .stream.readNative!{u8}()
                    if value > 1
                    {
                        fail SerializationError{"serialized boolean is not 0 or 1"}
                    }

                    return cast(NT, value != 0)

                case .U8: let v = try .stream.readNative!{u8}()
                    return cast(NT, v)

                case .U16: let v = try .stream.readNative!{u16}()
                    return cast(NT, v)

                case .U32, .Rune: let v = try .stream.readNative!{u32}()
                    return cast(NT, v)

                case .U64: let v = try .stream.readNative!{u64}()
                    return cast(NT, v)

                case .S8: let v = try .stream.readNative!{s8}()
                    return cast(NT, v)

                case .S16: let v = try .stream.readNative!{s16}()
                    return cast(NT, v)

                case .S32: let v = try .stream.readNative!{s32}()
                    return cast(NT, v)

                case .S64: let v = try .stream.readNative!{s64}()
                    return cast(NT, v)

                case .F32: let v = try .stream.readNative!{f32}()
                    return cast(NT, v)

                case .F64: let v = try .stream.readNative!{f64}()
                    return cast(NT, v)

                default: break
                }
            }

            #static if NT == bool
            {
                let value = try .stream.readNative!{u8}()
                if value > 1
                {
                    fail SerializationError{"serialized boolean is not 0 or 1"}
                }

                return value != 0
            }

            return try .stream.readNative!{NT}()
        }
    }
}
