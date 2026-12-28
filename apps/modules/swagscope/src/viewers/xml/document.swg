#global internal
#global namespace Viewers.XmlTree

using Core

private const ByteLimit      = 1024 * 1024_u64
private const ElementLimit   = 8 * 1024_u64
private const AttributeLimit = 8 * 1024_u64
private const DepthLimit     = 64_u64
private const BindingLimit   = 256_u64
private const XmlUri         = "http://www.w3.org/XML/1998/namespace"
private const XmlnsUri       = "http://www.w3.org/2000/xmlns/"

struct Element
{
    nameStart:      u64
    nameEnd:        u64
    end:            u64
    parent:         u64 = Swag.U64.Max
    namespaceIndex: u64
    position:       u64        // One-based index when a sibling has the same expanded name.
    summary:        String     // First nonblank text run; used only on leaf rows.
    firstAttribute: u64
    attributeCount: u64
}

struct Attribute
{
    element:        u64
    nameStart:      u64
    nameEnd:        u64
    valueStart:     u64
    valueEnd:       u64
    namespaceIndex: u64
    decoded:        String
}

struct Document
{
    bytes:      Array!{u8}
    elements:   Array!{Element}
    attributes: Array!{Attribute}
    namespaces: Array!{String}
}

private struct Binding
{
    prefix:         string = ""     // Borrowed from the original start tag's attribute name.
    namespaceIndex: u64
}

private struct OpenElement
{
    element:  u64
    bindings: u64     // Number of active namespace declarations before this element.
}

private struct SiblingGroup
{
    first: u64
    count: u64
}

// Maps a lexical qualified name to its prefix and local part.
private func qualifiedName(name: string)->struct {prefix: string, local: string} fail
{
    let colon = Utf8.indexOf(name, ":")
    if colon == Swag.U64.Max
    {
        return {"", name}
    }

    let local = name[colon + 1 to]
    if not colon or not local.count or Utf8.contains(local, ":")
    {
        fail Errors.InvalidFormatError{texts().ui_Invalid}
    }

    return {name[until colon], local}
}

impl Document
{
    func load(fileName: string)->Document fail
    {
        var file = try File.openReadLive(fileName)
        let size = try file.size()
        if size > ByteLimit
        {
            fail Errors.UnsupportedFormatError{texts().ui_ByteLimit}
        }

        var result: #returntype
        result.bytes.resize(size)
        if size and not try file.readExactAt(0, result.bytes.toSlice())
        {
            fail Errors.InvalidFormatError{texts().ui_Incomplete}
        }

        try result.indexElements()
        return result
    }

    // Indexes a caller's already captured XML bytes and owns the copy used by source ranges.
    func fromBytes(bytes: [..] const u8)->Document fail
    {
        if bytes.count > ByteLimit
        {
            fail Errors.UnsupportedFormatError{texts().ui_ByteLimit}
        }

        var result: #returntype
        result.bytes.add(bytes)
        try result.indexElements()
        return result
    }

    mtd const spelling(start, end: u64)->string => cast(string, .bytes.toSlice()[start until end])

    mtd const name(index: u64)->string
    {
        let element = ref .elements[index]
        return .spelling(element.nameStart, element.nameEnd)
    }

    mtd const source(index: u64)->string
    {
        let element = ref .elements[index]
        return .spelling(element.nameStart - 1, element.end)
    }

    mtd const namespaceName(index: u64)->string => .namespaces[.elements[index].namespaceIndex].toString()

    mtd const attributeName(index: u64)->string
    {
        let attribute = ref .attributes[index]
        return .spelling(attribute.nameStart, attribute.nameEnd)
    }

    mtd const attributeSource(index: u64)->string
    {
        let attribute = ref .attributes[index]
        return .spelling(attribute.nameStart, attribute.valueEnd + 1)
    }

    mtd const attributeValue(index: u64)->string
    {
        let attribute = ref .attributes[index]
        return attribute.decoded.isEmpty() ? .spelling(attribute.valueStart, attribute.valueEnd) : attribute.decoded.toString()
    }

    mtd const attributeNamespace(index: u64)->string => .namespaces[.attributes[index].namespaceIndex].toString()

    mtd const attributePath(index: u64, qualified = false)->String
    {
        var result = .path(.attributes[index].element, qualified)
        result += "/@"
        let name = .attributeName(index)
        if qualified
        {
            let {local} = expect qualifiedName(name)
            result += Format.toString("Q{%}%", .attributeNamespace(index), local)
        }
        else
        {
            result += name
        }

        return result
    }

    // When qualified, each step uses an XPath 3.1 URI-qualified name independent of prefix bindings.
    mtd const path(index: u64, qualified = false)->String
    {
        var ancestors: Array!{u64}
        var current = index
        while current != Swag.U64.Max
        {
            ancestors.add(current)
            current = .elements[current].parent
        }

        var result: #returntype
        for item in ancestors.reversed()
        {
            result += '/'_u8
            if qualified
            {
                let {local} = expect qualifiedName(.name(item))
                result += Format.toString("Q{%}%", .namespaceName(item), local)
            }
            else
            {
                result += .name(item)
            }

            let position = .elements[item].position
            if position
            {
                result += Format.toString("[%]", position)
            }
        }

        return result
    }

    private mtd indexElements() fail
    {
        let source = .spelling(0, .bytes.count)
        let bom    = Utf8.startsWith(source, "\uFEFF") ? 3_u64 : 0_u64
        var scan   = Package.Scanner.create(source[bom to])
        var token:      Package.Token
        var open:       Array!{OpenElement}
        var bindings:   Array!{Binding}
        var siblings:   HashTable!{String, SiblingGroup}
        var namespaces: HashTable!{String, u64}
        .namespaces.add("")
        .namespaces.add(XmlUri)
        namespaces.add("", 0)
        namespaces.add(XmlUri, 1)

        while scan.next(ref token)
        {
            switch #complete token.kind
            {
            case .Start:
                if open.isEmpty() and .elements.count
                {
                    fail Errors.InvalidFormatError{texts().ui_Invalid}
                }

                if .elements.count == ElementLimit or open.count == DepthLimit
                {
                    fail Errors.UnsupportedFormatError{texts().ui_ElementLimit}
                }

                let saved = bindings.count
                try .readBindings(ref bindings, ref namespaces, ref token)
                let {prefix, local} = try qualifiedName(token.name)
                var element: Element
                element.nameStart      = bom + token.nameStart
                element.nameEnd        = element.nameStart + token.name.count
                element.namespaceIndex = try namespaceOf(ref bindings, prefix)
                element.parent         = open.isEmpty() ? Swag.U64.Max : open.back().element
                let index = .elements.count
                element.firstAttribute = .attributes.count
                try .readAttributes(ref bindings, ref token, index, bom)
                element.attributeCount = .attributes.count - element.firstAttribute
                let key = Format.toString("%:%:%", element.parent, element.namespaceIndex, local)
                if let group = siblings.tryFind(key)
                {
                    .elements[group.value.first].position = 1
                    group.value.count += 1
                    element.position  = group.value.count
                }
                else
                {
                    siblings.add(key, {first: index, count: 1})
                }

                if token.empty
                {
                    element.end = bom + scan.offset
                    bindings.resize(saved)
                }
                else
                {
                    open.add({element: index, bindings: saved})
                }

                .elements.add(#move element)

            case .End:
                if open.isEmpty() or .name(open.back().element) != token.name
                {
                    fail Errors.InvalidFormatError{texts().ui_Invalid}
                }

                let closed = open.popBack()
                bindings.resize(closed.bindings)
                .elements[closed.element].end = bom + scan.offset

            case .Text:
                let contents = Latin1.trim(token.text)
                if not contents.count
                {
                    continue
                }

                if open.isEmpty()
                {
                    fail Errors.InvalidFormatError{texts().ui_Invalid}
                }

                let element = ref .elements[open.back().element]
                if element.summary.isEmpty()
                {
                    element.summary = previewText(contents)
                }
            }
        }

        if scan.damaged and Utf8.startsWith(scan.source[scan.offset to], "<!DOCTYPE")
        {
            fail Errors.UnsupportedFormatError{texts().ui_DocumentType}
        }

        if scan.damaged or not open.isEmpty() or .elements.isEmpty()
        {
            fail Errors.InvalidFormatError{texts().ui_Invalid}
        }
    }

    private mtd readBindings(bindings: *Array!{Binding}, namespaces: *HashTable!{String, u64}, token: *const Package.Token) fail
    {
        let start = bindings.count
        for ref attribute in token.attributes
        {
            let name = attribute.name
            if name != "xmlns" and not Utf8.startsWith(name, "xmlns:")
            {
                continue
            }

            let prefix = name == "xmlns" ? "" : name[6 to]
            let uri    = attribute.value()
            if (name != "xmlns" and (not prefix.count or Utf8.contains(prefix, ":"))) or
               (prefix.count and not uri.count) or
               prefix == "xmlns" or
               uri == XmlnsUri or
               (prefix == "xml") != (uri == XmlUri) or
               Utf8.contains(uri, "{") or
               Utf8.contains(uri, "}")
            {
                fail Errors.InvalidFormatError{texts().ui_InvalidNamespace}
            }

            for ref binding in bindings.toSlice()[start to] where binding.prefix == prefix
            {
                fail Errors.InvalidFormatError{texts().ui_InvalidNamespace}
            }

            if bindings.count == BindingLimit
            {
                fail Errors.UnsupportedFormatError{texts().ui_NamespaceLimit}
            }

            let value = String.from(uri)
            let id    = namespaces.tryFind(value)?.value orelse .namespaces.count
            if id == .namespaces.count
            {
                namespaces.add(value, id)
                .namespaces.add(value)
            }

            bindings.add({prefix, namespaceIndex: id})
        }
    }

    private mtd readAttributes(bindings: *const Array!{Binding}, token: *const Package.Token, index, bom: u64) fail
    {
        var names: HashSet!{String}
        for ref item in token.attributes
        {
            if item.name == "xmlns" or Utf8.startsWith(item.name, "xmlns:")
            {
                continue
            }

            if .attributes.count == AttributeLimit
            {
                fail Errors.UnsupportedFormatError{texts().ui_AttributeLimit}
            }

            let {prefix, local} = try qualifiedName(item.name)

            // A default namespace applies to elements. Unprefixed attributes have no namespace.
            let ns  = prefix.count ? try namespaceOf(bindings, prefix) : 0_u64
            let key = Format.toString("%:%", ns, local)
            if names.contains(key)
            {
                fail Errors.InvalidFormatError{texts().ui_DuplicateAttribute}
            }

            names.add(key)
            .attributes.add({element: index, nameStart: bom + item.nameStart, nameEnd: bom + item.nameStart + item.name.count,
                             valueStart: bom + item.valueStart, valueEnd: bom + item.valueEnd, namespaceIndex: ns, decoded: item.decoded})
        }
    }
}

private func namespaceOf(bindings: *const Array!{Binding}, prefix: string)->u64 fail
{
    if prefix == "xml"
    {
        return 1
    }

    var index = bindings.count
    while index
    {
        index -= 1
        let binding = ref bindings[index]
        if binding.prefix == prefix
        {
            return binding.namespaceIndex
        }
    }

    if prefix.count
    {
        fail Errors.InvalidFormatError{texts().ui_InvalidNamespace}
    }

    return 0
}

// Keeps tree labels concise while clipping only between UTF-8 characters.
func previewText(value: string)->String
{
    const ByteCount = 192_u64
    if value.count <= ByteCount
    {
        return safeMediaText(value)
    }

    var end = ByteCount
    while (value[end] & 0xC0) == 0x80
    {
        end -= 1
    }

    var display = safeMediaText(value[until end])
    display += "…"
    return display
}
