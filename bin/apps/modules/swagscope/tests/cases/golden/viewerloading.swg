#global private

using Core, Gui, Pixel

// The full card fits a narrow cell at fractional scale, including the wrapped progress detail.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(410, 360, dpiScale: 1.25)
    defer host.shutdown()
    shipFrame(ref host)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.applyTheme(cast(u32, AppearanceTheme.Dark))
    registerAppStrings(ref host.app.resources)
    expect host.app.setLanguage("fr")
    defer expect host.app.setLanguage(ReferenceLanguage)
    window.home.hide()
    window.applyLayout()

    let loading = window.loadingOverlay
    loading.setFile("02-Inspection.pdf")
    loading.setProgress({phase: .IndexingDocument,
                         percent: 47,
                         detail: "Indexation des pages et des annotations avant l’affichage du document"})
    loading.reveal()
    loading.cover(window.documentPanel.clientRect())
    let card   = loading.card.clientRect()
    let title  = loading.label.position
    let detail = loading.detail.position
    let font   = unwrap loading.label.font().regular
    Swag.require(Utf8.contains(loading.label.text(), "02-Inspection.pdf"))
    Swag.require(Utf8.contains(loading.detail.text(), "47"))
    Swag.require(title.width >= Painter.measureStringSnapped(loading.label.text(), font, deviceScale: loading.deviceScale()))
    Swag.require(detail.height >= loading.detail.itf.measureContent({detail.width, 0}).y)
    Swag.require(detail.height > loading.detail.font().regular!.height)
    Swag.require(title.bottom() < detail.y and detail.bottom() < card.bottom())
    let ground = loading.card.themeColors().surface
    Swag.require(loading.label.themeColors().label_DisabledText.contrastRatio(ground) >= 4.5)
    Swag.require(loading.detail.themeColors().label_DisabledText.contrastRatio(ground) >= 4.5)
    Swag.require(detail.right() < card.right() and loading.card.position.width < loading.position.width)
    var image = host.renderSettled(window)
    Pixel.Testing.assertImageGolden(ref image, "viewer.loading.progress.encre")
}
