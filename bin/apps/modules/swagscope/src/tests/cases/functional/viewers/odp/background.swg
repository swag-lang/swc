#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Gui.Testing, Pixel, Viewers

// The inherited bitmap keeps its density, and automatic ink adapts at each authored frame.
#test
{
    const Styles  = """
        <document-styles><styles>
          <fill-image name="Photo" href="Pictures/star%20field.jpg"/>
          <page-layout name="Page"><page-layout-properties page-width="1in" page-height="0.5in"/></page-layout>
          <style name="Bitmap" family="drawing-page"><drawing-page-properties fill="bitmap" fill-image-name="Photo"
            repeat="repeat" fill-image-width="0cm" fill-image-height="0cm" fill-image-ref-point="center"/></style>
          <style name="Stretch" family="drawing-page"><drawing-page-properties repeat="stretch"/></style>
          <style name="Color" family="drawing-page"><drawing-page-properties fill="solid" fill-color="#2468ac"/></style>
          <style name="Hidden" family="drawing-page"><drawing-page-properties background-visible="false"/></style>
          <style name="AutoParagraph" family="paragraph"><text-properties use-window-font-color="true"/></style>
          <style name="AutoRun" family="text"><text-properties use-window-font-color="true"/></style>
          <style name="Explicit" family="text"><text-properties color="#f22a19" use-window-font-color="true"/></style>
          <master-page name="Master" page-layout-name="Page" style-name="Bitmap"/>
        </styles></document-styles>"""
    const Content = """
        <document-content><body><presentation>
          <page name="Fitted" master-page-name="Master">
            <frame text-style-name="AutoParagraph" x="0.1in" y="0.1in" width="0.25in" height="0.2in">
              <text-box><p>Left option<span style-name="Explicit"> explicit</span></p></text-box></frame>
            <frame x="0.6in" y="0.1in" width="0.25in" height="0.2in">
              <text-box><p><span style-name="AutoRun">Right option</span></p></text-box></frame>
            <custom-shape x="0.4in" y="0.2in" width="0.1in" height="0.1in"><p>Note</p><enhanced-geometry type="cloud-callout"/></custom-shape>
          </page>
          <page name="Stretched" master-page-name="Master" style-name="Stretch"/>
          <page name="Color only" master-page-name="Master" style-name="Color"/>
          <page name="No background" master-page-name="Master" style-name="Hidden">
            <frame text-style-name="AutoParagraph" x="0.1in" y="0.1in" width="0.25in" height="0.2in">
              <text-box><p>Default ink</p></text-box></frame></page>
          <page name="Reading" master-page-name="Master"><frame><text-box><p>Missing bounds</p></text-box></frame></page>
        </presentation></body></document-content>"""

    var image = Image.create(120, 72, .RGB8)
    image.fill(Color.fromRgb(240, 150, 101))
    for y in 72
    {
        for x in 60
        {
            let index = (y * 120 + x) * 3
            image.pixels[index]     = 16
            image.pixels[index + 1] = 24
            image.pixels[index + 2] = 64
        }
    }

    var jfif: ImageMetadata
    jfif.tag.add("JFIF")
    const Density: [9] u8 = [1, 1, 1, 0, 72, 0, 72, 0, 0]
    jfif.value.add(Density)
    image.metadata.add(#move jfif)
    let encoded = expect image.encodeToBytes("backdrop.jpg")
    let files: [4] StoredZipFile = [
        {name: "mimetype",                bytes: cast([..] const u8, "application/vnd.oasis.opendocument.presentation")},
        {name: "content.xml",             bytes: cast([..] const u8, Content)},
        {name: "styles.xml",              bytes: cast([..] const u8, Styles)},
        {name: "Pictures/star field.jpg", bytes: encoded.toSlice()}]
    let path = tempFilePath("scope-odp-bitmap-backdrop-", ".odp")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, storedZipBytes(files).toSlice())

    let presentation = expect Odp.load(path)
    let page         = ref presentation.slides[0]
    Swag.require(page.simplified and page.usesFittedCanvas() and not page.omittedImages)
    Swag.require(Utf8.contains(page.backgroundHtml, "left:-33.3333vw;top:-50.0000vh;width:166.6667vw;height:200.0000vh;"))
    Swag.require(page.shapes[0].positioned and
                 page.shapes[1].positioned and
                 page.shapes[0].bounds.x < page.shapes[1].bounds.x)
    Swag.require(Utf8.contains(page.shapes[0].html, "color:#FFFFFF;"))
    Swag.require(Utf8.contains(page.shapes[0].html, "color:#f22a19;"))
    Swag.require(Utf8.contains(page.shapes[1].html, "color:#000000;"))
    let canvas = page.canvasHtml(presentation.width, presentation.height)
    Swag.require(Utf8.indexOf(canvas, "data:image/jpeg") < Utf8.indexOf(canvas, "Left option"))
    Swag.require(not Utf8.contains(page.readingHtml(), "data:image/jpeg"))

    Swag.require(Utf8.contains(presentation.slides[1].backgroundHtml, "width:100.0000vw;height:100.0000vh;"))
    Swag.require(presentation.slides[2].background == "2468ac" and presentation.slides[2].backgroundHtml.isEmpty())
    Swag.require(presentation.slides[3].background == "FFFFFF" and presentation.slides[3].backgroundHtml.isEmpty())
    Swag.require(Utf8.contains(presentation.slides[3].shapes[0].html, "color:#000000;"))
    Swag.require(not presentation.slides[4].usesFittedCanvas() and Utf8.contains(presentation.slides[4].readingHtml(), "Missing bounds"))

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, true, width: 800, height: 560)
    let panel  = assume cast(*Pptx.Panel, window.currentView)
    let view   = unwrap panel.view
    let point  = view.localToSurface(Math.Point{view.position.width * 0.9, view.position.height * 0.9})
    let frame  = host.render(window)
    let pixel  = frame.pixelColor(cast(s32, point.x), cast(s32, point.y))
    Swag.require(pixel.r > 210 and pixel.g > 130 and pixel.g < 170 and pixel.b > 80 and pixel.b < 125)
}
