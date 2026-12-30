#global #[Swag.StrictSafety]
#global private

using Core, Pixel, Pdf

// A page with nothing but text has no vector geometry to prepare, and preparing an invalid scale
// is refused rather than half-applied.
#test
{
    var reader = expect Reader.open(guiTestFixturePath("llvm-polly-raghesh-masters-thesis.pdf"))
    var page   = expect reader.loadPage(69)
    page.prepare(2)
    page.prepare(0)
    page.prepare(-1)
    let image = expect page.render({scale: 0.5, maxDimension: 8192})
    Swag.require(image.isValid())
}

// Prepared clip trees are painted by the regular triangle path used by the viewer.
func paintPreparedClips(page: *Page)->Image
{
    var cpu: RenderCpu
    cpu.begin(200, 100, Color.fromArgb(Argb.White))
    let renderer: IRenderer = ref cpu
    defer renderer.end()

    var fonts: RenderFontCache
    fonts.prepare(0)
    var painter = Painter.create(renderer)
    painter.begin()
    let textures  = func(_: *const Pdf.Item, _: u64, _: PageImageSize)->Texture { return {} }
    let placement = Math.Transform2.createTranslation(0, 0)
    expect drawPageItems(ref painter, page, placement, 1, 1, ref fonts, "", textures)
    painter.end()
    expect painter.render()
    return cpu.takeSurfaceImage()
}

// Independent clip trees can prepare concurrently; siblings still inherit the same parent.
#[Swag.TestTag("parallel")]
#test
{
    var content: String
    for group in 36
    {
        let x = (group % 6) * 29
        let y = (group / 6) * 15
        content += Format.toString("q 1 0 0 1 % % cm 1 1 m 25 1 l 1 13 l h W n ", x, y)
        content += "q 3 2 m 23 2 l 3 11 l h W n 0 0 1 rg 0 0 25 15 re f Q "
        content += "q 6 0 m 27 3 l 1 14 l h W* n 1 0 0 rg 0 0 25 15 re f Q Q "
    }

    let fileName = Testing.tempFilePath("pdf-prepared-clips-", ".pdf")
    defer discard catch File.delete(fileName)
    let bytes = singlePagePdf("", cast([..] const u8, content.toString()), "")
    discard expect File.writeAllBytes(fileName, bytes.toSlice())
    var reader = expect Reader.open(fileName)

    let workers = Swag.workerCount()
    defer Swag.setWorkerCount(workers)
    Swag.setWorkerCount(1)
    var serial = expect reader.loadPage(0)
    serial.prepare(1)

    Swag.setWorkerCount(4)
    var parallelPage = expect reader.loadPage(0)
    Swag.require(parallelPage.clipPaths.count == 108)
    parallelPage.prepare(1)
    for shape in parallelPage.clipPaths where (unwrap shape).parent != InvalidClipPath
    {
        Swag.require(shape.hasIntersection)
    }

    let expected = paintPreparedClips(ref serial)
    let actual   = paintPreparedClips(ref parallelPage)
    Swag.require(actual.pixelColor(4, 95).argb != Argb.White)
    Swag.require(Slice.equals(actual.pixels.toSlice(), expected.pixels.toSlice()))
}
