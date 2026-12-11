#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

func writeSlideResumeDeck()->String
{
    const Order         = """
        <p:presentation><p:sldIdLst>
        <p:sldId id="256" r:id="first"/><p:sldId id="257" r:id="middle"/><p:sldId id="258" r:id="last"/>
        </p:sldIdLst></p:presentation>
        """
    const Relationships = """
        <Relationships>
        <Relationship Id="first" Type="relationships/slide" Target="slides/first.xml"/>
        <Relationship Id="middle" Type="relationships/slide" Target="slides/middle.xml"/>
        <Relationship Id="last" Type="relationships/slide" Target="slides/last.xml"/>
        </Relationships>
        """
    const Slide         = "<p:sld><p:cSld><p:spTree><p:sp><p:txBody><a:p><a:r><a:t>%</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:cSld></p:sld>"
    let first    = Format.toString(Slide, "Beginning")
    let middle   = Format.toString(Slide, "Middle")
    let last     = Format.toString(Slide, "End")
    let contents = storedZipBytes([{name: "ppt/presentation.xml", bytes: cast([..] const u8, Order)},
                                   {name: "ppt/_rels/presentation.xml.rels", bytes: cast([..] const u8, Relationships)},
                                   {name: "ppt/slides/first.xml", bytes: cast([..] const u8, first.toString())},
                                   {name: "ppt/slides/middle.xml", bytes: cast([..] const u8, middle.toString())},
                                   {name: "ppt/slides/last.xml", bytes: cast([..] const u8, last.toString())}])
    let fileName = Testing.tempFilePath("scope-slide-resume-", ".pptx")
    discard expect File.writeAllBytes(fileName, contents.toSlice())
    return fileName
}

func writeSlideResumeDrawing()->String
{
    return odgTestPackage("""
        <draw:page draw:name="Beginning"><draw:rect svg:x="1cm" svg:y="1cm" svg:width="2cm" svg:height="2cm"/></draw:page>
        <draw:page draw:name="Middle"><draw:rect svg:x="4cm" svg:y="1cm" svg:width="2cm" svg:height="2cm"/></draw:page>
        <draw:page draw:name="End"><draw:rect svg:x="7cm" svg:y="1cm" svg:width="2cm" svg:height="2cm"/></draw:page>
        """, rawPages: true)
}

// All three readers resume their middle slide or page, with a different viewport and the same file revision.
#test
{
    let slides = writeSlideResumeDeck()
    let odp    = isolatedScopeFixture("odp/watershed.odp")
    let odg    = writeSlideResumeDrawing()
    defer discard catch File.delete(slides)
    defer discardIsolatedScopeFixture(odp)
    defer discard catch File.delete(odg)

    for fixture in [{file: slides, key: "pptx"}, {file: odp, key: "odp"}, {file: odg, key: "odg"}]
    {
        let fileName = fixture.file
        let original = expect File.version(fileName)
        var saved: String
        scope
        {
            var host: Testing.HeadlessHost
            host.setup(1_000, 610)
            let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
            window.systemPlaces.clear()
            window.openFile(fileName)
            completeQueuedViewerFile(ref host, window)
            Swag.require(window.choices[window.activeChoiceIndex].key == fixture.key and window.currentView is Pptx.Panel)
            let view = assume cast(*Pptx.Panel, window.currentView)
            Swag.require(view.presentation.slides.count == 3 and view.slide == 0)
            view.showSlide(1)
            window.captureResume()
            let point = unwrap window.resumePoint(fileName)
            Swag.require(point.page == 1 and point.pages == 3 and point.reading.fileIdentity.count != 0)
            saved = saveViewerState(window)
        }

        scope
        {
            var host: Testing.HeadlessHost
            host.setup(620, 480)
            let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
            loadViewerState(window, saved.toSlice())
            window.resumeFile(fileName)
            completeQueuedViewerFile(ref host, window)
            Swag.require(window.choices[window.activeChoiceIndex].key == fixture.key and window.currentView is Pptx.Panel)
            let view = assume cast(*Pptx.Panel, window.currentView)
            Swag.require(view.slide == 1 and
                         view.navigation.currentPage == 1 and
                         not window.readingState.restoring)

            // A remembered alternate remains the reader for this session.
            if fixture.key == "pptx"
            {
                for choice, index in window.choices where choice.key == "hex"
                {
                    window.selectViewer(cast(u32, index))
                    break
                }

                completeQueuedViewerFile(ref host, window)
                window.resumeFile(fileName)
                completeQueuedViewerFile(ref host, window)
                Swag.require(window.choices[window.activeChoiceIndex].key == "hex")
            }
        }

        let replacement = Testing.tempFilePath("scope-deck-replaced-", Path.lowercaseExtension(fileName))
        defer discard catch File.delete(replacement)
        let contents = expect File.readAllBytes(fileName)
        discard expect File.writeAllBytes(replacement, contents.toSlice())
        expect File.move(fileName, replacement)
        let current = expect File.version(fileName)
        Swag.require(current.size() == original.size() and not current.sameFile(original))

        var host: Testing.HeadlessHost
        host.setup(620, 480)
        let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
        loadViewerState(window, saved.toSlice())
        window.resumeFile(fileName)
        completeQueuedViewerFile(ref host, window)
        Swag.require(window.choices[window.activeChoiceIndex].key == fixture.key and window.currentView is Pptx.Panel)
        let view = assume cast(*Pptx.Panel, window.currentView)
        Swag.require(view.slide == 0 and not window.readingState.restoring)
    }
}

// A package replaced while its members are being opened cannot contribute a resume point.
#test
{
    let fileName    = writeSlideResumeDeck()
    let replacement = Format.toString("%.replacement", fileName)
    defer discard catch File.delete(fileName)
    defer discard catch File.delete(replacement)

    let original = expect File.version(fileName)
    let contents = expect File.readAllBytes(fileName)
    discard expect File.writeAllBytes(replacement, contents.toSlice())

    var registry = createViewerPluginRegistry()
    for ref plugin in registry.plugins where plugin.key == "pptx"
    {
        plugin.create = func(host)
        {
            func replaceDuringLoad(name: string)->Pptx.Presentation fail
            {
                try File.move(name, Format.toString("%.replacement", name))
                return try Pptx.loadPresentationFile(name)
            }

            Pptx.createPresentationViewer(host, ref replaceDuringLoad)
        }

        break
    }

    var host: Testing.HeadlessHost
    host.setup(860, 520)
    let window = ViewerWindow.create(ref host.surfaceWnd, #move registry)
    window.openFile(fileName)
    completeViewerWindowClassification(ref host, window)
    window.stopTimer(ref window.fileWatchTimer)
    completeQueuedViewerFile(ref host, window)

    Swag.require(window.fileWatch.current.version.sameVersion(original))
    let current = expect File.version(fileName)
    Swag.require(current.size() == original.size() and not current.sameFile(original))
    Swag.require(window.currentView is Pptx.Panel)
    let view = assume cast(*Pptx.Panel, window.currentView)
    Swag.require(view.presentation.slides.count == 3)
    view.showSlide(1)
    window.captureResume()
    Swag.require(not window.resumePoint(fileName), "Changing a package during load must discard its resume identity")
}
