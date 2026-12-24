#global private

using Core, Gui, Gui.Testing

#[Swag.TestTag("golden")]
#test
{
    let path = goldenTempFile("Project notes.txt")
    defer discardIsolatedScopeFixture(path)
    discard expect File.writeAllText(path, "Project notes\n\nReview the first draft.\nSend the report to the team.\n")

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, false, width: 1120, height: 680)
    registerAppStrings(ref host.app.resources)
    expect host.app.setLanguage("fr")
    defer discard catch host.app.setLanguage(ReferenceLanguage)

    // The local NTFS volume refused its raw handle. The folder scan already supplied results.
    let lens = Lens.View.create(window)
    lens.addSource(.File, func|window|(results) { window.describeIndexedFiles(results, "C:") })
    var invocations: u64
    lens.addCatalogSource(func|ref invocations|(catalog) fail
    {
        let action = Commands.Binding{spec: {name: IndexRestartCommand, title: appStrings().lens_RestartForIndex,
                                             description: appStrings().help_RestartForIndex},
                                      invoke: func|ref invocations|(_, _, _) fail { invocations += 1 }}
        try catalog.join("scope.files", "File Index", [action])
    })
    let search = ref window.fileLensSearch
    search.timer = window.addTimer(100_ms)
    defer window.stopTimer(ref search.timer)
    search.query         = "report"
    search.revision      = fileIndexRevision()
    search.pageQuery     = search.query
    search.resultsQuery  = search.query
    search.results.count = 3
    search.page.add({path: "C:/Projects/Atlas/Field report.pdf"})
    search.page.add({path: "C:/Projects/Atlas/Quarterly report.docx"})
    search.page.add({path: "C:/Users/Camille/Documents/Report notes.txt"})

    lens.open("/report")
    host.finishAnimations()
    let section = unwrap lens.results.sections[0]
    Swag.require(section.entries.count == 3)
    Swag.require(lens.chosenEntry()!.title == "Field report.pdf")
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "lens.files.restart.encre")

    host.keyPress(.Tab)
    host.keyPress(.Return)
    Swag.require(invocations == 1 and lens.isOpen() and lens.query() == "/report")
    Swag.require(lens.chosenEntry()!.title == "Field report.pdf")
}
