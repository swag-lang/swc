#global if #command == Swag.CompilerCommand.Test

using Swag, Core

// The optional raster bound keeps an embedded bitmap small without changing its aspect ratio.
#test
{
    var source = Image.create(64, 32, .RGBA8)
    source.fill(Argb.Red)
    let bytes = expect source.encodeToBytes("embedded.png")
    let svg   = Format.toString("<svg width='32' height='32'><image width='32' height='32' href='data:image/png;base64,%'/></svg>",
                                Base64.encode(bytes.toSlice()))

    let full = expect Svg.Drawing.parse(svg.toString())
    Swag.require(full.rasterImages.count == 1)
    Swag.require(full.rasterImages[0].width == 64 and full.rasterImages[0].height == 32)

    let bounded = expect Svg.Drawing.parse(svg.toString(), {rasterPreviewMaxSide: 8})
    Swag.require(bounded.rasterImages.count == 1)
    Swag.require(bounded.rasterImages[0].width == 8 and bounded.rasterImages[0].height == 4)

    let image = bounded.rasterize(32, 32, 1)
    Swag.require(image.pixelColor(16, 2).a == 0)
    Swag.require(image.pixelColor(16, 16).r > 200)
    Swag.require(image.pixelColor(30, 16).r > 200)
}

// Group ranges retain nested paint-order spans and their parent links.
#test
{
    const Source = """\
        <svg width='16' height='16'><g><rect width='4' height='4'/><g>\
        <rect x='4' width='4' height='4'/></g></g><rect y='8' width='4' height='4'/></svg>"""
    let drawing = expect Svg.Drawing.parse(Source)

    Swag.require(drawing.items.count == 3 and drawing.groupRanges.count == 3)
    let root  = ref drawing.groupRanges[0]
    let outer = ref drawing.groupRanges[1]
    let inner = ref drawing.groupRanges[2]
    Swag.require(root.firstItem == 0 and root.itemCount == 3 and root.parent == Swag.U64.Max)
    Swag.require(outer.firstItem == 0 and outer.itemCount == 2 and outer.parent == 0)
    Swag.require(inner.firstItem == 1 and inner.itemCount == 1 and inner.parent == 1)
}
