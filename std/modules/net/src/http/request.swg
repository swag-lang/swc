#global #[Swag.StrictSafety]
#global export
#global namespace Http

using Core

// One HTTP request header; both strings are borrowed for the duration of the request.
struct Header
{
    public
    {
        name:  string     // HTTP token field name using ASCII letters, digits, and permitted punctuation.
        value: string     // Field value without control characters.
    }
}

// Receives one response-body chunk and returns whether the transfer should continue.
alias BodyHandler = func(context: maybe *void, bytes: [..] const u8)->bool

// Fills part or all of a request-body chunk and returns its byte count; zero signals end of input.
alias BodyReader = func(context: maybe *void, buffer: [..] u8)->u64

// The method of a request sent through an [[Net.Http.Client]].
enum Method
{
    Get         // Reads a resource.
    Head        // Reads the headers of a resource, without its body.
    Post        // Sends data to be processed.
    Put         // Stores data at the target.
    Patch       // Changes part of a resource.
    Delete      // Removes a resource.
    Options     // Asks what the target supports.
}

// Reports a request stopped by its [[Net.Http.Cancellation]].
struct CancelledError
{
    public using base: Swag.BaseError     // Embedded base state.
}

// A request to stop transfers, which another thread can raise while they run.
//
// One value can be shared by several requests, such as all those of a page. It cannot be lowered
// once raised. Linux notices it during a transfer, within about a second when nothing moves.
// Windows checks it between native calls, so a call that waits ends at its timeout first.
#[Swag.NoCopy]
struct Cancellation
{
    internal flag: Swag.AtomicFlag
}

impl Cancellation
{
    // Stops the requests that use this value, now and later. Safe from any thread.
    mtd cancel()
    {
        .flag.raise()
    }

    // Returns whether [[Net.Http.Cancellation.cancel]] was called.
    mtd const isCancelled()->bool => .flag.isRaised()
}

// Limits, headers, and optional body streaming callbacks for a synchronous HTTP request.
struct RequestOptions
{
    public
    {
        headers:           Array!{Header}               // Request headers, whose strings are borrowed for the call.
        userAgent:         string = "Swag Net"          // User-Agent sent to the server.
        timeoutMs:         u32    = 15_000              // Timeout in milliseconds: per phase on Windows, whole transfer on Linux.
        maxBodyBytes:      u64    = 4 * 1024 * 1024     // Maximum response body size in bytes.
        maxRedirects:      u8                           // Maximum GET redirects to follow; zero returns the redirect response.
        bodyHandler:       maybe BodyHandler            // Receives chunks instead of storing the body when supplied.
        bodyContext:       maybe *void                  // Borrowed state passed to `bodyHandler` for this call.
        requestBodyLength: u64                          // Exact number of bytes the request body reader will produce.
        bodyReader:        maybe BodyReader             // Supplies request chunks when sending a streamed body.
        requestContext:    maybe *void                  // Borrowed state passed to `bodyReader` for this call.
        decompress:        bool                         // Asks for a compressed body and delivers its content; excludes `bodyHandler`.
        #[Swag.View]
        cancellation: maybe *Cancellation               // Borrowed request to stop, checked during this call.
    }
}

// Options accepted by [[Net.Http.get]].
alias GetOptions = RequestOptions

// Options accepted by [[Net.Http.post]].
alias PostOptions = RequestOptions

// One response header; duplicate names and their received order are preserved.
struct ResponseHeader
{
    public
    {
        name:  String     // Header field name as returned by the peer.
        value: String     // Header field value with surrounding whitespace removed.
    }
}

// An HTTP response whose body and header values are owned by the value.
struct Response
{
    public
    {
        status:   u32            // HTTP status code, including non-success responses.
        body:     Array!{u8}     // Response body bytes.
        location: String         // First Location header value; empty when the response has none.
        headers:  Array!{ResponseHeader}     // Response headers in received order, including duplicate names.
    }
}
