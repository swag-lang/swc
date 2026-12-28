#global namespace Usd

using Core, Core.Errors

// Nesting of prims and dictionaries the writer follows, beyond what a reader accepts.
private const MaxWrittenDepth = 1024_u32

private const OutputBucketBytes = 64 * 1024_u64

private struct TextWriter
{
    output:       ConcatBuffer
    layer:        *const Layer
    minorVersion: u8     // Version 1.x of the format the constructs written so far need.
    primCount:    u64
    numbers:      NumberText     // Storage of the numbers being written.
}

// Writes `layer` as a USDA document that reads back as the same layer.
//
// Fails when a name, a path or a value has no text form.
func writeText(layer: Layer)->String fail
{
    var writer = TextWriter{layer: ref layer}
    writer.output.setBucketSize(OutputBucketBytes)
    writer.put("#usda 1.0\n")
    try writer.writeLayer()

    const MinorVersionOffset = 8
    var result = writer.output.moveToString()
    result[MinorVersionOffset] = '0'_u8 + writer.minorVersion
    return result
}

private func isTextType(type: ValueType)->bool
{
    switch type
    {
    case .String, .Token, .AssetPath, .PathExpression, .StringVector, .TokenVector: return true
    default: return false
    }
}

// Writes the packed elements from `first` until `end` of an array, with their parentheses, and a
// comma before each one but the first of the array.
private func putNumbers(output: *NumberText, value: Value, layout: ElementLayout, first, end: u64)
{
    // Writes one scalar.
    #[Swag.Inline]
    func putNumber(output: *NumberText, bytes: [..] const u8, kind: ComponentKind)
    {
        #[Swag.Inline]
        func load!{T}(from: [..] const u8)->T => cast([*] const T, pointerAt!{u8}(from, 0, #sizeof(T)))[0]

        #[Swag.Inline]
        func putSigned(output: *NumberText, value: s64)
        {
            let bits = cast #bit(u64, value)
            output.putInteger(value < 0 ? ~bits + #wrap 1 : bits, value < 0)
        }

        switch kind
        {
        case .None:         break
        case .Bool, .UChar: output.putInteger(bytes[0], false)
        case .UInt:         output.putInteger(load!{u32}(bytes), false)
        case .UInt64:       output.putInteger(load!{u64}(bytes), false)
        case .Int:          putSigned(output, load!{s32}(bytes))
        case .Int64:        putSigned(output, load!{s64}(bytes))
        case .Half:         output.putSingle(halfToFloat(load!{u16}(bytes)))
        case .Float:        output.putSingle(load!{f32}(bytes))
        case .Double:       output.putDouble(load!{f64}(bytes))
        }
    }

    // Text writes the real part of a quaternion first; the packed form ends with it.
    let type         = value.type
    let isQuaternion = type == .Quath or type == .Quatf or type == .Quatd
    let rows         = type == .Matrix2d ? 2_u32 : type == .Matrix3d ? 3_u32 : type == .Matrix4d ? 4_u32 : 1_u32
    let columns      = layout.count / rows
    let size         = componentSize(layout.kind)
    let stride       = cast(u64, layout.count * size)
    for index in first until end
    {
        // The separators take less than one more number for each row and one for the element.
        output.reserve((layout.count + rows + 1) * (MaxNumberText + 2))
        if index
        {
            output.putText(", ")
        }

        let bytes = value.bytes.toSlice()[index * stride until (index + 1) * stride]
        if layout.count == 1
        {
            putNumber(output, bytes, layout.kind)
            continue
        }

        if rows > 1
        {
            output.putText("( ")
        }

        for row in rows
        {
            output.putText(row ? ", (" : "(")
            for column in columns
            {
                if column
                {
                    output.putText(", ")
                }

                let source = isQuaternion ? (column + 3) % 4 : row * columns + column
                putNumber(output, bytes[source * size until (source + 1) * size], layout.kind)
            }

            output.put(')')
        }

        if rows > 1
        {
            output.putText(" )")
        }
    }
}

private func isFloating(kind: ComponentKind)->bool => kind == .Half or kind == .Float or kind == .Double

private func isListOp(type: ValueType)->bool
{
    switch type
    {
    case .TokenListOp, .StringListOp, .IntListOp, .Int64ListOp,
         .UIntListOp, .UInt64ListOp, .UnregisteredListOp:
        return true

    default: return false
    }
}

private impl TextWriter
{
    #[Swag.Inline]
    mtd put(text: string)
    {
        .output.addBytes(text, contiguous: false)
    }

    mtd putAll(parts: string...)
    {
        for part in parts
        {
            .put(part)
        }
    }

    // Starts a line at nesting `depth`.
    mtd indent(depth: u32)
    {
        for _ in depth
        {
            .put("    ")
        }
    }

    // Writes a string between quotes, tripled when it holds a line end.
    mtd putQuoted(text: string)
    {
        let hasLines  = Utf8.contains(text, '\n'_u8)
        let useSingle = Utf8.contains(text, '"'_u8) and not Utf8.contains(text, '\''_u8)
        let quote     = useSingle ? '\''_u8 : '"'_u8
        let quotes    = hasLines ? (useSingle ? "'''" : "\"\"\"") : (useSingle ? "'" : "\"")
        let isUtf8    = Utf8.isValid(text)

        .put(quotes)
        var start = 0_u64
        for index in text.count
        {
            let byte      = text[index]
            let isEscaped = byte == quote or byte == '\\' or byte == 127 or (byte < ' ' and byte != '\n')
            if not isEscaped and (isUtf8 or byte < 0x80)
            {
                continue
            }

            .put(text[start until index])
            start = index + 1
            switch byte
            {
            case '\t':
                .put("\\t")

            case '\r':
                .put("\\r")

            case '"', '\'', '\\':
                .putAll("\\", text[index until index + 1])

            default:
                const Digits = "0123456789abcdef"
                .put("\\x")
                .put(Digits[byte >> 4 until (byte >> 4) + 1])
                .put(Digits[byte & 15 until (byte & 15) + 1])
            }
        }

        .put(text[start to])
        .put(quotes)
    }

    mtd putAsset(path: string) fail
    {
        for index in path.count where path[index] < ' '
        {
            fail invalidError("USD asset path \"%\" holds a control character", path)
        }

        if not Utf8.isValid(path)
        {
            fail invalidError("USD asset path is not valid UTF-8")
        }

        if not Utf8.contains(path, '@'_u8)
        {
            .putAll("@", path, "@")
            return
        }

        var escaped = String.from(path)
        escaped.replace("@@@", "\\@@@")
        .putAll("@@@", escaped, "@@@")
    }

    mtd putPath(path: string) fail
    {
        for index in path.count where path[index] <= ' ' or path[index] == '>' or path[index] == '<'
        {
            fail invalidError("USD path \"%\" cannot be written as text", path)
        }

        .putAll("<", path, ">")
    }

    // Writes a number with the fewest digits.
    mtd putDouble(value: f64)
    {
        .numbers.bytes.count = 0
        .numbers.reserve(MaxNumberText)
        .numbers.putDouble(value)
        .put(cast(string, .numbers.bytes.toSlice()))
    }

    // Writes `count` packed elements of a numeric type, separated by commas. Long arrays are cut in
    // runs of elements written in parallel, then put together in order.
    mtd putElements(value: Value, layout: ElementLayout, count: u64) fail
    {
        const RunElements = 4096_u64
        const BatchRuns   = 64_u64

        let runs = (count + RunElements - 1) / RunElements
        if runs <= 1
        {
            .numbers.bytes.count = 0
            putNumbers(ref .numbers, value, layout, 0, count)
            .put(cast(string, .numbers.bytes.toSlice()))
            return
        }

        // A batch bounds how much text waits to be put together.
        var texts: Array!{NumberText}
        texts.resize(Math.min(runs, BatchRuns))
        for batch in (runs + BatchRuns - 1) / BatchRuns
        {
            let first     = batch * BatchRuns
            let batchRuns = Math.min(runs - first, BatchRuns)
            parallel for |ref texts, ref value, layout, first, count| index in batchRuns
            {
                let text  = ref texts[index]
                let start = (first + index) * RunElements
                text.bytes.count = 0
                putNumbers(text, value, layout, start, Math.min(start + RunElements, count))
            }

            for index in batchRuns
            {
                .put(cast(string, texts[index].bytes.toSlice()))
            }

            try checkImportCancellation("USD")
        }
    }

    // Writes a value declared with the type `typeName`.
    mtd putValue(value: Value, typeName: string, depth: u32) fail
    {
        const CancellationElements = 65536_u64

        switch value.type
        {
        case .ValueBlock:
            .put("None")
            return

        case .AnimationBlock:
            .put("AnimationBlock")
            return

        case .Unregistered:
            return try .putSource(value, typeName)

        default:
            break
        }

        let declared = valueTypeOf(typeName)
        let isList   = value.isArray or
                       value.type == .DoubleVector or
                       value.type == .StringVector or
                       value.type == .TokenVector
        let layout  = elementLayout(value.type)
        let wanted  = elementLayout(declared.type)
        let matches = declared.type != .Invalid and
                      declared.isArray == isList and
                      layout.count == wanted.count and
                      isFloating(layout.kind) == isFloating(wanted.kind) and
                      isTextType(value.type) == isTextType(declared.type) and
                      (value.type == .Dictionary) == (declared.type == .Dictionary)
        if not matches
        {
            fail invalidError("USD value does not match its declared type \"%\"", typeName)
        }

        if value.type == .Dictionary
        {
            try .putDictionary(value.entries.toSlice(), depth)
            return
        }

        let count = value.count()
        if not isList and count != 1
        {
            fail invalidError("USD value of type \"%\" holds % elements instead of one", typeName, count)
        }

        if isList
        {
            .put("[")
        }

        if layout.count
        {
            try .putElements(value, layout, count)
        }

        for index in layout.count ? 0 : count
        {
            if index
            {
                .put(", ")
            }

            if declared.type == .AssetPath
            {
                try .putAsset(value.strings[index])
            }
            else
            {
                .putQuoted(value.strings[index])
            }

            if index % CancellationElements == CancellationElements - 1
            {
                try checkImportCancellation("USD")
            }
        }

        if isList
        {
            .put("]")
        }
    }

    // Writes a value kept as its source, declared with the type `typeName`.
    mtd putSource(value: Value, typeName: string) fail
    {
        let source = value.text()
        if not source.count
        {
            fail invalidError("USD value of an unknown type has no source text")
        }

        // Edits of arrays of text need version 1.2 of the format.
        if Utf8.startsWith(source, "edit") and isTextType(valueTypeOf(typeName).type)
        {
            .minorVersion = Math.max(.minorVersion, 2_u8)
        }

        .put(source)
    }

    mtd putDictionary(entries: [..] const DictionaryEntry, depth: u32) fail
    {
        if depth >= MaxWrittenDepth
        {
            fail limitError("USD dictionaries nest deeper than the limit of % levels", MaxWrittenDepth)
        }

        .put("{\n")
        for entry in entries
        {
            let typeName = entry.typeName.isEmpty() ? typeNameOf(entry.value) : entry.typeName
            if not entry.value.isValid() or valueTypeOf(typeName).type == .Invalid
            {
                fail unsupportedError("USD dictionary entry \"%\" has no text form", entry.name)
            }

            .indent(depth + 1)
            .putTypeName(typeName)
            .putKey(entry.name)
            .put(" = ")
            try .putValue(entry.value, typeName, depth + 1)
            .put("\n")
        }

        .indent(depth)
        .put("}")
    }

    // Writes the name of a dictionary entry, between quotes unless it is an identifier.
    mtd putKey(name: string)
    {
        if isIdentifier(name)
        {
            .put(name)
        }
        else
        {
            .putQuoted(name)
        }
    }

    // Writes a type name and a space.
    mtd putTypeName(typeName: string)
    {
        // This type needs version 1.4 of the format.
        if Utf8.startsWith(typeName, "duration")
        {
            .minorVersion = Math.max(.minorVersion, 4_u8)
        }

        .putAll(typeName, " ")
    }

    // Writes a list of strings between quotes.
    mtd putStrings(texts: [..] const String)
    {
        .put("[")
        for text, index in texts
        {
            if index
            {
                .put(", ")
            }

            .putQuoted(deref text)
        }

        .put("]")
    }

    // Writes a line per edit of a list, each item of it by `putItem`.
    #[Swag.Macro]
    mtd putListOp!{T}(list: ListOp!{T}, subject: string, depth: u32, putItem: #code(item: *const T))
    {
        let edits: [6] struct {name: string, items: *const Array!{T}} = [
            {"",         ref list.explicit},
            {"delete ",  ref list.deleted},
            {"add ",     ref list.added},
            {"prepend ", ref list.prepended},
            {"append ",  ref list.appended},
            {"reorder ", ref list.ordered}]

        for edit, order in edits
        {
            let isWritten = order ? not list.isExplicit and not edit.items.isEmpty() : list.isExplicit
            if not isWritten
            {
                continue
            }

            .indent(depth)
            .putAll(edit.name, subject, " = ")
            if edit.items.isEmpty()
            {
                .put("None\n")
                continue
            }

            .put("[")
            for index in edit.items.count
            {
                if index
                {
                    .put(", ")
                }

                #inject(putItem, item = ref edit.items[index])
            }

            .put("]\n")
        }
    }

    // Writes the lines of the metadata fields, the comment first.
    mtd writeFields(fields: [..] const Field, depth: u32) fail
    {
        if let comment = findField(fields, "comment")
        {
            .indent(depth)
            .putQuoted(comment.text())
            .put("\n")
        }

        for field in fields where field.name != "comment" and field.value.type != .Spline
        {
            if not isIdentifier(field.name)
            {
                fail invalidError("USD metadata field \"%\" is not a valid name", field.name)
            }

            if isListOp(field.value.type)
            {
                try .writeListField(deref field, depth)
                continue
            }

            .indent(depth)
            .putAll(field.name == "documentation" ? "doc" :
                    field.name == "layerRelocates" ? "relocates" :
                    field.name.toString(),
                    " = ")
            try .writeFieldValue(field.name, field.value, depth)
            .put("\n")
        }
    }

    mtd writeFieldValue(name: string, value: Value, depth: u32) fail
    {
        switch value.type
        {
        case .Bool where not value.isArray:
            .put(value.number(0) != 0 ? "true" : "false")

        case .Permission:
            if not isIdentifier(value.text())
            {
                fail invalidError("USD permission \"%\" is not valid", value.text())
            }

            .put(value.text())

        case .Token where name == "symmetryFunction" and isIdentifier(value.text()):
            .put(value.text())

        case .Dictionary where name == "prefixSubstitutions" or name == "suffixSubstitutions":
            .put("{")
            for entry, index in value.entries
            {
                .put(index ? ", " : " ")
                .putQuoted(entry.name)
                .put(": ")
                .putQuoted(entry.value.text())
            }

            .put(" }")

        case .Relocates where name == "layerRelocates":
            .put("{\n")
            for index in value.strings.count / 2
            {
                .indent(depth + 1)
                try .putPath(value.strings[index * 2])
                .put(": ")
                try .putPath(value.strings[index * 2 + 1])
                .put(",\n")
            }

            .indent(depth)
            .put("}")

        default:
            let typeName = typeNameOf(value)
            if typeName.isEmpty() and value.type != .Unregistered
            {
                fail unsupportedError("USD metadata field \"%\" has no text form", name)
            }

            try .putValue(value, typeName, depth)
        }
    }

    // Writes a line per edit of a list-op field.
    mtd writeListField(field: Field, depth: u32) fail
    {
        for entry in field.value.entries
        {
            .indent(depth)
            if entry.name != "explicit"
            {
                .putAll(entry.name, " ")
            }

            .putAll(field.name, " = ")
            if entry.value.count() == 0
            {
                .put("None\n")
                continue
            }

            if entry.value.type == .Unregistered
            {
                .put("[")
                for source, index in entry.value.strings
                {
                    .putAll(index ? ", " : "", deref source)
                }

                .put("]\n")
                continue
            }

            try .putValue(entry.value, typeNameOf(entry.value), depth)
            .put("\n")
        }
    }

    // Writes the scale and offset of an arc, and its custom data, when they say something.
    mtd writeArcParameters(offset: LayerOffset, customData: [..] const DictionaryEntry, depth: u32) fail
    {
        if offset.offset == 0 and offset.scale == 1 and not customData.count
        {
            return
        }

        var separator = " ("
        if offset.offset != 0
        {
            .putAll(separator, "offset = ")
            .putDouble(offset.offset)
            separator = "; "
        }

        if offset.scale != 1
        {
            .putAll(separator, "scale = ")
            .putDouble(offset.scale)
            separator = "; "
        }

        if customData.count
        {
            .putAll(separator, "customData = ")
            try .putDictionary(customData, depth)
        }

        .put(")")
    }

    mtd writeReferences(references: ListOp!{Reference}, subject: string, depth: u32) fail
    {
        .putListOp(references, subject, depth)
        {
            if not item.asset.isEmpty()
            {
                try .putAsset(item.asset)
            }

            if item.asset.isEmpty() or not item.primPath.isEmpty()
            {
                try .putPath(item.primPath)
            }

            try .writeArcParameters(item.offset, item.customData.toSlice(), depth)
        }
    }

    mtd writePaths(paths: ListOp!{String}, subject: string, depth: u32) fail
    {
        .putListOp(paths, subject, depth)
        {
            try .putPath(deref item)
        }
    }

    mtd writeNames(names: ListOp!{String}, subject: string, depth: u32)
    {
        .putListOp(names, subject, depth)
        {
            .putQuoted(deref item)
        }
    }

    mtd writeLayer() fail
    {
        if .layer.prims.isEmpty()
        {
            fail invalidError("USD layer has no root prim")
        }

        // Layer metadata.
        if not .layer.metadata.isEmpty() or not .layer.subLayers.isEmpty()
        {
            .put("(\n")
            try .writeFields(.layer.metadata.toSlice(), 1)
            if not .layer.subLayers.isEmpty()
            {
                .put("    subLayers = [\n")
                for subLayer in .layer.subLayers
                {
                    .indent(2)
                    try .putAsset(subLayer.asset)
                    try .writeArcParameters(subLayer.offset, [], 2)
                    .put(",\n")
                }

                .put("    ]\n")
            }

            .put(")\n")
        }

        let root = ref .layer.prims[0]
        if not root.childOrder.isEmpty()
        {
            .put("\nreorder rootPrims = ")
            .putStrings(root.childOrder.toSlice())
            .put("\n")
        }

        for child in root.children
        {
            .put("\n")
            try .writePrim(child, 0)
        }
    }

    // Reports whether a prim has something to say between parentheses.
    mtd const hasMetadata(prim: Prim)->bool
    {
        return not prim.metadata.isEmpty() or
               not prim.apiSchemas.isEmpty() or
               not prim.references.isEmpty() or
               not prim.payloads.isEmpty() or
               not prim.inherits.isEmpty() or
               not prim.specializes.isEmpty() or
               not prim.variantSetNames.isEmpty() or
               not prim.variantSelections.isEmpty() or
               prim.prototype != NoPrim
    }

    mtd writePrimMetadata(prim: Prim, depth: u32) fail
    {
        .put("(\n")
        let inner = depth + 1
        try .writeFields(prim.metadata.toSlice(), inner)
        .writeNames(prim.apiSchemas, "apiSchemas", inner)
        try .writePaths(prim.inherits, "inherits", inner)
        try .writePaths(prim.specializes, "specializes", inner)
        try .writeReferences(prim.references, "references", inner)
        try .writeReferences(prim.payloads, "payload", inner)
        .writeNames(prim.variantSetNames, "variantSets", inner)

        // The shared subtree of a composed instance comes back through an internal reference.
        if prim.prototype != NoPrim
        {
            if not prim.references.isEmpty()
            {
                fail unsupportedError("USD prim \"%\" is an instance with references of its own", prim.name)
            }

            .indent(inner)
            .put("prepend references = ")
            try .putPath(.layer.pathOf(prim.prototype))
            .put("\n")
        }

        if not prim.variantSelections.isEmpty()
        {
            .indent(inner)
            .put("variants = {\n")
            for selection in prim.variantSelections
            {
                if not isVariantName(selection.variantSet)
                {
                    fail invalidError("USD variant set \"%\" is not a valid name", selection.variantSet)
                }

                if not selection.variant.isEmpty() and not isVariantName(selection.variant)
                {
                    fail invalidError("USD variant \"%\" of \"%\" is not a valid name",
                                      selection.variant,
                                      selection.variantSet)
                }

                .indent(inner + 1)
                .put("string ")
                .putKey(selection.variantSet)
                .put(" = ")
                .putQuoted(selection.variant)
                .put("\n")
            }

            .indent(inner)
            .put("}\n")
        }

        .indent(depth)
        .put(")")
    }

    // Counts one more prim, so that a layer whose lists form a cycle fails.
    mtd enterPrim(index, depth: u32) fail
    {
        .primCount += 1
        if index >= .layer.prims.count or .primCount >= .layer.prims.count
        {
            fail invalidError("USD layer has a prim that is missing or in several places")
        }

        if depth >= MaxWrittenDepth
        {
            fail limitError("USD prims nest deeper than the limit of % levels", MaxWrittenDepth)
        }
    }

    mtd writePrim(index, depth: u32) fail
    {
        try .enterPrim(index, depth)
        let prim = ref .layer.prims[index]
        if not isIdentifier(prim.name)
        {
            fail invalidError("USD prim \"%\" does not have a valid name", .layer.pathOf(index))
        }

        .indent(depth)
        switch prim.specifier
        {
        case .Def:   .put("def ")
        case .Over:  .put("over ")
        case .Class: .put("class ")
        }

        if not prim.typeName.isEmpty()
        {
            // Types of plugins can have dots in their names.
            var plainName = String.from(prim.typeName)
            plainName.replace(".", "_")
            if not isIdentifier(plainName)
            {
                fail invalidError("USD prim \"%\" does not have a valid type", .layer.pathOf(index))
            }

            .putAll(prim.typeName, " ")
        }

        .putAll("\"", prim.name, "\"")
        if .hasMetadata(deref prim)
        {
            .put(" ")
            try .writePrimMetadata(deref prim, depth)
        }

        .put("\n")
        .indent(depth)
        .put("{\n")
        try .writeBody(deref prim, depth + 1)
        .indent(depth)
        .put("}\n")
    }

    // Writes what a prim or a variant holds between braces.
    mtd writeBody(prim: Prim, depth: u32) fail
    {
        if not prim.childOrder.isEmpty()
        {
            .indent(depth)
            .put("reorder nameChildren = ")
            .putStrings(prim.childOrder.toSlice())
            .put("\n")
        }

        if not prim.propertyOrder.isEmpty()
        {
            .indent(depth)
            .put("reorder properties = ")
            .putStrings(prim.propertyOrder.toSlice())
            .put("\n")
        }

        for property in prim.properties
        {
            if not isIdentifier(property.name, namespaced: true)
            {
                fail invalidError("USD property \"%\" is not a valid name", property.name)
            }

            if property.isRelationship
            {
                try .writeRelationship(deref property, depth)
            }
            else
            {
                try .writeAttribute(deref property, depth)
            }
        }

        for child, order in prim.children
        {
            if order or not prim.properties.isEmpty()
            {
                .put("\n")
            }

            try .writePrim(child, depth)
        }

        // The format has no form for a set without variants; the names of the sets still tell it.
        for set in prim.variantSets where not set.variants.isEmpty()
        {
            try .writeVariantSet(deref set, depth)
        }
    }

    mtd writeVariantSet(set: VariantSet, depth: u32) fail
    {
        if not isVariantName(set.name)
        {
            fail invalidError("USD variant set \"%\" is not a valid name", set.name)
        }

        .indent(depth)
        .putAll("variantSet \"", set.name, "\" = {\n")
        for variant in set.variants
        {
            if not isVariantName(variant.name)
            {
                fail invalidError("USD variant \"%\" of \"%\" is not a valid name", variant.name, set.name)
            }

            try .enterPrim(variant.prim, depth)
            let content = ref .layer.prims[variant.prim]
            .indent(depth + 1)
            .putAll("\"", variant.name, "\" ")
            if .hasMetadata(deref content)
            {
                try .writePrimMetadata(deref content, depth + 1)
                .put(" ")
            }

            .put("{\n")
            try .writeBody(deref content, depth + 2)
            .indent(depth + 1)
            .put("}\n")
        }

        .indent(depth)
        .put("}\n")
    }

    // Ends a declaration with the metadata of the property.
    mtd writePropertyMetadata(property: Property, depth: u32) fail
    {
        // A spline has a statement of its own.
        var hasFields = false
        for field in property.metadata where field.value.type != .Spline
        {
            hasFields = true
        }

        if hasFields
        {
            .put(" (\n")
            try .writeFields(property.metadata.toSlice(), depth + 1)
            .indent(depth)
            .put(")")
        }

        .put("\n")
    }

    mtd writeRelationship(property: Property, depth: u32) fail
    {
        // An explicit list belongs to the declaration, the edits have statements of their own.
        .indent(depth)
        .putAll(property.custom ? "custom rel " : "rel ", property.name)
        if property.targets.isExplicit
        {
            .put(" = ")
            for target, index in property.targets.explicit
            {
                .put(index ? ", " : "[")
                try .putPath(deref target)
            }

            .put(property.targets.explicit.isEmpty() ? "None" : "]")
        }

        try .writePropertyMetadata(property, depth)
        if not property.targets.isExplicit
        {
            try .writePaths(property.targets, String.join("rel ", property.name), depth)
        }
    }

    mtd writeAttribute(property: Property, depth: u32) fail
    {
        // The type, from the value when the attribute does not name it.
        var typeName = String.from(property.typeName)
        if typeName.isEmpty()
        {
            typeName = typeNameOf(property.value)
            for value in property.samples.values where typeName.isEmpty()
            {
                typeName = typeNameOf(deref value)
            }
        }

        let element = typeName.endsWith("[]") ? typeName[until typeName.count - 2] : typeName.toString()
        if not isIdentifier(element)
        {
            fail invalidError("USD attribute \"%\" does not have a valid type", property.name)
        }

        if property.samples.times.count != property.samples.values.count
        {
            fail invalidError("USD attribute \"%\" does not have as many sample times as values", property.name)
        }

        // The declaration, which carries what no other statement can.
        let subject = String.join(property.uniform ? "uniform " : "", typeName, " ", property.name)
        .indent(depth)
        .put(property.custom ? "custom " : "")
        .put(property.uniform ? "uniform " : "")
        .putTypeName(typeName)
        .put(property.name)
        if property.value.type != .Invalid
        {
            .put(" = ")
            try .putAttributeValue(property, property.value, typeName, depth)
        }

        try .writePropertyMetadata(property, depth)

        if not property.samples.times.isEmpty()
        {
            .indent(depth)
            .putAll(subject, ".timeSamples = {\n")
            for time, index in property.samples.times
            {
                if not Math.isFinite(time)
                {
                    fail invalidError("USD attribute \"%\" has a sample whose time is not finite", property.name)
                }

                .indent(depth + 1)
                .putDouble(time)
                .put(": ")
                try .putAttributeValue(property, property.samples.values[index], typeName, depth)
                .put(",\n")
            }

            .indent(depth)
            .put("}\n")
        }

        for field in property.metadata where field.value.type == .Spline
        {
            // The binary form of a crate has no source text.
            if not field.value.text().count
            {
                fail unsupportedError("USD attribute \"%\" has a spline that cannot be written as text", property.name)
            }

            .indent(depth)
            .putAll(subject, ".spline = ")
            try .putSource(field.value, typeName)
            .put("\n")
        }

        try .writePaths(property.targets, String.join(subject, ".connect"), depth)
    }

    // Writes a value of an attribute, naming the attribute when it fails.
    mtd putAttributeValue(property: Property, value: Value, typeName: string, depth: u32) fail
    {
        if value.type == .Invalid or value.type == .Dictionary
        {
            fail invalidError("USD attribute \"%\" has a value no attribute can hold", property.name)
        }

        try .putValue(value, typeName, depth)
    }
}
