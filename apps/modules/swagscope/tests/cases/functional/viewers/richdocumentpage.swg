#global private

using Core, Gui

// What the two readings of the next page produce, and what holds the reading of the whole document.
private var g_Opening:  String
private var g_Whole:    String
private var g_Release:  Sync.Event
private var g_Failures: u32

internal struct StagedDocument
{
    internal html: String
}

impl StagedDocument
{
    internal mtd const details()->String => "whole"

    internal func load(_: string)->StagedDocument fail
    {
        Swag.require(try g_Release.waitFor(30_s))
        if g_Whole.isEmpty()
        {
            fail Errors.InvalidFormatError{"whole document"}
        }

        return {html: g_Whole}
    }

    internal func loadOpening(_: string)->StagedDocument fail
    {
        if g_Opening == "damaged"
        {
            fail Errors.InvalidFormatError{"opening"}
        }

        return {html: g_Opening}
    }
}

private alias StagedPage = RichDocumentPage!{StagedDocument}

private var g_Preparing: string = "Preparing"

private func createStagedPage(host: Viewer.Host)
{
    let page = StagedPage.create(host, "staged", ref g_Preparing, func(_) => HtmlStyle.theme(), withOutline: false, loadOpening: ref StagedDocument.loadOpening)
    page.dockStyle = .Center
}

// Opens a page whose whole document is held back, and lets its opening arrive.
private func openStagedPage(host: *Testing.HeadlessHost, opening, whole: string, services: Viewer.HostServices = {})->ViewerSession
{
    g_Opening = opening
    g_Whole   = whole
    g_Release = Sync.Event.create()
    host.setup(500, 400)
    let session = openTestViewer(testViewerPlugin(ref createStagedPage), ref host.root, "fixture.staged", services: services)
    let page    = assume cast(*StagedPage, session.view)
    host.root.applyLayout()
    completeViewerBackgroundLoad(host, ref page.opening)
    return session
}

private func finishStagedPage(host: *Testing.HeadlessHost, session: *const ViewerSession)
{
    g_Release.signal()
    let page = assume cast(*StagedPage, session.view)
    completeViewerBackgroundLoad(host, ref page.load)
    completeLoading(host, "the document page to load", func|session|()->bool => session.isLoading!())

    Swag.require(not session.isLoading!())
}

private func stagedParagraphs(count: u32)->String
{
    var result: String = "<html><body>"
    for index in count
    {
        result += Format.toString("<p id='p%'>Paragraph % holds a few words of text, and the needle.</p>", index, index)
    }

    result += "</body></html>"
    return result
}

// The opening is readable at once, while everything that needs the document still waits for it.
#test
{
    if Swag.workerCount() < 2
    {
        return
    }

    // The two sizes are on both sides of the one from which the view lays a document out on a worker.
    for count in [200_u32, 6000]
    {
        var host: Testing.HeadlessHost
        let session = openStagedPage(ref host, stagedParagraphs(60), stagedParagraphs(count))
        let page    = assume cast(*StagedPage, session.view)
        let view    = unwrap page.view
        Swag.require(session.isLoading!() and not session.needsLoadingOverlay!())
        Swag.require(page.document.html.isEmpty())

        // A search never answers for the opening alone.
        var matches: Array!{Viewer.SearchMatch}
        var progress = 0_u64
        Swag.require(not session.collectMatches!("needle", {}, ref progress, ref matches) and matches.isEmpty())

        // The reader stays at the passage reached in the opening.
        Swag.require(view.navigateToFragment("#p30"))
        let passage = view.readingPosition().sourceByteOffset()
        Swag.require(passage > 0)
        finishStagedPage(ref host, ref session)
        Swag.require(page.view == view and view.readingPosition().sourceByteOffset() == passage)
        Swag.require(session.collectMatches!("needle", {}, ref progress, ref matches) and matches.count == count)
        Swag.require(session.retire!())
    }
}

// Only the reading of the whole document reports a failure.
#test
{
    if Swag.workerCount() < 2
    {
        return
    }

    g_Failures = 0
    var services: Viewer.HostServices
    services.reportFailure = func(_, _) { g_Failures += 1 }

    // A failed opening, or an empty one, leaves the page waiting.
    for opening in ["damaged", ""]
    {
        var host: Testing.HeadlessHost
        let session = openStagedPage(ref host, opening, stagedParagraphs(3), services)
        let page    = assume cast(*StagedPage, session.view)
        Swag.require(not page.view and
                     session.isLoading!() and
                     session.needsLoadingOverlay!() and
                     g_Failures == 0)
        finishStagedPage(ref host, ref session)
        Swag.require(page.view != null and g_Failures == 0)
    }

    var host: Testing.HeadlessHost
    let session = openStagedPage(ref host, stagedParagraphs(60), "", services)
    let page    = assume cast(*StagedPage, session.view)
    Swag.require(page.view != null and g_Failures == 0)
    g_Release.signal()
    page.load.task.wait()
    host.pump()
    Swag.require(g_Failures == 1)
}

// A page is given up while its opening is on screen: it goes once the reading under way has let go of it.
#test
{
    if Swag.workerCount() < 2
    {
        return
    }

    var host: Testing.HeadlessHost
    let session = openStagedPage(ref host, stagedParagraphs(60), stagedParagraphs(200))
    let page    = assume cast(*StagedPage, session.view)
    Swag.require(not session.retire!())
    g_Release.signal()
    page.load.task.wait()
    host.pump()
    Swag.require(session.retire())
    Swag.require(page.document.html.isEmpty())
    page.destroy()
    host.pump()
}
