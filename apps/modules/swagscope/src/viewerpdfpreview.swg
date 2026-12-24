#global internal

using Core, Gui, Pixel, Viewers

// Holds one selected document's snapshot and at most one raster request in flight.
struct ViewerPdfPreview
{
    using operation: Viewer.BackgroundOperation
    active:          bool
    source:          String
    reader:          Pdf.Reader
    count:           u64
    image:           Image
    pages:           Array!{Texture}
    failure:         String
}

impl ViewerPdfPreview
{
    const PageLimit   = 4_u64
    const RasterSide  = 512_u32
    const SourceLimit = 128 * 1024 * 1024_u64

    mtd request(fileName: string, owner: *Wnd)
        where .owner keeps owner
        where .task keeps owner
    {
        if .started or not .failure.isEmpty() or (.count and .pages.count >= Math.min(.count, PageLimit))
        {
            return
        }

        let preview = me
        let index   = .pages.count
        .source = fileName
        .submit(func|preview, index|()
        {
            catch preview.render(index) as err
            {
                preview.failure = Viewer.failureText(err)
            }
        },
                owner)
    }

    private mtd render(index: u64) fail
    {
        if Swag.isCancelled()
        {
            return
        }

        if not index
        {
            if (try File.info(.source)).size > SourceLimit
            {
                fail Errors.OverflowError{}
            }

            var tooLarge = false
            let progress = func|ref tooLarge|(completed, total: u64)->bool
            {
                tooLarge = completed > SourceLimit or total > SourceLimit
                return not tooLarge and not Swag.isCancelled()
            }

            .reader = #move catch Pdf.Reader.open(.source, snapshotProgress: progress) as err
            {
                if tooLarge
                {
                    fail Errors.OverflowError{}
                }

                fail err
            }

            .count = .reader.pageCount()
        }

        if not Swag.isCancelled()
        {
            .image = #move try PdfDocument.renderPreviewPage(ref .reader, index, RasterSide)
        }
    }

    mtd clearDocument()
    {
        Swag.assert(not .started)
        Swag.drop(ref .reader, 1)
        Swag.init(ref .reader, 1)
        .source.clear()
        .count = 0
        .image = {}
        .failure.clear()
    }

    mtd cancel(renderer: IRenderer)
    {
        .active = false
        .task.cancel()
        for ref page in .pages
        {
            renderer.removeTexture(page)
        }

        .pages.clear()
        if not .started
        {
            .clearDocument()
        }
    }
}

impl ViewerInformation
{
    mtd canPreviewPdf()->bool => .includeAction and
                                 .hasSubject and
                                 .window.isExploring() and
                                 not .isArchive and
                                 not .entry.directory and
                                 .selectedChoice.key == "pdf"

    mtd openPdfPreview()
    {
        if not .canPreviewPdf() or .pdfPreview.active
        {
            return
        }

        .pdfPreview.active = true
        .describePdfPreview()
        let sheet = .window.infoSheet
        sheet.focusPolicy     = .Click
        sheet.focusRingRadius = sheet.themeMetrics().corner_Floating
        sheet.setFocus()
        .requestPdfPreview()
    }

    mtd closePdfPreview()
    {
        if not .pdfPreview.active
        {
            return
        }

        let sheet = .window.infoSheet
        sheet.clear()
        sheet.focusPolicy = .None
        if sheet.hasFocus()
        {
            .window.explorer?.focusContent()
        }

        .pdfPreview.cancel(.app().renderer)
    }

    mtd requestPdfPreview()
    {
        if .pdfPreview.active and .window.infoSheet.isLocallyVisible()
        {
            .pdfPreview.request(.entry.path, me)
        }
    }

    mtd finishPdfPreview(evt: *TaskEvent)->bool
    {
        if not .pdfPreview.claim(evt)
        {
            return false
        }

        .pdfPreview.wait()
        if .pdfPreview.task.isCancelled() or not .pdfPreview.active
        {
            .pdfPreview.clearDocument()
            .requestPdfPreview()
            return true
        }

        let first = .pdfPreview.pages.isEmpty()
        if .pdfPreview.image.isValid()
        {
            let texture = .app().renderer.addImage(ref .pdfPreview.image)
            if texture.isValid()
            {
                .pdfPreview.pages.add(texture)
            }
            else
            {
                .pdfPreview.failure = appStrings().ui_FailureUnreadable
            }
        }
        else if .pdfPreview.failure.isEmpty()
        {
            .pdfPreview.failure = appStrings().ui_FailureUnreadable
        }

        .pdfPreview.image = {}
        if first
        {
            .describePdfPreview()
        }
        else if not .pdfPreview.failure.isEmpty()
        {
            .window.infoSheet.addNote(.pdfPreview.failure)
        }
        else
        {
            .appendPdfPreviewPage(.pdfPreview.pages.count - 1)
        }

        .requestPdfPreview()
        return true
    }

    private mtd describePdfPreview()
    {
        let sheet   = .window.infoSheet
        let strings = PdfDocument.texts()
        sheet.clear()
        sheet.setSubjectFile(.entry.name)
        sheet.setTitle(.entry.name)
        sheet.setIdentity("PDF")
        sheet.setAction(appStrings().cmd_OpenChosen, ViewerCommands.OpenChosen)
        let details = sheet.setSecondaryAction(appStrings().explore_Details, "scope.pdf.preview.details")
        details.sigPressed += func|information = me|(_)
        {
            information.closePdfPreview()
            information.window.refreshInformation()
        }

        if .pdfPreview.pages.isEmpty() and .pdfPreview.started
        {
            sheet.addText(appStrings().ui_Loading)
            return
        }

        if .pdfPreview.count > ViewerPdfPreview.PageLimit
        {
            sheet.addText(Format.toString(strings.ui_PreviewPageLimit, ViewerPdfPreview.PageLimit, .pdfPreview.count))
        }

        for index in .pdfPreview.pages.count
        {
            .appendPdfPreviewPage(index)
        }

        if not .pdfPreview.failure.isEmpty()
        {
            sheet.addNote(.pdfPreview.failure)
        }
        else if .pdfPreview.pages.isEmpty()
        {
            sheet.addText(appStrings().ui_Loading)
        }
    }

    private mtd appendPdfPreviewPage(index: u64)
    {
        let sheet = .window.infoSheet
        sheet.addSection(Format.toString(PdfDocument.texts().ui_PreviewPage, index + 1))
        sheet.addPicture(.pdfPreview.pages[index])
    }
}
