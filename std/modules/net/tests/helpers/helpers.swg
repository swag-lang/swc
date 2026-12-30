#global #[Swag.StrictSafety]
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
    #[Swag.View]
    body:    [..] u8
    length:  u64
    calls:   u32
    proceed: bool
}

impl HttpBodyFixture
{
    mtd const text()->string
        where result from me => cast(string, .body[until .length])
}

struct HttpRequestBodyFixture
{
    body:   String
    offset: u64
    calls:  u32
}

func receiveHttpBody(context: maybe *void, bytes: [..] const u8)->bool
{
    var fixture: maybe *HttpBodyFixture
    #[Swag.Trusted("The HTTP tests pass a live HttpBodyFixture for the duration of each request")]
    {
        fixture = cast(*HttpBodyFixture, unwrap context)
    }

    Swag.require(bytes.count <= fixture.body.count - fixture.length)
    let end = fixture.length + bytes.count
    Slice.copy(fixture.body[fixture.length until end], bytes)
    fixture.length = end
    fixture.calls += 1
    return fixture.proceed
}

func supplyHttpRequestBody(context: maybe *void, buffer: [..] u8)->u64
{
    var fixture: maybe *HttpRequestBodyFixture
    #[Swag.Trusted("The HTTP tests pass a live HttpRequestBodyFixture for the duration of each request")]
    {
        fixture = cast(*HttpRequestBodyFixture, unwrap context)
    }

    let source = cast([..] const u8, fixture.body.toString())[fixture.offset to]
    let count  = Math.min(Math.min(buffer.count, 512), source.count)
    Slice.copy(buffer[until count], source[until count])
    fixture.offset += count
    fixture.calls  += 1
    return count
}
