#global #[Swag.StrictSafety]
#global public

using Core, Core.Errors

// Receives the bytes written so far and the expected total, zero when it is unknown.
alias DownloadProgress = func||(received: u64, total: u64)

// The limits of [[Net.downloadAsset]].
struct DownloadOptions
{
    public
    {
        maxBytes:        u64 = 1024 * 1024 * 1024     // Largest file accepted.
        timeoutMs:       u32 = 30 * 60 * 1000         // Timeout, see [[Net.Http.get]]: the whole transfer on Linux.
        allowUnverified: bool     // Accepts a file for which the release gives no digest.
        progress:        maybe DownloadProgress       // Called on the calling thread as bytes arrive.
        #[Swag.View]
        cancellation: maybe *Http.Cancellation        // Borrowed request to stop.
    }
}

// What the body handler of a download keeps between two chunks.
private struct DownloadState
{
    file:     File.FileStream
    hash:     Hash.Sha256
    received: u64
    total:    u64
    progress: maybe DownloadProgress
    failure:  Swag.Error     // Why a chunk could not be written.
}

// Downloads `asset` to the file `destination`, and checks it against its size and digest.
//
// The bytes go to a temporary file next to `destination`, which replaces it only once every check
// passed: a failure leaves no new file. A file without a digest is refused unless
// `options.allowUnverified` is set. A wrong size or digest fails with
// [[Core.Errors.InvalidFormatError]], and a refusal of the server with [[Net.NetworkError]], its
// code being the HTTP status.
//
// The digest comes from the release source: it detects a damaged download, not a source that
// publishes a wrong file. The call blocks: run it away from a user interface thread.
//
// ```swag
// let asset = unwrap Net.findAsset(status.release, func(name) => Utf8.endsWith(name, ".zip"))
// try Net.downloadAsset(asset, "update.zip")
// ```
func downloadAsset(asset: *const ReleaseAsset, destination: string, options: DownloadOptions = {}) fail
    where ends any Http.Cancellation
{
    if not destination.count or not asset.url.count
    {
        fail BadParameterError{"a download needs a source and a destination"}
    }

    if asset.sha256.isEmpty() and not options.allowUnverified
    {
        fail InvalidFormatError{"the release gives no digest for this file"}
    }

    if asset.size > options.maxBytes
    {
        fail InvalidFormatError{"the file is larger than accepted"}
    }

    var staged = File.stage(destination)
    var state: DownloadState
    state.file     = try File.open(staged.path.toString(), .CreateNew, .Write, .Zero)
    state.total    = asset.size
    state.progress = options.progress

    // The staged file cannot be deleted while it is open.
    defer state.file.close()

    var request: Http.RequestOptions
    request.timeoutMs    = options.timeoutMs
    request.maxRedirects = 5
    request.cancellation = options.cancellation
    request.bodyHandler  = ref writeDownload
    request.bodyContext  = ref state

    // The page that explains a refusal can be longer than a small file.
    request.maxBodyBytes = asset.size ? Math.max(asset.size, 64 * 1024) : options.maxBytes
    request.headers.add({name: "Accept", value: "application/octet-stream"})

    var client:  Http.Client
    var failure: Swag.Error
    var status:  u32
    catch
    {
        let answer = try client.request(asset.url.toString(), options: request)
        status = answer.response.status
    } into failure

    try state.failure.raise()
    try failure.raise()
    if status != 200
    {
        fail NetworkError{"the download was refused", code: cast(s32, status)}
    }

    if asset.size and state.received != asset.size
    {
        fail InvalidFormatError{"the file does not have the announced size"}
    }

    if not asset.sha256.isEmpty()
    {
        let digest = hexadecimal(state.hash.finalize())
        if Latin1.compare(digest.toString(), asset.sha256.toString(), ignoreCase: true)
        {
            fail InvalidFormatError{"the file does not match its digest"}
        }
    }

    state.file.close()
    try staged.commit()
}

private func writeDownload(context: maybe *void, bytes: [..] const u8)->bool
{
    #[Swag.Trusted("'downloadAsset' alone gives this handler, with the address of its state, which lasts for the request")]
    {
        return storeChunk(cast(*DownloadState, unwrap context), bytes)
    }
}

// Writes and hashes one chunk, and returns false when the disk refuses it.
private func storeChunk(state: *DownloadState, bytes: [..] const u8)->bool
{
    catch state.file.writeAll(bytes) into state.failure
    if not state.failure.isEmpty()
    {
        return false
    }

    state.hash.update(bytes)
    state.received += bytes.count
    if let progress = state.progress
    {
        progress(state.received, state.total)
    }

    return true
}

private func hexadecimal(digest: Hash.Sha256.Digest)->String
{
    const Digits = "0123456789abcdef"
    var result: #returntype
    result.reserve(65)

    // The digest is eight words, each written from its most significant digit.
    for word in digest
    {
        for index in 8_u32
        {
            result += Digits[(word >> (28 - 4 * index)) & 0xF]
        }
    }

    return result
}
