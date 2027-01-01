#global #[Swag.StrictSafety]
using Core, Pixel

func buildGrayScaleImage(source: Image, factor: f32)->Image
{
    var result = cloneImage(source)
    result.grayscale(factor)
    return result
}

func buildContrastImage(source: Image, amount: f32)->Image
{
    var result = cloneImage(source)
    result.contrast(amount)
    return result
}

func buildLightnessImage(source: Image, amount: f32)->Image
{
    var result = cloneImage(source)
    result.lightness(amount)
    return result
}

func buildGammaImage(source: Image, amount: f32)->Image
{
    var result = cloneImage(source)
    result.gamma(amount)
    return result
}

func buildInvertImage(source: Image)->Image
{
    var result = cloneImage(source)
    result.invert()
    return result
}

func buildTonalCards(source: Image)
{
    setTextureCard(ref g_TonalCards[0], "Original load", "Image.decode + addImage", g_SourceTexture)
    setImageCard(ref g_TonalCards[1], "Grayscale", "grayscale()", buildGrayScaleImage(source, 1.0))
    setImageCard(ref g_TonalCards[2], "Gray blend", "grayscale(0.55)", buildGrayScaleImage(source, 0.55))
    setImageCard(ref g_TonalCards[3], "Contrast +", "contrast(0.22)", buildContrastImage(source, 0.22))
    setImageCard(ref g_TonalCards[4], "Contrast -", "contrast(-0.18)", buildContrastImage(source, -0.18))
    setImageCard(ref g_TonalCards[5], "Lightness +", "lightness(0.18)", buildLightnessImage(source, 0.18))
    setImageCard(ref g_TonalCards[6], "Gamma 1.60", "gamma(1.60)", buildGammaImage(source, 1.60))
    setImageCard(ref g_TonalCards[7], "Invert", "invert()", buildInvertImage(source))
}

func drawTonalPage(painter: *Pixel.Painter)
    where waits
{
    drawPageHeader(painter,
                   "Pixel tonal filters",
                   "Page 1 : grayscale, contrast, lightness, gamma and inversion on the same local JPG.")
    for i in CardsPerPage
    {
        drawCard(painter, getCardRect(i), g_TonalCards[i])
    }
}
