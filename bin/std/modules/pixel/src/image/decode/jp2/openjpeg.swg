//! Format: JPEG 2000, OpenJPEG 2.x decoding ABI.
//! Role: Loads the optional decoder and reads an encoded image from a bounded memory stream.
//

#global namespace Jp2
#global private

using Core, Core.Errors

private const Success = 1_s32

// These structures mirror OpenJPEG's public 64-bit ABI.
private struct Parameters
{
    reduce, layers:                                 u32
    inputName, outputName:                          [4096] u8
    inputFormat, outputFormat:                      s32
    areaX0, areaX1, areaY0, areaY1:                  u32
    verbose:                                        s32
    tileIndex, tileCount:                           u32
    jpwlCorrect, jpwlExpectedComponents, jpwlTiles: s32
    flags:                                         u32
}

internal struct Component
{
    dx, dy, width, height, x0, y0, precision: u32
    obsoleteBits, signed, resolution, factor: u32
    data: const [*] s32?
    alpha: u16
}

internal struct Picture
{
    x0, y0, x1, y1, count: u32
    colorSpace: s32
    components: const [*] Component?
    icc: const [*] u8?
    iccLength: u32
}

#assert(#sizeof(Parameters) == 8252)
#assert(#sizeof(Component) == 64)
#assert(#offsetof(Component.data) == 48)
#assert(#sizeof(Picture) == 48)
#assert(#offsetof(Picture.components) == 24)

#[Swag.CallingConvention(.C)]
private alias Version = func()->const [*] u8?
#[Swag.CallingConvention(.C)]
private alias CreateCodec = func(s32)->*void?
#[Swag.CallingConvention(.C)]
private alias CreateStream = func(s32)->*void?
#[Swag.CallingConvention(.C)]
private alias Destroy = func(*void)
#[Swag.CallingConvention(.C)]
private alias DestroyPicture = func(*Picture)
#[Swag.CallingConvention(.C)]
private alias Defaults = func(*Parameters)
#[Swag.CallingConvention(.C)]
private alias Setup = func(*void, *Parameters)->s32
#[Swag.CallingConvention(.C)]
private alias Read = func([*] u8, u64, *void)->u64
#[Swag.CallingConvention(.C)]
private alias Skip = func(s64, *void)->s64
#[Swag.CallingConvention(.C)]
private alias Seek = func(s64, *void)->s32
#[Swag.CallingConvention(.C)]
private alias FreeData = func(*void)
#[Swag.CallingConvention(.C)]
private alias SetRead = func(*void, Read)
#[Swag.CallingConvention(.C)]
private alias SetSkip = func(*void, Skip)
#[Swag.CallingConvention(.C)]
private alias SetSeek = func(*void, Seek)
#[Swag.CallingConvention(.C)]
private alias SetData = func(*void, *void, FreeData?)
#[Swag.CallingConvention(.C)]
private alias SetLength = func(*void, u64)
#[Swag.CallingConvention(.C)]
private alias Header = func(*void, *void, *(*Picture?))->s32
#[Swag.CallingConvention(.C)]
private alias Decode = func(*void, *void, *Picture)->s32
#[Swag.CallingConvention(.C)]
private alias Finish = func(*void, *void)->s32

private struct Backend
{
    library:             NativeLibrary
    late createCodec:    CreateCodec
    late destroyCodec:   Destroy
    late defaultParams:  Defaults
    late setup:          Setup
    late destroyPicture: DestroyPicture
    late createStream:   CreateStream
    late destroyStream:  Destroy
    late setRead:        SetRead
    late setSkip:        SetSkip
    late setSeek:        SetSeek
    late setData:        SetData
    late setLength:      SetLength
    late header:         Header
    late decode:         Decode
    late finish:         Finish
}

private var g_Backend: Backend
private var g_BackendReady: bool
private var g_BackendMutex: Swag.Mutex

private func(T) bind(library: const *NativeLibrary, symbol: string)->T fail
{
    let address = library.symbol(symbol)
    if not address
    {
        fail UnsupportedFormatError{"OpenJPEG library lacks a required decode function"}
    }

    return cast(T, address)
}

private func loadLibrary()->NativeLibrary fail
{
    #static if #os == Swag.TargetOs.Windows
    {
        let executable = try Process.currentExecutablePath()
        let path = Path.combine(unwrap Path.directoryName(executable.toString()), "openjp2.dll")
        return catch NativeLibrary.load(path.toString())
        {
            fail UnsupportedFormatError{"JPEG 2000 requires openjp2.dll beside the executable"}
        }
    }
    else
    {
        return catch NativeLibrary.load("libopenjp2.so.7")
        {
            fail UnsupportedFormatError{"JPEG 2000 requires libopenjp2.so.7"}
        }
    }
}

private func backend()->*Backend fail
{
    g_BackendMutex.lock()
    defer g_BackendMutex.unlock()
    if g_BackendReady
    {
        return &g_Backend
    }

    var api: Backend
    api.library = try loadLibrary()
    let identify = try bind!{Version}(&api.library, "opj_version")
    let version = identify()
    if not version or version[0] != '2' or version[1] != '.'
    {
        fail UnsupportedFormatError{"JPEG 2000 requires OpenJPEG 2.x"}
    }

    api.createCodec    = try bind!{CreateCodec}(&api.library, "opj_create_decompress")
    api.destroyCodec   = try bind!{Destroy}(&api.library, "opj_destroy_codec")
    api.defaultParams  = try bind!{Defaults}(&api.library, "opj_set_default_decoder_parameters")
    api.setup          = try bind!{Setup}(&api.library, "opj_setup_decoder")
    api.destroyPicture = try bind!{DestroyPicture}(&api.library, "opj_image_destroy")
    api.createStream   = try bind!{CreateStream}(&api.library, "opj_stream_default_create")
    api.destroyStream  = try bind!{Destroy}(&api.library, "opj_stream_destroy")
    api.setRead        = try bind!{SetRead}(&api.library, "opj_stream_set_read_function")
    api.setSkip        = try bind!{SetSkip}(&api.library, "opj_stream_set_skip_function")
    api.setSeek        = try bind!{SetSeek}(&api.library, "opj_stream_set_seek_function")
    api.setData        = try bind!{SetData}(&api.library, "opj_stream_set_user_data")
    api.setLength      = try bind!{SetLength}(&api.library, "opj_stream_set_user_data_length")
    api.header         = try bind!{Header}(&api.library, "opj_read_header")
    api.decode         = try bind!{Decode}(&api.library, "opj_decode")
    api.finish         = try bind!{Finish}(&api.library, "opj_end_decompress")
    g_Backend = #move api
    g_BackendReady = true
    return &g_Backend
}

internal func isAvailable()->bool
{
    discard catch backend()
    {
        return false
    }

    return true
}

#drop
{
    g_BackendMutex.lock()
    defer g_BackendMutex.unlock()
    g_Backend.library.close()
    g_BackendReady = false
}

internal struct Input
{
    bytes: const [..] u8
    position: u64
}

#[Swag.CallingConvention(.C)]
private func readInput(destination: [*] u8, capacity: u64, user: *void)->u64
{
    let input = cast(*Input, user)
    let count = Math.min(input.bytes.count - input.position, capacity)
    if not count
    {
        return Swag.U64.Max
    }

    Memory.copy(destination, input.bytes.buffer + input.position, count)
    input.position += count
    return count
}

#[Swag.CallingConvention(.C)]
private func skipInput(delta: s64, user: *void)->s64
{
    let input = cast(*Input, user)
    let from  = cast(s64, input.position)
    if delta < -from or delta > cast(s64, input.bytes.count - input.position)
    {
        return -1
    }

    input.position = cast(u64, from + delta)
    return delta
}

#[Swag.CallingConvention(.C)]
private func seekInput(destination: s64, user: *void)->s32
{
    let input = cast(*Input, user)
    if destination < 0 or cast(u64, destination) > input.bytes.count
    {
        return 0
    }

    input.position = cast(u64, destination)
    return Success
}

internal struct Reader
{
    late api: *Backend
    codec: *void?
    stream: *void?
    internal picture: *Picture?
}

impl Reader
{
    mtd opDrop()
    {
        if .picture { .api.destroyPicture(.picture) }
        if .stream { .api.destroyStream(.stream) }
        if .codec { .api.destroyCodec(.codec) }
    }

    internal mtd start(input: *Input, codeStream: bool) fail
    {
        .api = try backend()
        .codec = .api.createCodec(codeStream ? 0 : 2)
        .stream = .api.createStream(Success)
        if not .codec or not .stream
        {
            fail InvalidFormatError{"cannot create a JPEG 2000 decoder"}
        }

        let codec = .codec
        let stream = .stream
        var parameters: Parameters
        .api.defaultParams(&parameters)
        if .api.setup(codec, &parameters) != Success
        {
            fail InvalidFormatError{"cannot configure the JPEG 2000 decoder"}
        }

        .api.setRead(stream, &readInput)
        .api.setSeek(stream, &seekInput)
        .api.setSkip(stream, &skipInput)
        .api.setData(stream, input, null)
        .api.setLength(stream, input.bytes.count)
        if .api.header(stream, codec, &.picture) != Success or not .picture
        {
            fail InvalidFormatError{"JPEG 2000 main header is invalid or truncated"}
        }
    }

    internal mtd decode() fail
    {
        let codec = unwrap .codec
        let stream = unwrap .stream
        if .api.decode(codec, stream, unwrap .picture) != Success or .api.finish(codec, stream) != Success
        {
            fail InvalidFormatError{"JPEG 2000 codestream is invalid or truncated"}
        }
    }
}
