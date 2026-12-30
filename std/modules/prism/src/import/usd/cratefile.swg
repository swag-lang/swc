#global namespace Usd

using Core

// What an index stored in a value refers to.
enum CrateIndexKind { Token, String, Path }

// Reads a crate forward from some offset, never past its end.
struct CrateCursor
{
    bytes: [..] const u8
    at:    u64
}

impl CrateCursor
{
    mtd const remaining()->u64 => .bytes.count - .at

    mtd take(count: u64)->[..] const u8 fail
    {
        if count > .remaining()
        {
            fail invalidError("USD crate data at offset % ends after %", .at, .bytes.count)
        }

        .at += count
        return .bytes[.at - count until .at]
    }

    mtd read!{T}()->T fail
    {
        let source = try .take(#sizeof(T))
        return cast([*] const T, source.buffer)[0]
    }

    // Reads a 64-bit count of elements of at least `size` bytes, which the rest of the file holds.
    mtd count(size: u64)->u64 fail
    {
        let count = try .read!{u64}()
        if count > .remaining() / size
        {
            fail invalidError("USD crate counts % elements at offset %, more than it holds", count, .at - 8)
        }

        return count
    }

    // Follows an offset relative to where it is stored.
    mtd follow() fail
    {
        let start  = .at
        let offset = try .read!{s64}()
        let target = cast #wrap(u64, offset) + #wrap start
        if target > .bytes.count
        {
            fail invalidError("USD crate offset at % leaves the file", start)
        }

        .at = target
    }
}

struct CrateField
{
    token: u32
    rep:   CrateRep
}

// An element of a path: the paths form a tree whose nodes name one element each.
struct CratePath
{
    token:      u32
    parent:     u32
    depth:      u32
    isDefined:  bool
    isProperty: bool
}

struct CrateSpec
{
    path:     u32
    fieldSet: u32     // First field of the spec in the field sets.
    type:     u32     // A [[Prism.Usd.CrateSpecType]], or a code this reader ignores.
}

// The tables of a crate, and the decoder of the values its fields refer to.
//
// Values share data, so a few bytes can stand for a great many: everything decoded is charged
// to a budget, which bounds memory and time together.
struct CrateFile
{
    bytes:     [..] const u8
    limits:    ReadLimits
    version:   u32             // Minor version.
    charged:   u64             // Bytes decoded so far.
    enclosing: Array!{u64}     // Offsets of the dictionaries and lists around the value being decoded.
    tokenText: Array!{u8}
    tokens:    Array!{string}     // Slices of `tokenText`.
    strings:   Array!{u32}        // Tokens.
    fields:    Array!{CrateField}
    fieldSets: Array!{u32}     // Groups of fields, each ended by `CrateEndOfFieldSet`.
    paths:     Array!{CratePath}
    specs:     Array!{CrateSpec}

    // Type code of the last value left out because this reader does not know it, until its reader
    // tells which one it was; `NoValueType` for none.
    unknownType: u32 = NoValueType
}

// Opening: the version, the section table, then the sections.
impl CrateFile
{
    func open(bytes: [..] const u8, limits: ReadLimits)->CrateFile fail
    {
        if not isCrate(bytes) or bytes.count < CrateBootstrapBytes
        {
            fail invalidError("USD crate has no valid header")
        }

        if bytes[8] != 0
        {
            fail unsupportedError("USD crate version %.%.% is not supported", bytes[8], bytes[9], bytes[10])
        }

        var result = CrateFile{bytes: bytes, limits: limits, version: bytes[9]}
        var cursor = CrateCursor{bytes, 16}
        let start  = try cursor.read!{u64}()
        if start > bytes.count
        {
            fail invalidError("USD crate table of sections starts after the end of the file")
        }

        cursor.at = start
        const SectionBytes = 32_u64
        let table = try cursor.take(try cursor.count(SectionBytes) * SectionBytes)

        // Returns a cursor over the content of the section `name`.
        func section(bytes, table: [..] const u8, name: string)->CrateCursor fail
        {
            for index in table.count / SectionBytes
            {
                let entry = table[index * SectionBytes until (index + 1) * SectionBytes]
                if cast(string, entry[0 until name.count]) != name or entry[name.count] != 0
                {
                    continue
                }

                var cursor = CrateCursor{entry, 16}
                let start  = try cursor.read!{u64}()
                let size   = try cursor.read!{u64}()
                if start > bytes.count or size > bytes.count - start
                {
                    fail invalidError("USD crate section % leaves the file", name)
                }

                return {bytes[start until start + size], 0}
            }

            fail invalidError("USD crate has no % section", name)
        }

        try result.readTokens(try section(bytes, table, CrateTokens))
        try result.readStrings(try section(bytes, table, CrateStrings))
        try result.readFields(try section(bytes, table, CrateFields))
        try result.readFieldSets(try section(bytes, table, CrateFieldSets))
        try checkImportCancellation("USD")

        let paths = try section(bytes, table, CratePaths)
        if result.version >= CrateVersionCompressed
        {
            try result.readPaths(paths)
        }
        else
        {
            try result.readPathRecords(paths)
        }

        try result.readSpecs(try section(bytes, table, CrateSpecs))
        try checkImportCancellation("USD")
        return result
    }

    // Counts `size` more decoded bytes, and fails when the file decodes to more than the limit.
    mtd charge(size: u64) fail
    {
        if size > .limits.maxValueBytes - .charged
        {
            fail limitError("USD crate exceeds the limit of % decoded bytes", .limits.maxValueBytes)
        }

        .charged += size
    }

    // Checks and charges a count of table entries that a compressed block stands for.
    mtd chargeEntries(count, size: u64, name: string)->u64 fail
    {
        if count >= Swag.U32.Max or count > (.limits.maxValueBytes - .charged) / size
        {
            fail limitError("USD crate section % has % entries, more than the limits allow", name, count)
        }

        .charged += count * size
        return count
    }

    // Reads `count` compressed 32-bit integers, which their size precedes.
    private mtd const readIntegers(cursor: *CrateCursor, count: u64)->Array!{u32} fail
    {
        let source = try cursor.take(try cursor.read!{u64}())
        if source.count > maxCompressedIntegerBytes(count, 4)
        {
            fail invalidError("USD crate compresses % integers in %", count, Format.byteSize(source.count))
        }

        var result: Array!{u32}
        if count
        {
            result.reserve(count)
            result.count = count
            try decodeIntegers!{u32}(result.toSlice(), source)
        }

        return result
    }

    private mtd readTokens(section: CrateCursor) fail
    {
        var cursor = section
        let count  = try .chargeEntries(try cursor.read!{u64}(), #sizeof(string), CrateTokens)
        let size   = try cursor.read!{u64}()
        try .charge(size)
        if .version >= CrateVersionCompressed
        {
            let source = try cursor.take(try cursor.read!{u64}())
            .tokenText = size ? try crateDecompress(source, size) : {}
        }
        else
        {
            .tokenText.add(try cursor.take(size))
        }

        if .tokenText.count != size
        {
            fail invalidError("USD crate tokens decode to % instead of %", Format.byteSize(.tokenText.count), Format.byteSize(size))
        }

        // Each token ends with a zero byte.
        if count > size
        {
            fail invalidError("USD crate has fewer bytes of tokens than tokens")
        }

        .tokens.reserve(count)
        let text  = .tokenText.toSlice()
        var start = 0_u64
        for byte, index in text where byte == 0
        {
            .tokens.add(cast(string, text[start until index]))
            start = index + 1
            if .tokens.count == count
            {
                break
            }
        }

        if .tokens.count != count
        {
            fail invalidError("USD crate has % tokens instead of %", .tokens.count, count)
        }
    }

    private mtd readStrings(section: CrateCursor) fail
    {
        var cursor = section
        let count  = try cursor.count(4)
        .strings.reserve(count)
        for _ in count
        {
            let token = try cursor.read!{u32}()
            if token >= .tokens.count
            {
                fail invalidError("USD crate string % names an unknown token", .strings.count)
            }

            .strings.add(token)
        }
    }

    private mtd readFields(section: CrateCursor) fail
    {
        var cursor = section
        let count  = try .chargeEntries(try cursor.read!{u64}(), #sizeof(CrateField), CrateFields)
        if .version >= CrateVersionCompressed
        {
            let tokens = try .readIntegers(ref cursor, count)
            let source = try cursor.take(try cursor.read!{u64}())
            let reps   = try crateDecompress(source, count * 8)
            if reps.count != count * 8
            {
                fail invalidError("USD crate has % of field values for % fields", Format.byteSize(reps.count), count)
            }

            let values = cast([*] const u64, reps.storage())
            .fields.reserve(count)
            for token, index in tokens
            {
                .fields.add({token, {values[index]}})
            }
        }
        else
        {
            // A record starts with four bytes of padding.
            const RecordBytes = 16_u64
            var records = CrateCursor{try cursor.take(count * RecordBytes), 0}
            .fields.reserve(count)
            for _ in count
            {
                discard try records.read!{u32}()
                let token = try records.read!{u32}()
                .fields.add({token, {try records.read!{u64}()}})
            }
        }

        for field, index in .fields where field.token >= .tokens.count
        {
            fail invalidError("USD crate field % has an unknown name", index)
        }
    }

    private mtd readFieldSets(section: CrateCursor) fail
    {
        var cursor = section
        let count  = try .chargeEntries(try cursor.read!{u64}(), 4, CrateFieldSets)
        if .version >= CrateVersionCompressed
        {
            .fieldSets = try .readIntegers(ref cursor, count)
        }
        else
        {
            let source = try cursor.take(count * 4)
            .fieldSets.add(Swag.makeSlice(cast([*] const u32, source.buffer), count))
        }

        for field in .fieldSets where field >= .fields.count and field != CrateEndOfFieldSet
        {
            fail invalidError("USD crate field set names the unknown field %", field)
        }

        // With this, a walk from any index ends.
        if .fieldSets.count and .fieldSets.back() != CrateEndOfFieldSet
        {
            fail invalidError("USD crate field sets have no end")
        }
    }

    // Places the path `index` in the tree. A path without parent is the root.
    private mtd definePath(index, token: u32, isProperty: bool, parent: u32) fail
    {
        if index >= .paths.count or .paths[index].isDefined
        {
            fail invalidError("USD crate path % is out of range or defined twice", index)
        }

        let isRoot = parent == Swag.U32.Max
        if not isRoot and token >= .tokens.count
        {
            fail invalidError("USD crate path % has an unknown name", index)
        }

        // A property and its target can lie below the deepest prim.
        let depth = isRoot ? 0 : .paths[parent].depth + 1
        if depth > .limits.maxDepth + 2
        {
            fail limitError("USD crate exceeds the limit of % nested prims", .limits.maxDepth)
        }

        .paths[index] = {token, parent, depth, isDefined: true, isProperty}
    }

    // Reads the paths as three arrays in depth-first order: the index of each path, its name,
    // negated for a property, and where its relatives are.
    private mtd readPaths(section: CrateCursor) fail
    {
        const ChildOnly = -1_s32
        const Leaf      = -2_s32

        // Only the empty path is counted without being encoded.
        var cursor    = section
        let pathCount = try .chargeEntries(try cursor.read!{u64}(), #sizeof(CratePath), CratePaths)
        let count     = try .chargeEntries(try cursor.read!{u64}(), 12, CratePaths)
        if count > pathCount or pathCount - count > count + 1
        {
            fail invalidError("USD crate encodes % paths out of %", count, pathCount)
        }

        let indices = try .readIntegers(ref cursor, count)
        let names   = try .readIntegers(ref cursor, count)
        let jumps   = try .readIntegers(ref cursor, count)
        .paths.resize(pathCount)

        struct Pending
        {
            at:     u64
            parent: u32
        }

        // Each entry defines a path once, so the walk ends whatever the jumps say.
        var pending: Array!{Pending}
        if count
        {
            pending.add({0, Swag.U32.Max})
        }

        while not pending.isEmpty()
        {
            var entry = pending.popBack()
            for
            {
                if entry.at >= count
                {
                    fail invalidError("USD crate path tree leaves its table")
                }

                let index = indices[entry.at]
                let name  = cast #wrap(s32, names[entry.at])
                let jump  = cast #wrap(s32, jumps[entry.at])
                if name == Swag.S32.Min or jump < Leaf
                {
                    fail invalidError("USD crate path % has an invalid place in its tree", index)
                }

                try .definePath(index, cast(u32, Math.abs(name)), name < 0, entry.parent)
                if jump == Leaf
                {
                    break
                }

                if jump > 0
                {
                    pending.add({entry.at + cast(u32, jump), entry.parent})
                }

                entry.at += 1
                if jump == ChildOnly or jump > 0
                {
                    entry.parent = index
                }
            }
        }
    }

    // Reads the paths of the first versions: a record for each one, followed by its children, and
    // by the offset of its next sibling when it has both.
    private mtd readPathRecords(section: CrateCursor) fail
    {
        const HasChild   = 1_u8
        const HasSibling = 2_u8
        const IsProperty = 4_u8

        // The offsets are from the start of the file.
        var cursor = section
        let count  = try .chargeEntries(try cursor.read!{u64}(), #sizeof(CratePath), CratePaths)
        if count > .bytes.count
        {
            fail invalidError("USD crate counts % paths, more than it holds", count)
        }

        .paths.resize(count)

        struct Pending
        {
            at:     u64
            parent: u32
        }

        let sectionStart = cast(u64, section.bytes.buffer) - cast(u64, .bytes.buffer)
        var pending: Array!{Pending}
        if count
        {
            pending.add({sectionStart + cursor.at, Swag.U32.Max})
        }

        while not pending.isEmpty()
        {
            let entry   = pending.popBack()
            var parent  = entry.parent
            var records = CrateCursor{.bytes, entry.at}
            for
            {
                if .version == CrateVersionPaddedRecords
                {
                    discard try records.read!{u32}()
                }

                let index = try records.read!{u32}()
                let token = try records.read!{u32}()
                let bits  = (try records.take(4))[0]
                try .definePath(index, token, (bits & IsProperty) != 0, parent)
                if not (bits & (HasChild | HasSibling))
                {
                    break
                }

                if bits & HasChild
                {
                    if bits & HasSibling
                    {
                        let sibling = try records.read!{u64}()
                        if sibling > .bytes.count
                        {
                            fail invalidError("USD crate path % has a sibling outside the file", index)
                        }

                        pending.add({sibling, parent})
                    }

                    parent = index
                }
            }
        }
    }

    private mtd readSpecs(section: CrateCursor) fail
    {
        var cursor = section
        let count  = try .chargeEntries(try cursor.read!{u64}(), #sizeof(CrateSpec), CrateSpecs)
        .specs.reserve(count)
        if .version >= CrateVersionCompressed
        {
            let paths     = try .readIntegers(ref cursor, count)
            let fieldSets = try .readIntegers(ref cursor, count)
            let types     = try .readIntegers(ref cursor, count)
            for path, index in paths
            {
                .specs.add({path, fieldSets[index], types[index]})
            }
        }
        else
        {
            let paddingBytes = .version == CrateVersionPaddedRecords ? 4_u64 : 0_u64
            for _ in count
            {
                discard try cursor.take(paddingBytes)
                let path     = try cursor.read!{u32}()
                let fieldSet = try cursor.read!{u32}()
                .specs.add({path, fieldSet, try cursor.read!{u32}()})
            }
        }

        for spec, index in .specs
        {
            if spec.path >= .paths.count or not .paths[spec.path].isDefined
            {
                fail invalidError("USD crate spec % has an unknown path", index)
            }

            if spec.fieldSet >= .fieldSets.count
            {
                fail invalidError("USD crate spec % has an unknown field set", index)
            }
        }
    }
}

// Names and paths.
impl CrateFile
{
    mtd const token(index: u32)->string fail
    {
        if index >= .tokens.count
        {
            fail invalidError("USD crate value names the unknown token %", index)
        }

        return .tokens[index]
    }

    mtd const stringAt(index: u32)->string fail
    {
        if index >= .strings.count
        {
            fail invalidError("USD crate value names the unknown string %", index)
        }

        return .tokens[.strings[index]]
    }

    // Returns an owned, charged copy of a name.
    mtd ownText(text: string)->String fail
    {
        try .charge(#sizeof(String) + text.count)
        return text
    }

    // Returns the text of the path `index`. A path that is in no tree is the empty path.
    mtd pathText(index: u32)->String fail
    {
        if index >= .paths.count
        {
            fail invalidError("USD crate value names the unknown path %", index)
        }

        var result: String
        if not .paths[index].isDefined
        {
            return result
        }

        var chain: Array!{u32}
        var bytes   = 1_u64
        var current = index
        while .paths[current].depth
        {
            chain.add(current)
            bytes   += .tokens[.paths[current].token].count + 1
            current = .paths[current].parent
        }

        try .charge(#sizeof(String) + bytes)
        if chain.isEmpty()
        {
            return "/"
        }

        // The content of a variant follows its selection without a slash, and a target or a
        // selection brings its own brackets.
        var previous = "/"
        for step in chain.reversed()
        {
            let name = .tokens[.paths[step].token]
            if .paths[step].isProperty
            {
                result += "."
            }
            else if not Utf8.startsWith(name, "{") and
                    not Utf8.startsWith(name, "[") and
                    not Utf8.startsWith(previous, "{")
            {
                result += "/"
            }

            result   += name
            previous = name
        }

        return result
    }
}

// Values.
impl CrateFile
{
    mtd const cursorAt(rep: CrateRep)->CrateCursor fail
    {
        if rep.isInlined() or rep.payload() > .bytes.count
        {
            fail invalidError("USD crate value of type % is not in the file", rep.code())
        }

        return {.bytes, rep.payload()}
    }

    // Reads an index and returns the text it stands for.
    private mtd indexedText(index: u32, kind: CrateIndexKind)->String fail
    {
        switch kind
        {
        case .Token:  return try .ownText(try .token(index))
        case .String: return try .ownText(try .stringAt(index))
        case .Path:   return try .pathText(index)
        }
    }

    // Reads a 64-bit count, then as many indices.
    private mtd indexedTexts(cursor: *CrateCursor, kind: CrateIndexKind)->Array!{String} fail
    {
        var result: #returntype
        let count = try cursor.count(4)
        try .charge(count * #sizeof(String))
        result.reserve(count)
        for _ in count
        {
            result.add(try .indexedText(try cursor.read!{u32}(), kind))
        }

        return result
    }

    // Decodes the value `rep` stands for.
    //
    // The types this module has no use for, and those of later versions, give an invalid value.
    // `depth` counts the values around this one: dictionaries, lists and references to a value.
    mtd value(rep: CrateRep, depth: u32 = 0)->Value fail
    {
        if depth > .limits.maxDepth
        {
            fail limitError("USD crate exceeds the limit of % nested values", .limits.maxDepth)
        }

        try .charge(#sizeof(Value))
        var result: #returntype
        let type = rep.type()
        if type == .Invalid
        {
            .unknownType = cast(u32, rep.code())
            return result
        }

        if rep.isArrayEdit()
        {
            return try .arrayEdit(rep, depth)
        }

        result.type    = type
        result.isArray = rep.isArray()
        let layout = elementLayout(type)
        if layout.count and type != .DoubleVector
        {
            result.bytes = rep.isArray() ? try .numbers(rep, layout) : try .number(rep, layout)
            return result
        }

        switch type
        {
        case .String, .Token, .AssetPath, .PathExpression:
            try .readTexts(ref result, rep)

        case .TokenVector:
            var cursor = try .cursorAt(rep)
            result.isArray = true
            result.strings = try .indexedTexts(ref cursor, .Token)

        case .StringVector:
            var cursor = try .cursorAt(rep)
            result.isArray = true
            result.strings = try .indexedTexts(ref cursor, .String)

        case .PathVector:
            var cursor = try .cursorAt(rep)
            result.isArray = true
            result.strings = try .indexedTexts(ref cursor, .Path)

        case .DoubleVector, .LayerOffsetVector:
            let size   = type == .DoubleVector ? 8_u64 : 16_u64
            var cursor = try .cursorAt(rep)
            let count  = try cursor.count(size)
            try .charge(count * size)
            result.isArray = true
            result.bytes.add(try cursor.take(count * size))

        // The names are those of the text format.
        case .Specifier:
            result.strings.add(try CrateFile.nameOf(rep, ["def", "over", "class"]))

        case .Permission:
            result.strings.add(try CrateFile.nameOf(rep, ["public", "private"]))

        case .Variability:
            result.strings.add(try CrateFile.nameOf(rep, ["varying", "uniform", "uniform"]))

        case .ValueBlock, .AnimationBlock:
            break

        case .Dictionary:
            if not rep.isInlined()
            {
                var cursor = try .cursorAt(rep)
                try .enter(cursor.at, "dictionary")
                result.entries = try .dictionary(ref cursor, depth)
                .enclosing.removeBack()
            }

        case .TokenListOp, .StringListOp, .PathListOp, .IntListOp,
             .UIntListOp, .Int64ListOp, .UInt64ListOp, .UnregisteredListOp:
            try .readListEdit(ref result, rep, depth)

        // The value is in another value, which is stored after the offset of its reference.
        case .Value, .Unregistered:
            var cursor = try .cursorAt(rep)
            try cursor.follow()
            result = try .value({try cursor.read!{u64}()}, depth + 1)
            if type == .Unregistered and result.type == .String
            {
                result.type = .Unregistered
            }

        case .Relocates:
            var cursor = try .cursorAt(rep)
            let count  = try cursor.count(8)
            for _ in count * 2
            {
                result.strings.add(try .pathText(try cursor.read!{u32}()))
            }

        case .Spline:
            var cursor = try .cursorAt(rep)
            let count  = try cursor.count(1)
            try .charge(count)
            result.bytes.add(try cursor.take(count))
            result.entries = try .splineData(ref cursor, depth)

        default:
            .unknownType = cast(u32, rep.code())
            return {}
        }

        return result
    }

    // Records that the value at `offset` is being decoded, and fails when it is inside itself. The
    // caller removes it from `enclosing` once it is read.
    private mtd enter(offset: u64, what: string) fail
    {
        if Slice.findLinear(.enclosing.toSlice(), offset) < .enclosing.count
        {
            fail invalidError("USD crate % at offset % contains itself", what, offset)
        }

        .enclosing.add(offset)
    }

    // Reads an edit of an array: the references to its literals and to its instructions.
    private mtd arrayEdit(rep: CrateRep, depth: u32)->Value fail
    {
        var result: #returntype
        result.type    = rep.type()
        result.isArray = true
        result.isEdit  = true
        if not rep.payload()
        {
            return result
        }

        var cursor   = try .cursorAt(rep)
        let literals = CrateRep{try cursor.read!{u64}()}
        let words    = CrateRep{try cursor.read!{u64}()}
        if literals.isArrayEdit() or
           words.isArrayEdit() or
           literals.type() != result.type or
           words.type() != .Int64
        {
            fail invalidError("USD crate array edit has values of the wrong type")
        }

        result         = try .value(literals, depth + 1)
        result.isArray = true
        result.isEdit  = true
        result.entries.clear()
        result.entries.add(DictionaryEntry{value: try .value(words, depth + 1)})
        return result
    }

    // Returns the member of `names` an inlined enumeration value selects.
    private func nameOf(rep: CrateRep, names: [..] const string)->string fail
    {
        if not rep.isInlined() or rep.payload() >= names.count
        {
            fail invalidError("USD crate value of type % is not one of its names", rep.code())
        }

        return names[rep.payload()]
    }

    // Reads a scalar or an array of strings, tokens, asset paths or path expressions.
    private mtd readTexts(result: *Value, rep: CrateRep) fail
    {
        let isToken = result.type == .Token
        if rep.isArray()
        {
            if not rep.payload()
            {
                return
            }

            var cursor = try .cursorAt(rep)
            let count  = try .arrayCount(ref cursor, 4)
            try .charge(count * #sizeof(String))
            result.strings.reserve(count)
            for _ in count
            {
                result.strings.add(try .indexedText(try cursor.read!{u32}(), isToken ? .Token : .String))
            }

            return
        }

        // An inlined asset path is a token, unlike one in an array.
        if rep.isInlined()
        {
            let isIndexOfToken = isToken or result.type == .AssetPath
            result.strings.add(try .indexedText(cast #wrap(u32, rep.payload()), isIndexOfToken ? .Token : .String))
            return
        }

        var cursor = try .cursorAt(rep)
        result.strings.add(try .indexedText(try cursor.read!{u32}(), isToken ? .Token : .String))
    }

    // Reads the header of an array and returns its count, which `size` bytes for each element of
    // the file justify; 0 when the elements are compressed.
    private mtd const arrayCount(cursor: *CrateCursor, size: u64)->u64 fail
    {
        if .version < CrateVersionNoRank
        {
            discard try cursor.read!{u32}()
        }

        let count = .version < CrateVersionWideCounts ? try cursor.read!{u32}() : try cursor.read!{u64}()
        if size and count > cursor.remaining() / size
        {
            fail invalidError("USD crate array of % elements ends after the file", count)
        }

        return count
    }

    // Reads one numeric element, inlined or not, as packed bytes.
    private mtd const number(rep: CrateRep, layout: ElementLayout)->Array!{u8} fail
    {
        var result: #returntype
        let size  = componentSize(layout.kind)
        let bytes = cast(u64, size) * layout.count
        if not rep.isInlined()
        {
            var cursor = try .cursorAt(rep)
            result.add(try cursor.take(bytes))
            return result
        }

        result.resize(bytes)
        let payload = rep.payload()
        let target  = result.storage()
        if bytes <= 4
        {
            Memory.copy(target, cast([*] const u8, ref payload), bytes)
            return result
        }

        // Scalars of 64 bits are inlined in 32 bits when they fit.
        let low = cast #wrap(u32, payload)
        if layout.count == 1
        {
            switch layout.kind
            {
            case .Int64:  cast([*] s64, target)[0] = cast #wrap(s32, low)
            case .UInt64: cast([*] u64, target)[0] = low
            default:      cast([*] f64, target)[0] = cast #bit(f32, low)
            }

            return result
        }

        // Vectors of small integers are inlined as signed bytes, and matrices as their diagonal
        // when it is all they have.
        let type      = rep.type()
        let isMatrix  = type == .Matrix2d or type == .Matrix3d or type == .Matrix4d
        let dimension = isMatrix ? (type == .Matrix2d ? 2_u32 : type == .Matrix3d ? 3_u32 : 4_u32) : layout.count
        if type == .Quatd or type == .Quatf or type == .Quath
        {
            fail invalidError("USD crate quaternion has no data")
        }

        for index in dimension
        {
            let small = cast #wrap(s8, low >> (index * 8))
            let slot  = isMatrix ? index * (dimension + 1) : index
            switch layout.kind
            {
            case .Half:   cast([*] u16, target)[slot] = floatToHalf(small)
            case .Float:  cast([*] f32, target)[slot] = small
            case .Double: cast([*] f64, target)[slot] = small
            default:      cast([*] s32, target)[slot] = small
            }
        }

        return result
    }

    // Reads the elements of a numeric array as packed bytes.
    private mtd numbers(rep: CrateRep, layout: ElementLayout)->Array!{u8} fail
    {
        var result: #returntype
        if not rep.payload()
        {
            return result
        }

        let size         = cast(u64, componentSize(layout.kind)) * layout.count
        let isCompressed = rep.isCompressed() and .version >= CrateVersionNoRank
        var cursor       = try .cursorAt(rep)
        let count        = try .arrayCount(ref cursor, isCompressed ? 0 : size)
        if count > .limits.maxValueBytes / size
        {
            fail limitError("USD crate array of % elements exceeds the limit of % decoded bytes", count, .limits.maxValueBytes)
        }

        try .charge(count * size)
        if not isCompressed or count < CrateMinCompressedCount
        {
            result.add(try cursor.take(count * size))
            return result
        }

        if not crateCompresses(layout)
        {
            fail invalidError("USD crate array of type % cannot be compressed", rep.code())
        }

        result.reserve(count * size)
        result.count = count * size
        let target = result.toSlice()
        switch layout.kind
        {
        case .Int, .UInt:     try decodeIntegers!{u32}(writableScalarsOf!{u32}(target), try .integerSource(ref cursor, count, 4))
        case .Int64, .UInt64: try decodeIntegers!{u64}(writableScalarsOf!{u64}(target), try .integerSource(ref cursor, count, 8))
        case .Half:           try .compressedFloats!{u16}(writableScalarsOf!{u16}(target), ref cursor, layout.kind)
        case .Float:          try .compressedFloats!{u32}(writableScalarsOf!{u32}(target), ref cursor, layout.kind)
        default:              try .compressedFloats!{u64}(writableScalarsOf!{u64}(target), ref cursor, layout.kind)
        }

        return result
    }

    // Takes the bytes of `count` compressed integers of `size` bytes, after their own size.
    private mtd const integerSource(cursor: *CrateCursor, count, size: u64)->[..] const u8 fail
    {
        let source = try cursor.take(try cursor.read!{u64}())
        if source.count > maxCompressedIntegerBytes(count, size)
        {
            fail invalidError("USD crate compresses % integers in %", count, Format.byteSize(source.count))
        }

        return source
    }

    // Reads floating-point numbers, of which `Bits` is the bit pattern, stored as integers when
    // they all are, or as indices in a table of the few values they have.
    private mtd const compressedFloats!{Bits}(target: [..] Bits, cursor: *CrateCursor, kind: ComponentKind) fail
    {
        let count  = target.count
        let coding = try cursor.read!{u8}()
        if coding == 'i'
        {
            let source = try .integerSource(cursor, count, 4)
            var integers: Array!{s32}
            integers.reserve(count)
            integers.count = count
            try decodeIntegers!{u32}(cast([..] u32, integers.toSlice()), source)
            for integer, index in integers
            {
                let number = cast(f64, integer)
                switch kind
                {
                case .Half:  target[index] = cast #wrap(Bits, floatToHalf(cast(f32, number)))
                case .Float: target[index] = cast #wrap(Bits, cast #bit(u32, cast(f32, number)))
                default:     target[index] = cast #wrap(Bits, cast #bit(u64, number))
                }
            }

            return
        }

        if coding != 't'
        {
            fail invalidError("USD crate compressed array of kind % has the unknown coding %", kind, coding)
        }

        let tableCount = cast(u64, try cursor.read!{u32}())
        let table      = scalarsOf!{Bits}(try cursor.take(tableCount * #sizeof(Bits)))
        let source     = try .integerSource(cursor, count, 4)
        var indices: Array!{u32}
        indices.reserve(count)
        indices.count = count
        try decodeIntegers!{u32}(indices.toSlice(), source)
        for slot, index in indices
        {
            if slot >= tableCount
            {
                fail invalidError("USD crate compressed array has the entry % in a table of %", slot, tableCount)
            }

            target[index] = table[slot]
        }
    }

    // Reads a count of entries, each a name and the relative offset of the reference to its value.
    private mtd dictionary(cursor: *CrateCursor, depth: u32)->Array!{DictionaryEntry} fail
    {
        const EntryBytes = 20_u64
        var result: #returntype
        for _ in try cursor.count(EntryBytes)
        {
            try .charge(#sizeof(DictionaryEntry))
            var entry: DictionaryEntry
            entry.name = try .ownText(try .stringAt(try cursor.read!{u32}()))
            try cursor.follow()

            let rep = CrateRep{try cursor.read!{u64}()}
            entry.value    = try .value(rep, depth + 1)
            entry.typeName = rep.code() == CrateDurationCode
                             ? (rep.isArray() ? "duration[]" : "duration")
                             : typeNameOf(entry.value)
            result.add(#move entry)
        }

        return result
    }

    // Reads the custom data of the knots of a spline: entries named by the bits of their time.
    private mtd splineData(cursor: *CrateCursor, depth: u32)->Array!{DictionaryEntry} fail
    {
        const EntryBytes = 16_u64
        var result: #returntype
        for _ in try cursor.count(EntryBytes)
        {
            try .charge(#sizeof(DictionaryEntry))
            var entry: DictionaryEntry
            entry.name          = Format.toString("%", try cursor.read!{f64}())
            entry.typeName      = "dictionary"
            entry.value.type    = .Dictionary
            entry.value.entries = try .dictionary(cursor, depth + 1)
            result.add(#move entry)
        }

        return result
    }

    // Reads the list edits of a metadata field, each list an entry of the value.
    private mtd readListEdit(result: *Value, rep: CrateRep, depth: u32) fail
    {
        var cursor = try .cursorAt(rep)
        try .enter(cursor.at, "list operation")
        let bits   = cast(CrateListBits, try cursor.read!{u8}())
        let lists: [6] struct { bit: CrateListBits, name: string } = [{.HasExplicit, "explicit"},
                                                               {.HasAdded, "add"},
                                                               {.HasPrepended, "prepend"},
                                                               {.HasAppended, "append"},
                                                               {.HasDeleted, "delete"},
                                                               {.HasOrdered, "reorder"}]
        for list in lists
        {
            let isPresent = (bits & list.bit) == list.bit
            if not isPresent and not (list.bit == .HasExplicit and (bits & .Explicit) == .Explicit)
            {
                continue
            }

            var entry: DictionaryEntry
            entry.name = list.name
            entry.value.isArray = true
            switch result.type
            {
            case .TokenListOp:  entry.value.type = .Token
            case .StringListOp: entry.value.type = .String
            case .PathListOp:   entry.value.type = .PathVector
            case .IntListOp:    entry.value.type = .Int
            case .UIntListOp:   entry.value.type = .UInt
            case .Int64ListOp:  entry.value.type = .Int64
            case .UInt64ListOp: entry.value.type = .UInt64
            default:            entry.value.type = .Unregistered
            }

            entry.typeName = typeNameOf(entry.value)
            if isPresent
            {
                let layout = elementLayout(entry.value.type)
                if entry.value.type == .Unregistered
                {
                    for _ in try cursor.count(16)
                    {
                        try cursor.follow()
                        let item = try .value({try cursor.read!{u64}()}, depth + 1)
                        try .charge(#sizeof(String))
                        entry.value.strings.add(item.text())
                    }
                }
                else if layout.count
                {
                    let size  = cast(u64, componentSize(layout.kind))
                    let count = try cursor.count(size)
                    try .charge(count * size)
                    entry.value.bytes.add(try cursor.take(count * size))
                }
                else
                {
                    let kind = result.type == .TokenListOp ? CrateIndexKind.Token :
                               result.type == .StringListOp ? CrateIndexKind.String : CrateIndexKind.Path
                    entry.value.strings = try .indexedTexts(ref cursor, kind)
                }
            }

            result.entries.add(#move entry)
        }

        .enclosing.removeBack()
    }
}

// The fields that have a type of their own in a layer.
impl CrateFile
{
    // Reads the names of a token array or vector as token indices.
    mtd tokenIndices(rep: CrateRep)->Array!{u32} fail
    {
        var result: #returntype
        if rep.isArray() and not rep.payload()
        {
            return result
        }

        if rep.type() != .TokenVector and (rep.type() != .Token or not rep.isArray())
        {
            fail invalidError("USD crate list of names has the type %", rep.code())
        }

        var cursor = try .cursorAt(rep)
        let count  = rep.isArray() ? try .arrayCount(ref cursor, 4) : try cursor.count(4)
        try .charge(count * 4)
        let source = try cursor.take(count * 4)
        result.add(Swag.makeSlice(cast([*] const u32, source.buffer), count))
        for token in result where token >= .tokens.count
        {
            fail invalidError("USD crate list of names has the unknown token %", token)
        }

        return result
    }

    // Reads a scalar token or string.
    mtd text(rep: CrateRep)->String fail
    {
        let value = try .value(rep)
        return try .ownText(value.text())
    }

    mtd texts(rep: CrateRep)->Array!{String} fail
    {
        var value = try .value(rep)
        return #move value.strings
    }

    // Reads list edits whose items are of `kind`.
    mtd textListOp(rep: CrateRep, type: ValueType, kind: CrateIndexKind)->ListOp!{String} fail
    {
        try .requireType(rep, type)
        var result: #returntype
        var cursor = try .cursorAt(rep)
        let bits   = cast(CrateListBits, try cursor.read!{u8}())
        let lists:  [6] struct { bit: CrateListBits, items: *Array!{String} } = [{.HasExplicit, ref result.explicit},
                                                                          {.HasAdded, ref result.added},
                                                                          {.HasPrepended, ref result.prepended},
                                                                          {.HasAppended, ref result.appended},
                                                                          {.HasDeleted, ref result.deleted},
                                                                          {.HasOrdered, ref result.ordered}]
        result.isExplicit = (bits & .Explicit) == .Explicit
        for list in lists where (bits & list.bit) == list.bit
        {
            deref list.items = try .indexedTexts(ref cursor, kind)
        }

        return result
    }

    // Reads the list edits of the references or the payloads of a prim. Before version 0.8 a prim
    // had one payload at most, stored alone.
    mtd referenceListOp(rep: CrateRep)->ListOp!{Reference} fail
    {
        var result: #returntype
        let type = rep.type()
        if type == .ValueBlock
        {
            return result
        }

        var cursor = try .cursorAt(rep)
        if type == .Payload
        {
            result.isExplicit = true
            let payload = try .reference(ref cursor, true)
            if not payload.asset.isEmpty() or not payload.primPath.isEmpty()
            {
                result.explicit.add(payload)
            }

            return result
        }

        let isPayload = type == .PayloadListOp
        if not isPayload
        {
            try .requireType(rep, .ReferenceListOp)
        }

        let bits = cast(CrateListBits, try cursor.read!{u8}())
        let lists: [6] struct { bit: CrateListBits, items: *Array!{Reference} } = [{.HasExplicit, ref result.explicit},
                                                                            {.HasAdded, ref result.added},
                                                                            {.HasPrepended, ref result.prepended},
                                                                            {.HasAppended, ref result.appended},
                                                                            {.HasDeleted, ref result.deleted},
                                                                            {.HasOrdered, ref result.ordered}]
        result.isExplicit = (bits & .Explicit) == .Explicit
        for list in lists where (bits & list.bit) == list.bit
        {
            for _ in try cursor.count(8)
            {
                list.items.add(try .reference(ref cursor, isPayload))
            }
        }

        return result
    }

    private mtd reference(cursor: *CrateCursor, isPayload: bool)->Reference fail
    {
        try .charge(#sizeof(Reference))
        var result: #returntype
        result.asset    = try .ownText(try .stringAt(try cursor.read!{u32}()))
        result.primPath = try .pathText(try cursor.read!{u32}())
        if not isPayload or .version >= CrateVersionPayloadOffsets
        {
            result.offset = try CrateFile.layerOffset(cursor)
        }

        if not isPayload
        {
            result.customData = try .dictionary(cursor, 0)
        }

        return result
    }

    private func layerOffset(cursor: *CrateCursor)->LayerOffset fail
    {
        let offset = try cursor.read!{f64}()
        return {offset, try cursor.read!{f64}()}
    }

    mtd layerOffsets(rep: CrateRep)->Array!{LayerOffset} fail
    {
        try .requireType(rep, .LayerOffsetVector)
        var result: #returntype
        var cursor = try .cursorAt(rep)
        let count  = try cursor.count(#sizeof(LayerOffset))
        try .charge(count * #sizeof(LayerOffset))
        for _ in count
        {
            result.add(try CrateFile.layerOffset(ref cursor))
        }

        return result
    }

    mtd variantSelections(rep: CrateRep)->Array!{VariantSelection} fail
    {
        try .requireType(rep, .VariantSelections)
        var result: #returntype
        var cursor = try .cursorAt(rep)
        for _ in try cursor.count(8)
        {
            try .charge(#sizeof(VariantSelection))
            var selection: VariantSelection
            selection.variantSet = try .ownText(try .stringAt(try cursor.read!{u32}()))
            selection.variant    = try .ownText(try .stringAt(try cursor.read!{u32}()))
            result.add(#move selection)
        }

        return result
    }

    // Reads time samples: the reference to their times, which several attributes can share, then
    // the references to their values. The data comes before what refers to it.
    mtd timeSamples(rep: CrateRep)->TimeSamples fail
    {
        try .requireType(rep, .TimeSamples)
        var result: #returntype
        var cursor = try .cursorAt(rep)
        try cursor.follow()
        let times = try .value({try cursor.read!{u64}()})
        if elementLayout(times.type).kind != .Double
        {
            fail invalidError("USD crate time samples have times that are not numbers")
        }

        try cursor.follow()
        let count = try cursor.count(8)
        if count != times.count()
        {
            fail invalidError("USD crate time samples have % times and % values", times.count(), count)
        }

        try .charge(count * 8)
        result.times.reserve(count)
        result.values.reserve(count)
        for index in count
        {
            let time = times.number(index)
            if not Math.isFinite(time) or (index and time <= result.times.back())
            {
                fail invalidError("USD crate time samples have a time that is not finite or not in order")
            }

            result.times.add(time)
            result.values.add(try .value({try cursor.read!{u64}()}))
        }

        return result
    }

    private mtd const requireType(rep: CrateRep, type: ValueType) fail
    {
        if rep.type() != type
        {
            fail invalidError("USD crate field has the type % instead of %", rep.code(), type)
        }
    }
}
