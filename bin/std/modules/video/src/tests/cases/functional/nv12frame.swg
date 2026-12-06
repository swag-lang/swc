#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors, Core.Serialization, Pixel

// Both packed channel orders produce the same top-down BT.709 picture and shared chroma block.
#test
{
    // Image storage starts with the bottom row: red, blue, then black, white above it.
    const Rgb: [12] u8 = [255, 0, 0, 0, 0, 255, 0, 0, 0, 255, 255, 255]
    let image = Image.create(2, 2, .RGB8, Swag.makeSlice(ref Rgb[0], Rgb.count))
    var frame: Nv12Frame
    expect frame.convertFrom(ref image)
    const Expected: [6] u8 = [16, 235, 63, 32, 150, 153]
    Swag.require(frame.width == 2 and frame.height == 2)
    Swag.require(frame.luma().count == 4 and frame.chroma().count == 2)
    Swag.require(Memory.compare(frame.bytes.storage(), ref Expected[0], Expected.count) == 0)

    const Bgra: [16] u8 = [0, 0, 255, 0, 255, 0, 0, 128,
                           0, 0, 0, 255, 255, 255, 255, 16]
    let reordered = Image.create(2, 2, .BGRA8, Swag.makeSlice(ref Bgra[0], Bgra.count))
    expect frame.convertFrom(ref reordered)
    Swag.require(Memory.compare(frame.bytes.storage(), ref Expected[0], Expected.count) == 0)

    const Bgr: [12] u8 = [0, 0, 255, 255, 0, 0, 0, 0, 0, 255, 255, 255]
    let bgrImage = Image.create(2, 2, .BGR8, Swag.makeSlice(ref Bgr[0], Bgr.count))
    expect frame.convertFrom(ref bgrImage)
    Swag.require(Memory.compare(frame.bytes.storage(), ref Expected[0], Expected.count) == 0)

    const Rgba: [16] u8 = [255, 0, 0, 0, 0, 0, 255, 128,
                           0, 0, 0, 255, 255, 255, 255, 16]
    let rgbaImage = Image.create(2, 2, .RGBA8, Swag.makeSlice(ref Rgba[0], Rgba.count))
    expect frame.convertFrom(ref rgbaImage)
    Swag.require(Memory.compare(frame.bytes.storage(), ref Expected[0], Expected.count) == 0)

    const Wide: [24] u8 = [0, 0, 0, 0, 0, 0, 255, 255, 255, 255, 255, 255,
                           0, 0, 0, 0, 0, 0, 255, 255, 255, 255, 255, 255]
    let wideImage = Image.create(4, 2, .RGB8, Swag.makeSlice(ref Wide[0], Wide.count))
    expect frame.convertFrom(ref wideImage)
    const WideExpected: [12] u8 = [16, 16, 235, 235, 16, 16, 235, 235, 128, 128, 128, 128]
    Swag.require(frame.width == 4 and frame.luma().count == 8 and frame.chroma().count == 4)
    Swag.require(Memory.compare(frame.bytes.storage(), ref WideExpected[0], WideExpected.count) == 0)
}

// Unsupported formats, odd dimensions, and inconsistent storage leave a previous frame intact.
#test
{
    const Black: [12] u8 = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
    let image = Image.create(2, 2, .RGB8, Swag.makeSlice(ref Black[0], Black.count))
    var frame: Nv12Frame
    expect frame.convertFrom(ref image)
    const Expected: [6] u8 = [16, 16, 16, 16, 128, 128]
    Swag.require(Memory.compare(frame.bytes.storage(), ref Expected[0], Expected.count) == 0)
    var rejected: Swag.Error
    let odd = Image.create(3, 2, .RGB8)
    discard catch frame.convertFrom(ref odd) into rejected
    Swag.require(rejected.value() is BadParameterError)
    let gray = Image.create(2, 2, .Gray8)
    discard catch frame.convertFrom(ref gray) into rejected
    Swag.require(rejected.value() is UnsupportedFormatError)
    var truncated = Image.create(2, 2, .RGB8, Swag.makeSlice(ref Black[0], Black.count))
    truncated.pixels.resize(1)
    discard catch frame.convertFrom(ref truncated) into rejected
    Swag.require(rejected.value() is BadParameterError)

    const InvalidRgba: string = "{\"pixels\":[0,0,0,0],\"metadata\":[],\"byteCount\":4,\"width\":2,\"height\":2,\"rowStride\":2,\"pixelFormat\":3,\"alphaMode\":0,\"bitsPerPixel\":32,\"bytesPerPixel\":1}"
    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    let invalid = expect decoder.readAll!{Image}(cast([..] const u8, InvalidRgba))
    defer Memory.delete(invalid)
    discard catch frame.convertFrom(invalid) into rejected
    Swag.require(rejected.value() is BadParameterError)
    Swag.require(frame.width == 2 and frame.height == 2)
    Swag.require(Memory.compare(frame.bytes.storage(), ref Expected[0], Expected.count) == 0)
}

// A decoded BT.709 4:2:0 picture converts directly, respecting padded planar rows.
#test
{
    const Luma: [22] u8 = [16, 17, 18, 19, 0, 0,
                           26, 27, 28, 29, 0, 0,
                           36, 37, 38, 39, 0, 0,
                           46, 47, 48, 49]
    const Cb:       [5] u8  = [100, 110, 0, 130, 140]
    const Cr:       [5] u8  = [150, 140, 0, 120, 110]
    const Expected: [24] u8 = [16, 17, 18, 19,
                               26, 27, 28, 29,
                               36, 37, 38, 39,
                               46, 47, 48, 49,
                               100, 150, 110, 140,
                               130, 120, 140, 110]

    var planar: PlanarFrame
    planar.resize(4, 4)
    planar.strideLuma   = 6
    planar.strideChroma = 3
    planar.luma.resize(Luma.count)
    planar.chromaB.resize(Cb.count)
    planar.chromaR.resize(Cr.count)
    Memory.copy(planar.luma.storage(), ref Luma[0], Luma.count)
    Memory.copy(planar.chromaB.storage(), ref Cb[0], Cb.count)
    Memory.copy(planar.chromaR.storage(), ref Cr[0], Cr.count)
    planar.matrix = .Bt709

    var frame: Nv12Frame
    expect frame.convertFrom(ref planar)
    Swag.require(frame.width == 4 and frame.height == 4)
    Swag.require(frame.luma().count == 16 and frame.chroma().count == 8)
    Swag.require(Memory.compare(frame.bytes.storage(), ref Expected[0], Expected.count) == 0)

    planar.matrix = .Bt601
    var rejected: Swag.Error
    discard catch frame.convertFrom(ref planar) into rejected
    Swag.require(rejected.value() is UnsupportedFormatError)
    Swag.require(Memory.compare(frame.bytes.storage(), ref Expected[0], Expected.count) == 0)

    planar.resize(4, 4, fullHeightChroma: true)
    planar.matrix = .Bt709
    Swag.require(planar.isValid())
    discard catch frame.convertFrom(ref planar) into rejected
    Swag.require(rejected.value() is UnsupportedFormatError)
    Swag.require(Memory.compare(frame.bytes.storage(), ref Expected[0], Expected.count) == 0)
}
