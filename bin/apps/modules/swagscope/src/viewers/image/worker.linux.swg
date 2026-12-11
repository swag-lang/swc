#global if #os == Swag.TargetOs.Linux
#global internal
#global namespace Viewers.Picture.Worker

using Core, Pixel

private func readBytes(bytes: [..] u8)->bool
{
    var offset = 0_u64
    while offset < bytes.count
    {
        let count = Linux.read(0, bytes.buffer + offset, bytes.count - offset)
        if count < 0 and Linux.errno() == Linux.EINTR
        {
            continue
        }

        if count <= 0
        {
            return false
        }

        offset += cast(u64, count)
    }

    return true
}

private func writeBytes(bytes: [..] const u8)->bool
{
    var offset = 0_u64
    while offset < bytes.count
    {
        let count = Linux.write(1, bytes.buffer + offset, bytes.count - offset)
        if count < 0 and Linux.errno() == Linux.EINTR
        {
            continue
        }

        if count <= 0
        {
            return false
        }

        offset += cast(u64, count)
    }

    return true
}

private func readValue!{T}(value: *T)->bool        => readBytes(Swag.makeSlice(cast([*] u8, value), #sizeof(T)))
private func writeValue!{T}(value: *const T)->bool => writeBytes(Swag.makeSlice(cast([*] const u8, value), #sizeof(T)))

private func sendHeader(kind: MessageKind, jobId, size: u32)->bool
{
    let header = Header{kind: cast(u16, kind), jobId: jobId, size: size}
    return writeValue(ref header)
}

private func sendFailure(jobId: u32, failure: Failure)->ExitStatus
{
    let code = cast(u32, failure)
    return sendHeader(.Failure, jobId, cast(u32, #sizeof(u32))) and writeValue(ref code) ? .Completed : .Transport
}

private func receiveSource(jobId: u32, encoded: [..] u8)->ExitStatus
{
    var offset = 0_u64
    while offset < encoded.count
    {
        let size  = cast(u32, Math.min(encoded.count - offset, cast(u64, MaxRangeBytes)))
        let range = SourceRange{offset: offset, size: size}
        if not sendHeader(.ReadRange, jobId, cast(u32, #sizeof(SourceRange))) or not writeValue(ref range)
        {
            return .Transport
        }

        var reply: Header
        if not readValue(ref reply) or
           not reply.matches(.SourceBytes, jobId, size) or
           not readBytes(encoded[offset until offset + size])
        {
            return .Protocol
        }

        offset += size
    }

    return .Completed
}

private func sendRaster(jobId: u32, image: *const Image)->ExitStatus
{
    let width  = cast(u32, image.width)
    let height = cast(u32, image.height)
    let stride = width * 4
    let size   = cast(u64, stride) * height
    if image.pixelFormat != .RGBA8 or
       width == 0 or
       height == 0 or
       width > MaxSide or
       height > MaxSide or
       size > MaxRasterBytes or
       stride != image.rowStride or
       size != image.byteCount or
       image.pixels.count != size
    {
        return sendFailure(jobId, .Decode)
    }

    let raster = Raster{width, height, stride}
    if not sendHeader(.Raster, jobId, cast(u32, #sizeof(Raster) + size)) or not writeValue(ref raster)
    {
        return .Transport
    }

    // Pixel stores the bottom row first. The wire image always starts with the top row.
    let pixels = image.pixels.toSlice()
    for row in height
    {
        let start = cast(u64, height - 1 - row) * stride
        if not writeBytes(pixels[start until start + stride])
        {
            return .Transport
        }
    }

    return .Completed
}

// Runs one request without a window or path. The host can only send bytes after Ready confirms
// the descriptor and OS security checks. A failure to arm the sandbox permits no decode.
func runLinuxWorker()->ExitStatus
{
    if not enterLinuxSandbox()
    {
        return .Unavailable
    }

    if not sendHeader(.Ready, 0, 0)
    {
        return .Transport
    }

    var header:  Header
    var request: Request
    if not readValue(ref header) or
       header.jobId == 0 or
       not header.matches(.Decode, header.jobId, cast(u32, #sizeof(Request))) or
       not readValue(ref request)
    {
        return .Protocol
    }

    if request.sourceSize == 0 or
       request.sourceSize > MaxInputBytes or
       request.maxWidth == 0 or
       request.maxWidth > MaxSide or
       request.maxHeight == 0 or
       request.maxHeight > MaxSide
    {
        return sendFailure(header.jobId, .Limit)
    }

    var encoded: Array!{u8}
    encoded.resize(request.sourceSize)
    let received = receiveSource(header.jobId, encoded.toSlice())
    if received != .Completed
    {
        return received
    }

    var format = ImageFormat{name: "", extensions: ""}
    let bytes  = encoded.toSlice()
    if bytes.count < 14 or
       Memory.compare(bytes.buffer, "qoif".buffer, 4) != 0 or
       not Image.tryDetectFormat(bytes, ref format) or
       format.extensions != ".qoi"
    {
        return sendFailure(header.jobId, .UnsupportedFormat)
    }

    let width  = Math.make32(bytes[4], bytes[5], bytes[6], bytes[7])
    let height = Math.make32(bytes[8], bytes[9], bytes[10], bytes[11])
    if width == 0 or height == 0 or width > request.maxWidth or height > request.maxHeight
    {
        return sendFailure(header.jobId, .Limit)
    }

    let pixels  = cast(u64, width) * height
    let options = DecodeOptions{decodeMetadata: false, maxInputBytes: MaxInputBytes, maxPixels: pixels, maxDecodedBytes: pixels * 4}
    var image   = #move catch Image.decode("worker.qoi", bytes, options)
    {
        return sendFailure(header.jobId, .Decode)
    }

    if not image.isValid() or image.width != width or image.height != height
    {
        return sendFailure(header.jobId, .Decode)
    }

    image.convertTo(.RGBA8)
    return sendRaster(header.jobId, ref image)
}

// Also called by the native integration test's early entry point.
func dispatchLinuxWorkerArgument()
{
    if not Env.hasArgument(Argument)
    {
        return
    }

    let arguments = Env.arguments()
    if arguments.count != 2 or arguments[1] != Argument
    {
        exitLinuxWorker(.Protocol)
        return
    }

    exitLinuxWorker(runLinuxWorker())
}
