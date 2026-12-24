using Core, Pixel, Pdf

// The expected colors are what poppler's `pdftoppm -r 72` paints at the same pixels, within the
// small differences of antialiasing and gradient rounding.
private func requireColor(image: *const Image, x, y: s32, r, g, b: u8, tolerance = 6_s32)
{
    let pixel = image.pixelColor(x, y)
    let off   = Math.max(Math.abs(cast(s32, pixel.r) - cast(s32, r)), Math.abs(cast(s32, pixel.g) - cast(s32, g)), Math.abs(cast(s32, pixel.b) - cast(s32, b)))
    Swag.require(off <= tolerance, Format.toString("pixel (%, %) is (%, %, %), expected (%, %, %)", x, y, pixel.r, pixel.g, pixel.b, r, g, b).toString())
}

private func renderFixture(name: string)->Image fail
{
    let path   = guiTestFixturePath(name)
    var reader = try Reader.open(path.toString())
    return try reader.renderPage(0)
}

// A saved copy paints what the original paints.
private func requireSavedCopy(name: string, image: *const Image) fail
{
    let path     = guiTestFixturePath(name)
    let bytes    = try File.readAllBytes(path.toString())
    let document = #move try Document.decode(bytes.toSlice())
    let written  = try document.encode()
    let saved    = #move try Document.decode(written.toSlice())
    let again    = try saved.editPage(0).render()
    Swag.require(image.width == again.width and image.height == again.height)
    var far = 0
    for y in image.height
    {
        for x in image.width
        {
            let a   = image.pixelColor(cast(s32, x), cast(s32, y))
            let b   = again.pixelColor(cast(s32, x), cast(s32, y))
            let off = Math.max(Math.abs(cast(s32, a.r) - cast(s32, b.r)), Math.abs(cast(s32, a.g) - cast(s32, b.g)), Math.abs(cast(s32, a.b) - cast(s32, b.b)))
            if off > 8
            {
                far += 1
            }
        }
    }

    Swag.require(far <= 40, Format.toString("% pixels differ after saving", far).toString())
}

// Shading patterns selected by `scn` paint their shading through the filled path, and a stitching
// function joins its pieces, in `sh` as well as in a pattern.
#test
{
    const Name = "synthetic-shading-patterns.pdf"
    let image = expect renderFixture(Name)

    // Axial pattern in a rectangle, then a pattern moved by its matrix into a triangle.
    requireColor(image, 12, 50, 249, 0, 6)
    requireColor(image, 50, 50, 128, 0, 128)
    requireColor(image, 88, 50, 6, 0, 249)
    requireColor(image, 145, 30, 191, 191, 64)
    requireColor(image, 145, 80, 32, 32, 223)
    requireColor(image, 5, 50, 255, 255, 255)
    requireColor(image, 95, 50, 255, 255, 255)

    // The stitched `sh` strip: red to blue to yellow, then a reversed piece to green.
    requireColor(image, 20, 100, 208, 0, 47)
    requireColor(image, 60, 100, 19, 0, 236)
    requireColor(image, 100, 100, 127, 127, 128)
    requireColor(image, 150, 100, 66, 161, 0)
    requireColor(image, 185, 100, 231, 243, 0)

    // The curved path filled with the stitched pattern, and the radial one over its square.
    requireColor(image, 30, 180, 161, 0, 94)
    requireColor(image, 100, 180, 255, 255, 255)
    requireColor(image, 190, 190, 255, 255, 255)
    requireColor(image, 150, 170, 127, 127, 128, 10)
    expect requireSavedCopy(Name, image)
}

// Tiling cells of several fills, strokes, a turned matrix and a non-rectangular fill path.
#test
{
    const Name = "synthetic-tiling-patterns.pdf"
    let image = expect renderFixture(Name)

    // The four-color cell: PDF y runs up, so the cell's lower row is the lower pair of colors.
    requireColor(image, 15, 15, 0, 153, 0, 0)
    requireColor(image, 25, 15, 255, 0, 0, 0)
    requireColor(image, 15, 25, 0, 0, 255, 0)
    requireColor(image, 25, 25, 255, 204, 0, 0)

    // The stroked cell inherits the tint chosen with `scn` and leaves the rest of its cell.
    requireColor(image, 126, 74, 26, 128, 26, 0)

    // The diamond cell fills the triangle only.
    requireColor(image, 155, 170, 229, 128, 0, 3)
    requireColor(image, 115, 20, 255, 255, 255, 0)
    expect requireSavedCopy(Name, image)
}

// Mode 7 text in a standard font that is not embedded still clips what follows to its letters.
#test
{
    const Name = "synthetic-text-clip.pdf"
    let image = expect renderFixture(Name)

    // The gradient shows inside the letter C and not in its counter or anywhere outside the word.
    requireColor(image, 15, 51, 232, 0, 25, 40)
    requireColor(image, 20, 51, 255, 255, 255, 0)
    requireColor(image, 150, 51, 255, 255, 255, 0)
    requireColor(image, 100, 160, 255, 255, 255, 0)

    // Second word: only the strips over the letters are painted, in the color each strip has.
    requireColor(image, 21, 115, 0, 0, 0, 0)
    requireColor(image, 21, 129, 0, 153, 0, 40)
    requireColor(image, 150, 115, 255, 255, 255, 0)
    requireColor(image, 150, 129, 255, 255, 255, 0)

    // The text after the clip, in the same font, is drawn unclipped.
    requireColor(image, 14, 176, 0, 0, 0, 0)
    expect requireSavedCopy(Name, image)
}

// Images that are masked, keyed, stencils or turned are replicated once they grow fourfold, and
// the replicated blocks sit on the device pixels the reference rasterizer chooses.
#test
{
    const Name = "synthetic-image-sampling.pdf"
    let image = expect renderFixture(Name)

    // Soft-masked and color-keyed images, with their transparent texels showing the ground.
    requireColor(image, 30, 12, 120, 200, 160, 1)
    requireColor(image, 45, 30, 180, 150, 160, 1)
    requireColor(image, 20, 48, 60, 50, 160, 1)
    requireColor(image, 100, 30, 180, 150, 160, 1)
    requireColor(image, 95, 48, 120, 50, 40, 1)
    requireColor(image, 80, 12, 230, 230, 230, 2)

    // The stencil: blue blocks where the mask paints, the ground between them.
    requireColor(image, 146, 12, 229, 229, 229, 2)
    requireColor(image, 155, 12, 0, 77, 204, 2)

    // The plain upscaled image beside the smaller smooth cases.
    requireColor(image, 12, 80, 60, 200, 40, 1)
    requireColor(image, 40, 100, 180, 100, 40, 1)
    expect requireSavedCopy(Name, image)
}

// An image enlarged less than fourfold, or one asking for smooth sampling, is sampled at
// `i * source / device` with no half-pixel offset, and a turned image is hard-edged, point sampled
// unless it asks for smoothing.
#test
{
    const Name = "synthetic-image-smooth.pdf"
    let image = expect renderFixture(Name)

    // Small enlargements, the large smooth one and the anisotropic one.
    requireColor(image, 15, 11, 147, 201, 103, 2)
    requireColor(image, 21, 18, 250, 72, 108, 2)
    requireColor(image, 43, 12, 250, 156, 66, 2)
    requireColor(image, 40, 16, 208, 92, 98, 2)
    requireColor(image, 13, 56, 60, 126, 102, 2)
    requireColor(image, 42, 51, 250, 155, 66, 2)
    requireColor(image, 35, 40, 210, 220, 99, 2)
    requireColor(image, 68, 61, 120, 109, 126, 2)
    requireColor(image, 76, 60, 226, 116, 111, 2)

    // Turned images: whole source pixels, or smooth when asked, and the ground right at the edge.
    requireColor(image, 144, 39, 110, 40, 60, 2)
    requireColor(image, 140, 46, 40, 40, 150, 2)
    requireColor(image, 148, 26, 250, 100, 150, 2)
    requireColor(image, 153, 85, 250, 40, 60, 2)
    requireColor(image, 143, 92, 130, 40, 86, 2)
    requireColor(image, 24, 148, 110, 100, 150, 2)
    requireColor(image, 20, 149, 40, 100, 60, 2)
    requireColor(image, 114, 145, 110, 100, 150, 2)
    requireColor(image, 128, 130, 250, 160, 60, 2)
    requireColor(image, 100, 160, 217, 217, 217, 1)
    expect requireSavedCopy(Name, image)
}

// Sampled (Type 0) and PostScript calculator (Type 4) functions, and a stitching of stitchings,
// give the colors of the reference, including the hard step of a conditional calculator.
#test
{
    const Name = "synthetic-shading-functions.pdf"
    let image = expect renderFixture(Name)

    // The five-sample red, yellow, green, cyan, blue ramp.
    requireColor(image, 30, 25, 255, 114, 0)
    requireColor(image, 70, 25, 168, 255, 0)
    requireColor(image, 110, 25, 0, 255, 58)
    requireColor(image, 150, 25, 0, 225, 255)
    requireColor(image, 185, 25, 0, 27, 255)

    // The calculator's step: blue below one half and red above, with no blending between.
    requireColor(image, 40, 65, 0, 0, 255)
    requireColor(image, 95, 65, 0, 0, 255)
    requireColor(image, 104, 65, 255, 0, 0)
    requireColor(image, 150, 65, 255, 0, 0)

    // The calculator's smooth curves.
    requireColor(image, 30, 105, 253, 29, 226)
    requireColor(image, 60, 105, 82, 71, 184)
    requireColor(image, 140, 105, 168, 184, 70)
    requireColor(image, 180, 105, 48, 241, 14)

    // The stitching whose second piece is itself a stitching, then a reversed sampled function.
    requireColor(image, 30, 145, 140, 0, 115)
    requireColor(image, 80, 145, 143, 143, 112)
    requireColor(image, 98, 145, 245, 245, 10)
    requireColor(image, 102, 145, 0, 26, 255)
    requireColor(image, 120, 145, 0, 230, 255)
    expect requireSavedCopy(Name, image)
}

// Text filled with a shading or tiling pattern paints the pattern through its glyphs, and a radial
// shading that is not extended leaves the ground outside its outer circle and inside its inner one.
#test
{
    const Name = "synthetic-pattern-text.pdf"
    let image = expect renderFixture(Name)

    // The axial pattern across the word, and the checker cell in the glyphs of the second word.
    requireColor(image, 82, 62, 153, 0, 102)
    requireColor(image, 145, 53, 64, 0, 191)
    requireColor(image, 100, 37, 128, 0, 128)
    requireColor(image, 64, 118, 0, 128, 0)
    requireColor(image, 69, 81, 255, 128, 0)
    requireColor(image, 5, 5, 230, 230, 230)

    // Ring, disc and hole: the corners and the hollow show the ground, the rest the gradient.
    requireColor(image, 1, 143, 230, 230, 230)
    requireColor(image, 35, 170, 230, 230, 230)
    requireColor(image, 35, 150, 83, 186, 0)
    requireColor(image, 100, 170, 0, 153, 0)
    requireColor(image, 170, 170, 230, 230, 230)
    requireColor(image, 150, 150, 255, 255, 0)
    expect requireSavedCopy(Name, image)
}

// Modes 4 to 6 paint their fill and stroke and then clip what follows to the glyphs: the shading
// covers the fill and the inner half of the stroke, and the outer half stays visible.
#test
{
    const Name = "synthetic-text-modes.pdf"
    let image = expect renderFixture(Name)

    // Fill and clip, stroke and clip, fill, stroke and clip: the gradient inside each word.
    requireColor(image, 16, 36, 4, 145, 67)
    requireColor(image, 86, 36, 22, 109, 139)
    requireColor(image, 97, 111, 25, 104, 150)
    requireColor(image, 95, 167, 24, 105, 148)

    // The stroke around the second word, and the ground outside every word.
    requireColor(image, 110, 97, 51, 51, 51)
    requireColor(image, 190, 100, 235, 235, 235)
    requireColor(image, 190, 30, 235, 235, 235)
    expect requireSavedCopy(Name, image)
}

// A pattern with far more tiles than a content stream replays paints the color its cell averages
// to, in a rectangle and in a triangle, and a coarse pattern after it still replays its tiles.
#test
{
    const Name = "synthetic-tiling-fine.pdf"
    let image = expect renderFixture(Name)
    requireColor(image, 50, 50, 102, 0, 102, 8)
    requireColor(image, 170, 160, 102, 0, 102, 8)
    requireColor(image, 15, 185, 255, 204, 0, 8)
    requireColor(image, 25, 175, 0, 153, 0, 8)
    requireColor(image, 190, 190, 242, 242, 242)
}
