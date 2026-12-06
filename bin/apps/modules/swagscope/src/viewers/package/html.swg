#global internal
#global namespace Viewers.Package

using Core

// Appends package text as HTML without allowing source content to introduce markup.
func appendHtmlEscaped(result: *String, source: string)
{
    for value in source
    {
        switch value
        {
        case '&': deref result += "&amp;"
        case '<': deref result += "&lt;"
        case '>': deref result += "&gt;"
        case '"': deref result += "&quot;"
        default:  deref result += value
        }
    }
}
