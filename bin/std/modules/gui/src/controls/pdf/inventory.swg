#global public
#global namespace Pdf

using Core

// Describes one annotation of a page without running anything it names.
struct AnnotationInfo
{
    public
    {
        pageIndex:     u64                // Zero-based page that lists the annotation.
        subtype:       String             // The PDF subtype name, such as `Text`, `Highlight`, `Link` or `Widget`.
        bounds:        Math.Rectangle     // The annotation rectangle in displayed page coordinates, from the page top-left.
        contents:      String             // The comment or alternate text, or empty.
        author:        String             // The `/T` title, usually the author of a markup annotation, or empty.
        name:          String             // The `/NM` identifier, or empty.
        modified:      String             // The `/M` modification date in PDF date syntax, or empty.
        flags:         u32                // The `/F` flag bits.
        hasAppearance: bool               // Whether the annotation has a normal appearance stream.
        objectNumber:  u32                // Indirect object number, or zero for a direct dictionary.
    }
}

// Tells where an attachment was found.
enum AttachmentSource
{
    Catalog         // The document's `/EmbeddedFiles` name tree.
    Associated      // An associated file listed by `/AF` on the catalog or a page.
    Annotation      // A file attachment annotation on a page.
}

// Describes one embedded file without reading its data.
struct Attachment
{
    public
    {
        source:       AttachmentSource     // Where the entry was found.
        pageIndex:    u64                  // For annotations and page associations, the zero-based page; otherwise `Swag.U64.Max`.
        key:          String               // The name tree key or annotation name, or empty.
        fileName:     String               // The file name the author gave, exactly as stored.
        description:  String               // The `/Desc` text, or empty.
        mimeType:     String               // The stream `/Subtype` media type, or empty.
        modified:     String               // The `/Params /ModDate` in PDF date syntax, or empty.
        size:         u64                  // The authored `/Params /Size` in bytes, or `Swag.U64.Max` when absent.
        relationship: String               // The `/AFRelationship` name, or empty.
        streamNumber: u32                  // Object number of the embedded stream, which [[Gui.Pdf.Reader.readAttachment]] reads.
    }
}

// Tells how a form field accepts input.
enum FormFieldKind
{
    Text            // A single or multi-line text field.
    CheckBox        // A box with two states.
    RadioButton     // One choice of a group.
    PushButton      // A button that holds no value.
    ComboBox        // A drop-down choice.
    ListBox         // A scrolling list of choices.
    Signature       // A digital signature field.
    Unknown         // A field type this reader does not name.
}

// Describes one AcroForm terminal field and its saved value.
struct FormField
{
    public
    {
        name:      String           // The fully qualified name, partial names joined by periods.
        kind:      FormFieldKind    // The field type.
        value:     String           // The saved `/V` as text, or the selected state name; empty when unset.
        options:   Array!{String}   // The display text of each `/Opt` choice of a choice field.
        flags:     u32              // The inherited `/Ff` bits.
        readOnly:  bool             // Whether the read-only flag is set.
        required:  bool             // Whether the required flag is set.
        pageIndex: u64              // Zero-based page of the first widget, or `Swag.U64.Max` when none is placed.
    }
}

// Describes one optional content group, also called a layer.
struct ContentLayer
{
    public
    {
        name:           String     // The group name.
        visible:        bool       // Whether the default configuration shows the group.
        locked:         bool       // Whether the default configuration locks its state.
        objectNumber:   u32        // Indirect object number of the group.
    }
}

// Describes a signature field and the signature dictionary it holds, without validating it.
struct SignatureInfo
{
    public
    {
        fieldName:     String      // The fully qualified signature field name.
        signed:        bool        // Whether the field holds a signature value.
        signer:        String      // The `/Name` the signature claims, or empty.
        reason:        String      // The `/Reason`, or empty.
        location:      String      // The `/Location`, or empty.
        date:          String      // The `/M` signing time in PDF date syntax, or empty.
        filter:        String      // The `/Filter` name of the signature handler, or empty.
        subFilter:     String      // The `/SubFilter` name of the signature encoding, or empty.
        contentsBytes: u64         // Size of the `/Contents` signature in bytes, or zero.
        coversFile:    bool        // Whether the `/ByteRange` ends at the end of the file.
        pageIndex:     u64         // Zero-based page of the widget, or `Swag.U64.Max`.
    }
}

// Tells which part of the document holds an action that runs script.
enum ScriptOrigin
{
    Document        // The catalog's `/JavaScript` name tree or additional actions.
    OpenAction      // The catalog's open action.
    Page            // A page's additional actions.
    Annotation      // A link or other annotation action.
    Field           // A form field action.
}

// Locates one JavaScript action. The script is never run and its text is not returned.
struct ScriptReference
{
    public
    {
        origin:    ScriptOrigin     // Where the action is attached.
        pageIndex: u64              // Zero-based page for page, annotation and field actions; otherwise `Swag.U64.Max`.
        name:      String           // The tree key or field name, or empty.
        trigger:   String           // The additional-actions key such as `E` or `Fo`, `A` for the main action, or empty.
        size:      u64              // Length of the script in bytes.
    }
}

// Reports what the document's security handler permits, as the author set it.
//
// The flags are advice a reader honors; they do not stop a reader that ignores them.
struct Permissions
{
    public
    {
        encrypted:           bool     // Whether the document has a security handler.
        revision:            s64      // The handler revision, or zero when not encrypted.
        flags:               u32      // The raw `/P` bits, or all ones when not encrypted.
        canPrint:            bool     // Printing is allowed.
        canModify:           bool     // Changing the content is allowed.
        canCopy:             bool     // Copying text and graphics is allowed.
        canAnnotate:         bool     // Adding or changing annotations and form fields is allowed.
        canFillForms:        bool     // Filling existing form fields is allowed.
        canExtract:          bool     // Extracting text for accessibility is allowed.
        canAssemble:         bool     // Inserting, rotating and deleting pages is allowed.
        canPrintHighQuality: bool     // Printing at full resolution is allowed.
    }
}

// Lists the passive components of a document: nothing in it is executed or decoded.
struct Inventory
{
    public
    {
        annotations: Array!{AnnotationInfo}     // Every annotation of every page, in page order.
        attachments: Array!{Attachment}         // Embedded files from the catalog, associated files and annotations.
        fields:      Array!{FormField}          // AcroForm terminal fields in tree order.
        layers:      Array!{ContentLayer}              // Optional content groups.
        signatures:  Array!{SignatureInfo}      // Signature fields.
        scripts:     Array!{ScriptReference}    // JavaScript actions, located but not read.
        permissions: Permissions                // What the security handler permits.
        truncated:   bool                       // Whether a list was cut at [[Gui.Pdf.Inventory.MaxEntries]].
    }
}

impl Inventory
{
    // The most entries any one list keeps, bounding the cost of a hostile document.
    const MaxEntries = 100_000_u64
}

// Tells how the bytes of an image stream are stored.
enum ImageEncoding
{
    Jpeg            // A DCT stream: the bytes are a complete JPEG file.
    Jpeg2000        // A JPX stream: the bytes are a complete JPEG 2000 file.
    Ccitt           // CCITT fax data without a container.
    Jbig2           // JBIG2 data in PDF's embedded form.
    Raw             // Samples with at most a general-purpose filter such as Flate; no image file.
}

// Describes one image XObject a page paints, without decoding its pixels.
struct PageImage
{
    public
    {
        name:         String           // The resource name the content uses.
        objectNumber: u32              // Indirect object number, which [[Gui.Pdf.Reader.readImageStream]] reads.
        width:        u32              // Width in samples.
        height:       u32              // Height in samples.
        bits:         u32              // Bits per component, or one for a stencil mask.
        colorSpace:   String           // The color space name, or `ICCBased`, `Indexed` and other family names; empty for a mask.
        encoding:     ImageEncoding    // How the stored bytes are encoded.
        storedSize:   u64              // The stored stream length in bytes.
        isMask:       bool             // Whether the image is a stencil mask.
    }
}

// Holds an image stream with the bytes the file stores for it.
struct ImageStream
{
    public
    {
        encoding: ImageEncoding     // What the bytes are.
        bytes:    Array!{u8}        // The stream after general-purpose filters; a JPEG or JPEG 2000 file for those encodings.
    }
}

// Decodes a text string, removing the object's encryption when the document has one.
private func nodeText(parser: *PdfParser, raw, enclosing: u32)->String
{
    let id = parser.resolve(raw)
    if id == InvalidNode or parser.nodes[id].kind != .String
    {
        return {}
    }

    let source = parser.nodes[id].text.toSlice()
    let method = parser.stringEncryption.toString()
    if not parser.isEncrypted or method == "Identity"
    {
        return decodeMetadataText(source)
    }

    let owner = parser.nodes[raw].kind == .Reference ? id : enclosing
    if (method != "V2" and method != "AESV2") or owner == InvalidNode or not parser.nodes[owner].hasObjectNumber
    {
        return {}
    }

    let plain = catch parser.decryptObjectBytes(owner, source, method) { return {} }
    return decodeMetadataText(plain.toSlice())
}

private func entryText(parser: *PdfParser, dictId: u32, key: string, enclosing: u32)->String
    => nodeText(parser, parser.dictRaw(dictId, key), parser.nodes[dictId].hasObjectNumber ? dictId : enclosing)

// Returns the object number a node carries, or zero for a direct object.
private func objectNumberOf(parser: *PdfParser, id: u32)->u32
    => id != InvalidNode and parser.nodes[id].hasObjectNumber ? parser.nodes[id].objectNumber : 0

private func isDictionary(parser: *PdfParser, id: u32)->bool => id != InvalidNode and parser.nodes[id].kind == .Dictionary

private func isArray(parser: *PdfParser, id: u32)->bool => id != InvalidNode and parser.nodes[id].kind == .Array

// Collects the `(key, value)` pairs of a name tree. Cycles and excessive size end the walk.
//
// `owner` is the indirect object that contains `root`, whose key decrypts the tree's strings.
private func readNameTree(parser: *PdfParser, root, owner: u32)->Array!{NamePair}
{
    var result: #returntype
    var pending: Array!{NamePair}
    var visited: HashTable!{u32, bool}
    pending.add(NamePair{value: root, owner: owner})
    while pending.count and result.count < Inventory.MaxEntries
    {
        let next = pending.popBack()
        let node = parser.resolve(next.value)
        if node == InvalidNode or visited.contains(node)
        {
            continue
        }

        visited[node] = true
        let own   = parser.nodes[node].hasObjectNumber ? node : next.owner
        let pairs = parser.dict(node, "Names")
        if isArray(parser, pairs)
        {
            let values = parser.nodes[pairs].values
            let holder = parser.nodes[pairs].hasObjectNumber ? pairs : own
            var index  = 0_u64
            while index + 1 < values.count
            {
                result.add(NamePair{key: nodeText(parser, values[index], holder), value: values[index + 1]})
                index += 2
            }
        }

        let kids = parser.dict(node, "Kids")
        if isArray(parser, kids)
        {
            for child in parser.nodes[kids].values
            {
                pending.add(NamePair{value: child, owner: parser.nodes[kids].hasObjectNumber ? kids : own})
            }
        }
    }

    return result
}

// Returns the size of the script an action holds, or -1 when the action is not JavaScript.
private func scriptSize(parser: *PdfParser, action: u32)->s64
{
    if not isDictionary(parser, action) or parser.name(parser.dict(action, "S")) != "JavaScript"
    {
        return -1
    }

    let script = parser.dict(action, "JS")
    if script == InvalidNode
    {
        return 0
    }

    if parser.nodes[script].kind == .String
    {
        return cast(s64, parser.nodes[script].text.count)
    }

    return parser.nodes[script].kind == .Dictionary ? cast(s64, parser.nodes[script].stream.count) : 0
}

private func addScript(inventory: *Inventory, parser: *PdfParser, action: u32, origin: ScriptOrigin, pageIndex: u64, name: string, trigger: string)
{
    let size = scriptSize(parser, action)
    if size < 0 or inventory.scripts.count >= Inventory.MaxEntries
    {
        return
    }

    var entry: ScriptReference
    entry.origin    = origin
    entry.pageIndex = pageIndex
    entry.name      = name
    entry.trigger   = trigger
    entry.size      = cast(u64, size)
    inventory.scripts.add(#move entry)
}

// Lists the main action and every additional action of `owner`.
private func addActionScripts(inventory: *Inventory, parser: *PdfParser, owner: u32, origin: ScriptOrigin, pageIndex: u64, name: string)
{
    addScript(inventory, parser, parser.dict(owner, "A"), origin, pageIndex, name, "A")
    let additional = parser.dict(owner, "AA")
    if isDictionary(parser, additional)
    {
        for key, value in parser.nodes[additional].entries
        {
            addScript(inventory, parser, parser.resolve(value), origin, pageIndex, name, key.toString())
        }
    }
}

private func readFileSpec(inventory: *Inventory, parser: *PdfParser, spec: u32, source: AttachmentSource, pageIndex: u64, key: string, seen: *HashTable!{u32, bool})
{
    if not isDictionary(parser, spec) or inventory.attachments.count >= Inventory.MaxEntries
    {
        return
    }

    let files = parser.dict(spec, "EF")
    var stream = InvalidNode
    for candidate in ["UF", "F", "DOS", "Mac", "Unix"]
    {
        stream = parser.dict(files, candidate)
        if isDictionary(parser, stream)
        {
            break
        }
    }

    if not isDictionary(parser, stream) or not parser.nodes[stream].hasObjectNumber or seen.contains(parser.nodes[stream].objectNumber)
    {
        return
    }

    seen[parser.nodes[stream].objectNumber] = true
    var entry: Attachment
    entry.source       = source
    entry.pageIndex    = pageIndex
    entry.key          = key
    entry.streamNumber = parser.nodes[stream].objectNumber
    entry.fileName     = entryText(parser, spec, "UF", InvalidNode)
    if entry.fileName.isEmpty()
    {
        entry.fileName = entryText(parser, spec, "F", InvalidNode)
    }

    entry.description  = entryText(parser, spec, "Desc", InvalidNode)
    entry.relationship = String.from(parser.name(parser.dict(spec, "AFRelationship")))
    entry.mimeType     = String.from(parser.name(parser.dict(stream, "Subtype")))
    let params         = parser.dict(stream, "Params")
    entry.size         = Swag.U64.Max
    if isDictionary(parser, params)
    {
        let size = parser.integer(parser.dict(params, "Size"), -1)
        if size >= 0
        {
            entry.size = cast(u64, size)
        }

        entry.modified = entryText(parser, params, "ModDate", stream)
    }

    inventory.attachments.add(#move entry)
}

private func fieldKind(type: string, flags: u32)->FormFieldKind
{
    switch type
    {
    case "Tx": return .Text
    case "Sig": return .Signature
    case "Btn":
        if flags & (1 << 16)
        {
            return .PushButton
        }

        return flags & (1 << 15) ? .RadioButton : .CheckBox
    case "Ch": return flags & (1 << 17) ? .ComboBox : .ListBox
    }

    return .Unknown
}

// Reads the saved value of a field as text: strings, names, and the first entry of an array.
private func fieldValueText(parser: *PdfParser, field: u32, enclosing: u32)->String
{
    let raw = parser.dictRaw(field, "V")
    var id  = parser.resolve(raw)
    if id == InvalidNode
    {
        return {}
    }

    if parser.nodes[id].kind == .Name
    {
        return String.from(parser.nodes[id].text.toString())
    }

    if parser.nodes[id].kind == .Array
    {
        if not parser.nodes[id].values.count
        {
            return {}
        }

        return nodeText(parser, parser.nodes[id].values[0], id)
    }

    return nodeText(parser, raw, parser.nodes[field].hasObjectNumber ? field : enclosing)
}

private struct FieldContext
{
    type:  String
    flags: u32
    name:  String
}

private struct NamePair
{
    key:   String
    value: u32
    owner: u32
}

private func readFields(inventory: *Inventory, parser: *PdfParser, nodes: [..] const u32, parent: FieldContext, pageOf: *HashTable!{u32, u64}, depth: u32, visited: *HashTable!{u32, bool})
{
    if depth > 32
    {
        return
    }

    for raw in nodes
    {
        let node = parser.resolve(raw)
        if not isDictionary(parser, node) or visited.contains(node) or inventory.fields.count >= Inventory.MaxEntries
        {
            continue
        }

        visited[node] = true
        var context = parent
        let partial = entryText(parser, node, "T", InvalidNode)
        if not partial.isEmpty()
        {
            context.name = parent.name.isEmpty() ? partial : Format.toString("%.%", parent.name, partial)
        }

        let type = parser.name(parser.dict(node, "FT"))
        if type.count
        {
            context.type = String.from(type)
        }

        let flagsId = parser.dict(node, "Ff")
        if flagsId != InvalidNode
        {
            context.flags = cast(u32, parser.integer(flagsId))
        }

        // Kids that carry a partial name are fields; the others are widgets of this field.
        let kids = parser.dict(node, "Kids")
        var nested = false
        if isArray(parser, kids)
        {
            for kid in parser.nodes[kids].values
            {
                if parser.dictRaw(kid, "T") != InvalidNode
                {
                    nested = true
                    break
                }
            }
        }

        if nested
        {
            readFields(inventory, parser, parser.nodes[kids].values.toSlice(), context, pageOf, depth + 1, visited)
            continue
        }

        var field: FormField
        field.name     = context.name
        field.flags    = context.flags
        field.kind     = fieldKind(context.type.toString(), context.flags)
        field.readOnly = (context.flags & 1) != 0
        field.required = (context.flags & 2) != 0
        field.value    = fieldValueText(parser, node, InvalidNode)
        field.pageIndex = Swag.U64.Max
        let options = parser.dict(node, "Opt")
        if isArray(parser, options)
        {
            for option in parser.nodes[options].values
            {
                let choice = parser.resolve(option)
                if isArray(parser, choice) and parser.nodes[choice].values.count > 1
                {
                    field.options.add(nodeText(parser, parser.nodes[choice].values[1], choice))
                }
                else
                {
                    field.options.add(nodeText(parser, option, options))
                }
            }
        }

        // The widget is the field itself or one of its kids.
        let place = pageOf.tryFind(node)
        if place
        {
            field.pageIndex = place.value
        }
        else if isArray(parser, kids)
        {
            for kid in parser.nodes[kids].values
            {
                let widget = pageOf.tryFind(parser.resolve(kid))
                if widget
                {
                    field.pageIndex = widget.value
                    break
                }
            }
        }

        if field.kind == .Signature
        {
            var signature: SignatureInfo
            signature.fieldName = field.name
            signature.pageIndex = field.pageIndex
            let value = parser.dict(node, "V")
            if isDictionary(parser, value)
            {
                signature.signed    = true
                signature.signer    = entryText(parser, value, "Name", InvalidNode)
                signature.reason    = entryText(parser, value, "Reason", InvalidNode)
                signature.location  = entryText(parser, value, "Location", InvalidNode)
                signature.date      = entryText(parser, value, "M", InvalidNode)
                signature.filter    = String.from(parser.name(parser.dict(value, "Filter")))
                signature.subFilter = String.from(parser.name(parser.dict(value, "SubFilter")))
                let contents        = parser.dict(value, "Contents")
                if contents != InvalidNode and parser.nodes[contents].kind == .String
                {
                    signature.contentsBytes = parser.nodes[contents].text.count
                }

                let range = parser.dict(value, "ByteRange")
                if isArray(parser, range) and parser.nodes[range].values.count == 4
                {
                    let start  = parser.integer(parser.nodes[range].values[2])
                    let length = parser.integer(parser.nodes[range].values[3])
                    signature.coversFile = cast(u64, start + length) == parser.bytes.count
                }
            }

            inventory.signatures.add(#move signature)
            field.value.clear()
        }

        inventory.fields.add(#move field)
    }
}

private func collectMembers(parser: *PdfParser, list: u32, set: *HashTable!{u32, bool})
{
    if not isArray(parser, list)
    {
        return
    }

    for item in parser.nodes[list].values
    {
        set.add(parser.resolve(item), true)
    }
}

private func readLayers(inventory: *Inventory, parser: *PdfParser)
{
    let properties = parser.dict(parser.catalogId, "OCProperties")
    let groups     = parser.dict(properties, "OCGs")
    if not isArray(parser, groups)
    {
        return
    }

    let config   = parser.dict(properties, "D")
    let baseOff  = parser.name(parser.dict(config, "BaseState")) == "OFF"
    var on:     HashTable!{u32, bool}
    var off:    HashTable!{u32, bool}
    var locked: HashTable!{u32, bool}
    collectMembers(parser, parser.dict(config, "ON"), ref on)
    collectMembers(parser, parser.dict(config, "OFF"), ref off)
    collectMembers(parser, parser.dict(config, "Locked"), ref locked)

    for group in parser.nodes[groups].values
    {
        let node = parser.resolve(group)
        if not isDictionary(parser, node) or inventory.layers.count >= Inventory.MaxEntries
        {
            continue
        }

        var layer: ContentLayer
        layer.name         = entryText(parser, node, "Name", InvalidNode)
        layer.objectNumber = objectNumberOf(parser, node)
        layer.visible      = baseOff ? on.contains(node) : not off.contains(node)
        layer.locked       = locked.contains(node)
        inventory.layers.add(#move layer)
    }
}

private func readPermissions(parser: *PdfParser)->Permissions
{
    var result: #returntype
    result.flags = Swag.U32.Max
    if not parser.isEncrypted
    {
        result.canPrint, result.canModify, result.canCopy, result.canAnnotate = true
        result.canFillForms, result.canExtract, result.canAssemble, result.canPrintHighQuality = true
        return result
    }

    let handler = parser.resolve(parser.trailerEncrypt)
    result.encrypted = true
    result.revision  = parser.integer(parser.dict(handler, "R"))
    result.flags     = cast(u32, parser.integer(parser.dict(handler, "P")))

    // Revision 2 defines only the first four capabilities; the others follow the print and
    // modify bits there, as readers do.
    let flags = result.flags
    result.canPrint             = (flags & (1 << 2)) != 0
    result.canModify            = (flags & (1 << 3)) != 0
    result.canCopy              = (flags & (1 << 4)) != 0
    result.canAnnotate          = (flags & (1 << 5)) != 0
    result.canFillForms         = result.revision >= 3 ? (flags & (1 << 8)) != 0 : result.canAnnotate
    result.canExtract           = result.revision >= 3 ? (flags & (1 << 9)) != 0 : result.canCopy
    result.canAssemble          = result.revision >= 3 ? (flags & (1 << 10)) != 0 : result.canModify
    result.canPrintHighQuality  = result.revision >= 3 ? (flags & (1 << 11)) != 0 : result.canPrint
    return result
}

internal func readInventory(parser: *PdfParser, sources: [..] const PageSource)->Inventory
{
    var result: #returntype
    var pageOf:   HashTable!{u32, u64}
    var seenFiles: HashTable!{u32, bool}
    result.permissions = readPermissions(parser)
    readLayers(ref result, parser)

    let catalog = parser.catalogId
    let names   = parser.dict(catalog, "Names")
    for entry in readNameTree(parser, parser.dictRaw(names, "EmbeddedFiles"), catalog)
    {
        readFileSpec(ref result, parser, parser.resolve(entry.value), .Catalog, Swag.U64.Max, entry.key.toString(), ref seenFiles)
    }

    for entry in readNameTree(parser, parser.dictRaw(names, "JavaScript"), catalog)
    {
        addScript(ref result, parser, parser.resolve(entry.value), .Document, Swag.U64.Max, entry.key.toString(), "")
    }

    addActionScripts(ref result, parser, catalog, .Document, Swag.U64.Max, "")
    let openAction = parser.dict(catalog, "OpenAction")
    addScript(ref result, parser, openAction, .OpenAction, Swag.U64.Max, "", "")
    let associated = parser.dict(catalog, "AF")
    if isArray(parser, associated)
    {
        for spec in parser.nodes[associated].values
        {
            readFileSpec(ref result, parser, parser.resolve(spec), .Associated, Swag.U64.Max, "", ref seenFiles)
        }
    }

    for source, pageIndex in sources
    {
        let page = source.objectId
        var region: PageRegion
        var outcome: Swag.Error
        catch { region = try pageBox(parser, page, source.mediaBoxId, source.cropBoxId, source.rotate) } into outcome
        let hasRegion = outcome.isEmpty()
        addActionScripts(ref result, parser, page, .Page, cast(u64, pageIndex), "")
        let pageFiles = parser.dict(page, "AF")
        if isArray(parser, pageFiles)
        {
            for spec in parser.nodes[pageFiles].values
            {
                readFileSpec(ref result, parser, parser.resolve(spec), .Associated, cast(u64, pageIndex), "", ref seenFiles)
            }
        }

        let annotations = parser.dict(page, "Annots")
        if not isArray(parser, annotations)
        {
            continue
        }

        let owner = parser.nodes[annotations].hasObjectNumber ? annotations : page

        for raw in parser.nodes[annotations].values
        {
            let node = parser.resolve(raw)
            if not isDictionary(parser, node)
            {
                continue
            }

            if result.annotations.count >= Inventory.MaxEntries
            {
                result.truncated = true
                break
            }

            var entry: AnnotationInfo
            entry.pageIndex = cast(u64, pageIndex)
            let subtype     = parser.name(parser.dict(node, "Subtype"))
            entry.subtype   = String.from(subtype)
            entry.contents  = entryText(parser, node, "Contents", owner)
            entry.author    = entryText(parser, node, "T", owner)
            entry.name      = entryText(parser, node, "NM", owner)
            entry.modified  = entryText(parser, node, "M", owner)
            let flags       = parser.integer(parser.dict(node, "F"))
            if flags >= 0 and flags <= Swag.U32.Max
            {
                entry.flags = cast(u32, flags)
            }

            let appearance = parser.dict(parser.dict(node, "AP"), "N")
            entry.hasAppearance = appearance != InvalidNode
            entry.objectNumber  = objectNumberOf(parser, node)
            let rect            = parser.dict(node, "Rect")
            if hasRegion and isArray(parser, rect) and parser.nodes[rect].values.count >= 4
            {
                let first = Math.Point{cast(f32, parser.number(parser.nodes[rect].values[0], 0)), cast(f32, parser.number(parser.nodes[rect].values[1], 0))}
                let last  = Math.Point{cast(f32, parser.number(parser.nodes[rect].values[2], 0)), cast(f32, parser.number(parser.nodes[rect].values[3], 0))}
                entry.bounds.set(displayedPagePoint(first, region), displayedPagePoint(last, region))
            }

            if objectNumberOf(parser, node)
            {
                pageOf[node] = cast(u64, pageIndex)
            }

            let isWidget = subtype == "Widget"
            addActionScripts(ref result, parser, node, isWidget ? ScriptOrigin.Field : ScriptOrigin.Annotation, cast(u64, pageIndex), "")
            if subtype == "FileAttachment"
            {
                let key = entry.name.isEmpty() ? entry.contents.toString() : entry.name.toString()
                readFileSpec(ref result, parser, parser.dict(node, "FS"), .Annotation, cast(u64, pageIndex), key, ref seenFiles)
            }

            result.annotations.add(#move entry)
        }
    }

    let form   = parser.dict(catalog, "AcroForm")
    let fields = parser.dict(form, "Fields")
    if isArray(parser, fields)
    {
        var visited: HashTable!{u32, bool}
        readFields(ref result, parser, parser.nodes[fields].values.toSlice(), {}, ref pageOf, 0, ref visited)
    }

    return result
}

internal func imageEncoding(parser: *PdfParser, image: u32)->ImageEncoding
{
    var last = String{}
    let filter = parser.dict(image, "Filter")
    if isArray(parser, filter)
    {
        let values = parser.nodes[filter].values
        if values.count
        {
            last = String.from(parser.name(values[values.count - 1]))
        }
    }
    else
    {
        last = String.from(parser.name(filter))
    }

    switch last.toString()
    {
    case "DCTDecode", "DCT":  return .Jpeg
    case "JPXDecode":         return .Jpeg2000
    case "CCITTFaxDecode", "CCF": return .Ccitt
    case "JBIG2Decode":       return .Jbig2
    }

    return .Raw
}

private func collectImages(parser: *PdfParser, resources: u32, result: *Array!{PageImage}, visited: *HashTable!{u32, bool}, depth: u32)
{
    let objects = parser.dict(resources, "XObject")
    if not isDictionary(parser, objects) or depth > 8
    {
        return
    }

    for name, raw in parser.nodes[objects].entries
    {
        let node = parser.resolve(raw)
        if not isDictionary(parser, node) or visited.contains(node) or result.count >= Inventory.MaxEntries
        {
            continue
        }

        visited[node] = true
        let subtype = parser.name(parser.dict(node, "Subtype"))
        if subtype == "Form"
        {
            collectImages(parser, parser.dict(node, "Resources"), result, visited, depth + 1)
            continue
        }

        if subtype != "Image"
        {
            continue
        }

        var image: PageImage
        image.name         = name
        image.objectNumber = objectNumberOf(parser, node)
        image.width        = cast(u32, Math.max(parser.integer(parser.dict(node, "Width")), 0_s64))
        image.height       = cast(u32, Math.max(parser.integer(parser.dict(node, "Height")), 0_s64))
        image.isMask       = parser.boolean(parser.dict(node, "ImageMask"))
        image.bits         = image.isMask ? 1 : cast(u32, Math.max(parser.integer(parser.dict(node, "BitsPerComponent")), 0_s64))
        image.encoding     = imageEncoding(parser, node)
        image.storedSize   = parser.nodes[node].stream.count
        if not image.isMask
        {
            let space = parser.dict(node, "ColorSpace")
            if isArray(parser, space) and parser.nodes[space].values.count
            {
                image.colorSpace = String.from(parser.name(parser.nodes[space].values[0]))
            }
            else
            {
                image.colorSpace = String.from(parser.name(space))
            }
        }

        result.add(#move image)
    }
}

internal func readPageImages(parser: *PdfParser, source: PageSource)->Array!{PageImage}
{
    var result: #returntype
    var visited: HashTable!{u32, bool}
    let own = parser.dict(source.objectId, "Resources")
    collectImages(parser, own != InvalidNode ? own : source.resourcesId, ref result, ref visited, 0)
    return result
}
