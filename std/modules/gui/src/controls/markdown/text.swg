#global #[Swag.StrictSafety]
#global internal
#global namespace Markdown

using Core

// Reads one image from the inline display protocol. Literal '<' characters are escaped by the
// producer; both the view and resource preparation skip those escapes before calling this.
func parseImageTag(text: string)->struct { alt: string, source: string, eat: u64 }
{
    if not Utf8.startsWith(text, "<img>")
    {
        return {alt: "", source: "", eat: 0}
    }

    let altEnd = Utf8.indexOf(text, "</img><src>", 5)
    if altEnd == Swag.U64.Max
    {
        return {alt: "", source: "", eat: 0}
    }

    let sourceEnd = Utf8.indexOf(text, "</src>", altEnd + 11)
    if sourceEnd == Swag.U64.Max
    {
        return {alt: "", source: "", eat: 0}
    }

    return {alt: text[5 until altEnd], source: text[altEnd + 11 until sourceEnd], eat: sourceEnd + 6}
}

// Decodes the character reference starting at `start` into inline markup. CommonMark takes every
// name of HTML5 and any number of at most seven decimal or six hexadecimal digits, each one closed
// by its semicolon. Any other text keeps its `&`.
func decodeEntity(source: string, start: u64)->struct { value: String, eat: u64 }
{
    var result: #returntype
    result.value = "&"
    result.eat   = 1

    let entity = htmlDecodeEntity(source, start)
    if not entity.eat or source[start + entity.eat - 1] != ';'
    {
        return result
    }

    if source[start + 1] == '#'
    {
        // `&#1234567;` and `&#x123456;` are the longest.
        if entity.eat > 10
        {
            return result
        }
    }

    result.value.clear()
    for character in [entity.first, entity.second]
    {
        if character == '<'
        {
            result.value += "<<"
        }
        else if character
        {
            result.value.append(character)
        }
    }

    result.eat = entity.eat
    return result
}

// Escapes document text for the inline markup protocol. Only '<' opens a protocol tag, so a
// literal '<' doubles into '<<' and every other character, '>' included, passes through unchanged.
func richText(text: string, decodeEntities = false)->String
{
    var result: #returntype
    var index = 0_u64
    while index < text.count
    {
        if decodeEntities and text[index] == '&'
        {
            let entity = decodeEntity(text, index)
            result += entity.value
            index  += entity.eat
            continue
        }

        if text[index] == '<'
        {
            result += "<<"
        }
        else
        {
            result += text[index]
        }

        index += 1
    }

    return result
}
