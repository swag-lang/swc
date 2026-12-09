#global namespace CaptureImages

using Pixel.ImageCodecs, Core.Errors

// File operations and their dialogs share the same selection.
var Decoders: [8] ImageFileDecoder
var Encoders: [8] ImageFileEncoder

#init
{
    Decoders = [pngDecoder(), jpgDecoder(), bmpDecoder(), tgaDecoder(), gifDecoder(), webpDecoder(), tiffDecoder(), icoDecoder()]
    Encoders = [pngEncoder(), jpgEncoder(), bmpEncoder(), tgaEncoder(), gifEncoder(), webpEncoder(), tiffEncoder(), icoEncoder()]
}

func canLoad(fileName: string)->bool => ImageFileDecoder.find(fileName, Decoders) != null
func canSave(fileName: string)->bool => ImageFileEncoder.find(fileName, Encoders) != null

func load(fileName: string)->Image fail
{
    let codec = ImageFileDecoder.find(fileName, Decoders)
    if not codec
    {
        fail UnsupportedFormatError{"no matching image decoder"}
    }

    return try codec.load(fileName)
}

func openAnimation(fileName: string)->ImageReader fail
{
    let codec = ImageFileDecoder.find(fileName, Decoders)
    if not codec
    {
        fail UnsupportedFormatError{"no matching image decoder"}
    }

    return try codec.openAnimation(fileName)
}

func encode(image: *const Image, fileName: string, options: maybe any)->ConcatBuffer fail
{
    let codec = ImageFileEncoder.find(fileName, Encoders)
    if not codec
    {
        fail UnsupportedFormatError{"no matching image encoder"}
    }

    return try codec.encode(image, options)
}
