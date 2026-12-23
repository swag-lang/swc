#global internal
#global namespace Viewers.Package

using Core

// Appends package text as HTML without allowing source content to introduce markup.
func appendHtmlEscaped(result: *String, source: string)
{
    var plain = 0_u64
    for value, at in cast([..] const u8, source)
    {
        var entity: string
        switch value
        {
        case '&': entity = "&amp;"
        case '<': entity = "&lt;"
        case '>': entity = "&gt;"
        case '"': entity = "&quot;"
        default:  continue
        }

        deref result += source[plain until at]
        deref result += entity
        plain        = at + 1
    }

    deref result += source[plain to]
}
