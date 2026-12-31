#global if #os == Swag.TargetOs.Linux
#global #[Swag.StrictSafety]
#global internal
#global namespace Http

using Core

enum TransferFailure
{
    None
    Overflow            // The headers or the body exceed their limit.
    MalformedHeader     // A response header line is invalid.
    Cancelled           // The body handler asked to stop.
    BodyRead            // The body reader broke its declared length.
    Aborted             // The caller cancelled the request.
}

// The state of one transfer, which libcurl hands back to each callback.
struct Transfer
{
    #[Swag.View]
    options:              *const RequestOptions
    response:             Response
    headerParser:         ResponseHeaderParser
    bodyBytes:            u64
    requestBodyRemaining: u64
    failure:              TransferFailure
    #[Swag.View]
    request:       *const TransferHandle
    method:        Method
    followsBySelf: bool     // The caller follows redirects, and has no use for their bodies.
}

func sendChunk(transfer: *Transfer, bytes: [..] u8)->u64
{
    let requested = Math.min(bytes.count, transfer.requestBodyRemaining)
    if requested == 0
    {
        return 0
    }

    let reader = unwrap transfer.options.bodyReader
    var read: u64
    #[Swag.Trusted("The request supplies the callback with its own context")]
    {
        read = reader(transfer.options.requestContext, bytes[until requested])
    }
    if read == 0 or read > requested
    {
        transfer.failure = .BodyRead
        return Curl.CURL_READFUNC_ABORT
    }

    transfer.requestBodyRemaining -= read
    return read
}

func receiveChunk(transfer: *Transfer, bytes: [..] const u8)->u64
    where ends transfer.response.body
{
    let options = transfer.options
    let length  = bytes.count
    if length > options.maxBodyBytes - transfer.bodyBytes
    {
        transfer.failure = .Overflow
        return 0
    }

    if transfer.followsBySelf
    {
        if isFollowedRedirect(transfer.request.status(),
                              ref transfer.response,
                              transfer.method,
                              options.bodyReader != null)
        {
            return length
        }
    }

    transfer.bodyBytes += length
    if not options.bodyHandler
    {
        transfer.response.body.add(bytes)
    }
    else
    {
        var shouldContinue: bool
        #[Swag.Trusted("The request supplies the callback with its own context")]
        {
            shouldContinue = options.bodyHandler(options.bodyContext, bytes)
        }

        if not shouldContinue
        {
            transfer.failure = .Cancelled
            return 0
        }
    }

    return length
}

func receiveLine(transfer: *Transfer, bytes: [..] const u8)->u64
    where ends transfer.response.headers
{
    switch transfer.headerParser.addLine(ref transfer.response, cast(string, bytes))
    {
    case .Accepted:
        return bytes.count

    case .Malformed:
        transfer.failure = .MalformedHeader
        return 0

    case .Overflow:
        transfer.failure = .Overflow
        return 0
    }
}
