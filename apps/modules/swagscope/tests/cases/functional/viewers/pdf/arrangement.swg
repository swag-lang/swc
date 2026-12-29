#global private

using Core, Pixel, Gui, Gui.Testing, Viewers

// Rotation and layout are commands of the view: the thumbnails turn with the pages, the document
// stays as it was, and returning to it finds the pages as they were left.
#test
{
    let fileName = createMultipagePdfFixture(5)
    defer discard catch File.delete(fileName)
    let original  = expect File.readAllBytes(fileName)
    var host: HeadlessHost
    let workspace = testWorkspace(ref host, width: 880, height: 420)
    defer host.shutdown()
    let window = workspace.primary
    window.openFile(fileName, remember: false)
    completeQueuedViewerFile(ref host, window)
    let view = assume cast(*PdfDocument.Panel, window.currentView)
    let pdf  = view.pdfView
    window.sendCommandEvent(ViewerCommands.Outline)
    settlePdfGallery(ref host, view)
    let upright = view.pageTexture(0)
    Swag.require(upright.isValid() and upright.height > upright.width)

    window.sendCommandEvent("scope.pdf.rotateClockwise")
    Swag.require(pdf.rotation == 1)
    settlePdfGallery(ref host, view)
    let turned = view.pageTexture(0)
    Swag.require(turned.isValid() and turned.width > turned.height)

    // A batch started before the turn is drawn again rather than shown.
    view.clearThumbnails()
    view.requestThumbnails()
    Swag.require(view.thumbnailTask.isPending() or view.thumbnailTask.isDone())
    window.sendCommandEvent("scope.pdf.rotateCounterClockwise")
    window.sendCommandEvent("scope.pdf.rotateCounterClockwise")
    Swag.require(pdf.rotation == 3)
    settlePdfGallery(ref host, view)
    Swag.require(view.pageTexture(0).width > view.pageTexture(0).height)
    window.sendCommandEvent("scope.pdf.rotateCounterClockwise")
    settlePdfGallery(ref host, view)
    Swag.require(view.pageTexture(0).height > view.pageTexture(0).width)

    // A cover has no meaning until pages are paired.
    Swag.require(window.sendComputeCommandStateEvent("scope.pdf.coverPage").disabled)
    var choseLayout: bool
    host.app.sigFrame += func|host = ref host, ref choseLayout|(_)
    {
        if let root = host.capturedPopupMenu() where not choseLayout
        {
            choseLayout = true
            host.finishAnimations()
            let area = host.surfaceWnd.surfaceRect()
            Swag.require(root.surfaceRect().bottom() <= area.bottom() + root.themeMetrics().menuPopup_ShadowSize)
            Swag.require(host.openPopupSubMenu(appStrings().scene_Layout))
            let layout = unwrap host.capturedPopupMenu()
            Swag.require(layout.items[0]!.checked and layout.items.back()!.disabled)
            Swag.require(host.clickPopupMenuItem("scope.pdf.layoutFacing"))
        }
    }

    host.clickWnd(view.zoomLabel)
    host.app.sigFrame.clear()
    host.pumpPostedEvents()
    Swag.require(choseLayout and pdf.pageLayout == .Facing)
    window.sendCommandEvent("scope.pdf.coverPage")
    Swag.require(pdf.coverPage)
    window.sendCommandEvent("scope.pdf.next")
    Swag.require(pdf.pageIndex == 1)
    window.sendCommandEvent("scope.pdf.next")
    Swag.require(pdf.pageIndex == 3)
    window.sendCommandEvent("scope.pdf.previous")
    window.sendCommandEvent("scope.pdf.layoutContinuousFacing")
    Swag.require(pdf.pageLayout == .ContinuousFacing and pdf.pageIndex == 1)

    // Presentation shows single pages and gives the arrangement back.
    window.sendCommandEvent("scope.pdf.rotateCounterClockwise")
    Swag.require(window.togglePdfPresentation(view) and pdf.pageLayout == .Single and pdf.rotation == 1)
    Swag.require(window.endPdfPresentation() and pdf.pageLayout == .ContinuousFacing)

    workspace.newTab()
    workspace.selectScene(0)
    let reopened = workspace.activeDocument()
    completeQueuedViewerFile(ref host, reopened)
    let restored = assume cast(*PdfDocument.Panel, reopened.currentView).pdfView
    Swag.require(restored.rotation == 1 and restored.pageLayout == .ContinuousFacing and restored.coverPage)
    Swag.require(restored.pageIndex == 1)
    Swag.require((expect File.readAllBytes(fileName)) == original)
}
