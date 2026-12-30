#global #[Swag.StrictSafety]
#global namespace CaptureImages

using Pixel.ImageCodecs, Core.Errors, Core, Pixel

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
    where waits =>
    try ImageFileDecoder.load(fileName, Decoders)

func openAnimation(fileName: string)->ImageReader fail
    where waits =>
    try ImageFileDecoder.openAnimation(fileName, Decoders)

func encode(image: *const Image, fileName: string, options: maybe any)->ConcatBuffer fail
    where result from nothing
    where waits
{
    let codec = ImageFileEncoder.find(fileName, Encoders)
    if not codec
    {
        fail UnsupportedFormatError{"no matching image encoder"}
    }

    return try codec.encode(image, options)
}
