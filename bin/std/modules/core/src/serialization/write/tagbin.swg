#global namespace Serialization
#global namespace Write
#global public

using Swag, Core.Errors

// Version mark written after the root signature.
//
// This is the only supported TagBin generation. It deliberately differs from every
// historical marker, so obsolete data stops at the header instead of being interpreted
// with another layout.
const TagBinVersion1 = 0xFAFAFAFC_u32

// Header flags of a version 1 stream.
//
// These values are the on-disk format; never renumber them.
#[Swag.EnumFlags]
enum TagBinHeaderFlags: u32
{
    Zero = 0     // No option is enabled.
    StreamCompressed = 1     // The whole body is stored as one deflate payload.
}

// Marks written before the sections and elements of a TagBin stream.
//
// These values are the on-disk format; never renumber them.
enum TagBinSignature: u32
{
    Root     = 0xC0DE0000     // Root element of the serialization structure
    Fat      = 0xC0DE0001     // FAT table identifier for unordered sections
    Sequence = 0xC0DE0002     // Start of a sequence (array or list)
    Version  = 0xC0DE0003     // Indicates that a version number is present
    Raw      = 0xC0DE0004     // Indicates raw POD data with no structure
    UnRaw    = 0xC0DE0005     // Indicates non-POD structured data
    ShapeDir = 0xC0DE0006     // Shape directory of a version 1 stream
}

// Shape id of a section whose fields are self-described in the stream rather than referenced from the shape directory.
//
// Used for dynamic fields written through [[Core.Serialization.Serializer.serialize]] and for
// types that drive their own fields with [[Core.Serialization.ISerialize]].
const TagBinAdHocShape = 0xFFFFFFFF_u32

// Additional signature for each value in an ad-hoc section, stored after its key and static type identity.
//
// These numbers are the on-disk format, so both cases are pinned. Every element ever
// written carries bit 0, which is why [[Core.Serialization.Write.TagBinValueFlags.None]] is
// one rather than zero; renumbering them makes an existing stream decode its plain
// values as compressed ones.
#[Swag.EnumFlags]
enum TagBinValueFlags: u8
{
    None       = 1     // No value option is enabled.
    Compressed = 2     // The value payload is deflate compressed.
}

// Per-field flags stored in a shape directory entry of a version 1 stream.
//
// These values are the on-disk format; never renumber them.
#[Swag.EnumFlags]
enum TagBinShapeFlags: u8
{
    Zero       = 0     // No option is enabled.
    Compressed = 1     // Every payload of this field is stored as a deflate size pair.
}

// Tracks the encoding state of one open section.
struct TagBinSection
{
    public
    {
        startSeek:    ConcatBufferPosition     // Position of the patched section header words.
        mapSeek:      HashTable!{string, ConcatBufferPosition}     // Ad-hoc sections: maps field keys to their position.
        keys:         ArrayPtr!{String}        // Owns stable text borrowed by 'mapSeek'.
        offsets:      Array!{u32}              // Shaped sections: per-field offsets, relative to the section payload.
        plan:         maybe *const Plan             // Shaped sections: the plan driving the field order.
        payloadStart: u64                      // Offset of the first payload byte of the section.
        fieldIndex:   u64                      // Shaped sections: index of the next field to write.
        kind:         SectionKind              // How the values of the section are framed.
    }
}

// Writes the TagBin binary format.
//
// The writer produces the single version 1 layout described by
// [[Core.Serialization.Read.TagBin]].
#[Swag.Opaque]
struct TagBin
{
    public
    {
        compressionFlags:    Core.Compress.Deflate.CompressionFlags    = .Zero          // Deflate flags for compressed payloads.
        compressionLevel:    Core.Compress.Deflate.CompressionLevel    = .BestSpeed     // Deflate level for compressed payloads.
        compressionStrategy: Core.Compress.Deflate.CompressionStrategy = .Default       // Deflate strategy for compressed payloads.

        // Identifies a document written through the low-level streaming API.
        //
        // `writeAll` uses the root type's [[Core.Serialization.Schema]] instead.
        schema: String

        // Whether the whole stream body is compressed as one deflate payload at the end of the write.
        //
        // This replaces the per-field [[Core.Serialization.Compress]] attribute when most of the
        // stream benefits from compression.
        compressStream: bool
    }

    private u64FieldPositionCallback: maybe func||(*const Plan, u64, ConcatBufferPosition)

    // Writing state: the compressor, the section stack and the buffer pools it recycles.

    private
    {
        rootType:         maybe typeinfo                    // Root type supplied by the high-level encoder.
        compressor:       Core.Compress.Deflate        // Compressor used for compressed sections.
        finalOutput:      maybe *ConcatBuffer               // Caller buffer receiving the document.
        output:           maybe *ConcatBuffer               // Current sink: the document body or a field scratch buffer.
        body:             ConcatBuffer                 // Stages a compressed body or a document overwriting existing bytes.
        bodyStart:        u64                          // Position of the body when writing directly to the caller.
        streamCompressed: bool                         // Compression mode recorded in the document header.
        shapeIds:         HashTable!{u64, u32}         // Maps each serialization plan address to its shape id.
        shapePlans:       Array!{*const Plan}          // The plan of each registered shape, by shape id.
        headerPatch:      ConcatBufferPosition         // Position of the shape directory offset in the header.
        freeSections:     ArrayPtr!{TagBinSection}     // Pool of reusable section structures.
        sections:         ArrayPtr!{TagBinSection}     // Stack of currently active sections.
        outStack:         Array!{maybe *ConcatBuffer}       // Output buffers of the enclosing sections.
        elemStack:        Array!{{ compressed: bool, tmpBuf: maybe *ConcatBuffer }}     // Element stack.
        freeTmpBuf:       Array!{maybe *ConcatBuffer}       // Pool of reusable scratch buffers, owned by the writer.
    }
}

internal impl TagBin
{
    // Observes native u64 fields written directly to the caller's buffer.
    mtd setU64FieldPositionCallback(callback: maybe func||(*const Plan, u64, ConcatBufferPosition))
    {
        .u64FieldPositionCallback = callback
    }
}

private impl TagBin
{
    // Pushes a reset section on the stack, reusing a released one when possible.
    mtd newSection()->*TagBinSection
    {
        if not .freeSections.isEmpty()
        {
            let ptr = unwrap .freeSections.popBack()
            ptr.mapSeek.clear()
            ptr.keys.clear()
            ptr.offsets.clear()
            ptr.plan       = null
            ptr.fieldIndex = 0
            .sections.add(ptr)
            return ptr
        }

        return .sections.addNew()
    }

    // Pops the current section and keeps it for reuse.
    mtd releaseSection()
    {
        let ptr = .sections.popBack()
        .freeSections.add(ptr)
    }

    // Releases the scratch buffers the writer still owns. A concatenation buffer owns its
    // bucket chain and states no copy, so the pool holds pointers and releases them here.
    mtd opDrop()
    {
        for buf in .freeTmpBuf
        {
            Memory.delete(buf)
        }

        for ref element in .elemStack where element.tmpBuf
        {
            Memory.delete(element.tmpBuf)
        }
    }

    mtd acquireTmpBuf()->*ConcatBuffer
    {
        if not .freeTmpBuf.isEmpty()
        {
            let b = unwrap .freeTmpBuf.popBack()
            b.clear()
            return b
        }

        return Memory.new!{ConcatBuffer}()
    }

    mtd releaseTmpBuf(b: *ConcatBuffer)
    {
        b.clear()
        .freeTmpBuf.add(b)
    }

    // Returns the shape id of a plan, registering the shape on first use.
    mtd shapeIdFor(plan: *const Plan)->u32
    {
        let key = cast(u64, plan)
        let e   = .shapeIds.tryFind(key)
        if e
        {
            return e.value
        }

        let id = cast(u32, .shapePlans.count)
        .shapePlans.add(plan)
        .shapeIds.add(key, id)
        return id
    }

    // Returns a wire offset in the current body or in a field's temporary payload.
    mtd frameOffset(position: ConcatBufferPosition)->u64
    {
        let offset = ConcatBuffer.offsetOf(position)
        return .output == .finalOutput ? offset - .bodyStart : offset
    }

    // Emits the same versioned records as the field-wise path, omitting native padding.
    mtd writeNumericRecords(plan: *const Plan, data: [*] const u8, count: u64)
    {
        let output      = unwrap .output
        let offsetsSize = plan.numericOffsets.count * #sizeof(u32)
        let rowSize     = #sizeof(TagBinStructPrefix) + plan.numericSize + offsetsSize
        var prefix      = TagBinStructPrefix{
            signature: .Version,
            version: plan.version,
            fat: .Fat,
            shape: .shapeIdFor(plan),
            fatSeek: .frameOffset(output.position()) + #sizeof(TagBinStructPrefix) + plan.numericSize}
        let offsets = plan.numericOffsets.storage()
        var source  = data
        for count
        {
            let record = output.reserveInPlace(rowSize)
            let packed = record + #sizeof(TagBinStructPrefix)
            Memory.copy(record, ref prefix, #sizeof(TagBinStructPrefix))
            if plan.numericRuns.isEmpty()
            {
                Memory.copy(packed, source, plan.numericSize)
            }
            else
            {
                var destination = packed
                for ref run in plan.numericRuns
                {
                    Memory.copy(destination, source + run.offset, run.size)
                    destination += run.size
                }
            }

            Memory.copy(packed + plan.numericSize, offsets, offsetsSize)
            prefix.fatSeek += rowSize
            source         += plan.numericStride
        }
    }

    // Opens a section. A raw section starts with a patched byte length, so a reader can
    // verify that the raw layout it decoded is the one that was written.
    mtd beginSectionWithPlan(kind: SectionKind, plan: maybe *const Plan)
    {
        let sec = .newSection()
        sec.kind = kind
        sec.plan = plan

        let output = unwrap .output
        if kind == .Raw
        {
            sec.startSeek = output.position()
            output.addNative(0_u64)     // Will store the raw byte length here
            sec.payloadStart = .frameOffset(output.position())
            return
        }

        if kind != .Unordered
        {
            return
        }

        output.addNative(TagBinSignature.Fat)
        if plan
        {
            output.addNative(.shapeIdFor(plan))
        }
        else
        {
            output.addNative(TagBinAdHocShape)
        }

        sec.startSeek = output.position()
        output.addNative(0_u64)     // Will store the fat offset here
        if not plan
        {
            output.addNative(0_u64)
        }     // Ad-hoc sections also store the fat count here

        sec.payloadStart = .frameOffset(output.position())
    }
}

impl TagBin
{
    // Supplies the root type used to derive the document schema.
    #[Swag.NoDoc]
    mtd setRootType(type: typeinfo)
    {
        .rootType = type
    }

    // Returns false, because TagBin is a binary format.
    mtd isTextual()->bool => false

    // Returns the wire identity written for a type value.
    //
    // Aliases are resolved, enums use their underlying type, and named structs use the CRC of
    // their qualified name. A missing type returns zero.
    mtd typeCrcOf(type: maybe typeinfo)->u32 => wireTypeCrc(type)

    // Writes `value` as LEB128 to `output`.
    mtd writeVarintTo(output: *ConcatBuffer, value: u64)
    {
        if value < 128
        {
            output.addNative(cast(u8, value))
            return
        }

        var bytes: [10] u8
        let width = leb128Length(value)
        writeLeb128(cast([*] u8, ref bytes[0]), value, width)
        output.addBytes(bytes[until width], contiguous: false)
    }

    // Writes an unsigned value as LEB128, the framing encoding of a version 1 stream.
    mtd writeVarint(value: u64)
    {
        .writeVarintTo(unwrap .output, value)
    }

    // Validates and returns the stable key of a concrete interface object.
    #[Swag.NoDoc]
    mtd interfaceTypeKey(type: maybe typeinfo)->string fail
    {
        if not type
        {
            return ""
        }

        let key = wireTypeKey(type)
        if key == ""
        {
            fail SerializationError{"interface object type needs a Serialization.TypeKey attribute"}
        }

        if Reflection.typeFromKey(key) != type
        {
            fail SerializationError{Errors.mkString(Format.toString("interface object key [[%]] does not resolve to one registered type", key))}
        }

        return key
    }

    // Writes the stable key of a concrete interface object.
    #[Swag.NoDoc]
    mtd writeInterfaceType(type: maybe typeinfo) fail
    {
        let key = try .interfaceTypeKey(type)
        .writeVarint(key.count)
        .output!.addBytes(key)
    }

    // Starts writing a document that [[Core.Serialization.Write.TagBin.endRoot]] appends to `buf`.
    mtd startWrite(buf: *ConcatBuffer)
    {
        .finalOutput = buf
        .output      = ref .body
        .body.clear()
        .shapeIds.clear()
        .shapePlans.clear()
        .outStack.clear()
        for ref element in .elemStack where element.tmpBuf
        {
            .releaseTmpBuf(element.tmpBuf)
        }

        .elemStack.clear()
        .sections.clear()
    }

    // Writes the stream header.
    mtd beginRoot()
    {
        let header    = unwrap .finalOutput
        let appending = ConcatBuffer.offsetOf(header.position()) == header.count()
        header.addNative(TagBinSignature.Root)
        header.addNative(TagBinVersion1)

        let schema = .rootType ? wireSchema(.rootType) : .schema.toString()
        .rootType = null
        .writeVarintTo(header, schema.count)
        header.addBytes(schema)

        var flags: TagBinHeaderFlags = .Zero
        .streamCompressed = .compressStream
        if .streamCompressed
        {
            flags.add(.StreamCompressed)
        }

        header.addNative(flags)

        .headerPatch = header.position()
        header.addNative(0_u64)     // Will store the shape directory offset here

        // Appending preserves borrowed patch positions in the caller's bucket chain.
        if appending and not .streamCompressed
        {
            .bodyStart = ConcatBuffer.offsetOf(header.position())
            .output    = header
        }
    }

    // Writes the shape directory, patches the header, and appends the body to the caller buffer.
    //
    // The body is compressed when `compressStream` is set and compression makes it smaller.
    mtd endRoot()
    {
        Swag.assert(.sections.isEmpty())
        let header = unwrap .finalOutput
        let output = unwrap .output
        Swag.assert(output == header or output == ref .body)

        // Shape directory: the field list of every struct type used by the stream,
        // written once.
        let shapeDirOffset = .frameOffset(output.position())
        output.addNative(TagBinSignature.ShapeDir)
        .writeVarint(.shapePlans.count)
        for plan in .shapePlans
        {
            .writeVarint(plan.fields.count)
            for ref pf in plan.fields
            {
                .writeVarint(pf.key.count)
                output.addBytes(pf.key)
                output.addNative(pf.wireCrc)
                var flags: TagBinShapeFlags = .Zero
                if pf.compressed
                {
                    flags.add(.Compressed)
                }

                output.addNative(flags)
            }
        }

        let endPos = header.position()
        header.setPosition(.headerPatch)
        header.addNative(shapeDirOffset)
        header.setPosition(endPos)

        if output == header
        {
            return
        }

        // The body always holds at least the shape directory, so the slice exists.
        .body.makeLinear()
        let bodyBytes = unwrap .body.toSlice()

        if .streamCompressed
        {
            .compressor.init(.compressionLevel, .compressionStrategy, .compressionFlags)

            var compressBuffer: Array!{u8}
            var errOutcome:     Swag.Error
            catch .compressor.compress(ref compressBuffer, bodyBytes) into errOutcome
            let err = errOutcome.value()

            if err != null or compressBuffer.count >= bodyBytes.count
            {
                // Equal sizes tell the reader the body is stored uncompressed.
                header.addNative(cast(u64, bodyBytes.count))
                header.addNative(cast(u64, bodyBytes.count))
                header.addBytes(bodyBytes)
            }
            else
            {
                header.addNative(cast(u64, bodyBytes.count))
                header.addNative(compressBuffer.count)
                header.addBytes(compressBuffer.toSlice())
            }
        }
        else
        {
            header.addBytes(bodyBytes)
        }

        .body.clear()
    }

    // Opens a section of kind `kind`.
    mtd beginSection(kind: SectionKind)
    {
        .beginSectionWithPlan(kind, null)
    }

    // Closes the current section and writes its index.
    mtd endSection()
    {
        let sec    = unwrap .sections.back()
        let output = unwrap .output

        if sec.kind == .Raw
        {
            // Patch the raw byte length.
            let curSeek = output.position()
            let rawLen  = .frameOffset(curSeek) - sec.payloadStart
            output.setPosition(sec.startSeek)
            output.addNative(rawLen)
            output.setPosition(curSeek)
        }
        else if sec.kind == .Unordered and sec.plan
        {
            // Shaped section: the fat is the per-field offsets, in shape order.
            let fatSeek = .frameOffset(output.position())
            let offsets = Swag.makeSlice(cast([*] const u8, sec.offsets.storage()), sec.offsets.count * #sizeof(u32))
            output.addBytes(offsets, contiguous: false)

            let curSeek = output.position()
            output.setPosition(sec.startSeek)
            output.addNative(fatSeek)
            output.setPosition(curSeek)
        }
        else if sec.kind == .Unordered
        {
            // Ad-hoc section: the fat carries its own crc/offset pairs and its count.
            let fatSeek = .frameOffset(output.position())
            output.addNative(TagBinSignature.Fat)
            for k, v in sec.mapSeek
            {
                .writeVarint(k.count)
                output.addBytes(k)
                output.addNative(.frameOffset(v))     // Offset inside the body
            }

            let curSeek = output.position()
            output.setPosition(sec.startSeek)
            output.addNative(fatSeek)
            output.addNative(sec.mapSeek.count)
            output.setPosition(curSeek)
        }

        .releaseSection()
    }

    // Opens the struct `structType` and returns whether it wrote all of its fields.
    mtd beginStruct(structType: maybe typeinfo, data: maybe [*] const u8)->bool fail
    {
        let output = unwrap .output
        if not structType
        {
            output.addNative(TagBinSignature.Version)
            output.addNative(0_u32)
            .beginSectionWithPlan(.Unordered, null)
            return false
        }

        let plan = try planFor(assume cast(*const Swag.TypeInfoStruct, structType))
        if data and plan.numericSize
        {
            .writeNumericRecords(plan, data, 1)
            .beginSectionWithPlan(.Ordered, null)
            return true
        }

        if plan.podFinal
        {
            output.addNative(TagBinSignature.Raw)
            .beginSectionWithPlan(.Raw, null)
            return false
        }

        output.addNative(TagBinSignature.Version)
        output.addNative(plan.version)

        // A type that drives its own fields through 'ISerialize' can write anything, so
        // its section stays self-described instead of referencing a shape.
        .beginSectionWithPlan(.Unordered, plan.hasCustom ? null : plan)
        return false
    }

    // Closes the struct that [[Core.Serialization.Write.TagBin.beginStruct]] opened.
    mtd endStruct()
    {
        .endSection()
    }

    // Opens the field `val` in the current section.
    //
    // Fails when an ad-hoc section already holds a field with the same key.
    mtd beginElement(val: TypeValue) fail
    {
        Swag.assert(not .sections.isEmpty(), "Missing a previous 'beginSection' call")

        // If section is raw, then we just have values without versioning
        let sec = unwrap .sections.back()
        if sec.kind == .Raw
        {
            return
        }

        let output = unwrap .output
        var compressed: bool

        if sec.plan
        {
            // Shaped section: fields arrive in plan order, so the element carries no
            // inline metadata at all. Its offset goes to the fat, everything else is in
            // the shape.
            let plan = sec.plan
            Swag.assert(sec.fieldIndex < plan.fields.count)
            let pf = plan.fields.storage() + sec.fieldIndex
            Swag.assert(pf.key == wireFieldKey(val))
            sec.fieldIndex += 1

            let off = .frameOffset(output.position()) - sec.payloadStart
            if off > cast(u64, Swag.U32.Max)
            {
                fail SerializationError{"section payload exceeds the 4 GiB shaped section limit", field: val}
            }

            sec.offsets.add(cast(u32, off))

            compressed = pf.compressed
            if .u64FieldPositionCallback and
               not compressed and
               pf.value.pointedType == u64 and
               output == .finalOutput
            {
                .u64FieldPositionCallback(plan, sec.fieldIndex - 1, output.position())
            }
        }
        else
        {
            let key = wireFieldKey(val)
            if key == ""
            {
                fail SerializationError{"serialized field needs a non-empty key", field: val}
            }

            if sec.mapSeek.contains(key)
            {
                fail SerializationError{Errors.mkString(Format.toString("serialized ad-hoc field key [[%]] is already used", key)), field: val}
            }

            let ownedKey = sec.keys.addNew()
            deref ownedKey = String.from(key)
            sec.mapSeek.add((deref ownedKey).toString(), output.position())

            // Write element signature
            .writeVarint(key.count)
            output.addBytes(key)
            output.addNative(wireTypeCrc(val.pointedType))

            var valSig: TagBinValueFlags = .None
            compressed = Reflection.hasAttribute(val, Compress) or Reflection.hasAttribute(val.pointedType, Compress)
            if compressed
            {
                valSig.add(TagBinValueFlags.Compressed)
            }

            output.addNative(valSig)
        }

        // If compressed, push a new ConcatBuffer that will collect all payload for this element
        if compressed
        {
            // push parent buffer on stack and switch current output
            let tmp = .acquireTmpBuf()
            .elemStack.add({compressed: true, tmpBuf: tmp})

            // From now, write to this temporary output
            .outStack.add(.output)
            .output = tmp
        }
        else
        {
            // track a non-compressed element to keep nesting consistent
            .elemStack.add({compressed: false, tmpBuf: null})
        }
    }

    // Closes the current field, compressing its payload when the field asks for it.
    mtd endElement(_: TypeValue)
    {
        // If section is raw, then we just have values without versioning
        let sec = unwrap .sections.back()
        if sec.kind == .Raw
        {
            return
        }

        Swag.assert(not .elemStack.isEmpty())
        let ctx = .elemStack.popBack()
        if not ctx.compressed
        {
            return
        }

        // We must have a previous buffer to append into
        Swag.assert(not .outStack.isEmpty())
        let parentOut = unwrap .outStack.popBack()

        // Gather uncompressed bytes
        let tmpBuf     = unwrap ctx.tmpBuf
        let childBytes = tmpBuf.toString()

        // Compress
        .compressor.init(.compressionLevel, .compressionStrategy, .compressionFlags)

        var compressBuffer: Array!{u8}
        var errOutcome:     Swag.Error
        catch .compressor.compress(ref compressBuffer, childBytes.toSlice()) into errOutcome
        let err = errOutcome.value()

        if compressBuffer.count >= childBytes.length or err != null
        {
            // No compression, just store input
            parentOut.addNative(childBytes.length)     // uncompressedSize
            parentOut.addNative(childBytes.length)     // compressedSize
            parentOut.addBytes(childBytes)
        }
        else
        {
            parentOut.addNative(childBytes.length)        // uncompressedSize
            parentOut.addNative(compressBuffer.count)     // compressedSize
            parentOut.addBytes(compressBuffer.toSlice())
        }

        // Switch current 'output' back to parent and recycle tmp
        .output = parentOut
        .releaseTmpBuf(tmpBuf)
    }

    // Does nothing: TagBin values need no opening mark.
    mtd beginValue() {}

    // Does nothing: TagBin values need no closing mark.
    mtd endValue() {}

    // Opens a sequence of `countElem` values and returns whether it wrote all of them.
    mtd beginSequence(typeElem: maybe typeinfo, data: maybe *const void, countElem: u64)->bool
    {
        let output = unwrap .output
        output.addNative(TagBinSignature.Sequence)
        .writeVarint(countElem)

        let dynamicArray  = Reflection.isDynamicArray(typeElem)
        let valueType     = dynamicArray ? Reflection.dynamicArrayElementType(typeElem) : typeElem
        let {raw, sizeof} = isPodFinal(valueType)
        output.addNative(raw ? TagBinSignature.Raw : TagBinSignature.UnRaw)
        if raw
        {
            // The byte length lets a reader verify the raw element layout or skip it.
            let byteCount = countElem * sizeof
            .writeVarint(byteCount)
            if data
            {
                let bytes = dynamicArray ? cast(*const Array!{u8}, data).storage() : cast([*] const u8, data)
                output.addBytes(Swag.makeSlice(bytes, byteCount))
            }

            return true
        }

        if not data or not countElem or not valueType
        {
            return false
        }

        let resolved = Reflection.resolveAliases(valueType)
        if not Reflection.isStruct(resolved) or
           resolved == String or
           Reflection.isDynamicArray(resolved)
        {
            return false
        }

        let plan = catch planFor(assume cast(*const Swag.TypeInfoStruct, resolved))
        {
            // The field-wise writer reports any invalid plan before writing an element.
            return false
        }

        if not plan.numericSize
        {
            return false
        }

        let records = dynamicArray ? cast(*const Array!{u8}, data).storage() : cast([*] const u8, data)
        .writeNumericRecords(plan, records, countElem)
        return true
    }

    // Does nothing: a TagBin sequence needs no closing mark.
    mtd endSequence() {}

    /////////////////////////////////
    // VALUES
    /////////////////////////////////

    // Writes `value` as the host lays it out, or a string as its byte count followed by its bytes.
    mtd writeNative!{NT}(value: NT)
    {
        let output = unwrap .output
        #static if Reflection.isString(NT)
        {
            .writeVarint(value.count)
            output.addBytes(value)
        }
        else
        {
            output.addNative(value)
        }
    }
}
