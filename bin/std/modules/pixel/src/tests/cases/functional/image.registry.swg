#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

var registryEncoderDrops: u32
var registryDecoderDrops: u32
var registryAllocator:    Swag.Allocator

struct RegistryPadding!{N: u32}
{
    value: u32 = N
}

impl IImageEncoder for RegistryPadding
{
    mtd impl format()->ImageFormat => ImageFormat{"Registry padding", ".registrypadding"}
    mtd impl encode(result: *ConcatBuffer, image: Image, options: maybe any) fail {}
}

impl IImageDecoder for RegistryPadding
{
    mtd impl format()->ImageFormat => ImageFormat{"Registry padding", ".registrypadding"}
    mtd impl decode(bytes: [..] const u8, options: DecodeOptions)->Image fail => Image.create(1, 1, .RGBA8)
}

func registerPaddingCodecs!{N: u32}()
{
    Image.registerEncoder!{RegistryPadding!{N}}()
    Image.registerDecoder!{RegistryPadding!{N}}()
    #static if N > 0
    {
        registerPaddingCodecs!{N - 1}()
    }
}

struct RegistryEncoder
{
    marker: u32 = 0xABCD
}

impl RegistryEncoder
{
    mtd opDrop()
    {
        Swag.require(.marker == 0xABCD)
        registryEncoderDrops += 1
    }
}

impl IImageEncoder for RegistryEncoder
{
    mtd impl format()->ImageFormat => {"Registry encoder", ".registrytest"}

    mtd impl encode(result: *ConcatBuffer, _: Image, options: maybe any) fail
    {
        registerPaddingCodecs!{31}()
        if options != null
        {
            fail BadParameterError{}
        }

        result.addBytes("encoded")
    }
}

struct RegistryDecoder
{
    marker: u32 = 0x1234
}

struct TruncatedPixelDecoder {}

impl IImageDecoder for TruncatedPixelDecoder
{
    mtd impl format()->ImageFormat => {"Truncated pixel output", ".truncatedpixels"}

    mtd impl decode(_: [..] const u8, options: DecodeOptions)->Image fail
    {
        var result: Image
        result.init(1, 1, .RGBA8)
        if options.decodePixels
        {
            result.allocPixels()
            result.pixels.resize(3)
        }

        return result
    }
}

impl RegistryDecoder
{
    mtd opDrop()
    {
        Swag.require(.marker == 0x1234)
        registryDecoderDrops += 1
    }
}

impl IImageDecoder for RegistryDecoder
{
    mtd impl format()->ImageFormat => {"Registry decoder", ".registrytest"}

    mtd impl decode(bytes: [..] const u8, _: DecodeOptions)->Image fail
    {
        registerPaddingCodecs!{31}()
        if bytes.count == 1
        {
            fail BadParameterError{}
        }

        return Image.create(1, 1, .RGBA8)
    }
}

internal impl Image
{
    // Isolate global registration and poison freed registry storage so stale borrows are visible.
    func checkRegistryCallback(decoding, failing: bool)
    {
        let backing: IAllocator = ref registryAllocator
        var oldEncoders         = #move customEncoders
        var oldDecoders         = #move customDecoders
        defer
        {
            customEncoders = #move oldEncoders
            customDecoders = #move oldDecoders
        }

        customEncoders.allocator = backing
        customDecoders.allocator = backing
        registerEncoder!{Png.Encoder}()
        registerDecoder!{Png.Decoder}()
        Swag.require(customEncoders.isEmpty() and customDecoders.isEmpty())

        registerEncoder!{RegistryEncoder}()
        registerDecoder!{RegistryDecoder}()
        let encoderStorage = customEncoders.buffer
        let decoderStorage = customDecoders.buffer
        registryEncoderDrops, registryDecoderDrops = 0

        if decoding
        {
            let bytes = failing ? "x" : "input"
            var errOutcome: Swag.Error
            var result:     #decltype(expect Image.decode("image.registrytest", cast([..] const u8, bytes)))
            catch { result = try Image.decode("image.registrytest", cast([..] const u8, bytes)) } into errOutcome
            let err = errOutcome.value()
            Swag.require((err != null) == failing)
            if not failing
            {
                Swag.require(result.width == 1 and result.height == 1)
            }

            Swag.require(registryDecoderDrops == (failing ? 1 : 2))
        }
        else
        {
            let image = Image.create(1, 1, .RGBA8)
            let options:    maybe any = failing ? cast(maybe any, true) : null
            var errOutcome: Swag.Error
            var result:     #decltype(expect image.encode("image.registrytest", options))
            catch { result = try image.encode("image.registrytest", options) } into errOutcome
            let err = errOutcome.value()
            Swag.require((err != null) == failing)
            if not failing
            {
                Swag.require(result.toString() == "encoded")
            }

            Swag.require(registryEncoderDrops == 1)
        }

        Swag.require(customEncoders.buffer != encoderStorage)
        Swag.require(customDecoders.buffer != decoderStorage)
        Swag.require(customEncoders.count == 33 and customDecoders.count == 33)
    }
}

#test
{
    registryAllocator.setup()

    // Poisoning freed storage is an allocator diagnostic, so only a runtime built with it fills.
    registryAllocator.configure(false, false, false, false, #hastag("Swag.AllocatorDiagnostics"))
    Image.checkRegistryCallback(false, false)
    Image.checkRegistryCallback(false, true)
    Image.checkRegistryCallback(true, false)
    Image.checkRegistryCallback(true, true)
    Swag.require(registryAllocator.stats().countAlloc == 0)
    let backing: IAllocator = ref registryAllocator
    var request: AllocatorRequest
    backing.freeAll(ref request)
}

// Direct decoding rejects incomplete pixels but permits metadata-only results.
#test
{
    Image.registerDecoder!{TruncatedPixelDecoder}()

    var errorOutcome: Swag.Error
    var image:        #decltype(expect Image.decode("image.truncatedpixels", "input"))
    catch { image = try Image.decode("image.truncatedpixels", "input") } into errorOutcome
    Swag.require((errorOutcome.value() is InvalidFormatError))

    let probe = expect Image.decode("image.truncatedpixels", "input", {decodePixels: false})
    Swag.require(probe.width == 1 and probe.height == 1 and probe.byteCount == 4 and probe.pixels.count == 0)
}

// Format strings preserve empty separators, aliases, and Unicode case folding.
#test
{
    let aliases = ImageFormat{"Localized aliases", ";.tif;;.éx;"}
    Swag.require(aliases.matches("scan.TIF"))
    Swag.require(aliases.matches("scan.ÉX"))
    Swag.require(not aliases.matches("scan.tif;"))
    Swag.require(not aliases.matches("scan"))
}
