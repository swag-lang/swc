#global namespace Usd

using Core

private const CancellationPrims = 4096_u64

// A table of values up to this size replaces the floating-point numbers that repeat them.
private const MaxTableCount = 1024_u64

// A path to write, in the tree the paths section encodes.
private struct PathNode
{
    token:       u32
    parent:      u32 = NoPrim
    firstChild:  u32 = NoPrim
    lastChild:   u32 = NoPrim
    nextSibling: u32 = NoPrim
    isProperty:  bool
    hasSpec:     bool
}

// The lists of an edit, in the order they are stored.
private const ListOrder: [6] CrateListBits = [.HasExplicit, .HasAdded, .HasPrepended, .HasAppended, .HasDeleted, .HasOrdered]

private struct Blob
{
    offset: u64
    size:   u64
}

// Builds the bytes of a crate. Names, paths, values, fields and field sets are each stored once,
// however many times the layer repeats them.
private struct CrateWriter
{
    bytes:        Array!{u8}     // The file so far: its header, then its values.
    version:      u32 = CrateVersionPayloadOffsets
    tokens:       Array!{String}
    tokenPlaces:  HashTable!{String, u32}
    strings:      Array!{u32}     // Tokens.
    stringPlaces: HashTable!{u32, u32}
    paths:        Array!{PathNode}
    pathPlaces:   HashTable!{u64, u32}     // By parent, name and kind.
    emptyPath:    u32 = NoPrim
    blobs:        HashTable!{u64, Blob}     // By the hash of their content.
    fields:       Array!{CrateField}
    fieldPlaces:  HashTable!{u64, u32}     // By the hash of the field.
    fieldSets:    Array!{u32}
    setPlaces:    HashTable!{u64, u32}     // First field of each set, by the hash of the set.
    specs:        Array!{CrateSpec}
    current:      Array!{u32}     // Fields of the spec being written.
}

#[Swag.Inline]
private func append!{T}(bytes: *Array!{u8}, value: T)
{
    bytes.add(Swag.makeSlice(cast([*] const u8, ref value), #sizeof(T)))
}

private func rawBytes!{T}(items: Array!{T})->[..] const u8
{
    return Swag.makeSlice(cast([*] const u8, items.storage()), items.count * #sizeof(T))
}

// Writes a reference to a value that is stored elsewhere, after its relative offset.
private func appendNested(bytes: *Array!{u8}, rep: CrateRep)
{
    append(bytes, 8_s64)
    append(bytes, rep.raw)
}

// Encodes a layer as a crate, of version 0.8 unless a value needs a later one.
func writeCrate(layer: Layer)->Array!{u8} fail
{
    var writer: CrateWriter
    writer.bytes.resize(CrateBootstrapBytes)

    // A property negates the index of its name, so the first token must name none.
    discard try writer.token(";-)")
    writer.paths.add(PathNode{})
    try writer.writeLayer(layer)
    try writer.writeSections()
    return #move writer.bytes
}

// Appending to the file.
private impl CrateWriter
{
    // Starts a value at a multiple of eight bytes, so that a reader can map its numbers in place.
    mtd begin()->u64
    {
        while .bytes.count % 8
        {
            .bytes.add(0)
        }

        return .bytes.count
    }

    // Ends the value that starts at `start` and returns its offset. A value the file already
    // holds is taken back.
    mtd end(start: u64)->u64
    {
        let content = .bytes.toSlice()[start to]
        let hash    = Hash.xxHash64(content)
        let known   = .blobs.tryFind(hash)
        if not known
        {
            discard .blobs.add(hash, {start, content.count})
            return start
        }

        let blob = known.value
        if blob.size == content.count and
           Memory.compare(.bytes.storage() + blob.offset, content.buffer, blob.size) == 0
        {
            .bytes.resize(start)
            return blob.offset
        }

        return start
    }

    mtd require(version: u32)
    {
        .version = Math.max(.version, version)
    }
}

// Names and paths.
private impl CrateWriter
{
    mtd token(text: string)->u32 fail
    {
        if let known = .tokenPlaces.tryFind(text)
        {
            return known.value
        }

        if Slice.findLinear(text, 0) < text.count
        {
            fail invalidError("USD crate cannot store the text \"%\", which contains a zero byte", text)
        }

        if .tokens.count >= cast(u64, Swag.S32.Max)
        {
            fail limitError("USD crate has too many names")
        }

        let index = cast(u32, .tokens.count)
        .tokens.add(text)
        discard .tokenPlaces.add(text, index)
        return index
    }

    mtd stringIndex(text: string)->u32 fail
    {
        let token = try .token(text)
        if let known = .stringPlaces.tryFind(token)
        {
            return known.value
        }

        let index = cast(u32, .strings.count)
        .strings.add(token)
        discard .stringPlaces.add(token, index)
        return index
    }

    // Returns the path of the element `name` below `parent`, added when it is new.
    mtd childPath(parent: u32, name: string, isProperty: bool)->u32 fail
    {
        let token = try .token(name)
        let key   = (cast(u64, parent) << 32) | (token << 1) | (isProperty ? 1 : 0)
        if let known = .pathPlaces.tryFind(key)
        {
            return known.value
        }

        if .paths.count >= cast(u64, Swag.S32.Max)
        {
            fail limitError("USD crate has too many paths")
        }

        let index = cast(u32, .paths.count)
        .paths.add(PathNode{token: token, parent: parent, isProperty: isProperty})
        discard .pathPlaces.add(key, index)

        let owner = ref .paths[parent]
        if owner.firstChild == NoPrim
        {
            owner.firstChild = index
        }
        else
        {
            .paths[owner.lastChild].nextSibling = index
        }

        owner.lastChild = index
        return index
    }

    // Returns the path an absolute path text names. The empty text is the empty path, which is
    // counted but is in no tree.
    mtd path(text: string)->u32 fail
    {
        if not text.count
        {
            if .emptyPath == NoPrim
            {
                .emptyPath = cast(u32, .paths.count)
                .paths.add(PathNode{})
            }

            return .emptyPath
        }

        if text[0] != '/'
        {
            fail invalidError("USD crate cannot store the relative path \"%\"", text)
        }

        // Returns the offset after the bracket that closes the one at `start`.
        func closing(text: string, start: u64)->u64 fail
        {
            let open  = text[start]
            let close = open == '{' ? cast(u8, '}') : cast(u8, ']')
            var depth = 0_u32
            for at in start until text.count
            {
                if text[at] == open
                {
                    depth += 1
                }
                else if text[at] == close
                {
                    depth -= 1
                    if not depth
                    {
                        return at + 1
                    }
                }
            }

            fail invalidError("USD path \"%\" has an open bracket", text)
        }

        var result = 0_u32
        var at     = 1_u64
        while at < text.count
        {
            // A selection of a variant and a target are elements with their brackets.
            if text[at] == '{' or text[at] == '['
            {
                let end = try closing(text, at)
                result = try .childPath(result, text[at until end], false)
                at     = end
                if at < text.count and text[at] == '/'
                {
                    at += 1
                }

                continue
            }

            let isProperty = text[at] == '.'
            if isProperty
            {
                at += 1
            }

            let start = at
            while at < text.count and
                  text[at] != '/' and
                  text[at] != '.' and
                  text[at] != '{' and
                  text[at] != '['
            {
                at += 1
            }

            if not isIdentifier(text[start until at], isProperty)
            {
                fail invalidError("USD path \"%\" is not valid", text)
            }

            result = try .childPath(result, text[start until at], isProperty)
            if at < text.count and text[at] == '/'
            {
                at += 1
            }
        }

        return result
    }
}

// Values.
private impl CrateWriter
{
    // Stores a value and returns the reference to it. `typeName` is the USDA type of the attribute
    // or the entry that holds it, which says whether a double is a duration.
    mtd value(value: Value, typeName: string = "")->CrateRep fail
    {
        let layout     = elementLayout(value.type)
        let isDuration = value.type == .Double and Utf8.startsWith(typeName, "duration")
        let code       = isDuration ? CrateDurationCode : cast(u8, value.type)
        if isDuration
        {
            .require(CrateVersionDurations)
        }

        if layout.count and value.type != .DoubleVector
        {
            return value.isArray ? try .numbers(value, layout, code) : try .number(value, layout, code)
        }

        var content: Array!{u8}
        switch value.type
        {
        case .Invalid:
            fail invalidError("USD crate cannot store a value without type")

        case .ValueBlock:
            return CrateRep.inlined(code, 0)

        case .AnimationBlock:
            .require(CrateVersionSplines)
            return CrateRep.inlined(code, 0)

        case .String, .Token, .AssetPath, .PathExpression:
            return try .texts(value, code)

        case .TokenVector:
            return try .indexVector(code, value.strings, .Token)

        case .StringVector:
            return try .indexVector(code, value.strings, .String)

        case .PathVector:
            return try .indexVector(code, value.strings, .Path)

        case .DoubleVector, .LayerOffsetVector:
            let size = value.type == .DoubleVector ? 8_u64 : 16_u64
            if value.bytes.count % size
            {
                fail invalidError("USD crate value of type % has an incomplete element", value.type)
            }

            append(ref content, value.bytes.count / size)
            content.add(value.bytes.toSlice())
            return .stored(code, content)

        case .Specifier:
            return try nameIndex(value, code, ["def", "over", "class"])

        case .Permission:
            return try nameIndex(value, code, ["public", "private"])

        case .Variability:
            return try nameIndex(value, code, ["varying", "uniform"])

        case .Dictionary:
            if value.entries.isEmpty()
            {
                return CrateRep.inlined(code, 0)
            }

            try .appendEntries(ref content, value.entries, try .entryReps(value.entries))
            return .stored(code, content)

        case .TokenListOp, .StringListOp, .PathListOp, .IntListOp,
             .UIntListOp, .Int64ListOp, .UInt64ListOp, .UnregisteredListOp:
            return try .listEdit(value, code)

        case .Unregistered:
            appendNested(ref content, try .value(Value.ofString(.String, value.text())))
            return .stored(code, content)

        case .Relocates:
            .require(CrateVersionRelocates)
            append(ref content, value.strings.count / 2)
            content.add(rawBytes(try .indices(value.strings, .Path)))
            return .stored(code, content)

        case .Spline:
            return try .spline(value, code)

        default:
            fail unsupportedError("USD crate cannot store a value of type %", value.type)
        }
    }

    mtd entryReps(entries: Array!{DictionaryEntry})->Array!{CrateRep} fail
    {
        var result: #returntype
        for entry in entries
        {
            result.add(try .value(entry.value, entry.typeName))
        }

        return result
    }

    // Writes to `content` the entries of a dictionary, whose values are already stored.
    mtd appendEntries(content: *Array!{u8}, entries: Array!{DictionaryEntry}, reps: Array!{CrateRep}) fail
    {
        append(content, entries.count)
        for entry, index in entries
        {
            append(content, try .stringIndex(entry.name))
            appendNested(content, reps[index])
        }
    }

    // Stores `content` as the value of the type `code`.
    mtd stored(code: u8, content: Array!{u8}, flags: u64 = 0)->CrateRep
    {
        let start = .begin()
        .bytes.add(content.toSlice())
        return CrateRep.make(code, flags, .end(start))
    }

    // Returns the inlined index of the name of an enumeration.
    func nameIndex(value: Value, code: u8, names: [..] const string)->CrateRep fail
    {
        let text = value.text()
        for name, index in names where name == text
        {
            return CrateRep.inlined(code, index)
        }

        fail invalidError("USD crate cannot store the name \"%\" as a value of type %", text, value.type)
    }

    mtd indices(texts: Array!{String}, kind: CrateIndexKind)->Array!{u32} fail
    {
        var result: #returntype
        result.reserve(Math.max(texts.count, 1_u64))
        for text in texts
        {
            switch kind
            {
            case .Token:  result.add(try .token(deref text))
            case .String: result.add(try .stringIndex(deref text))
            case .Path:   result.add(try .path(deref text))
            }
        }

        return result
    }

    // Stores a count, then the index of each text.
    mtd indexVector(code: u8, texts: Array!{String}, kind: CrateIndexKind, flags: u64 = 0)->CrateRep fail
    {
        var content: Array!{u8}
        append(ref content, texts.count)
        content.add(rawBytes(try .indices(texts, kind)))
        return .stored(code, content, flags)
    }

    // Stores a scalar or an array of strings, tokens, asset paths or path expressions.
    mtd texts(value: Value, code: u8)->CrateRep fail
    {
        if value.type == .PathExpression
        {
            .require(CrateVersionPathExpressions)
        }

        if value.isArray
        {
            if value.strings.isEmpty()
            {
                return CrateRep.make(code, CrateRep.ArrayBit, 0)
            }

            return try .indexVector(code, value.strings, value.type == .Token ? .Token : .String, CrateRep.ArrayBit)
        }

        if value.strings.count != 1
        {
            fail invalidError("USD crate value of type % has % texts instead of one", value.type, value.strings.count)
        }

        switch value.type
        {
        case .String: return CrateRep.inlined(code, try .stringIndex(value.text()))

        case .PathExpression: var content: Array!{u8}
            append(ref content, try .stringIndex(value.text()))
            return .stored(code, content)

        // An inlined asset path is a token, unlike one in an array.
        default: return CrateRep.inlined(code, try .token(value.text()))
        }
    }

    // Stores the edits of a list: one byte that says which lists there are, then each of them.
    mtd listEdit(value: Value, code: u8)->CrateRep fail
    {
        // Lists are stored in this order.
        const Lists: [6] { bit: CrateListBits, name: string } = [{.HasExplicit, "explicit"},
                                                                 {.HasAdded, "add"},
                                                                 {.HasPrepended, "prepend"},
                                                                 {.HasAppended, "append"},
                                                                 {.HasDeleted, "delete"},
                                                                 {.HasOrdered, "reorder"}]
        var content: Array!{u8}
        content.add(0)
        for list in Lists
        {
            for entry in value.entries where entry.name == list.name
            {
                content[0] |= cast(u8, list.bit) | (list.bit == .HasExplicit ? 1 : 0)
                try .appendListItems(ref content, value.type, entry.value)
                break
            }
        }

        return .stored(code, content)
    }

    // Writes to `content` the items of one list of a metadata field of the type `listType`.
    mtd appendListItems(content: *Array!{u8}, listType: ValueType, items: Value) fail
    {
        append(content, items.count())
        if listType == .UnregisteredListOp
        {
            for text in items.strings
            {
                appendNested(content, try .value(Value.ofString(.String, deref text)))
            }

            return
        }

        if elementLayout(items.type).count
        {
            content.add(items.bytes.toSlice())
            return
        }

        let kind = listType == .TokenListOp ? CrateIndexKind.Token :
                   listType == .PathListOp ? CrateIndexKind.Path :
                   CrateIndexKind.String
        content.add(rawBytes(try .indices(items.strings, kind)))
    }

    // Stores the edits of a list of tokens, strings or paths.
    mtd textListOp(list: ListOp!{String}, type: ValueType, kind: CrateIndexKind)->CrateRep fail
    {
        let lists: [6] *const Array!{String} = [ref list.explicit,
                                                ref list.added,
                                                ref list.prepended,
                                                ref list.appended,
                                                ref list.deleted,
                                                ref list.ordered]
        var content: Array!{u8}
        content.add(list.isExplicit ? 1_u8 : 0_u8)
        for items, index in lists where not items.isEmpty()
        {
            content[0] |= cast(u8, ListOrder[index])
            append(ref content, items.count)
            content.add(rawBytes(try .indices(deref items, kind)))
        }

        return .stored(cast(u8, type), content)
    }

    // Stores the edits of a list of references or payloads.
    mtd referenceListOp(list: ListOp!{Reference}, type: ValueType)->CrateRep fail
    {
        let lists: [6] *const Array!{Reference} = [ref list.explicit,
                                                   ref list.added,
                                                   ref list.prepended,
                                                   ref list.appended,
                                                   ref list.deleted,
                                                   ref list.ordered]
        var content: Array!{u8}
        content.add(list.isExplicit ? 1_u8 : 0_u8)
        for items, index in lists where not items.isEmpty()
        {
            content[0] |= cast(u8, ListOrder[index])
            append(ref content, items.count)
            for ref item in deref items
            {
                append(ref content, try .stringIndex(item.asset))
                append(ref content, try .path(item.primPath))
                append(ref content, item.offset.offset)
                append(ref content, item.offset.scale)
                if type == .ReferenceListOp
                {
                    try .appendEntries(ref content, item.customData, try .entryReps(item.customData))
                }
            }
        }

        return .stored(cast(u8, type), content)
    }

    // Stores a spline as the crate it came from held it. The source text of one that comes from
    // USDA has no binary form here.
    mtd spline(value: Value, code: u8)->CrateRep fail
    {
        if value.bytes.isEmpty()
        {
            fail unsupportedError("USD crate cannot store a spline read from text")
        }

        // The low half of the first byte is the version of the data.
        let format = value.bytes[0] & 15
        .require(format <= 1 ? CrateVersionSplines : CrateVersionDurations)

        // Knots with custom data are named by their time.
        var times: Array!{f64}
        var knots: Array!{Array!{CrateRep}}
        for entry in value.entries
        {
            times.add((try StrConv.parseF64Invariant(entry.name)).value)
            knots.add(try .entryReps(entry.value.entries))
        }

        var content: Array!{u8}
        append(ref content, value.bytes.count)
        content.add(value.bytes.toSlice())
        append(ref content, times.count)
        for time, index in times
        {
            append(ref content, time)
            try .appendEntries(ref content, value.entries[index].value.entries, knots[index])
        }

        return .stored(code, content)
    }

    // Stores one numeric element, inlined when it is small enough.
    mtd number(value: Value, layout: ElementLayout, code: u8)->CrateRep fail
    {
        let size = cast(u64, componentSize(layout.kind)) * layout.count
        if value.bytes.count != size
        {
            fail invalidError("USD crate value of type % has % bytes instead of %", value.type, value.bytes.count, size)
        }

        if value.type == .TimeCode
        {
            .require(CrateVersionTimeCodes)
        }

        let small = smallNumber(value, layout)
        if small.isSmall and code != CrateDurationCode
        {
            return CrateRep.inlined(code, small.payload)
        }

        return .stored(code, value.bytes)
    }

    // Returns the 32 bits that stand for a numeric element, if they can: its own, those of the
    // same number in a narrower type, or a signed byte for each component of a vector or for the
    // diagonal of a matrix that has nothing else.
    func smallNumber(value: Value, layout: ElementLayout)->{isSmall: bool, payload: u64}
    {
        let source = value.bytes.storage()
        if value.bytes.count <= 4
        {
            var payload = 0_u64
            Memory.copy(cast([*] u8, ref payload), source, value.bytes.count)
            return {true, payload}
        }

        // OpenUSD reads these types from the file only.
        if value.type == .TimeCode or
           value.type == .Quatd or
           value.type == .Quatf or
           value.type == .Quath
        {
            return {false, 0}
        }

        if layout.count == 1
        {
            switch layout.kind
            {
            case .Int64:
                let number = cast([*] const s64, source)[0]
                let low    = cast #wrap(s32, number)
                return {low == number, cast #bit(u32, low)}

            case .UInt64:
                let number = cast([*] const u64, source)[0]
                return {number <= Swag.U32.Max, cast #wrap(u32, number)}

            default:
                let number = cast([*] const f64, source)[0]
                if not Math.isFinite(number) or Math.abs(number) > Swag.F32.Max
                {
                    return {false, 0}
                }

                let single = cast(f32, number)
                return {single == number, cast #bit(u32, single)}
            }
        }

        let isMatrix  = value.type == .Matrix2d or value.type == .Matrix3d or value.type == .Matrix4d
        let dimension = value.type == .Matrix2d ? 2_u32 : value.type == .Matrix3d ? 3_u32 : 4_u32
        var payload   = 0_u64
        for index in layout.count
        {
            let number       = value.number(index)
            let isOnDiagonal = not isMatrix or index % (dimension + 1) == 0
            if not (number >= (isOnDiagonal ? -128 : 0) and number <= (isOnDiagonal ? 127 : 0)) or
               Math.trunc(number) != number or
               isNegativeZero(number)
            {
                return {false, 0}
            }

            if isOnDiagonal
            {
                let slot = isMatrix ? index / (dimension + 1) : index
                payload |= cast(u64, cast #wrap(u8, cast(s8, number))) << (slot * 8)
            }
        }

        return {true, payload}
    }

    #[Swag.Inline]
    func isNegativeZero(number: f64)->bool => cast #bit(u64, number) == 0x8000_0000_0000_0000

    // Stores a numeric array: its count, then its elements, compressed when they gain from it.
    mtd numbers(value: Value, layout: ElementLayout, code: u8)->CrateRep fail
    {
        let size = cast(u64, componentSize(layout.kind)) * layout.count
        if value.bytes.count % size
        {
            fail invalidError("USD crate array of type % has an incomplete element", value.type)
        }

        if value.type == .TimeCode
        {
            .require(CrateVersionTimeCodes)
        }

        if value.bytes.isEmpty()
        {
            return CrateRep.make(code, CrateRep.ArrayBit, 0)
        }

        // Timecodes and durations have no compressed form.
        let count = value.bytes.count / size
        let start = .begin()
        append(ref .bytes, count)
        if count >= CrateMinCompressedCount and
           crateCompresses(layout) and
           value.type != .TimeCode and
           code != CrateDurationCode
        {
            let coded = try compressedNumbers(value.bytes.storage(), count, layout.kind)
            if not coded.isEmpty()
            {
                .bytes.add(coded.toSlice())
                return CrateRep.make(code, CrateRep.ArrayBit | CrateRep.CompressedBit, .end(start))
            }
        }

        .bytes.add(value.bytes.toSlice())
        return CrateRep.make(code, CrateRep.ArrayBit, .end(start))
    }

    // Returns the compressed form of an array of scalars, empty for floating-point numbers that
    // are neither integers nor few.
    func compressedNumbers(source: [*] const u8, count: u64, kind: ComponentKind)->Array!{u8} fail
    {
        switch kind
        {
        case .Int, .UInt:     return try sizedIntegers(cast([*] const u32, source), count)
        case .Int64, .UInt64: return try sizedIntegers(cast([*] const u64, source), count)
        case .Half:           return try compressedFloats(cast([*] const u16, source), count, kind)
        case .Float:          return try compressedFloats(cast([*] const u32, source), count, kind)
        default:              return try compressedFloats(cast([*] const u64, source), count, kind)
        }
    }

    // Returns compressed integers after their size in bytes.
    func sizedIntegers!{T}(source: [*] const T, count: u64)->Array!{u8} fail
    {
        let coded = try encodeIntegers(source, count)
        var result: #returntype
        result.reserve(coded.count + 8)
        append(ref result, coded.count)
        result.add(coded.toSlice())
        return result
    }

    // Codes floating-point numbers, given as their bits, as integers or as indices in a table.
    #[Swag.Safety(.BoundCheck, false)]
    func compressedFloats!{Bits}(source: [*] const Bits, count: u64, kind: ComponentKind)->Array!{u8} fail
    {
        // Returns the number `bits` stands for.
        #[Swag.Inline]
        func numberOf(bits: Bits, kind: ComponentKind)->f64
        {
            #static if #sizeof(Bits) == 8
            {
                discard kind
                return cast #bit(f64, bits)
            }
            else
            {
                return kind == .Half ? halfToFloat(cast #wrap(u16, bits)) : cast #bit(f32, cast(u32, bits))
            }
        }

        var result:   #returntype
        var integers: Array!{s32}
        for index in count
        {
            let number = numberOf(source[index], kind)
            if not (number >= Swag.S32.Min and number <= Swag.S32.Max) or
               Math.trunc(number) != number or
               isNegativeZero(number)
            {
                break
            }

            integers.add(cast(s32, number))
        }

        if integers.count == count
        {
            result.add('i')
            result.add((try sizedIntegers(cast([*] const u32, integers.storage()), count)).toSlice())
            return result
        }

        // Finds the distinct values, and gives up as soon as they are too many.
        const Slots = MaxTableCount * 4
        let maxCount = Math.min(count / 4, MaxTableCount)
        var slots:   [Slots] u32
        var table:   Array!{Bits}
        var indices: Array!{u32}
        for index in count
        {
            let bits = source[index]
            var slot = (cast(u64, bits) * #wrap 0x9E37_79B9_7F4A_7C15) >> 52
            while slots[slot] and table[slots[slot] - 1] != bits
            {
                slot = (slot + 1) & (Slots - 1)
            }

            if not slots[slot]
            {
                if table.count == maxCount
                {
                    return result
                }

                table.add(bits)
                slots[slot] = cast(u32, table.count)
            }

            indices.add(slots[slot] - 1)
        }

        result.add('t')
        append(ref result, cast(u32, table.count))
        result.add(rawBytes(table))
        result.add((try sizedIntegers(indices.storage(), count)).toSlice())
        return result
    }

    // Stores time samples. The attributes that vary at the same times share them.
    mtd timeSamples(samples: TimeSamples, typeName: string)->CrateRep fail
    {
        if samples.times.count != samples.values.count
        {
            fail invalidError("USD time samples have % times and % values", samples.times.count, samples.values.count)
        }

        var times: Array!{u8}
        append(ref times, samples.times.count)
        times.add(rawBytes(samples.times))

        var content: Array!{u8}
        appendNested(ref content, .stored(cast(u8, ValueType.DoubleVector), times))
        append(ref content, 8_s64)
        append(ref content, samples.values.count)
        for value in samples.values
        {
            append(ref content, (try .value(value, typeName)).raw)
        }

        return .stored(cast(u8, ValueType.TimeSamples), content)
    }
}

// Specs.
private impl CrateWriter
{
    // Adds a field to the spec being written.
    mtd field(name: string, rep: CrateRep) fail
    {
        let field = CrateField{try .token(name), rep}
        let hash  = (rep.raw + #wrap field.token * #wrap 0xC2B2_AE3D_27D4_EB4F_u64) * #wrap 0x9E37_79B9_7F4A_7C15_u64
        if let known = .fieldPlaces.tryFind(hash)
        {
            let other = .fields[known.value]
            if other.token == field.token and other.rep.raw == rep.raw
            {
                .current.add(known.value)
                return
            }
        }

        let index = cast(u32, .fields.count)
        .fields.add(field)
        discard .fieldPlaces.add(hash, index)
        .current.add(index)
    }

    mtd metadata(fields: Array!{Field}, owner: string) fail
    {
        for ref field in fields where field.value.type != .Invalid
        {
            let rep = catch .value(field.value) as error
            {
                fail unsupportedError("USD crate cannot store the field \"%\" of %: %", field.name, owner, Errors.message(error))
            }

            try .field(field.name, rep)
        }
    }

    // Ends the spec of `path` with the fields added since the last one.
    mtd spec(path: u32, type: CrateSpecType) fail
    {
        if .paths[path].hasSpec
        {
            fail invalidError("USD layer has two elements named \"%\" in one place", .tokens[.paths[path].token])
        }

        .paths[path].hasSpec = true
        .current.add(CrateEndOfFieldSet)
        let fields = .current.toSlice()
        let hash   = Hash.xxHash64(rawBytes(.current))
        var place  = cast(u32, .fieldSets.count)
        if let known = .setPlaces.tryFind(hash)
        {
            let start = known.value
            if .fieldSets.count - start >= fields.count and
               Memory.compare(.fieldSets.storage() + start, fields.buffer, fields.count * 4) == 0
            {
                place = start
            }
        }

        if place == .fieldSets.count
        {
            .fieldSets.add(fields)
            discard .setPlaces.add(hash, place)
        }

        .specs.add({path, place, cast(u32, type)})
        .current.clear()
    }

    mtd writeLayer(layer: Layer) fail
    {
        if layer.prims.isEmpty()
        {
            fail invalidError("USD layer has no root")
        }

        // The path of each prim, given by its parent. A prim no other names is not written.
        var places: Array!{u32}
        places.resize(layer.prims.count)
        places.fill(NoPrim)
        places[0] = 0
        for ref prim, index in layer.prims where places[index] != NoPrim
        {
            if index % CancellationPrims == 0
            {
                try checkImportCancellation("USD")
            }

            try .writePrim(layer, prim, cast(u32, index), ref places)
        }
    }

    // Writes a prim or the content of a variant, with its properties and its variant sets.
    mtd writePrim(layer: Layer, prim: *const Prim, index: u32, places: *Array!{u32}) fail
    {
        // Gives a path to a prim that `prim` contains.
        func place(places: *Array!{u32}, owner, child, path: u32) fail
        {
            if child <= owner or child >= places.count or places[child] != NoPrim
            {
                fail invalidError("USD layer has a prim that comes before its parent or has two of them")
            }

            places[child] = path
        }

        let path = places[index]
        var childNames: Array!{String}
        for child in prim.children
        {
            let name = child < layer.prims.count ? layer.prims[child].name.toString() : ""
            if not isIdentifier(name)
            {
                fail invalidError("USD prim name \"%\" is not valid", name)
            }

            try place(places, index, child, try .childPath(path, name, false))
            childNames.add(name)
        }

        var propertyNames: Array!{String}
        for ref property in prim.properties
        {
            if not isIdentifier(property.name, true)
            {
                fail invalidError("USD property name \"%\" is not valid", property.name)
            }

            propertyNames.add(property.name)
            try .writeProperty(path, property)
        }

        var setNames: Array!{String}
        for ref set in prim.variantSets
        {
            setNames.add(set.name)
            var variantNames: Array!{String}
            for variant in set.variants
            {
                variantNames.add(variant.name)
                let name    = Format.toString("{%=%}", set.name, variant.name)
                let content = try .childPath(path, name, false)
                if variant.prim == NoPrim
                {
                    try .spec(content, .Variant)
                }
                else
                {
                    try place(places, index, variant.prim, content)
                }
            }

            try .field("variantChildren", try .indexVector(cast(u8, ValueType.TokenVector), variantNames, .Token))
            try .spec(try .childPath(path, Format.toString("{%=}", set.name), false), .VariantSet)
        }

        let isVariant = .tokens[.paths[path].token].startsWith("{")
        let isRoot    = index == 0
        if not isRoot and not isVariant
        {
            try .field("specifier", CrateRep.inlined(cast(u8, ValueType.Specifier), cast(u64, prim.specifier)))
        }

        if isRoot
        {
            try .writeSubLayers(layer.subLayers)
            try .metadata(layer.metadata, "the layer")
        }
        else
        {
            try .writePrimFields(prim)
        }

        try .names("properties", propertyNames)
        try .names("primChildren", childNames)
        try .names("variantSetChildren", setNames)
        try .spec(path, isRoot ? .Root : isVariant ? .Variant : .Prim)
    }

    // Adds a field that lists names, unless there are none.
    mtd names(field: string, names: Array!{String}) fail
    {
        if not names.isEmpty()
        {
            try .field(field, try .indexVector(cast(u8, ValueType.TokenVector), names, .Token))
        }
    }

    mtd writePrimFields(prim: *const Prim) fail
    {
        if not prim.typeName.isEmpty()
        {
            try .field("typeName", try .value(Value.ofToken(prim.typeName)))
        }

        try .textEdits("apiSchemas", prim.apiSchemas, .TokenListOp, .Token)
        try .textEdits("inheritPaths", prim.inherits, .PathListOp, .Path)
        try .textEdits("specializes", prim.specializes, .PathListOp, .Path)
        try .textEdits("variantSetNames", prim.variantSetNames, .StringListOp, .String)
        if not prim.references.isEmpty()
        {
            try .field("references", try .referenceListOp(prim.references, .ReferenceListOp))
        }

        if not prim.payloads.isEmpty()
        {
            try .field("payload", try .referenceListOp(prim.payloads, .PayloadListOp))
        }

        if not prim.variantSelections.isEmpty()
        {
            var content: Array!{u8}
            append(ref content, prim.variantSelections.count)
            for ref selection in prim.variantSelections
            {
                append(ref content, try .stringIndex(selection.variantSet))
                append(ref content, try .stringIndex(selection.variant))
            }

            try .field("variantSelection", .stored(cast(u8, ValueType.VariantSelections), content))
        }

        try .names("primOrder", prim.childOrder)
        try .names("propertyOrder", prim.propertyOrder)
        try .metadata(prim.metadata, prim.name)
    }

    mtd textEdits(name: string, list: ListOp!{String}, type: ValueType, kind: CrateIndexKind) fail
    {
        if not list.isEmpty()
        {
            try .field(name, try .textListOp(list, type, kind))
        }
    }

    mtd writeSubLayers(subLayers: Array!{SubLayer}) fail
    {
        if subLayers.isEmpty()
        {
            return
        }

        var assets:  Array!{String}
        var offsets: Array!{u8}
        append(ref offsets, subLayers.count)
        for ref subLayer in subLayers
        {
            assets.add(subLayer.asset)
            append(ref offsets, subLayer.offset.offset)
            append(ref offsets, subLayer.offset.scale)
        }

        try .field("subLayers", try .indexVector(cast(u8, ValueType.StringVector), assets, .String))
        try .field("subLayerOffsets", .stored(cast(u8, ValueType.LayerOffsetVector), offsets))
    }

    mtd writeProperty(owner: u32, property: *const Property) fail
    {
        if not property.typeName.isEmpty()
        {
            try .field("typeName", try .value(Value.ofToken(property.typeName)))
        }

        if property.custom
        {
            try .field("custom", CrateRep.inlined(cast(u8, ValueType.Bool), 1))
        }

        // OpenUSD declares every relationship uniform.
        if property.uniform or property.isRelationship
        {
            try .field("variability", CrateRep.inlined(cast(u8, ValueType.Variability), 1))
        }

        if property.value.type != .Invalid
        {
            let rep = catch .value(property.value, property.typeName) as error
            {
                fail unsupportedError("USD crate cannot store the value of \"%\": %", property.name, Errors.message(error))
            }

            try .field("default", rep)
        }

        if not property.samples.times.isEmpty()
        {
            try .field("timeSamples", try .timeSamples(property.samples, property.typeName))
        }

        try .textEdits(property.isRelationship ? "targetPaths" : "connectionPaths", property.targets, .PathListOp, .Path)
        try .metadata(property.metadata, property.name)
        let type = property.isRelationship ? CrateSpecType.Relationship : CrateSpecType.Attribute
        try .spec(try .childPath(owner, property.name, true), type)
    }
}

// Sections.
private impl CrateWriter
{
    // Appends the sections after the values, then their table, and completes the header.
    mtd writeSections() fail
    {
        struct Section
        {
            name:  string
            start: u64
            size:  u64
        }

        var sections: Array!{Section}
        for name in [CrateTokens, CrateStrings, CrateFields, CrateFieldSets, CratePaths, CrateSpecs]
        {
            let start = .bytes.count
            switch name
            {
            case CrateTokens:
                try .writeTokens()

            case CrateStrings:
                append(ref .bytes, .strings.count)
                .bytes.add(rawBytes(.strings))

            case CrateFields:
                try .writeFields()

            case CrateFieldSets:
                append(ref .bytes, .fieldSets.count)
                try .integers(.fieldSets)

            case CratePaths:
                try .writePaths()

            case CrateSpecs:
                try .writeSpecs()
            }

            sections.add({name, start, .bytes.count - start})
        }

        let table = .begin()
        append(ref .bytes, sections.count)
        for section in sections
        {
            // Names fill sixteen bytes.
            .bytes.add(section.name)
            for 16 - section.name.count
            {
                .bytes.add(0)
            }

            append(ref .bytes, section.start)
            append(ref .bytes, section.size)
        }

        let header = .bytes.storage()
        Memory.copy(header, CrateSignature.buffer, CrateSignature.count)
        header[9] = cast(u8, .version)
        Memory.copy(header + 16, cast([*] const u8, ref table), 8)
    }

    // Appends compressed integers after their size.
    mtd integers(values: Array!{u32}) fail
    {
        .bytes.add((try sizedIntegers(values.storage(), values.count)).toSlice())
    }

    mtd writeTokens() fail
    {
        var text: Array!{u8}
        for token in .tokens
        {
            text.add(token.toSlice())
            text.add(0)
        }

        let block = try crateCompress(text.toSlice())
        append(ref .bytes, .tokens.count)
        append(ref .bytes, text.count)
        append(ref .bytes, block.count)
        .bytes.add(block.toSlice())
    }

    mtd writeFields() fail
    {
        var names: Array!{u32}
        var reps:  Array!{u64}
        for field in .fields
        {
            names.add(field.token)
            reps.add(field.rep.raw)
        }

        append(ref .bytes, .fields.count)
        try .integers(names)
        let block = try crateCompress(rawBytes(reps))
        append(ref .bytes, block.count)
        .bytes.add(block.toSlice())
    }

    // Writes the tree of the paths depth first. The jump of a path says where its relatives are:
    // -2 for neither child nor sibling, -1 for a child, which follows it, 0 for a sibling, which
    // follows it, and the distance to the sibling when the child follows it.
    mtd writePaths() fail
    {
        struct Pending
        {
            path: u32
            from: u32     // Entry of the path this one is the sibling of.
        }

        var indices: Array!{u32}
        var names:   Array!{u32}
        var jumps:   Array!{u32}
        var pending: Array!{Pending}
        pending.add({0, NoPrim})
        while not pending.isEmpty()
        {
            let entry = pending.popBack()
            var path  = entry.path
            if entry.from != NoPrim
            {
                jumps[entry.from] = cast(u32, indices.count) - entry.from
            }

            while path != NoPrim
            {
                let node = .paths[path]
                let from = cast(u32, indices.count)
                indices.add(path)
                names.add(node.isProperty ? 0 - #wrap node.token : node.token)
                if node.firstChild == NoPrim
                {
                    jumps.add(node.nextSibling == NoPrim ? cast #bit(u32, -2_s32) : 0)
                    path = node.nextSibling
                    continue
                }

                jumps.add(cast #bit(u32, -1_s32))
                if node.nextSibling != NoPrim
                {
                    pending.add({node.nextSibling, from})
                }

                path = node.firstChild
            }
        }

        append(ref .bytes, .paths.count)
        append(ref .bytes, indices.count)
        try .integers(indices)
        try .integers(names)
        try .integers(jumps)
    }

    mtd writeSpecs() fail
    {
        var paths:     Array!{u32}
        var fieldSets: Array!{u32}
        var types:     Array!{u32}
        for spec in .specs
        {
            paths.add(spec.path)
            fieldSets.add(spec.fieldSet)
            types.add(spec.type)
        }

        append(ref .bytes, .specs.count)
        try .integers(paths)
        try .integers(fieldSets)
        try .integers(types)
    }
}
