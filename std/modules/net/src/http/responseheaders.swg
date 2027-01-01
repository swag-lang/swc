#global #[Swag.StrictSafety]
#global internal
#global namespace Http

using Core

const MaxResponseHeaderBytes = 64 * 1024_u64
const MaxLocationBytes       = 4096_u64

enum HeaderLineResult
{
    Accepted
    Malformed
    Overflow
}

// Collects the header lines of a transfer, keeping only those of its final response.
struct ResponseHeaderParser
{
    byteCount: u64
    inHeaders: bool
}

impl ResponseHeaderParser
{
    // Adds one line, with or without its line ending, to the headers of `response`.
    mtd addLine(response: *Response, line: string)->HeaderLineResult
        where ends response.headers
    {
        if line.count > MaxResponseHeaderBytes - .byteCount
        {
            return .Overflow
        }

        .byteCount += line.count
        if Utf8.startsWith(line, "HTTP/")
        {
            // Redirect and informational headers must not leak into the final response.
            response.headers.clear()
            .inHeaders = true
            return .Accepted
        }

        let text = trimLineEnd(line)
        if text.count == 0
        {
            .inHeaders = false
        }

        if not .inHeaders
        {
            return .Accepted
        }

        return addField(response, text) ? .Accepted : .Malformed
    }

    private func trimLineEnd(line: string)->string
    {
        var end = line.count
        while end > 0 and (line[end - 1] == '\r' or line[end - 1] == '\n')
        {
            end -= 1
        }

        return line[until end]
    }

    private func addField(response: *Response, text: string)->bool
    {
        // An obsolete folded line continues the value of the previous header.
        if text[0] == ' ' or text[0] == '\t'
        {
            if response.headers.isEmpty() or hasControlByte(text, true)
            {
                return false
            }

            let value = trimBlanks(text)
            if value.count != 0
            {
                let header = ref response.headers[response.headers.count - 1]
                if not header.value.isEmpty()
                {
                    header.value += " "
                }

                header.value += value
            }

            return true
        }

        let field = splitField(text)
        if not isToken(field.name) or hasControlByte(field.value, true)
        {
            return false
        }

        response.headers.add({name: String.from(field.name), value: String.from(field.value)})
        return true
    }
}

// Publishes the first Location header once all headers are known.
func resolveLocation(response: *Response) fail
    where ends response.location
{
    for header in response.headers where isSameName(header.name.toString(), "location")
    {
        if header.value.count > MaxLocationBytes
        {
            fail Errors.OverflowError{}
        }

        response.location = header.value
        return
    }
}
