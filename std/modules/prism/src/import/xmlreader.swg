#global internal

using Core, Core.Math, Swag

// Reads XML for the formats built on it.

// Nested elements open at one time, unless the format sets [[Prism.XmlReader.maxDepth]].
private const DefaultElementDepth = 256_u64

// Attributes of one element, which are compared with each other to refuse duplicates.
private const MaxElementAttributes = 256_u64

// Namespace declarations in scope at one time.
private const MaxNamespaceBindings = 1024_u64

private func xmlInvalidError(format: string, values: ...)->Errors.InvalidFormatError
    => Errors.InvalidFormatError{Errors.mkString(Format.toString(format, values))}

private func xmlUnsupportedError(format: string, values: ...)->Errors.UnsupportedFormatError
    => Errors.UnsupportedFormatError{Errors.mkString(Format.toString(format, values))}

private func xmlLimitError(format: string, values: ...)->Errors.OverflowError
    => Errors.OverflowError{Errors.mkString(Format.toString(format, values))}

private const XmlNamespace = "http://www.w3.org/XML/1998/namespace"

// What [[Prism.XmlReader.next]] stopped on.
enum XmlEvent
{
    Start        // An element opened. Its name and attributes are readable until the next event.
    End          // The innermost open element closed.
    Finished     // The document ended.
}

// One attribute of the current element.
struct XmlAttribute
{
    name:  string     // Name without its prefix.
    space: string     // Namespace of its prefix, or empty without one.
    value: string     // Value with its entities decoded.

    private isDecoded: bool     // Whether `value` is in the buffer that the next element reuses.
}

// A piece of character data.
struct XmlText
{
    value:     string     // As the document holds it.
    isEncoded: bool       // Whether it has entities, which [[Prism.XmlReader.decode]] replaces.
}

private struct NamespaceBinding
{
    prefix: string
    space:  string
    depth:  u64     // Number of open elements once the declaring one is open.
}

// Reads the elements and attributes of an XML document in order, without building a tree.
//
// Names and values borrow the document text, or a buffer the next element reuses, so a consumer
// copies what it keeps. Prefixes are resolved to namespaces. Comments, processing instructions and
// character data, CDATA sections included, are skipped, unless `keepsText` keeps the latter for a
// format that has data out of its attributes. A document type declaration is refused, so there is no entity besides the five
// predefined ones and character references, and nothing outside the document is ever read.
//
// Memory is bounded by the document and the nesting, attribute and namespace limits.
struct XmlReader
{
    name:       string = ""                      // Name of the current element without its prefix.
    space:      string = ""                      // Namespace of the current element, or empty.
    attributes: Array!{XmlAttribute}             // Attributes of the current element, without namespace declarations.
    keepsText:  bool                             // Whether `texts` receives character data.
    maxDepth:   u64    = DefaultElementDepth     // Nested elements open at one time.
    texts:      Array!{XmlText}                  // Character data between the last two events, in pieces that borrow the document.

    private
    {
        text:       string = ""
        source:     string = ""     // Name of the document in failure messages.
        offset:     u64
        elements:   Array!{string}     // Names of the open elements, as written.
        bindings:   Array!{NamespaceBinding}
        decoded:    String     // Values of the current element that hold entities.
        closing:    bool       // Whether the current element is an empty tag, whose end is still to report.
        hasElement: bool
    }
}

private func isXmlSpace(value: u8)->bool => value == ' ' or value == '\t' or value == '\r' or value == '\n'

private func isNameEnd(value: u8)->bool
    => isXmlSpace(value) or
       value == '=' or
       value == '/' or
       value == '>' or
       value == '<' or
       value == '&' or
       value == '"' or
       value == '\''

// Splits a qualified name at its colon. The prefix is empty when there is none.
private func splitName(qualified: string)->struct {prefix: string, name: string}
{
    let colon = Utf8.indexOf(qualified, ':')
    if colon == Swag.U64.Max
    {
        return {"", qualified}
    }

    return {qualified[until colon], qualified[colon + 1 to]}
}

impl XmlReader
{
    // Starts reading `bytes`, which must outlive the reader. `source` names the document in
    // failure messages. Fails when the document is not UTF-8.
    func open(bytes: [..] const u8, source: string)->XmlReader fail
        where result from bytes or source
    {
        if not Utf8.isValid(bytes)
        {
            fail xmlInvalidError("XML document \"%\" is not valid UTF-8", source)
        }

        var result: #returntype
        result.text   = cast(string, bytes)
        result.source = source
        if bytes.count >= 3 and bytes[0] == 0xEF and bytes[1] == 0xBB and bytes[2] == 0xBF
        {
            result.offset = 3
        }

        return result
    }

    // Returns the number of open elements, the current one included after a `Start`.
    mtd const depth()->u64 => .elements.count

    // Reports whether the current element is `name` in the namespace `space`.
    mtd const isElement(space, name: string)->bool => .name == name and .space == space

    // Returns an attribute of the current element, or null.
    //
    // Without `space`, the attribute has no prefix, or the namespace of its element.
    mtd const attribute(name: string, space: string = "")->maybe string
    {
        for attribute in .attributes where attribute.name == name
        {
            if attribute.space == space or (space.count == 0 and attribute.space == .space)
            {
                return attribute.value
            }
        }

        return null
    }

    // Returns the namespace that `prefix` names here, or null when it is not declared.
    mtd const namespaceOf(prefix: string)->maybe string
    {
        for index in reversed(.bindings.count)
        {
            if .bindings[index].prefix == prefix
            {
                return .bindings[index].space
            }
        }

        if prefix == "xml"
        {
            return XmlNamespace
        }

        return prefix.count == 0 ? "" : null
    }

    // Advances to the next child of the element open at `parentDepth`, skipping what is left of
    // the child before it. Returns false once that element closes.
    mtd nextChild(parentDepth: u64)->bool fail
        where ends .texts
    {
        for
        {
            switch try .next()
            {
            case .Start:
                if .elements.count == parentDepth + 1
                {
                    return true
                }

            case .End:
                if .elements.count < parentDepth
                {
                    return false
                }

            case .Finished:
                return false
            }
        }
    }

    // Appends the text of `value` to `result`, with its entities replaced.
    mtd const decode(value: string, result: *String) fail
    {
        var index = 0_u64
        while index < value.count
        {
            if value[index] != '&'
            {
                result.append(value[index])
                index += 1
                continue
            }

            let end = Utf8.indexOf(value, ';', index)
            if end == Swag.U64.Max
            {
                fail .syntaxError("an entity is not closed by ';'")
            }

            result.append(try .entityRune(value[index + 1 until end]))
            index = end + 1
        }
    }

    // Advances to the next element start or end.
    mtd next()->XmlEvent fail
        where ends .texts
    {
        .texts.clear()
        if .closing
        {
            .closing = false
            .closeElement()
            return .End
        }

        for
        {
            let start     = .offset
            var hasEntity = false
            while .offset < .text.count and .text[.offset] != '<'
            {
                hasEntity = hasEntity or .text[.offset] == '&'
                if .elements.isEmpty() and not isXmlSpace(.text[.offset])
                {
                    fail .syntaxError("text outside the root element")
                }

                .offset += 1
            }

            if .keepsText and .offset != start and not .elements.isEmpty()
            {
                .texts.add({.text[start until .offset], hasEntity})
            }

            if .offset == .text.count
            {
                if not .elements.isEmpty()
                {
                    fail .syntaxError(Format.toString("the element <%> is not closed", .elements.back()))
                }

                if not .hasElement
                {
                    fail .syntaxError("the document has no element")
                }

                return .Finished
            }

            let markup = .text[.offset to]
            if Utf8.startsWith(markup, "<!--")
            {
                try .skipPast("<!--", "-->")
            }
            else if Utf8.startsWith(markup, "<![CDATA[") and not .elements.isEmpty()
            {
                let first = .offset + "<![CDATA[".count
                try .skipPast("<![CDATA[", "]]>")
                if .keepsText
                {
                    .texts.add({.text[first until .offset - "]]>".count], false})
                }
            }
            else if Utf8.startsWith(markup, "<?")
            {
                try .skipPast("<?", "?>")
            }
            else if Utf8.startsWith(markup, "<!")
            {
                fail xmlUnsupportedError("XML document \"%\" has a document type declaration, which Prism does not read", .source)
            }
            else if Utf8.startsWith(markup, "</")
            {
                try .readEndTag()
                return .End
            }
            else
            {
                try .readStartTag()
                return .Start
            }
        }
    }
}

private impl XmlReader
{
    // Names the line of the failure, counted only now since valid documents never need it.
    mtd const syntaxError(reason: string)->Errors.InvalidFormatError
    {
        var line = 1_u64
        for index in .offset where .text[index] == '\n'
        {
            line += 1
        }

        return xmlInvalidError("XML document \"%\" line %: %", .source, line, reason)
    }

    mtd skipPast(opening, ending: string) fail
    {
        let end = Utf8.indexOf(.text, ending, .offset + opening.count)
        if end == Swag.U64.Max
        {
            fail .syntaxError(Format.toString("% is not closed by %", opening, ending))
        }

        .offset = end + ending.count
    }

    mtd skipSpaces()
    {
        while .offset < .text.count and isXmlSpace(.text[.offset])
        {
            .offset += 1
        }
    }

    mtd readName()->string fail
    {
        let start = .offset
        while .offset < .text.count and not isNameEnd(.text[.offset])
        {
            .offset += 1
        }

        if .offset == start
        {
            fail .syntaxError("a name is missing")
        }

        return .text[start until .offset]
    }

    mtd expectByte(value: u8) fail
    {
        if .offset == .text.count or .text[.offset] != value
        {
            fail .syntaxError(Format.toString("'%' is missing", cast(rune, value)))
        }

        .offset += 1
    }

    mtd closeElement()
    {
        while not .bindings.isEmpty() and .bindings.back().depth == .elements.count
        {
            .bindings.removeBack()
        }

        .elements.removeBack()
    }

    mtd readEndTag() fail
    {
        .offset += 2
        let name = try .readName()
        if .elements.isEmpty() or .elements.back() != name
        {
            fail .syntaxError(Format.toString("</%> does not close the innermost element", name))
        }

        .skipSpaces()
        try .expectByte('>')
        .closeElement()
    }

    mtd readStartTag() fail
    {
        if .elements.isEmpty() and .hasElement
        {
            fail .syntaxError("the document has a second root element")
        }

        if .elements.count == .maxDepth
        {
            fail xmlLimitError("XML document \"%\" exceeds the limit of % nested elements", .source, .maxDepth)
        }

        .offset += 1
        let qualified = try .readName()
        .hasElement = true
        .elements.add(qualified)
        .attributes.clear()

        // Until the whole tag is read, attributes keep their qualified name and encoded value.
        for
        {
            let start = .offset
            .skipSpaces()
            if .offset == .text.count
            {
                fail .syntaxError(Format.toString("the tag <%> is not closed", qualified))
            }

            if .text[.offset] == '>'
            {
                .offset += 1
                break
            }

            if .text[.offset] == '/'
            {
                .offset += 1
                try .expectByte('>')
                .closing = true
                break
            }

            if .offset == start
            {
                fail .syntaxError("a space is missing before an attribute")
            }

            try .readAttribute()
        }

        try .decodeValues()
        try .resolveNamespaces(qualified)
    }

    mtd readAttribute() fail
    {
        let name = try .readName()
        for attribute in .attributes where attribute.name == name
        {
            fail .syntaxError(Format.toString("the attribute % is repeated", name))
        }

        if .attributes.count == MaxElementAttributes
        {
            fail xmlLimitError("XML document \"%\" exceeds the limit of % attributes in one element", .source, MaxElementAttributes)
        }

        .skipSpaces()
        try .expectByte('=')
        .skipSpaces()
        if .offset == .text.count or (.text[.offset] != '"' and .text[.offset] != '\'')
        {
            fail .syntaxError(Format.toString("the value of the attribute % is not quoted", name))
        }

        let quote = .text[.offset]
        .offset += 1
        let start = .offset
        while .offset < .text.count and .text[.offset] != quote and .text[.offset] != '<'
        {
            .offset += 1
        }

        let value = .text[start until .offset]
        try .expectByte(quote)
        .attributes.add({name, "", value})
    }

    // Replaces the values that hold entities by slices of `decoded`.
    mtd decodeValues() fail
    {
        var encodedBytes: u64
        for attribute in .attributes where Utf8.indexOf(attribute.value, '&') != Swag.U64.Max
        {
            encodedBytes += attribute.value.count
        }

        if encodedBytes == 0
        {
            return
        }

        // Decoding never lengthens a value, so the slices taken below stay in place.
        .decoded.clear()
        .decoded.reserve(encodedBytes)
        for ref attribute in .attributes where Utf8.indexOf(attribute.value, '&') != Swag.U64.Max
        {
            let start = .decoded.toString().count
            try .decode(attribute.value, ref .decoded)
            attribute.value     = .decoded.toString()[start to]
            attribute.isDecoded = true
        }
    }

    mtd const entityRune(entity: string)->rune fail
    {
        switch entity
        {
        case "lt":   return '<'
        case "gt":   return '>'
        case "amp":  return '&'
        case "quot": return '"'
        case "apos": return '\''
        }

        if entity.count >= 2 and entity[0] == '#'
        {
            let isHex   = entity[1] == 'x'
            let digits  = entity[isHex ? 2 : 1 to]
            var code    = 0_u32
            var isValid = digits.count != 0
            for digit in digits
            {
                if isHex ? not Latin1.isHexDigit(digit) : not Latin1.isDigit(digit)
                {
                    isValid = false
                    break
                }

                code = Math.min(code * (isHex ? 16 : 10) + Latin1.hexValue(digit), 0x110000_u32)
            }

            if isValid and code != 0 and code < 0x110000 and Utf8.isValidRune(cast(rune, code))
            {
                return cast(rune, code)
            }
        }

        fail .syntaxError(Format.toString("the entity &%; is not defined", entity))
    }

    // Applies the namespace declarations of the tag, then resolves its prefixes.
    mtd resolveNamespaces(qualified: string) fail
    {
        var kept = 0_u64
        for index in .attributes.count
        {
            let attribute = .attributes[index]
            let isDefault = attribute.name == "xmlns"
            if not isDefault and not Utf8.startsWith(attribute.name, "xmlns:")
            {
                .attributes[kept] = attribute
                kept += 1
                continue
            }

            if .bindings.count == MaxNamespaceBindings
            {
                fail xmlLimitError("XML document \"%\" exceeds the limit of % namespace declarations", .source, MaxNamespaceBindings)
            }

            // A name written with entities only lives as long as its element. No format read here
            // has one, so it becomes an unknown namespace.
            let prefix = isDefault ? "" : attribute.name["xmlns:".count to]
            .bindings.add({prefix, attribute.isDecoded ? "&" : attribute.value, .elements.count})
        }

        .attributes.count = kept

        // Some published files forget to declare the prefix of a vendor element. The prefix then
        // stands for its namespace, which no format knows, so the element is ignored.
        let element = splitName(qualified)
        .name  = element.name
        .space = .namespaceOf(element.prefix) orelse element.prefix
        for ref attribute in .attributes
        {
            let split = splitName(attribute.name)
            attribute.name = split.name
            if split.prefix.count
            {
                attribute.space = .namespaceOf(split.prefix) orelse split.prefix
            }
        }
    }
}
