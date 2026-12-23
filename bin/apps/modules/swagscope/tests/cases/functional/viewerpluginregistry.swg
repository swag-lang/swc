#global private

using Core, Gui, Viewers

func viewerRegistryFixturePath(name: string)->String => scopeTestFixturePath(name, #curlocation)

private func choicePlugin(registry: *const ViewerPluginRegistry, choice: *const ViewerPluginChoice)->*const Viewer.Plugin => ref registry.plugins[choice.pluginIndex]

private func choiceName(registry: *const ViewerPluginRegistry, choice: *const ViewerPluginChoice)->string => choicePlugin(registry, choice).displayName()

private func createTestPlugin(host: Viewer.Host)
{
    host.attachView(Wnd.create!{Wnd}(host.contentParent()))
}

private func testPlugin(key = "custom", selector = ".plug")->Viewer.Plugin
{
    var result: #returntype
    result.key          = key
    result.staticName   = "Custom"
    result.iconAtlas    = viewerIcons()
    result.create       = ref createTestPlugin
    result.smokeFixture = "plug/custom.plug"
    result.addSelectors(selector)
    return result
}

// A name the registry does not know is not the end of the question. Bytes that read as text reach
// the text surface whatever the file is called, and bytes that do not stay with the fallbacks.
#test
{
    let textFile   = Gui.Testing.tempFilePath("scope-index-", ".unknown")
    let binaryFile = Gui.Testing.tempFilePath("scope-index-", ".png")
    defer discard catch File.delete(textFile)
    defer discard catch File.delete(binaryFile)
    expect File.writeAllBytes(textFile, "plain UTF-8 text")
    expect File.writeAllBytes(binaryFile, [0x89_u8, 0x50_u8, 0x4E_u8, 0x47_u8, 0_u8, 0xFF_u8])

    let registry = createViewerPluginRegistry()
    Swag.require(registry.plugins.count == 29)
    for plugin in registry.plugins
    {
        Swag.require(plugin.apiVersion == Viewer.ApiVersion and
                     plugin.create != null and
                     plugin.iconAtlas != null)
    }

    let picture = registry.choices(binaryFile)
    Swag.require(picture.count == 3)
    Swag.require(choiceName(ref registry, ref picture[0]) == "Image")
    Swag.require(choiceName(ref registry, ref picture[1]) == "Binary")
    Swag.require(choiceName(ref registry, ref picture[2]) == "Hexadecimal")
    Swag.require(picture[0].source == .Extension and picture[0].selector == ".png")
    Swag.require(picture[1].source == .Fallback and picture[2].source == .Fallback)

    let unknown = registry.choices(textFile)
    Swag.require(unknown.count == 3)
    Swag.require(unknown[0].key == PlainText.ViewerKey)
    Swag.require(choiceName(ref registry, ref unknown[1]) == "Binary")
    Swag.require(choiceName(ref registry, ref unknown[2]) == "Hexadecimal")
    Swag.require(registry.explicitlySupports("clip.gif"))
    Swag.require(not registry.explicitlySupports("clip.bin"))
}

// Declared compound suffixes select an archive, and so does a bare Zstandard stream.
#test
{
    let registry = createViewerPluginRegistry()
    for name, index in ["package.pkg.tar.zst", "PACKAGE.TAR.ZST", "package.tzst"]
    {
        let choices = registry.choices(name)
        Swag.require(choices[0].key == "archive" and choices[0].source == .Extension)
        Swag.require(choices[0].selector == (index == 2 ? ".tzst" : ".tar.zst"))
        var icon: u64
        Swag.require(registry.namePlugin(name, ref icon) and registry.plugins[icon].key == "archive")
    }

    // A bare stream opens as its decoded payload, with Binary still offered for the container itself.
    let compressed = registry.choices("payload.zst")
    var binary     = false
    for choice in compressed where choice.key == "binary" and choice.selector == ".zst"
    {
        binary = true
    }

    Swag.require(compressed[0].key == "archive" and compressed[0].selector == ".zst" and binary)
}

// The glyph of a row comes from the first plugin, in the order they were registered, with a
// selector that names the file, and from the first wildcard when none does.
#test
{
    var registry: ViewerPluginRegistry
    var index:    u64
    Swag.require(not registry.namePlugin("file.plug", ref index))

    var fallback = testPlugin("fallback", "*")
    fallback.addSelectors(".late")
    expect registry.register(#move fallback)
    expect registry.register(testPlugin("first", ".plug"))
    expect registry.register(testPlugin("second", ".plug"))
    expect registry.register(testPlugin("whole", "makefile"))
    expect registry.register(testPlugin("compound", ".tar.plug"))
    expect registry.register(testPlugin("dotted", ".profile"))

    func keyOf(registry: *const ViewerPluginRegistry, name: string)->String
    {
        var index: u64
        return registry.namePlugin(name, ref index) ? registry.plugins[index].key : String{}
    }

    Swag.require(keyOf(ref registry, "folder/File.PLUG") == "first")
    Swag.require(keyOf(ref registry, "folder/Makefile") == "whole")
    Swag.require(keyOf(ref registry, "makefile.other") == "fallback")
    Swag.require(keyOf(ref registry, "other.late") == "fallback")

    // A plugin registered earlier keeps a name a compound selector ends too, and a name that is
    // nothing but the selector has no such extension.
    Swag.require(keyOf(ref registry, "file.tar.plug") == "first")
    Swag.require(keyOf(ref registry, ".tar.plug") == "first")
    Swag.require(keyOf(ref registry, "tar.plug.gone") == "fallback")
    Swag.require(keyOf(ref registry, ".profile") == "dotted")
    Swag.require(keyOf(ref registry, "") == "fallback")
}

// Looking a name up finds the plugin a scan of the registry finds first, for every selector it
// holds, alone and behind another extension.
#test
{
    func namesFile(selector, name: string)->bool
    {
        // A name that is only `.tar.gz` has the extension `.gz` and no compound one.
        if selector == name
        {
            return selector[0] != '.' or not Utf8.contains(selector[1 to], ".")
        }

        return selector[0] == '.' and Utf8.endsWith(name, selector)
    }

    let registry = createViewerPluginRegistry()
    for plugin in registry.plugins
    {
        for selector in plugin.selectors where deref selector != "*"
        {
            let dotted = (deref selector)[0] == '.'
            for stem in ["", "name", "name.tar", "NAME.Old"]
            {
                var name = String.from(dotted ? stem : "")
                name += deref selector

                let lowered  = name.toLower()
                var expected = Swag.U64.Max
                for other, position in registry.plugins where expected == Swag.U64.Max
                {
                    for candidate in other.selectors where namesFile(candidate.toString(), lowered)
                    {
                        expected = position
                    }
                }

                var found: u64
                Swag.require(registry.namePlugin(name, ref found) and found == expected, name.toString())
            }
        }
    }
}

// Every descriptor carries one extension-qualified fixture path, and that file discovers the descriptor
// through the same generic selector and probe phases used by the application.
#test
{
    let registry = createViewerPluginRegistry()
    for plugin, i in registry.plugins
    {
        Swag.require(Utf8.contains(plugin.smokeFixture.toString(), "/"))
        let fixture = viewerRegistryFixturePath(plugin.smokeFixture)
        Swag.require(File.exists(fixture))

        var found: bool
        for choice in registry.choices(fixture) where choice.key == plugin.key
        {
            found = true
            break
        }

        Swag.require(found)
        for other, j in registry.plugins where j > i
        {
            Swag.require(plugin.smokeFixture != other.smokeFixture)
        }
    }
}

// Every document viewer describes its current file through the one application information sheet.
// Archives enter Explorer directly and are covered by its selection information tests.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()

    let registry = createViewerPluginRegistry()
    var host: Testing.HeadlessHost
    let window   = createFramedViewerWindow(ref host, false)
    for plugin in registry.plugins where plugin.key != "archive"
    {
        let file = viewerRegistryFixturePath(plugin.smokeFixture)
        window.openFile(file, remember: false)
        completeQueuedViewerFile(ref host, window)
        Swag.require(window.choices.count != 0, plugin.key.toString())
        for choice, index in window.choices where choice.key == plugin.key
        {
            window.selectViewer(cast(u32, index))
            completeQueuedViewerFile(ref host, window)
            break
        }

        Swag.require(window.choices[window.activeChoiceIndex].key == plugin.key)
        window.toggleInformation()
        if window.information.hasMediaSelection()
        {
            window.infoSheet.selectPage(1)
        }

        let information = window.infoSheet.text()
        Swag.require(window.infoSheet.isLocallyVisible())
        Swag.require(Utf8.contains(information, plugin.displayName()))
        Swag.require(Utf8.contains(information, Path.fileName(plugin.smokeFixture) orelse ""))
        Swag.require(window.infoSheet.action == null and window.infoSheet.secondary == null)
        window.toggleInformation()
    }
}

#test
{
    let registry = createViewerPluginRegistry()
    Swag.require(registry.explicitlySupports("Makefile"))
    Swag.require(registry.explicitlySupports("DOCKERFILE"))
    Swag.require(registry.explicitlySupports("CMakeLists.txt"))
    Swag.require(registry.explicitlySupports(".gitignore"))

    let html = registry.choices("page.html")
    Swag.require(choiceName(ref registry, ref html[0]) == "HTML" and choiceName(ref registry, ref html[1]) == "Code")
    let makefile = registry.choices("Makefile")
    Swag.require(choiceName(ref registry, ref makefile[0]) == "Code")
    Swag.require(makefile[0].source == .FileName and makefile[0].selector == "makefile")
    Swag.require(choiceName(ref registry, ref registry.choices("Dockerfile")[0]) == "Code")
    Swag.require(choiceName(ref registry, ref registry.choices("CMakeLists.txt")[0]) == "Code")
    Swag.require(choiceName(ref registry, ref registry.choices(".gitignore")[0]) == "Code")

    let tableChoices = registry.choices("data.csv")
    Swag.require(choiceName(ref registry, ref tableChoices[0]) == "Table" and
                 tableChoices[1].key == "binary" and
                 tableChoices[2].key == "hex")
    Swag.require(registry.choices("family.ttf")[0].key == "font")
    Swag.require(registry.choices("outlines.otf")[0].key == "font")
    Swag.require(registry.choices("movie.mp4")[0].key == "video")
    Swag.require(registry.choices("movie.mkv")[0].key == "video")
    Swag.require(registry.choices("score.mid")[0].key == "midi")
    Swag.require(registry.choices("scene.glb")[0].key == "model")
    Swag.require(registry.choices("dialogue.srt")[0].key == "subtitle")
    let openDocumentChoices = registry.choices("budget.ods")
    Swag.require(openDocumentChoices[0].key == "ods" and
                 openDocumentChoices[1].key == "archive" and
                 openDocumentChoices[2].key == "binary" and
                 openDocumentChoices[3].key == "hex")
    Swag.require(registry.choices("bundle.zip")[0].key == "archive")

    const SoundFiles: [14] string = ["sound.wav", "sound.flac", "sound.mp3", "sound.aac", "sound.ac3", "sound.eac3", "sound.ec3", "sound.dts", "sound.ogg", "sound.oga", "sound.opus", "sound.mka", "sound.wv", "sound.ape"]
    for file in SoundFiles
    {
        Swag.require(registry.choices(file)[0].key == "sound")
    }
}

// The interpreter line claims an extensionless script before wildcard plugins.
#test
{
    let fileName = Gui.Testing.tempFilePath("scope-shebang-", "")
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, "#!/usr/bin/env python3\nprint('hello')\n")

    let registry = createViewerPluginRegistry()
    let choices  = registry.choices(fileName)
    Swag.require(choices[0].key == "code" and
                 choices[1].key == PlainText.ViewerKey and
                 choices[2].key == "binary" and
                 choices[3].key == "hex")
    Swag.require(Code.detectLanguage(fileName) == .Python)
}

// A format whose bytes are text is offered twice: as the document it is, then as the source it is
// made of. A format whose bytes are not stays with the viewer that understands them.
#test
{
    let registry = createViewerPluginRegistry()

    let markdown = registry.choices(viewerRegistryFixturePath("md/comprehensive.md"))
    Swag.require(markdown.count == 4)
    Swag.require(markdown[0].key == "markdown" and
                 markdown[1].key == PlainText.ViewerKey and
                 markdown[2].key == "binary" and
                 markdown[3].key == "hex")

    let source = registry.choices(viewerRegistryFixturePath("cpp/sample.cpp"))
    Swag.require(source[0].key == "code" and source[1].key == PlainText.ViewerKey)

    let table = registry.choices(viewerRegistryFixturePath("csv/sample.csv"))
    Swag.require(table[0].key == "table" and table[1].key == PlainText.ViewerKey)

    let subtitles = registry.choices(viewerRegistryFixturePath("srt/sample.srt"))
    Swag.require(subtitles[0].key == "subtitle" and subtitles[1].key == PlainText.ViewerKey)

    let page = registry.choices(viewerRegistryFixturePath("html/sample.html"))
    Swag.require(page[0].key == "html" and page[1].key == "code" and page[2].key == PlainText.ViewerKey)

    for choice in registry.choices(viewerRegistryFixturePath("pdf/sample.pdf"))
    {
        Swag.require(choice.key != PlainText.ViewerKey)
    }

    for choice in registry.choices(viewerRegistryFixturePath("ttf/arabic.ttf"))
    {
        Swag.require(choice.key != PlainText.ViewerKey)
    }
}

// A name that says nothing leaves the file to say it. Every format that opens on a signature is
// recognized through a copy renamed to an extension nothing claims.
#test
{
    const Fixtures: [6] string = ["pdf/sample.pdf", "mid/sample.mid", "ttf/arabic.ttf", "zip/archive.zip", "html/sample.html", "otf/cjk.otf"]
    const Keys:     [6] string = ["pdf", "midi", "font", "archive", "html", "font"]

    let registry = createViewerPluginRegistry()
    for fixture, index in Fixtures
    {
        let renamed = Gui.Testing.tempFilePath("scope-sniff-", ".unknown")
        defer discard catch File.delete(renamed)
        expect File.duplicate(renamed, viewerRegistryFixturePath(fixture))
        let choices = registry.choices(renamed)
        Swag.require(choices[0].key == Keys[index] and choices[0].source == .Content)
        for _, pluginIndex in registry.plugins
        {
            var offered = false
            for choice in choices where choice.pluginIndex == pluginIndex
            {
                offered = true
                break
            }

            Swag.require(registry.offersViewer(renamed, pluginIndex) == offered)
        }
    }
}

// Text is text whichever encoding spells it, and a file with no extension at all is still read
// rather than dumped as bytes.
#test
{
    var utf16: Array!{u8}
    utf16.add(0xFF)
    utf16.add(0xFE)
    for c in "a wide export nothing claims"
    {
        utf16.add(cast(u8, c))
        utf16.add(0)
    }

    let fileName = Gui.Testing.tempFilePath("scope-wide-", "")
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, utf16.toSlice())

    let registry = createViewerPluginRegistry()
    Swag.require(registry.choices(fileName)[0].key == PlainText.ViewerKey)

    // Deciding an encoding is not accepting the file: bytes that decode into control characters
    // are not offered as a page of text.
    var binary: Array!{u8}
    for i in 512_u32
    {
        binary.add(cast(u8, ((i * 7) & 0xFF)))
    }

    let opaque = Gui.Testing.tempFilePath("scope-opaque-", "")
    defer discard catch File.delete(opaque)
    expect File.writeAllBytes(opaque, binary.toSlice())
    Swag.require(registry.choices(opaque)[0].key == "binary")
}

// Stable keys and icon contexts belong to descriptors rather than hard-coded choice variants.
#test
{
    let registry = createViewerPluginRegistry()
    for plugin, i in registry.plugins
    {
        Swag.require(not plugin.key.isEmpty() and plugin.key == plugin.key.toLower())
        for other, j in registry.plugins where j > i
        {
            Swag.require(plugin.key != other.key and plugin.iconIndex != other.iconIndex)
        }
    }

    let movie = registry.choices("movie.mp4")
    Swag.require(movie[0].key == "video" and ViewerIconValues[choicePlugin(ref registry, ref movie[0]).iconIndex] == .Video)
    Swag.require(movie[1].key == "binary" and ViewerIconValues[choicePlugin(ref registry, ref movie[1]).iconIndex] == .Binary)
    Swag.require(movie[2].key == "hex" and ViewerIconValues[choicePlugin(ref registry, ref movie[2]).iconIndex] == .Hex)

    let plain = Gui.Testing.tempFilePath("scope-keys-", ".txt")
    defer discard catch File.delete(plain)
    expect File.writeAllBytes(plain, "plain UTF-8 text")
    let readable = registry.choices(plain)
    Swag.require(readable[0].key == PlainText.ViewerKey)
    Swag.require(ViewerIconValues[choicePlugin(ref registry, ref readable[0]).iconIndex] == .Text)
}

// A descriptor unknown to the built-in registry participates in discovery and creation without
// adding a choice kind, editing the window, or learning any host implementation type.
#test
{
    var registry     = createViewerPluginRegistry()
    let builtInCount = registry.plugins.count
    expect registry.register(testPlugin())
    let choices = registry.choices("sample.plug")
    Swag.require(choices[0].key == "custom")

    var host: Testing.HeadlessHost
    host.setup(320, 200)
    var session = openTestViewer(deref choicePlugin(ref registry, ref choices[0]), ref host.root, "sample.plug")
    Swag.require(session.view != null and session.failureReason.isEmpty())

    var duplicate = testPlugin()
    var duplicateErrorOutcome: Swag.Error
    discard catch registry.register(#move duplicate) into duplicateErrorOutcome
    let duplicateError = duplicateErrorOutcome.value()
    Swag.require(duplicateError != null)

    var incompatible = testPlugin("future", ".future")
    incompatible.apiVersion = Viewer.ApiVersion + 1
    var versionErrorOutcome: Swag.Error
    discard catch registry.register(#move incompatible) into versionErrorOutcome
    let versionError = versionErrorOutcome.value()
    Swag.require(versionError != null)

    var emptySelector = testPlugin("empty")
    emptySelector.selectors.add("")
    var selectorErrorOutcome: Swag.Error
    discard catch registry.register(#move emptySelector) into selectorErrorOutcome
    let selectorError = selectorErrorOutcome.value()
    Swag.require(selectorError != null and registry.plugins.count == builtInCount + 1)
}

// Folder navigation groups files by explicitly registered plugins, with extension equality only
// when neither file has a named plugin.
#test
{
    var registry = createViewerPluginRegistry()
    expect registry.register(testPlugin("manifest", "manifest.foo"))
    Swag.require(registry.sharesViewer("a.png", "B.JPG"))
    Swag.require(registry.sharesViewer("a.png", "leica.RWL"))
    Swag.require(registry.sharesViewer("a.png", "sony.SR2"))
    Swag.require(registry.sharesViewer("a.png", "hasselblad.FFF"))
    Swag.require(not registry.sharesViewer("a.png", "b.wav"))
    Swag.require(registry.sharesViewer("x.foo", "y.FOO"))
    Swag.require(not registry.sharesViewer("x.foo", "y.bar"))
    Swag.require(not registry.sharesViewer("a.png", "x.foo"))
    Swag.require(registry.sharesViewer("a.png", "kodak.KDC"))

    var files: Array!{String}
    for name in ["B.JPG", "manifest.foo", "y.FOO", "b.wav", "capture.IIQ", "a.png", "x.foo", "scan.DCR", "phone.HEIC"]
    {
        files.add(name)
    }

    let pictures = registry.filesSharingViewer("a.png", files.toSlice())
    Swag.require(pictures.count == 5 and
                 pictures[0] == "B.JPG" and
                 pictures[1] == "capture.IIQ" and
                 pictures[2] == "a.png" and
                 pictures[3] == "scan.DCR" and
                 pictures[4] == "phone.HEIC")
    let image = registry.choices("capture.IIQ")[0].pluginIndex
    Swag.require(registry.offersViewer("B.JPG", image) and not registry.offersViewer("b.wav", image))
    Swag.require(registry.offersViewer("palette.AVIF", image))

    let unknown = registry.filesSharingViewer("x.foo", files.toSlice())
    Swag.require(unknown.count == 2 and unknown[0] == "y.FOO" and unknown[1] == "x.foo")
    let named = registry.filesSharingViewer("manifest.foo", files.toSlice())
    Swag.require(named.count == 1 and named[0] == "manifest.foo")
}
