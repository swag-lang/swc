#global namespace Usd

using Core, Core.Errors, Swag

// Bounds what a scan by name goes through, so a hostile file cannot make it quadratic.
private const MaxFields   = 1024_u64
private const MaxVariants = 4096_u64

// The edit a statement makes to a list, from the keyword before it.
private enum ListEdit
{
    Explicit
    Add
    Prepend
    Append
    Delete
    Reorder
}

// The specification a metadata block belongs to.
private enum Owner
{
    Layer
    Prim
    Property
}

private struct TextReader
{
    scanner:       TextScanner
    layer:         Layer
    limits:        ReadLimits
    propertyCount: u64
}

// Reports whether `head`, the first bytes of a file, starts a USDA document.
func isText(head: [..] const u8)->bool => Utf8.startsWith(head, "#usda ")

// Reads a USDA document. `identifier` is the path of the layer, for messages and anchoring.
func readText(bytes: [..] const u8, identifier: string, limits: ReadLimits = {})->Layer fail
{
    if not isText(bytes)
    {
        fail invalidError("USD text does not start with the #usda signature")
    }

    let scanner = TextScanner{
        text: cast(string, bytes),
        remainingBytes: limits.maxValueBytes,
        maxDepth: limits.maxDepth}

    var reader = TextReader{scanner: scanner, layer: Layer.create(identifier), limits: limits}
    try reader.readDocument()
    reader.layer.decodedBytes = limits.maxValueBytes - reader.scanner.remainingBytes
    return #move reader.layer
}

// Replaces one edit of a list. An explicit list and the other edits exclude each other.
private func setEdit!{T}(list: *ListOp!{T}, edit: ListEdit, items: #fwd Array!{T})
{
    if edit == .Explicit or list.isExplicit
    {
        deref list = {}
    }

    switch edit
    {
    case .Add:
        list.added = #fwd items

    case .Prepend:
        list.prepended = #fwd items

    case .Append:
        list.appended = #fwd items

    case .Delete:
        list.deleted = #fwd items

    case .Reorder:
        list.ordered = #fwd items

    case .Explicit:
        list.isExplicit = true
        list.explicit   = #fwd items
    }
}

// Reports whether `element`, without a `/` around it, can be in a path: a prim name with the
// variants selected in it, then a property and the target of a relationship with its attribute.
private func isPathElement(element: string)->bool
{
    var at = 0_u64
    while at < element.count and element[at] != '.'
    {
        if element[at] == '{'
        {
            let equal = Utf8.indexOf(element, '=', at)
            let end   = Utf8.indexOf(element, '}', at)
            if equal == Swag.U64.Max or end == Swag.U64.Max or equal > end
            {
                return false
            }

            let variant = element[equal + 1 until end]
            if not isVariantName(element[at + 1 until equal]) or (variant.count and not isVariantName(variant))
            {
                return false
            }

            at = end + 1
            continue
        }

        let start = at
        while at < element.count and element[at] != '.' and element[at] != '{'
        {
            at += 1
        }

        if not isIdentifier(element[start until at])
        {
            return false
        }
    }

    if at == element.count
    {
        return at != 0
    }

    let property = element[at + 1 to]
    let opening  = Utf8.indexOf(property, '[')
    if opening == Swag.U64.Max
    {
        return isIdentifier(property, namespaced: true)
    }

    // The target is a path of its own, without another target in it.
    let closing = Utf8.indexOf(property, ']', opening)
    if closing == Swag.U64.Max or not isIdentifier(property[until opening], namespaced: true)
    {
        return false
    }

    let target    = property[opening + 1 until closing]
    let attribute = property[closing + 1 to]
    return not Utf8.contains(target, '['_u8) and
           not resolvePath("/", target).isEmpty() and
           (not attribute.count or (attribute[0] == '.' and isIdentifier(attribute[1 to], namespaced: true)))
}

// Stands for the selection of a variant in the path a relative one starts from. `..` leaves it like
// a prim, but it does not show in the resolved path.
private const VariantElement = "/{}"

// Resolves `path` against the absolute prim path `anchor` and removes its `.` and `..` elements.
// Returns an empty string when it is not a valid path.
private func resolvePath(anchor, path: string)->String
{
    var result: String
    var at = 0_u64
    if path.count and path[0] == '/'
    {
        at = 1
        if path.count == 1
        {
            return "/"
        }
    }
    else if anchor != "/"
    {
        result = anchor
    }

    var isEnded = false
    while at <= path.count
    {
        // An element ends at `/`, except inside the target path of a relational attribute.
        let start    = at
        var isTarget = false
        while at < path.count and (path[at] != '/' or isTarget)
        {
            if path[at] == '['
            {
                isTarget = true
            }
            else if path[at] == ']'
            {
                isTarget = false
            }

            at += 1
        }

        let element = path[start until at]
        at += 1
        if isEnded or (element != "." and element != ".." and not isPathElement(element))
        {
            return ""
        }

        if element == "."
        {
            continue
        }

        if element == ".."
        {
            var end = result.count
            while end and result[end - 1] != '/'
            {
                end -= 1
            }

            if not end
            {
                return ""
            }

            result.removeBack(result.count - (end - 1))
            continue
        }

        // A property ends the path, and only a prim has one.
        if element[0] != '.'
        {
            result += "/"
        }
        else if result.isEmpty()
        {
            return ""
        }

        result  += element
        isEnded = Utf8.contains(element, '.'_u8)
    }

    if not path.count or path[0] != '/'
    {
        result.replace(VariantElement, "")
    }

    return result.isEmpty() ? "/" : result
}

private impl TextReader
{
    // Returns the path relative targets of prim `index` start from, for [[Prism.Usd.resolvePath]].
    mtd const anchorOf(index: u32)->String
    {
        var ancestors: Array!{u32}
        var current = index
        while current
        {
            ancestors.add(current)
            current = .layer.prims[current].parent
        }

        var result: String
        for ancestor in ancestors.reversed()
        {
            let name = .layer.prims[ancestor].name
            if name.isEmpty()
            {
                result += VariantElement
                continue
            }

            result += "/"
            result += name
        }

        return result.isEmpty() ? "/" : result
    }

    mtd readDocument() fail
    {
        with me.scanner
        {
            // The rest of the first line is the version, then a comment at most.
            const Signature = "#usda "
            var end = cast(u64, Signature.count)
            while end < .text.count and (Latin1.isDigit(.text[end]) or .text[end] == '.')
            {
                end += 1
            }

            let version = .text[Signature.count until end]
            if not Utf8.startsWith(version, "1.")
            {
                fail unsupportedError("USD text version \"%\" is not supported", version)
            }

            try .skipSpace()
        }

        if try .scanner.accept('(')
        {
            .scanner.offset -= 1
            try .readMetadata(.Layer, 0, 0)
        }

        var names: NameIndex
        while not try .scanner.isAtEnd()
        {
            if try .scanner.accept(';')
            {
                continue
            }

            if try .scanner.acceptWord("reorder")
            {
                if not try .scanner.acceptWord("rootPrims")
                {
                    fail .scanner.error("rootPrims is expected after reorder")
                }

                .layer.prims[0].childOrder = try .readOrder()
                continue
            }

            if not try .readPrim(0, 1, ref names)
            {
                fail .scanner.error("a prim is expected")
            }
        }
    }

    // Reads `= ["a", "b"]`.
    mtd readOrder()->Array!{String} fail
    {
        try .scanner.require('=', "a reorder statement")
        return try .readStrings("a name")
    }

    // Reads one string or a list of them. `None` is an empty list.
    mtd readStrings(what: string)->Array!{String} fail
    {
        var result: #returntype
        if try .scanner.acceptWord("None")
        {
            return result
        }

        if try .scanner.isAtString()
        {
            result.add(try .scanner.readString(what))
            return result
        }

        readTextList(ref .scanner)
        {
            try .scanner.charge(#sizeof(String))
            result.add(try .scanner.readString(what))
        }

        return result
    }

    // Reads one path or a list of them, resolved from the absolute path `anchor`. `None` is an empty list.
    mtd readPaths(anchor: string, onlyPrims = false)->Array!{String} fail
    {
        mtd readOne(anchor: string, onlyPrims: bool)->String fail
        {
            let path   = try .scanner.readPath()
            var result = resolvePath(anchor, path)
            if result.isEmpty() or (onlyPrims and result.contains('.'_u8))
            {
                fail .scanner.error("the path <%> is not valid", path)
            }

            try .scanner.charge(#sizeof(String) + result.count)
            return result
        }

        var result: #returntype
        if try .scanner.acceptWord("None")
        {
            return result
        }

        let first = try .scanner.peek()
        if first == '<'
        {
            result.add(try readOne(me, anchor, onlyPrims))
            return result
        }

        readTextList(ref .scanner)
        {
            result.add(try readOne(me, anchor, onlyPrims))
        }

        return result
    }

    // Reads the parameters in parentheses that can follow the asset path of an arc or a sublayer.
    mtd readArcParameters(offset: *LayerOffset, customData: maybe *Array!{DictionaryEntry}) fail
    {
        if not try .scanner.accept('(')
        {
            return
        }

        while not try .scanner.accept(')')
        {
            let isSeparator = (try .scanner.accept(';')) or try .scanner.accept(',')
            if isSeparator
            {
                continue
            }

            let name = try .scanner.readName("the parameter of an arc")
            try .scanner.require('=', "the parameters of an arc")
            switch name
            {
            case "offset", "scale":
                let number = (try readValue(ref .scanner, .Double, false)).number(0)
                if not Math.isFinite(number)
                {
                    fail .scanner.error("the % of an arc is not finite", name)
                }

                if name == "offset"
                {
                    offset.offset = number
                }
                else
                {
                    offset.scale = number
                }

            case "customData":
                if customData == null
                {
                    fail .scanner.error("a sublayer takes no custom data")
                }

                deref customData = try readDictionary(ref .scanner)

            default:
                fail .scanner.error("an arc has the unknown parameter \"%\"", name)
            }
        }
    }

    // Reads one reference or payload or a list of them. `None` is an empty list.
    mtd readReferences()->Array!{Reference} fail
    {
        mtd readOne()->Reference fail
        {
            var result: #returntype
            let first = try .scanner.peek()
            if first == '@'
            {
                result.asset = try .scanner.readAssetPath()
            }

            // Only the `<` of a path can follow here.
            let next = try .scanner.peek()
            if next == '<' or first != '@'
            {
                let path = try .scanner.readPath()
                if path.count
                {
                    result.primPath = path[0] == '/' ? resolvePath("/", path) : ""
                    if result.primPath.isEmpty() or Utf8.contains(path, '.'_u8)
                    {
                        fail .scanner.error("the path <%> of an arc is not an absolute prim path", path)
                    }
                }
            }

            try .readArcParameters(ref result.offset, ref result.customData)
            try .scanner.charge(#sizeof(Reference))
            return result
        }

        var result: #returntype
        if try .scanner.acceptWord("None")
        {
            return result
        }

        let first = try .scanner.peek()
        if first != '['
        {
            result.add(try readOne(me))
            return result
        }

        readTextList(ref .scanner)
        {
            result.add(try readOne(me))
        }

        return result
    }

    // Reads `{ <source>: <target>, ... }` as a flat list of pairs. An empty target removes the source.
    mtd readRelocates(anchor: string)->Value fail
    {
        mtd readOne(anchor: string)->String fail
        {
            let path   = try .scanner.readPath()
            var result = path.count ? resolvePath(anchor, path) : String{}
            if path.count and result.isEmpty()
            {
                fail .scanner.error("the path <%> is not valid", path)
            }

            try .scanner.charge(#sizeof(String) + result.count)
            return result
        }

        var result: #returntype
        result.type = .Relocates
        try .scanner.require('{', "relocates")
        while not try .scanner.accept('}')
        {
            result.strings.add(try readOne(me, anchor))
            try .scanner.require(':', "relocates")
            result.strings.add(try readOne(me, anchor))
            if not try .scanner.accept(',')
            {
                try .scanner.require('}', "relocates")
                break
            }
        }

        return result
    }

    // Reads the keyword of a list edit, when one is there and is not itself the name of what follows.
    mtd readEdit()->ListEdit fail
    {
        let word = try .scanner.peekWord()
        var edit = ListEdit.Explicit
        switch word
        {
        case "add":     edit = .Add
        case "prepend": edit = .Prepend
        case "append":  edit = .Append
        case "delete":  edit = .Delete
        case "reorder": edit = .Reorder
        default:        return .Explicit
        }

        let start = .scanner.offset
        .scanner.offset += word.count
        if try .scanner.accept('=')
        {
            .scanner.offset = start
            return .Explicit
        }

        return edit
    }

    // Reads the metadata block, in parentheses, of the layer, a prim or a property of it.
    mtd readMetadata(owner: Owner, prim: u32, property: u64) fail
    {
        try .scanner.require('(', "metadata")
        while not try .scanner.accept(')')
        {
            if try .scanner.accept(';')
            {
                continue
            }

            // A string without a name is the comment.
            if try .scanner.isAtString()
            {
                let text    = try .scanner.readString("a comment")
                let comment = Value.ofString(.String, text)
                try .setField(owner, prim, property, "comment", comment)
                continue
            }

            let edit = try .readEdit()
            let name = try .scanner.readName("the name of a metadata field")
            try .scanner.require('=', "metadata")

            let isStructural = (owner == .Prim and try .readArc(prim, edit, name)) or
                               (owner == .Layer and try .readLayerArc(edit, name))
            if not isStructural
            {
                try .setField(owner,
                              prim,
                              property,
                              name == "doc" ? "documentation" : name,
                              try .readFieldValue(edit, name),
                              edit)
            }
        }
    }

    // Reads the layer fields that have a member of their own. Returns false for the others.
    mtd readLayerArc(edit: ListEdit, name: string)->bool fail
    {
        switch name
        {
        case "subLayers" where edit == .Explicit:
            .layer.subLayers.clear()
            readTextList(ref .scanner)
            {
                try .scanner.charge(#sizeof(SubLayer))
                var subLayer: SubLayer
                subLayer.asset = try .scanner.readAssetPath()
                try .readArcParameters(ref subLayer.offset, null)
                .layer.subLayers.add(#move subLayer)
            }

            return true

        case "relocates":
            try .requireExplicit(edit, name)
            try .setField(.Layer, 0, 0, "layerRelocates", try .readRelocates("/"))
            return true
        }

        return false
    }

    // Reads the prim fields that have a member of their own. Returns false for the others.
    mtd readArc(prim: u32, edit: ListEdit, name: string)->bool fail
    {
        switch name
        {
        case "references":
            setEdit(ref .layer.prims[prim].references, edit, try .readReferences())

        case "payload":
            setEdit(ref .layer.prims[prim].payloads, edit, try .readReferences())

        case "inherits":
            let anchor = .anchorOf(prim)
            setEdit(ref .layer.prims[prim].inherits, edit, try .readPaths(anchor, onlyPrims: true))

        case "specializes":
            let anchor = .anchorOf(prim)
            setEdit(ref .layer.prims[prim].specializes, edit, try .readPaths(anchor, onlyPrims: true))

        case "variantSets":
            let names = try .readStrings("a variant set name")
            for setName in names where not isVariantName(deref setName)
            {
                fail .scanner.error("\"%\" is not a valid variant set name", deref setName)
            }

            setEdit(ref .layer.prims[prim].variantSetNames, edit, #move names)

        case "apiSchemas":
            setEdit(ref .layer.prims[prim].apiSchemas, edit, try .readStrings("an API schema"))

        case "variants":
            try .requireExplicit(edit, name)
            let entries    = try readDictionary(ref .scanner)
            let selections = ref .layer.prims[prim].variantSelections
            selections.clear()
            for entry in entries where entry.value.type == .String
            {
                selections.add(VariantSelection{entry.name, entry.value.text()})
            }

        case "relocates":
            try .requireExplicit(edit, name)
            let anchor = .anchorOf(prim)
            try .setField(.Prim, prim, 0, "relocates", try .readRelocates(anchor))

        default:
            return false
        }

        return true
    }

    // Fails on a list edit of the field `name`, which is not a list.
    mtd const requireExplicit(edit: ListEdit, name: string) fail
    {
        if edit != .Explicit
        {
            fail .scanner.error("the field \"%\" is not a list and does not accept a list edit", name)
        }
    }

    // Stores a metadata field, replacing the one of the same name. Several edits of a list join.
    mtd setField(owner: Owner,
                 prim: u32,
                 property: u64,
                 name: string,
                 value: #fwd Value,
                 edit = ListEdit.Explicit) fail
    {
        // Only the values of lists hold their items in entries an edit can join.
        if value.type != .StringListOp and value.type != .Int64ListOp and value.type != .UnregisteredListOp
        {
            try .requireExplicit(edit, name)
        }

        let fields = owner == .Layer ? ref .layer.metadata :
                     owner == .Prim ? ref .layer.prims[prim].metadata :
                     ref .layer.prims[prim].properties[property].metadata
        for ref field in fields where field.name == name
        {
            if edit == .Explicit or field.value.type != value.type
            {
                field.value = #fwd value
                return
            }

            // Several edits of a list join, and replace an explicit list.
            let entry = ref value.entries[0]
            for index in reversed(field.value.entries.count)
            {
                let known = ref field.value.entries[index]
                if known.name == entry.name or known.name == "explicit"
                {
                    field.value.entries.removeAtOrdered(index)
                }
            }

            field.value.entries.add(deref entry)
            return
        }

        if fields.count >= MaxFields
        {
            fail limitError("USD text gives more than % metadata fields to % ", MaxFields, .layer.pathOf(prim))
        }

        try .scanner.charge(#sizeof(Field))
        var field: Field
        field.name  = name
        field.value = #fwd value
        fields.add(#move field)
    }

    // Reads the value of a metadata field, whose type depends on its name.
    mtd readFieldValue(edit: ListEdit, name: string)->Value fail
    {
        switch name
        {
        case "customData", "customLayerData", "assetInfo", "sdrMetadata", "clips", "limits",
             "uiHints", "expressionVariables", "fallbackPrimTypes", "symmetryArguments":
            return try readValue(ref .scanner, .Dictionary, false)

        case "active", "hidden", "instanceable", "noLoadHint", "hasOwnedSubLayers":
            return try readValue(ref .scanner, .Bool, false)

        case "kind", "interpolation", "defaultPrim", "upAxis", "colorSpace",
             "colorManagementSystem", "bindMaterialAs", "connectability",
             "constraintTargetIdentifier", "outputName", "renderType":
            return try readValue(ref .scanner, .Token, false)

        case "doc", "documentation", "comment", "displayName", "displayGroup", "prefix",
             "suffix", "symmetricPeer", "owner", "sessionOwner", "renderSettingsPrimPath":
            return try readValue(ref .scanner, .String, false)

        case "startTimeCode", "endTimeCode", "startFrame", "endFrame",
             "timeCodesPerSecond", "framesPerSecond", "metersPerUnit", "kilogramsPerUnit":
            return try readValue(ref .scanner, .Double, false)

        case "elementSize", "framePrecision", "unauthoredValuesIndex":
            return try readValue(ref .scanner, .Int, false)

        case "arraySizeConstraint":
            return try readValue(ref .scanner, .Int64, false)

        case "weight":
            return try readValue(ref .scanner, .Float, false)

        case "colorConfiguration":
            return try readValue(ref .scanner, .AssetPath, false)

        case "allowedTokens":
            return try readValue(ref .scanner, .Token, true)

        case "displayGroupOrder":
            return try readValue(ref .scanner, .String, true)

        case "payloadAssetDependencies":
            return try readValue(ref .scanner, .AssetPath, true)

        case "clipSets":
            return try .readListField(edit, .StringListOp, .String)

        case "inactiveIds":
            return try .readListField(edit, .Int64ListOp, .Int64)

        case "permission":
            let permission = try .scanner.readName("a permission")
            if permission != "public" and permission != "private"
            {
                fail .scanner.error("the permission \"%\" is unknown", permission)
            }

            return Value.ofString(.Permission, permission)

        case "symmetryFunction":
            let isQuoted = try .scanner.isAtString()
            return isQuoted ?
                   try readValue(ref .scanner, .Token, false) :
                   Value.ofToken(try .scanner.readName("a symmetry function"))

        case "prefixSubstitutions", "suffixSubstitutions":
            return try .readSubstitutions()

        case "subLayers", "references", "payload", "inherits",
             "specializes", "variants", "variantSets", "apiSchemas":
            fail .scanner.error("the metadata field \"%\" does not belong here", name)
        }

        // An unknown field keeps its source, except a dictionary, which has its types.
        let next = try .scanner.peek()
        if edit != .Explicit
        {
            return try .readListField(edit, .UnregisteredListOp, .Unregistered)
        }

        return next == '{' ? try readValue(ref .scanner, .Dictionary, false) :
               Value.ofString(.Unregistered, try .scanner.readRaw())
    }

    // Reads the items of a list-op field: `items` arrays of `itemType` named for their edit.
    mtd readListField(edit: ListEdit, type, itemType: ValueType)->Value fail
    {
        func editName(edit: ListEdit)->string
        {
            switch edit
            {
            case .Explicit: return "explicit"
            case .Add:      return "add"
            case .Prepend:  return "prepend"
            case .Append:   return "append"
            case .Delete:   return "delete"
            case .Reorder:  return "reorder"
            }
        }

        var entry: DictionaryEntry
        entry.name = editName(edit)
        if try .scanner.acceptWord("None")
        {
            entry.value.type    = itemType
            entry.value.isArray = true
        }
        else if itemType == .Unregistered
        {
            entry.value.type    = itemType
            entry.value.isArray = true
            readTextList(ref .scanner)
            {
                try .scanner.charge(#sizeof(String))
                entry.value.strings.add(try .scanner.readRaw())
            }
        }
        else
        {
            entry.value = try readValue(ref .scanner, itemType, true)
        }

        var result: #returntype
        result.type = type
        result.entries.add(#move entry)
        return result
    }

    // Reads `{ "from": "to", ... }` as a dictionary of strings.
    mtd readSubstitutions()->Value fail
    {
        var result: #returntype
        result.type = .Dictionary
        try .scanner.require('{', "substitutions")
        while not try .scanner.accept('}')
        {
            try .scanner.charge(#sizeof(DictionaryEntry))
            var entry: DictionaryEntry
            entry.name     = try .scanner.readString("a substitution")
            entry.typeName = "string"
            try .scanner.require(':', "substitutions")
            let target = try .scanner.readString("a substitution")
            entry.value = Value.ofString(.String, target)
            result.entries.add(#move entry)
            if not try .scanner.accept(',')
            {
                try .scanner.require('}', "substitutions")
                break
            }
        }

        return result
    }

    // Reads a prim after its parent's names. Returns false, reading nothing, when no prim is there.
    mtd readPrim(parent, depth: u32, siblings: *NameIndex)->bool fail
    {
        let keyword   = try .scanner.peekWord()
        var specifier = Specifier.Def
        switch keyword
        {
        case "def":   specifier = .Def
        case "over":  specifier = .Over
        case "class": specifier = .Class
        default:      return false
        }

        if depth > .limits.maxDepth
        {
            fail limitError("USD text nests prims deeper than the limit of % levels", .limits.maxDepth)
        }

        .scanner.offset += keyword.count
        let isTyped  = not try .scanner.isAtString()
        let typeName = isTyped ? try .scanner.readName("a prim type", '.') : ""
        let name     = try .scanner.readString("a prim name")
        if not isIdentifier(name)
        {
            fail .scanner.error("\"%\" is not a valid prim name", name)
        }

        let place = siblings.findOrAdd(name)
        if not place.isNew
        {
            fail .scanner.error("the prim \"%\" is defined twice under %", name, .layer.pathOf(parent))
        }

        try .checkPrimCount()
        let prim = .layer.addPrim(parent, name, typeName, specifier)
        let next = try .scanner.peek()
        if next == '('
        {
            try .readMetadata(.Prim, prim, 0)
        }

        try .readBody(prim, depth)
        return true
    }

    mtd checkPrimCount() fail
    {
        const CancellationPrims = 1024

        if .layer.prims.count >= .limits.maxPrims or .layer.prims.count >= NoPrim
        {
            fail limitError("USD text exceeds the limit of % prims", .limits.maxPrims)
        }

        if .layer.prims.count % CancellationPrims == 0
        {
            try checkImportCancellation("USD")
        }
    }

    // Reads what a prim or a variant holds between braces.
    mtd readBody(prim, depth: u32) fail
    {
        var children:   NameIndex
        var properties: NameIndex
        try .scanner.require('{', "a prim")
        while not try .scanner.accept('}')
        {
            if try .scanner.accept(';')
            {
                continue
            }

            if try .readPrim(prim, depth + 1, ref children)
            {
                continue
            }

            if try .scanner.acceptWord("variantSet")
            {
                try .readVariantSet(prim, depth + 1)
                continue
            }

            let edit = try .readEdit()
            if edit == .Reorder and try .scanner.acceptWord("nameChildren")
            {
                .layer.prims[prim].childOrder = try .readOrder()
            }
            else if edit == .Reorder and try .scanner.acceptWord("properties")
            {
                .layer.prims[prim].propertyOrder = try .readOrder()
            }
            else
            {
                try .readProperty(prim, edit, ref properties)
            }
        }
    }

    // Reads `"set" = { "variant" (metadata) { content } ... }`.
    mtd readVariantSet(prim, depth: u32) fail
    {
        if depth > .limits.maxDepth
        {
            fail limitError("USD text nests variants deeper than the limit of % levels", .limits.maxDepth)
        }

        let name = try .scanner.readString("a variant set name")
        if not isVariantName(name)
        {
            fail .scanner.error("\"%\" is not a valid variant set name", name)
        }

        // A set can be opened several times.
        var setIndex = 0_u64
        while setIndex < .layer.prims[prim].variantSets.count and
              .layer.prims[prim].variantSets[setIndex].name != name
        {
            setIndex += 1
        }

        if setIndex >= MaxFields
        {
            fail limitError("USD prim % has more than % variant sets", .layer.pathOf(prim), MaxFields)
        }

        if setIndex == .layer.prims[prim].variantSets.count
        {
            var set: VariantSet
            set.name = name
            .layer.prims[prim].variantSets.add(#move set)
        }

        try .scanner.require('=', "a variant set")
        try .scanner.require('{', "a variant set")
        while not try .scanner.accept('}')
        {
            if try .scanner.accept(';')
            {
                continue
            }

            let variant = try .scanner.readString("a variant name")
            if not isVariantName(variant)
            {
                fail .scanner.error("\"%\" is not a valid variant name", variant)
            }

            for known in .layer.prims[prim].variantSets[setIndex].variants where known.name == variant
            {
                fail .scanner.error("the variant \"%\" of \"%\" is defined twice", variant, name)
            }

            if .layer.prims[prim].variantSets[setIndex].variants.count >= MaxVariants
            {
                fail limitError("USD variant set \"%\" has more than % variants", name, MaxVariants)
            }

            try .checkPrimCount()
            let content = cast(u32, .layer.prims.count)
            .layer.prims.add(Prim{specifier: .Over, parent: prim})
            .layer.prims[prim].variantSets[setIndex].variants.add(Variant{variant, content})
            let next = try .scanner.peek()
            if next == '('
            {
                try .readMetadata(.Prim, content, 0)
            }

            try .readBody(content, depth)
        }
    }

    // Reads one statement of an attribute or a relationship. Statements about the same property,
    // which say its type, its connections, its samples or its metadata, join in one `Property`.
    mtd readProperty(prim: u32, edit: ListEdit, names: *NameIndex) fail
    {
        // The qualifiers.
        var isCustom       = false
        var isUniform      = false
        var isRelationship = false
        for
        {
            if try .scanner.acceptWord("custom")
            {
                isCustom = true
                continue
            }

            // `config` is the old spelling of `uniform`, and `varying` is the default.
            if (try .scanner.acceptWord("uniform")) or try .scanner.acceptWord("config")
            {
                isUniform = true
                continue
            }

            if not try .scanner.acceptWord("varying")
            {
                break
            }
        }

        if try .scanner.acceptWord("rel")
        {
            isRelationship = true
        }

        let typeName = isRelationship ? String{} : try readTypeName(ref .scanner)
        let name     = try .scanner.readName("a property name", ':')
        let index    = try .openProperty(prim, name, typeName, isRelationship, names)
        with .layer.prims[prim].properties[index]
        {
            .custom  = .custom or isCustom
            .uniform = .uniform or isUniform
        }

        // What the statement gives.
        var aspect = ""
        if not isRelationship and try .scanner.accept('.')
        {
            aspect = try .scanner.readName("a property field")
        }

        if edit != .Explicit and not isRelationship and aspect != "connect"
        {
            fail .scanner.error("a list edit of \"%\" is neither a relationship nor a connection", name)
        }

        switch aspect
        {
        case "":
            let isGiven = try .scanner.accept('=')
            if isGiven and isRelationship
            {
                let anchor  = .anchorOf(prim)
                let targets = try .readPaths(anchor)
                setEdit(ref .layer.prims[prim].properties[index].targets, edit, #move targets)
            }
            else if isGiven
            {
                let value = try .readAttributeValue(typeName)
                .layer.prims[prim].properties[index].value = #move value
            }

        case "connect":
            try .scanner.require('=', "a connection")
            let anchor  = .anchorOf(prim)
            let targets = try .readPaths(anchor)
            setEdit(ref .layer.prims[prim].properties[index].targets, edit, #move targets)

        case "timeSamples":
            try .scanner.require('=', "time samples")
            let samples = try .readTimeSamples(typeName)
            .layer.prims[prim].properties[index].samples = #move samples

        case "spline":

            // No member holds a spline: its source is kept, so that text can write it back.
            try .scanner.require('=', "a spline")
            let source = try .scanner.readRaw()
            try .setField(.Property, prim, index, "spline", Value.ofString(.Spline, source))

        default:
            fail .scanner.error("the property \"%\" has the unknown field \"%\"", name, aspect)
        }

        let next = try .scanner.peek()
        if next == '('
        {
            try .readMetadata(.Property, prim, index)
        }
    }

    // Returns the index of the property `name` of a prim, new or already opened by another statement.
    mtd openProperty(prim: u32, name, typeName: string, isRelationship: bool, names: *NameIndex)->u32 fail
    {
        let place = names.findOrAdd(name)
        if not place.isNew
        {
            let known = ref .layer.prims[prim].properties[place.index]
            if known.isRelationship != isRelationship or known.typeName != typeName
            {
                fail .scanner.error("the property \"%\" already has another type", name)
            }

            return place.index
        }

        if .propertyCount >= .limits.maxProperties
        {
            fail limitError("USD text exceeds the limit of % properties", .limits.maxProperties)
        }

        .propertyCount += 1
        var property: Property
        property.name           = name
        property.typeName       = typeName
        property.isRelationship = isRelationship
        .layer.prims[prim].properties.add(#move property)
        return place.index
    }

    // Reads the value of an attribute: `None`, a value of its type, or the source of what this
    // module cannot represent, a value of an unknown type or an array edit.
    mtd readAttributeValue(typeName: string)->Value fail
    {
        let word = try .scanner.peekWord()
        switch word
        {
        case "None":
            .scanner.offset += word.count
            return Value{type: .ValueBlock}

        case "AnimationBlock":
            .scanner.offset += word.count
            return Value{type: .AnimationBlock}

        case "edit":
            let start = .scanner.offset
            .scanner.offset += word.count
            let next = try .scanner.peek()
            if next != '['
            {
                fail .scanner.error("an array edit has no list")
            }

            discard try .scanner.readRaw()
            return Value.ofString(.Unregistered, .scanner.text[start until .scanner.offset])
        }

        let type = valueTypeOf(typeName)
        if type.type != .Invalid
        {
            return try readValue(ref .scanner, type.type, type.isArray)
        }

        if typeName == "opaque" or typeName == "group"
        {
            fail .scanner.error("the type % takes no value", typeName)
        }

        return Value.ofString(.Unregistered, try .scanner.readRaw())
    }

    // Reads `{ <time>: <value>, ... }` in any order. The last value given to a time wins.
    mtd readTimeSamples(typeName: string)->TimeSamples fail
    {
        var result: #returntype
        var isSorted = true
        try .scanner.require('{', "time samples")
        while not try .scanner.accept('}')
        {
            let time = (try readValue(ref .scanner, .Double, false)).number(0)
            if not Math.isFinite(time)
            {
                fail .scanner.error("the time of a sample is not finite")
            }

            if not result.times.isEmpty() and time <= result.times.back()
            {
                isSorted = false
            }

            try .scanner.require(':', "a time sample")
            try .scanner.charge(#sizeof(Value) + #sizeof(f64))
            result.values.add(try .readAttributeValue(typeName))
            result.times.add(time)
            if not try .scanner.accept(',')
            {
                try .scanner.require('}', "time samples")
                break
            }
        }

        if isSorted
        {
            return result
        }

        // Sort places instead of values. Equal times stay in the order of the file.
        struct Place
        {
            time:  f64
            index: u64
        }

        var places: Array!{Place}
        for time, index in result.times
        {
            places.add({time, index})
        }

        places.sort(func(a, b) => a.time < b.time ? -1 :
                    a.time > b.time ? 1 :
                    a.index < b.index ? -1 : 1)
        var sorted: #returntype
        for place, order in places
        {
            if order + 1 < places.count and places[order + 1].time == place.time
            {
                continue
            }

            sorted.times.add(place.time)
            sorted.values.add(#move result.values[place.index])
        }

        return sorted
    }
}

// Reports whether `name` can name a variant or a set of them: identifier bytes, `|` and `-`, after an optional dot.
func isVariantName(name: string)->bool
{
    let start = Utf8.startsWith(name, ".") ? 1_u64 : 0_u64
    for index in start until name.count
    {
        let byte = name[index]
        if not isIdentifierByte(byte) and byte != '|' and byte != '-'
        {
            return false
        }
    }

    return name.count > start and Utf8.isValid(name)
}
