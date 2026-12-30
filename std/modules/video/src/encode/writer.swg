//! Format: Format-neutral video encoder registry and writer.
//! Supported: Extension-based encoder selection, streamed frame submission, finalization, and sink patching.
//! Not supported: This file does not write a concrete video or container format.
//! Role: This file owns encoder registration and the public writer that delegates to concrete format subfolders.
//
#global public

using Core, Core.Errors, Pixel

// One registered encoder: the format it writes, and the type that writes it.
internal struct EncoderDesc
{
    format: StreamFormat
    type:   *const Swag.TypeInfoStruct
}

// The default catalogue becomes reachable only through extension-based operations.
#[Swag.Compiler]
private func builtinEncoderFormat!{T}()->StreamFormat
{
    var codec: T
    return codec.IEncoder.format()
}

#[Swag.Macro]
private func builtinEncoder!{T}()->EncoderDesc =>
{#run builtinEncoderFormat!{T}(), #typeof(T)}

private const BuiltinEncoders = [
    builtinEncoder!{Y4m.Encoder}(),
    builtinEncoder!{Avi.Encoder}(),
    builtinEncoder!{Mp4.Encoder}()]

// Encodes one video format, one frame at a time, into a byte sink.
//
// An encoder instance is created per [[Video.Writer]] and keeps whatever state its format
// needs between frames, including the scratch storage of one frame. It never accumulates the
// encoded stream: everything it produces goes to the [[Core.ByteSink]] it is handed, so writing
// a long video costs the memory of one frame.
//
// `begin`, `addFrame` and `end` are called in that order, with `begin` and `end` each called once.
// A format whose header needs a value known only at the end — a frame count, a total size,
// an index — writes it in `end`, either as a trailer, or by reserving the field in the header and
// rewriting it with [[Core.ByteSink.patch]] once the last frame is written.
interface IEncoder
{
    // Describes the format this encoder writes.
    //
    // The registry stores the result once, at registration, and derives extension matching
    // from it. It is called on an encoder with no instance behind it, so it must return a
    // constant and must not read the encoder's own state.
    mtd format()->StreamFormat

    // Writes the stream header for a stream of the geometry and rate `info` describes.
    //
    // `info.frameCount` is zero here: a writer accepts frames until it is ended, so the count
    // is not known when the header is written.
    //
    // `options` is `null` for defaults, or points to the encoder-specific options structure —
    // [[Avi.EncodeOptions]] for AVI. A format with nothing to configure ignores it.
    mtd begin(sink: *ByteSink, info: StreamInfo, options: maybe any) fail
        where ends me
        where me apart from sink, options
        where ends any ConcatBuffer
        where ends sink
        where sink apart from me, options

    // Encodes one frame and appends it to the stream.
    //
    // The writer has already checked that the image is valid and has the geometry the stream was
    // opened with. Fail for what only the format knows, such as a pixel format it cannot encode.
    mtd addFrame(sink: *ByteSink, image: Image) fail
        where ends me
        where me apart from sink, image
        where lends me
        where ends any ConcatBuffer
        where ends sink
        where sink apart from me, image
        where lends sink
        where waits

    // Finishes the stream, writing whatever trailer the format needs.
    mtd end(sink: *ByteSink) fail
        where ends me
        where me apart from sink
        where ends any ConcatBuffer
        where ends sink
        where sink apart from me
}

// Encodes frames into a video stream without holding the stream in memory.
//
// A writer owns its sink and its encoder instance. Frames are appended in playback order and
// must all have the geometry the writer was created with; [[Video.Writer.end]] finishes the
// stream and is what decides whether it is complete, so its failure must be handled rather
// than left to destruction. A failed frame submission ends the writer because a format may
// have updated its index before the sink reports the write failure.
#[Swag.NoCopy]
struct Writer
{
    internal
    {
        sink:              ByteSink           // Bytes of the encoded stream.
        info:              StreamInfo         // Geometry and rate the stream was opened with.
        format:            StreamFormat       // Format claimed by the selected encoder.
        encoder:           maybe IEncoder     // Encoder instance owned by this writer.
        encoderType:       maybe *const Swag.TypeInfoStruct     // Concrete encoder type, used to release it.
        frames:            u64                // Number of frames appended so far.
        isEnded:           bool               // Whether finalization was attempted and frame writes stopped.
        isFinalized:       bool               // Whether encoder finalization and sink close both succeeded.
        finalizationError: Swag.Error         // Error from the failed finalization attempt, when present.
    }
}

impl Writer
{
    internal var encoders: SharedList!{EncoderDesc}

    // Registers an encoder type unless it is already present.
    //
    // `T` must implement [[Video.IEncoder]]. Registration stores its format and its type;
    // instances are created on demand, one per open writer.
    func registerEncoder!{T}()
    {
        #assert(Reflection.hasInterface(#typeof(T), IEncoder))

        registerEncoderImplementation(#typeof(T), Swag.makeInterface(null, #typeof(T), IEncoder))
    }

    // Non-generic bridge used by registerEncoder after its body is instantiated in the caller's
    // module. The registry itself remains module-internal.
    #[Swag.NoDoc]
    func registerEncoderImplementation(type: *const Swag.TypeInfoStruct, itf: IEncoder)
        where encoders keeps itf
    {
        for codec in BuiltinEncoders where codec.type == type
        {
            return
        }

        encoders.addOnce({itf.format(), type}, func|type|(encoder) => encoder.type == type)
    }

    // Returns the format written by each registered encoder, in registration order.
    //
    // The result is owned by the caller and is a snapshot: registering another encoder
    // afterwards does not change it. Use it to build the format list of a save dialog.
    func encodableFormats()->Array!{StreamFormat}
    {
        var result: #returntype
        result.reserve(BuiltinEncoders.count + encoders.count())
        for codec in BuiltinEncoders
        {
            result.add(codec.format)
        }

        for encoder in encoders
        {
            result.add(encoder.format)
        }

        return result
    }

    // Returns whether a registered encoder claims `fileName`, by its extension alone.
    func canCreate(fileName: string)->bool => findEncoder(fileName) != null

    // Returns the registered encoder claiming `fileName`, or `null` when none does.
    internal func findEncoder(fileName: string)->maybe *const EncoderDesc
    {
        for ref codec in BuiltinEncoders where codec.format.matches(fileName)
        {
            return codec
        }

        for encoder in encoders where encoder.format.matches(fileName)
        {
            return encoder
        }

        return null
    }

    // Creates `fileName` and writes the stream header for the given geometry and rate.
    //
    // The extension selects the encoder. Frames are written as they are appended, so the file
    // grows by one frame at a time and the writer never holds more than one.
    // Format-specific validation runs before an existing destination is replaced. A file I/O
    // failure while writing the accepted header may still leave an incomplete destination.
    //
    // `options` is `null` for the defaults of the selected format, or points to that format's
    // options structure, exactly as the Pixel image encoders take theirs.
    //
    // ## Example
    //
    // ```swag
    // let rate   = try Video.FrameRate.create(30, 1)
    // var writer = try Video.Writer.create("capture.avi", 640, 480, rate, Video.Avi.EncodeOptions{quality: 80})
    // var frame  = Pixel.Image.create(640, 480, .RGB8)
    // for index in 90_u64
    // {
    //     frame.fill(Pixel.Color.fromRgb(cast(u8, index), 64, 128))
    //     try writer.addFrame(frame)
    // }
    //
    // try writer.end()
    // ```
    func create(fileName: string, width, height: s32, frameRate: FrameRate, options: maybe any = null)->Writer fail
        where result from nothing
        where ends any ConcatBuffer
    {
        var result: #returntype
        try result.validate(fileName, width, height, frameRate)

        // Let the encoder validate its options and prepare its header before replacing a file.
        var headerBuffer: ConcatBuffer
        result.sink = ByteSink.createMemory(ref headerBuffer)
        try result.start(fileName, options)

        let header = headerBuffer.toArray()
        try result.sink.close()
        result.sink = try ByteSink.createFile(fileName)
        try result.sink.write(header.toSlice())
        return result
    }

    // Encodes into `buffer` instead of a file.
    //
    // `fileName` selects the encoder by extension; no file is opened. `buffer` is borrowed,
    // must stay valid until the writer is ended, and holds the whole encoded stream, so this
    // is for a stream a caller already knows is bounded.
    func createMemory(fileName: string, buffer: *ConcatBuffer, width, height: s32, frameRate: FrameRate, options: maybe any = null)->Writer fail
        where result from buffer
        where ends any ConcatBuffer
    {
        var result: #returntype
        try result.validate(fileName, width, height, frameRate)
        result.sink = ByteSink.createMemory(buffer)
        try result.start(fileName, options)
        return result
    }

    // Rejects a geometry or a rate no stream can carry, before anything is created.
    private mtd validate(fileName: string, width, height: s32, frameRate: FrameRate) fail
    {
        if width <= 0 or height <= 0
        {
            fail BadParameterError{"video width and height need positive values"}
        }

        if not frameRate.isValid()
        {
            fail BadParameterError{"video frame rate needs positive numerator and denominator values"}
        }

        if not canCreate(fileName)
        {
            fail UnsupportedFormatError{"no video encoder accepts this file extension"}
        }

        .info.width     = width
        .info.height    = height
        .info.frameRate = frameRate
    }

    // Selects the encoder for `fileName`, creates its instance, and writes the stream header.
    private mtd start(fileName: string, options: maybe any) fail
    {
        let selected = unwrap findEncoder(fileName)
        .format      = selected.format
        .encoderType = selected.type

        // The registry only ever holds types that implement the interface, so the table resolves.
        .encoder = unwrap Swag.makeInterface(Memory.new(selected.type), selected.type, IEncoder)
        try .encoder.begin(ref .sink, .info, options)
    }

    // Releases the encoder instance and the sink when the writer leaves scope.
    //
    // A writer dropped without [[Video.Writer.end]] leaves an unfinished stream behind; that is
    // the failure path, not a way to abandon a stream quietly.
    mtd opDrop()
    {
        .release()
    }

    // Appends one encoded frame to the stream.
    //
    // The image must have the geometry the writer was created with. All four 8-bit Pixel RGB
    // and BGR formats are accepted; whether alpha survives depends on the format being written.
    // If the encoder or sink fails while appending it, the writer becomes terminal and `end`
    // re-raises that failure rather than finalizing a possibly partial frame.
    mtd addFrame(image: Image) fail
        where ends .sink
        where ends any ConcatBuffer
    {
        if .isEnded
        {
            fail BadParameterError{"video frames cannot be added to an ended stream"}
        }

        if not .encoder
        {
            fail BadParameterError{"video writer has no open stream"}
        }

        if not image.isValid()
        {
            fail BadParameterError{"video frame needs allocated pixels"}
        }

        if image.width != .info.width or image.height != .info.height
        {
            fail BadParameterError{"video frame dimensions do not match the stream"}
        }

        var failure: Swag.Error
        catch .encoder.addFrame(ref .sink, image) into failure
        if not failure.isEmpty()
        {
            .isEnded = true
            .finalizationError = failure
            try .finalizationError.raise()
        }

        .frames += 1
    }

    // Finishes the stream and releases everything it held.
    //
    // Only a stream that ended without failing is complete. Repeated calls after success do
    // nothing; calls after failed finalization re-raise that failure.
    mtd end() fail
        where ends .encoder
        where ends .sink
        where ends any ConcatBuffer
    {
        if .isEnded
        {
            if .isFinalized
            {
                return
            }

            try .finalizationError.raise()
            fail BadParameterError{"video writer finalization previously failed"}
        }

        if not .encoder
        {
            fail BadParameterError{"video writer has no open stream"}
        }

        .isEnded = true
        var failure: Swag.Error
        catch .encoder.end(ref .sink) into failure
        if not failure.isEmpty()
        {
            .finalizationError = failure
            try .finalizationError.raise()
        }

        catch .sink.close() into failure
        if not failure.isEmpty()
        {
            .finalizationError = failure
            try .finalizationError.raise()
        }

        .release()
        .isFinalized = true
    }

    // Returns the number of frames appended so far.
    mtd const frameCount()->u64 => .frames

    // Returns the format of the encoded stream.
    mtd const streamFormat()->StreamFormat => .format

    // Returns the file the writer streams to, or an empty string for a memory stream.
    mtd const destinationPath()->string => .sink.path()

    // Releases the encoder instance. The sink closes itself with the writer.
    private mtd release()
    {
        if not .encoder
        {
            return
        }

        let type     = unwrap .encoderType
        let instance = unwrap .encoder.buffer
        if type.opDrop
        {
            type.opDrop(instance)
        }

        Memory.free(instance, cast(u64, type.sizeof))
        .encoder     = null
        .encoderType = null
    }
}
