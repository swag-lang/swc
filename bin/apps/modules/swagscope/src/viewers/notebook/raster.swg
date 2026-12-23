#global internal
#global namespace Viewers.Notebook

using Core, Pixel

private const RasterInputBytes   = 2 * 1024 * 1024_u64
private const RasterEncodedLimit = ((RasterInputBytes + 2) / 3) * 4 + 16 * 1024

struct SavedRasterBudget
{
    images: maybe *Array!{String}     // Receives accepted images, which the markup then names by index.
    private inputBytes:   u64 = 8 * 1024 * 1024
    private decodedBytes: u64 = 64 * 1024 * 1024
    private attempts:     u32 = 128
}

private func readMimeString(source: string)->String fail
{
    var reader: Serialization.Read.Json
    try reader.startRead(source)
    return try reader.readNative!{String}()
}

// Jupyter outputs can carry a scalar string or a sequence of string chunks.
func readMimeText(source: string, limit: u64)->String
{
    if not source.count or source.count > limit * 2
    {
        return {}
    }

    if source[0] == '"'_u8
    {
        let decoded = catch readMimeString(source) orelse String{}
        return decoded.count <= limit ? decoded : String{}
    }

    if source[0] != '['_u8
    {
        return {}
    }

    var reader: Serialization.Read.Json
    let index = catch reader.indexValues(cast([..] const u8, source), 4097) { return {} }
    var result: String
    for part in index.toSlice()[1 to]
    {
        if part.kind != .String or part.parent != 0
        {
            return {}
        }

        let decoded = catch readMimeString(source[part.start until part.end]) { return {} }
        if decoded.count > limit - result.count
        {
            return {}
        }

        result += decoded
    }

    return result
}

func readStoredRaster(source: string)->String => readMimeText(source, RasterEncodedLimit)

impl SavedRasterBudget
{
    private mtd rasterMarkup(encoded, alt, mediaType: string, codec: *const ImageFileDecoder)->String
    {
        if not encoded.count or not .attempts or not .inputBytes or not .decodedBytes
        {
            return {}
        }

        .attempts -= 1
        let bytes = catch Base64.decode(encoded, Math.min(RasterInputBytes, .inputBytes)) { return {} }
        .inputBytes -= bytes.count
        var options = DecodeOptions{decodePixels: false,
                                    decodeMetadata: false,
                                    maxInputBytes: RasterInputBytes,
                                    maxPixels: 4 * 1024 * 1024,
                                    maxDecodedBytes: 16 * 1024 * 1024}
        let geometry = catch codec.decode(bytes.toSlice(), options) { return {} }
        let retained = cast(u64, geometry.width) * cast(u64, geometry.height) * 8
        if retained > .decodedBytes
        {
            return {}
        }

        .decodedBytes        -= retained
        options.decodePixels = true
        discard catch codec.decode(bytes.toSlice(), options) { return {} }
        let uri = Format.toString("data:%;base64,%", mediaType, Base64.encode(bytes.toSlice()))
        if let images = .images
        {
            images.add(uri)
            return Format.toString("![%](data:%)", alt, images.count - 1)
        }

        return Format.toString("![%](%)", alt, uri)
    }

    // Attachment bundles use the same decoder and limits as saved cell outputs.
    mtd renderAttachment(source, alt: string)->String
    {
        if not .attempts or not .inputBytes or not .decodedBytes
        {
            return {}
        }

        var decoder: Serialization.Decoder!{Serialization.Read.Json}
        let data = catch decoder.readAll!{MimeData}(cast([..] const u8, source)) { return {} }
        defer Memory.delete(data)
        return .render(data, alt)
    }

    mtd render(data: *const MimeData, alt: string)->String
    {
        if not data.hasRasterRepresentation
        {
            return {}
        }

        let png   = ImageCodecs.pngDecoder()
        let image = .rasterMarkup(data.png, alt, "image/png", ref png)
        if not image.isEmpty()
        {
            return image
        }

        let jpeg = ImageCodecs.jpgDecoder()
        return .rasterMarkup(data.jpeg, alt, "image/jpeg", ref jpeg)
    }
}
