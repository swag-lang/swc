#global internal

using Core, Gui, Pixel

impl ViewerWindow
{
    mtd printView()->maybe *Wnd
    {
        if .isExploring() or .currentFile.isEmpty() or .activeChoiceIndex >= .instances.count
        {
            return null
        }

        let session = ref .instances[.activeChoiceIndex]
        let view    = session.view
        if not view or
           view != .currentView or
           not view.isVisible() or
           view.isPendingDestroy or
           not session.failureReason.isEmpty()
        {
            return null
        }

        if view is Viewers.Pptx.Panel as presentation where presentation.load.isPending()
        {
            return null
        }

        // A long document can show its opening before the text to print is there.
        if view is Viewers.Docx.Panel as word where word.load.isPending()
        {
            return null
        }

        if view is Viewers.Odt.Panel as text where text.load.isPending()
        {
            return null
        }

        if view is Viewers.Rtf.Panel as richText where richText.load.isPending()
        {
            return null
        }

        return view
    }

    mtd printCurrentView()
    {
        let view  = .printView()
        let owner = .surface
        if not view or not owner
        {
            return
        }

        let path = String.from(.currentFile)
        if view is Viewers.PdfDocument.Panel as pdf
        {
            PrintDlg.printPdf(owner, path, pdf.pdfView.rotation)
            return
        }

        if view is Viewers.PlainText.Panel as text
        {
            PrintDlg.printText(owner, path, text.encoding, cast(u32, text.tabWidth))
            return
        }

        if view is Viewers.Code.Panel as code
        {
            PrintDlg.printText(owner, path, code.encoding, cast(u32, code.tabWidth))
            return
        }

        let name = Path.fileName(path) orelse path.toString()
        if view is Viewers.Captions.Panel as captions where captions.track
        {
            let transcript = #move catch captions.printTranscript() as e
            {
                MessageDlg.error(owner, Gui.strings().print_InvalidPage, e)
                return
            }

            PrintDlg.printHtml(owner, transcript, name, path)
            return
        }

        if view is Viewers.Hex.Panel as hex
        {
            var pages = Viewers.Hex.PrintPages{fileName: path, fileSize: hex.grid.doc.fileSize}
            PrintDlg.printPages(owner, ref pages, name, path)
            return
        }

        if view is Viewers.Docx.Panel as word where word.view
        {
            PrintDlg.printHtml(owner, word.document.html, name, path)
            return
        }

        if view is Viewers.Odt.Panel as text where text.view
        {
            PrintDlg.printHtml(owner, text.document.html, name, path)
            return
        }

        if view is Viewers.Rtf.Panel as richText where richText.view
        {
            PrintDlg.printHtml(owner, richText.document.html, name, path)
            return
        }

        if view is Viewers.Html.Panel as html
        {
            let source = String.from(html.view.sourceFileName())
            PrintDlg.printHtmlFile(owner, source, html.view.encoding, html.view.isReaderMode())
            return
        }

        if view is Gui.Markdown.View
        {
            PrintDlg.printMarkdownFile(owner, path)
            return
        }

        if view is Viewers.Pptx.Panel as presentation where not presentation.presentation.slides.isEmpty()
        {
            var pages = Viewers.Pptx.PrintPages.capture(ref presentation.presentation)
            PrintDlg.printPages(owner, ref pages, name, path)
            return
        }

        if view is Viewers.Xlsx.Panel as workbook where workbook.grid and
                                                        workbook.grid.sheet and
                                                        not workbook.grid.sheet.chartSheet
        {
            var pages = #move catch Viewers.Xlsx.PrintPages.capture(unwrap workbook.grid) as e
            {
                MessageDlg.error(owner, Gui.strings().print_InvalidPage, e)
                return
            }

            PrintDlg.printPages(owner, ref pages, name, path, useSourcePaper: pages.hasAuthoredPageSetup())
            return
        }

        if view is Viewers.Picture.Panel as picture
        {
            let display = picture.imageView
            if display.hasPicture()
            {
                var image = #move catch display.readPicture() as e
                {
                    MessageDlg.error(owner, Gui.strings().print_InvalidPage, e)
                    return
                }

                if display.isMirrored
                {
                    image.mirror()
                }

                switch display.rotationQuarterTurns
                {
                case 1: image.rotate(.Clockwise90)
                case 2: image.rotate(.HalfTurn)
                case 3: image.rotate(.Clockwise270)
                }

                PrintDlg.printImage(owner, image, name)
                return
            }
        }

        let image = #move catch renderViewerForPrint(view, owner) as e
        {
            MessageDlg.error(owner, Gui.strings().print_InvalidPage, e)
            return
        }

        PrintDlg.printImage(owner, image, name, 96 * view.deviceScale())
    }
}

// Records only the document subtree so a lens, sidebar or adjacent pane cannot cover the output.
func renderViewerForPrint(view: *Wnd, surface: *Surface)->Image fail
{
    let scale  = view.deviceScale()
    let rect   = view.position
    let width  = cast(s32, Math.ceil(rect.width * scale))
    let height = cast(s32, Math.ceil(rect.height * scale))
    if width <= 0 or height <= 0
    {
        fail Errors.BadParameterError{}
    }

    let renderer = surface.app.renderer
    renderer.begin(surface.renderingContext())
    defer
    {
        if renderer is RenderOgl as ogl
        {
            ogl.finishFrameWithoutPresent()
        }
        else
        {
            renderer.end()
        }
    }

    var target = renderer.createRenderTarget(width, height)
    if not target.colorBuffer.isValid()
    {
        fail RenderResourceError{"The renderer could not allocate the viewer print target."}
    }

    defer renderer.deleteRenderTarget(ref target)

    var painter = Painter.create(renderer)
    var paint   = PaintContext{painter: ref painter, renderer}
    painter.setContentScale(scale)
    painter.begin()
    painter.bindRenderTarget(ref target, false)
    painter.setColorMaskFull()
    painter.clear(view.themeColors().view_Bk)
    painter.setColorMaskColor()
    painter.pushClippingRect({0, 0, rect.width, rect.height})
    painter.translateTransform(-rect.x, -rect.y)
    view.paint(ref paint)
    painter.popClippingRect()
    painter.unbindRenderTarget()
    painter.end()
    try painter.render()

    let image = #move renderer.readRenderTarget(ref target, 0, 0, width, height)
    if not image.isValid()
    {
        fail Errors.InvalidFormatError{}
    }

    return #move image
}
