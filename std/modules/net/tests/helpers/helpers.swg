#global internal

using Swag, Core

// Returns the module's test root for test cases stored under cases/<type>.
func testSourceRoot(loc: Swag.SourceCodeLocation = #callerlocation)->String
{
    var directory = Path.directoryName(loc.fileName)
    while directory != null
    {
        if Path.fileName(directory) == "cases"
        {
            return unwrap Path.directoryName(directory)
        }

        directory = Path.directoryName(directory)
    }

    Swag.require(false, "test source is outside cases")
    return ""
}

// The state of the body callbacks that the HTTP cases share.
struct HttpBodyFixture
{
    body:    String
    calls:   u32
    proceed: bool
}

struct HttpRequestBodyFixture
{
    body:   String
    offset: u64
    calls:  u32
}

func receiveHttpBody(context: maybe *void, bytes: [..] const u8)->bool
{
    let fixture = cast(*HttpBodyFixture, unwrap context)
    fixture.body.append(cast(string, bytes))
    fixture.calls += 1
    return fixture.proceed
}

func supplyHttpRequestBody(context: maybe *void, buffer: [..] u8)->u64
{
    let fixture = cast(*HttpRequestBodyFixture, unwrap context)
    let source  = cast([..] const u8, fixture.body.toString())
    let count   = Math.min(Math.min(buffer.count, 512), source.count - fixture.offset)
    Memory.copy(buffer.buffer, source.buffer + fixture.offset, count)
    fixture.offset += count
    fixture.calls  += 1
    return count
}
