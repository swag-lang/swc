#global namespace Collada

using Core, Core.Math, Prism.Usd

// An element index that names no element.
const NoElement = Swag.U32.Max

// Elements of one document.
private const MinElements = 4_u64 * 1024 * 1024
private func maxElements()->u64 => hostLimit(MinElements, 128)

// Nodes nested deeper than this are refused: poses are computed by walking the hierarchy.
const MaxHierarchyDepth = 1024_u32

// Numbers or faces read between two checks for cancellation: one list can hold millions.
const CancellationBatch = 65536_u64

// Elements nested in one document: the deepest node, with the elements above and inside it.
private const MaxElementDepth = MaxHierarchyDepth + 16

func nodeDepthError()->Errors.OverflowError
    => limitError("COLLADA nodes are nested deeper than the limit of %", MaxHierarchyDepth)

// A text of the document: a part of its bytes, or of the texts that had entities to decode.
private struct TextSpan
{
    start:     u64
    count:     u64
    isDecoded: bool
}

private struct ElementEntry
{
    name:           string     // Name without its prefix.
    parent:         u32 = NoElement
    firstChild:     u32 = NoElement
    lastChild:      u32 = NoElement
    nextSibling:    u32 = NoElement
    firstAttribute: u32
    attributeCount: u32
    text:           TextSpan     // Character data directly in the element.
}

private struct AttributeEntry
{
    name:  string
    value: TextSpan
}

// The elements of a COLLADA document, which refer to each other in any order.
//
// Elements are indices, the root being zero. Names are compared without their namespace: a document
// has one, and what other ones add is in `extra` elements.
#[Swag.NoCopy]
struct Document
{
    private
    {
        text:       string = ""     // The whole document, which outlives this.
        decoded:    String          // Texts that had entities, one after the other.
        elements:   Array!{ElementEntry}
        attributes: Array!{AttributeEntry}
        ids:        HashTable!{string, u32}     // First element with each `id`.
    }

    // Values that replace the text of an element while an animation is sampled.
    overrides: HashTable!{u32, Array!{f32}}
}

impl Document
{
    // Reads `text`, which must outlive the document.
    mtd read(text: [..] const u8) fail
        where .text keeps text
        where ends .attributes
        where ends .elements
    {
        var reader = try XmlReader.open(text, "COLLADA")
        reader.keepsText = true
        reader.maxDepth  = MaxElementDepth
        .text = cast(string, text)
        var open:      Array!{u32}
        var nodeDepth: u32     // Open `node` elements, checked here so that their limit is the one named.
        for
        {
            let event = try reader.next()
            if not open.isEmpty() and not reader.texts.isEmpty()
            {
                try .addText(open.back(), ref reader)
            }

            switch event
            {
            case .Start:
                if .elements.count == maxElements()
                {
                    fail limitError("COLLADA document exceeds the limit of % elements", maxElements())
                }

                if .elements.count % 65536 == 0
                {
                    try checkImportCancellation("COLLADA")
                }

                if reader.name == "node"
                {
                    if nodeDepth == MaxHierarchyDepth
                    {
                        fail nodeDepthError()
                    }

                    nodeDepth += 1
                }

                open.add(.addElement(ref reader, open.isEmpty() ? NoElement : open.back()))

            case .End:
                if .elements[open.popBack()].name == "node"
                {
                    nodeDepth -= 1
                }

            case .Finished:
                .indexIds()
                return
            }
        }
    }

    private mtd addElement(reader: *const XmlReader, parent: u32)->u32
    {
        let index = cast(u32, .elements.count)
        var entry = ElementEntry{name: reader.name, parent: parent, firstAttribute: cast(u32, .attributes.count)}

        // Those of other namespaces mean nothing here.
        for attribute in reader.attributes where attribute.space.count == 0
        {
            .attributes.add({attribute.name, .spanOf(attribute.value)})
            entry.attributeCount += 1
        }

        .elements.add(entry)
        if parent != NoElement
        {
            let last = .elements[parent].lastChild
            if last == NoElement
            {
                .elements[parent].firstChild = index
            }
            else
            {
                .elements[last].nextSibling = index
            }

            .elements[parent].lastChild = index
        }

        return index
    }

    // Finds the identifiers once every decoded text has its final place.
    private mtd indexIds()
    {
        for entry, index in .elements
        {
            for number in entry.firstAttribute until entry.firstAttribute + entry.attributeCount where .attributes[number].name == "id"
            {
                let id = .textOf(.attributes[number].value)
                if not .ids.contains(id)
                {
                    .ids.add(id, cast(u32, index))
                }
            }
        }
    }

    // Returns where `value` is, once copied when it is not in the document itself.
    private mtd spanOf(value: string)->TextSpan
    {
        let first = cast(u64, .text.buffer)
        let start = cast(u64, value.buffer)
        if value.count == 0
        {
            return {}
        }

        if start >= first and start < first + .text.count
        {
            return {start - first, value.count}
        }

        let result = TextSpan{.decoded.count, value.count, true}
        .decoded += value
        return result
    }

    // Adds the text that `reader` passed to that of `element`. Only the parts that comments and entities
    // separate are joined: what holds data has no child element.
    private mtd addText(element: u32, reader: *const XmlReader) fail
    {
        for part in reader.texts
        {
            if not part.isEncoded and isBlank(part.value)
            {
                continue
            }

            let text = ref .elements[element].text
            if text.count == 0 and not part.isEncoded
            {
                deref text = .spanOf(part.value)
                continue
            }

            // Decoded texts are in one place, so what the document holds is copied behind them.
            var start = .decoded.count
            if not text.isDecoded
            {
                .decoded += .textOf(deref text)
            }
            else if text.start + text.count == .decoded.count
            {
                start = text.start
            }
            else
            {
                return
            }

            if part.isEncoded
            {
                try reader.decode(part.value, ref .decoded)
            }
            else
            {
                .decoded += part.value
            }

            deref text = {start, .decoded.count - start, true}
        }
    }

    private mtd const textOf(span: TextSpan)->string
    {
        return (span.isDecoded ? .decoded.toString() : .text)[span.start until span.start + span.count]
    }

    mtd const root()->u32 => 0

    mtd const count()->u64 => .elements.count

    // What follows reads nothing from `NoElement`, so that a path of names needs no test.
    mtd const name(element: u32)->string => element == NoElement ? "" : .elements[element].name
    mtd const parent(element: u32)->u32  => element == NoElement ? NoElement : .elements[element].parent

    // Returns the text of `element` without the blanks around it.
    mtd const content(element: u32)->string
    {
        if element == NoElement
        {
            return ""
        }

        var result = .textOf(.elements[element].text)
        while result.count and isBlankByte(result[0])
        {
            result = result[1 to]
        }

        while result.count and isBlankByte(result[result.count - 1])
        {
            result = result[until result.count - 1]
        }

        return result
    }

    // Returns the first child of `element` named `name`, or `NoElement`.
    mtd const child(element: u32, name: string)->u32
    {
        return element == NoElement ? NoElement : .firstNamed(.elements[element].firstChild, name)
    }

    // Returns the element named `name` after `element` under the same parent, or `NoElement`.
    mtd const next(element: u32, name: string)->u32 => element == NoElement ? NoElement : .firstNamed(.elements[element].nextSibling, name)

    private mtd const firstNamed(first: u32, name: string)->u32
    {
        var result = first
        while result != NoElement and .elements[result].name != name
        {
            result = .elements[result].nextSibling
        }

        return result
    }

    // Returns the children of `element`, those named `name` when there is one.
    mtd const children(element: u32, name: string = "")->Array!{u32}
    {
        var result: #returntype
        var current = element == NoElement ? NoElement : .elements[element].firstChild
        while current != NoElement
        {
            if name.count == 0 or .elements[current].name == name
            {
                result.add(current)
            }

            current = .elements[current].nextSibling
        }

        return result
    }

    // Returns the value of an attribute of `element`, empty when it has none.
    mtd const attribute(element: u32, name: string)->string
    {
        if element == NoElement
        {
            return ""
        }

        let entry = ref .elements[element]
        for index in entry.firstAttribute until entry.firstAttribute + entry.attributeCount where .attributes[index].name == name
        {
            return .textOf(.attributes[index].value)
        }

        return ""
    }

    // Returns the name that a scene shows for `element`.
    mtd const label(element: u32)->string
    {
        let name = .attribute(element, "name")
        return name.count ? name : .attribute(element, "id")
    }

    // Returns the element that `url` names in this document, or `NoElement`.
    mtd const find(url: string)->u32
    {
        let id = Utf8.startsWith(url, "#") ? url[1 to] : url
        if let known = .ids.tryFind(id)
        {
            return known.value
        }

        return NoElement
    }

    // Returns the element that the attribute `name` of `element` refers to, when it is a `kind`.
    mtd const target(element: u32, name, kind: string)->u32
    {
        let result = .find(.attribute(element, name))
        return result != NoElement and .elements[result].name == kind ? result : NoElement
    }

    // Returns the first element under `element`, itself excluded, whose `sid` is `sid`, going down
    // level by level as the address syntax of COLLADA says.
    mtd const findSid(element: u32, sid: string)->u32
    {
        var level = .children(element)
        while not level.isEmpty()
        {
            var below: Array!{u32}
            for child in level
            {
                if .attribute(child, "sid") == sid
                {
                    return child
                }

                var inner = .elements[child].firstChild
                while inner != NoElement
                {
                    below.add(inner)
                    inner = .elements[inner].nextSibling
                }
            }

            level = #move below
        }

        return NoElement
    }

    // Returns the numbers in the text of `element`, or those an animation gives it.
    mtd const floats(element: u32)->Array!{f32} fail
    {
        if let given = .overrides.tryFind(element)
        {
            return given.value
        }

        var result: #returntype
        let text   = .content(element)
        var offset = 0_u64
        for
        {
            while offset < text.count and isBlankByte(text[offset])
            {
                offset += 1
            }

            if offset == text.count
            {
                return result
            }

            if result.count % CancellationBatch == CancellationBatch - 1
            {
                try checkImportCancellation("COLLADA")
            }

            let plain = plainF32(text, offset)
            if plain.end and (plain.end == text.count or isBlankByte(text[plain.end]))
            {
                result.add(plain.value)
                offset = plain.end
                continue
            }

            let word = wordAt(text, offset)
            offset += word.count

            // The lists of the schema spell these three, which no vertex can hold.
            if word == "INF" or word == "-INF" or word == "NaN"
            {
                result.add(0)
                continue
            }

            // Some exporters write numbers with the decimal comma of their language.
            var spelled = String.from(word)
            spelled.replace(",", ".")
            let value = catch StrConv.toF32(spelled.toString())
            {
                fail invalidError("COLLADA element <%> has the malformed number \"%\"", .elements[element].name, shown(word))
            }

            result.add(Math.isFinite(value) ? value : 0)
        }
    }

    // Returns the first number of `element`, or `fallback` when it is `NoElement` or empty.
    mtd const number(element: u32, fallback: f32)->f32 fail
    {
        if element == NoElement
        {
            return fallback
        }

        let values = try .floats(element)
        return values.isEmpty() ? fallback : values[0]
    }

    // Adds the integers in the text of `element` to `result`.
    mtd const readIntegers(element: u32, result: *Array!{s32}) fail
        where ends result
    {
        let text   = .content(element)
        var offset = 0_u64
        for
        {
            while offset < text.count and isBlankByte(text[offset])
            {
                offset += 1
            }

            if offset == text.count
            {
                return
            }

            if result.count % CancellationBatch == CancellationBatch - 1
            {
                try checkImportCancellation("COLLADA")
            }

            let plain = plainInteger(text, offset)
            if plain.end == 0 or
               (plain.end != text.count and not isBlankByte(text[plain.end])) or
               plain.value < Swag.S32.Min or
               plain.value > Swag.S32.Max
            {
                fail invalidError("COLLADA element <%> has the malformed integer \"%\"", .elements[element].name, shown(wordAt(text, offset)))
            }

            result.add(cast(s32, plain.value))
            offset = plain.end
        }
    }

    // Returns the words in the text of `element`.
    mtd const words(element: u32)->Array!{string}
    {
        var result: #returntype
        let text   = .content(element)
        var offset = 0_u64
        while offset < text.count
        {
            if isBlankByte(text[offset])
            {
                offset += 1
                continue
            }

            let word = wordAt(text, offset)
            result.add(word)
            offset += word.count
        }

        return result
    }

    // Returns the unsigned number in an attribute of `element`, or `fallback` when it has none.
    mtd const count(element: u32, name: string, fallback: u32)->u32 fail
    {
        let text = .attribute(element, name)
        if text.count == 0
        {
            return fallback
        }

        return catch StrConv.toU32(text)
        {
            fail invalidError("COLLADA element <%> has the malformed attribute %=\"%\"", .elements[element].name, name, shown(text))
        }
    }
}

private func isBlankByte(value: u8)->bool => value == ' ' or value == '\n' or value == '\r' or value == '\t'

private func isBlank(text: string)->bool
{
    for value in text where not isBlankByte(value)
    {
        return false
    }

    return true
}

private func wordAt(text: string, start: u64)->string
{
    var end = start
    while end < text.count and not isBlankByte(text[end])
    {
        end += 1
    }

    return text[start until end]
}

// Returns what an error message shows of a text of the file.
func shown(text: string)->String
{
    const MaxShown = 64_u64
    if text.count <= MaxShown
    {
        return text
    }

    var end = MaxShown
    while text[end] & 0xC0 == 0x80
    {
        end -= 1
    }

    return Format.toString("%...", text[until end])
}
