#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Package

using Core

// Appends package text as HTML without allowing source content to introduce markup.
func appendHtmlEscaped(result: *String, source: string)
    where ends result.buffer
{
    // Most text needs no escape at all, so what lies between two escapes is copied whole.
    var copied = 0_u64
    for value, index in source
    {
        var escape: string = ""
        switch value
        {
        case '&': escape = "&amp;"
        case '<': escape = "&lt;"
        case '>': escape = "&gt;"
        case '"': escape = "&quot;"
        default:  continue
        }

        deref result += source[copied until index]
        deref result += escape
        copied       = index + 1
    }

    deref result += source[copied to]
}
