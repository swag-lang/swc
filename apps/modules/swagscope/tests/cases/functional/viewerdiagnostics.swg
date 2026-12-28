#global private

using Core, Gui, Viewers

#test
{
    let strings = appStrings()
    Swag.require(Viewer.failureText(Errors.InvalidFormatError{"Broken record"}) ==
                 failureShape(strings.ui_FailureFormat, "Broken record"))
    Swag.require(Viewer.failureText(Errors.ParseIncompleteError{}) == strings.ui_FailureFormat)
    Swag.require(Viewer.failureText(Errors.UnsupportedFormatError{"Compression method 99"}) ==
                 failureShape(strings.ui_FailureUnsupported, "Compression method 99"))
    Swag.require(Viewer.failureText(Errors.InvalidVersion{}) == strings.ui_FailureUnsupported)
    Swag.require(Viewer.failureText(Errors.OverflowError{"More than 200 pages"}) ==
                 failureShape(strings.ui_FailureLimit, "More than 200 pages"))
    Swag.require(Viewer.failureText(null).isEmpty())
}

#test
{
    let unsupported = Viewer.FailureDiagnostic.fromError(Errors.UnsupportedFormatError{"Unsupported feature"})
    let damaged     = Viewer.FailureDiagnostic.fromError(Errors.ParseIncompleteError{})
    let missing     = Viewer.FailureDiagnostic.fromError(Errors.FileNotFoundError{})
    let limit       = Viewer.FailureDiagnostic.fromError(Errors.OverflowError{})
    let unreadable  = Viewer.FailureDiagnostic.fromError(Errors.BadParameterError{})
    Swag.require(unsupported.kind == .Unsupported and unsupported.detail == "Unsupported feature")
    Swag.require(damaged.kind == .InvalidContent and damaged.detail.isEmpty())
    Swag.require(missing.kind == .Missing and limit.kind == .Limit and unreadable.kind == .Unreadable)
}

#test
{
    var host: Testing.HeadlessHost
    host.setup(900, 600)
    defer host.shutdown()

    let reason  = "vkQueueSubmit2 returned VkResult.VK_ERROR_DEVICE_LOST"
    let failure = Viewer.FailureDiagnostic.fromRenderFailure(reason)
    let view    = ViewerErrorView.fromDiagnostic(ref host.surfaceWnd, failure.text(), ref failure)
    Swag.require(failure.kind == .Rendering)
    Swag.require(view.summaryLabel.text() == appStrings().ui_ViewerRenderError)
    Swag.require(view.reasonLabel.text() == reason)
}

// The PDF worker's diagnostic survives both hosts and the main window still offers the byte viewer.
#test
{
    let fileName = Testing.tempFilePath("scope-incomplete-document-", ".pdf")
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, "%PDF-1.6\n")

    var host: Testing.HeadlessHost
    host.setup(900, 600)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openFile(fileName, remember: false)
    completeQueuedViewerFile(ref host, window)
    let pdfChoice = window.activeChoiceIndex
    Swag.require(window.choices[pdfChoice].key == "pdf")
    let failed = ref window.instances[pdfChoice]
    Swag.require(failed.failureDiagnostic.kind == .InvalidContent)
    Swag.require(failed.failureDiagnostic.detail == "PDF catalog is missing")
    let error = assume cast(*ViewerErrorView, window.currentView)
    Swag.require(error.reasonLabel.text() == failed.failureDiagnostic.text())

    var byteChoice = Swag.U32.Max
    for index in error.alternativeChoices where window.choices[index].key == "hex"
    {
        byteChoice = index
        break
    }

    Swag.require(byteChoice != Swag.U32.Max and error.actions.isLocallyVisible())
    window.selectViewer(byteChoice)
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.activeChoiceIndex == byteChoice and not (window.currentView is ViewerErrorView))
    Swag.require(window.instances[pdfChoice].failureDiagnostic.detail == "PDF catalog is missing")

    let embedded = EmbeddedViewer.create(window.documentPanel, window)
    let document: Viewer.Embedded = embedded
    expect document.open(fileName, "Incomplete report")
    let panel = assume cast(*PdfDocument.Panel, embedded.currentView)
    panel.load.task.wait()
    host.pump()
    Swag.require(embedded.currentView is ViewerErrorView)
    let nested = ref embedded.instances[embedded.activeIndex]
    Swag.require(nested.failureDiagnostic.kind == .InvalidContent)
    Swag.require(nested.failureDiagnostic.detail == "PDF catalog is missing")
}

private func requireSlideDiagnostic(path, key: string, kind: Viewer.FailureKind, detail: string)
{
    let expectedDetail = String.from(detail)
    Swag.require(File.exists(path), path)
    var host: Testing.HeadlessHost
    let window = createFramedViewerWindow(ref host, true)
    defer host.shutdown()
    window.openFile(path, remember: false)
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.activeChoiceIndex < window.choices.count,
                 Format.toString("No active reader for % (Explorer %, % choices)", key, window.isExploring(), window.choices.count))
    Swag.require(window.choices[window.activeChoiceIndex].key == key, key)
    let session = ref window.instances[window.activeChoiceIndex]
    let error   = expect cast(*ViewerErrorView, window.currentView)
    Swag.require(session.failureDiagnostic.kind == kind, session.failureDiagnostic.detail)
    Swag.require(session.failureDiagnostic.detail == expectedDetail, session.failureDiagnostic.detail)
    Swag.require(error.reasonLabel.text() == session.failureDiagnostic.text())
    for alternative in error.alternativeChoices where window.choices[alternative].key == "hex"
    {
        return
    }

    Swag.require(false, "The error should offer hexadecimal inspection.")
}

// A table reader preserves the decoding category and detail for malformed UTF-8.
#test
{
    let fileName = Testing.tempFilePath("scope-diagnostics-table-", ".csv")
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, [0xFF_u8])

    var host: Testing.HeadlessHost
    host.setup(900, 600)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openFile(fileName, remember: false)
    completeQueuedViewerFile(ref host, window)

    let index = window.activeChoiceIndex
    Swag.require(window.choices[index].key == "table")
    let failed = ref window.instances[index]
    Swag.require(failed.failureDiagnostic.kind == .InvalidContent)
    Swag.require(not failed.failureDiagnostic.detail.isEmpty())
    let error = expect cast(*ViewerErrorView, window.currentView)
    Swag.require(error.reasonLabel.text() == failed.failureDiagnostic.text())
    var offersHex = false
    for alternative in error.alternativeChoices where window.choices[alternative].key == "hex"
    {
        offersHex = true
    }

    Swag.require(offersHex)
}

// The shared slide reader reports a named legacy format.
#test
{
    let legacy = Testing.tempFilePath("scope-presentation-legacy-", ".ppt")
    let detail = String.from(Pptx.texts().err_LegacyFormat)
    defer discard catch File.delete(legacy)
    expect File.writeAllBytes(legacy, "Legacy presentation fixture")
    requireSlideDiagnostic(legacy, "pptx", .Unsupported, detail)
}

// A damaged presentation still offers direct inspection of its bytes.
#test
{
    let damaged = odpTestPackage("<draw:page><draw:frame>")
    let detail  = String.from(Odp.texts().err_Invalid)
    defer discard catch File.delete(damaged)
    requireSlideDiagnostic(damaged, "odp", .InvalidContent, detail)
}

// The shape budget of a Draw page is reported separately from malformed content.
#test
{
    var pages: StrConv.StringBuilder
    pages.appendString("<draw:page>")
    for _ in 2049
    {
        pages.appendString("<draw:rect svg:x='0in' svg:y='0in' svg:width='1in' svg:height='1in'/>")
    }

    pages.appendString("</draw:page>")
    let oversized = odgTestPackage(pages.moveToString(), rawPages: true)
    let detail    = String.from(Odg.texts().err_TooLarge)
    defer discard catch File.delete(oversized)
    requireSlideDiagnostic(oversized, "odg", .Limit, detail)
}
