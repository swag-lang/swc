#global #[Swag.StrictSafety]
#global private

using Core, Gui, Viewers

// The MCP catalog discovers the active reader's typed command and queues the same GUI event.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("txt/comprehensive.txt"), true)
    defer host.shutdown()

    let catalog = expect window.lens.listMcpCommands(#raw """{"query":"scope.text.setZoom"}""")
    Swag.require(Utf8.contains(catalog, "scope.text.setZoom") and Utf8.contains(catalog, #raw """{\"percent\":125}"""))
    let call = expect window.lens.runMcpCommand(#raw """{"name":"scope.text.setZoom","arguments":{"percent":125}}""")
    Swag.require(Utf8.contains(call, "queued"))
    host.pumpPostedEvents()

    let view = assume cast(*PlainText.Panel, window.currentView)
    Swag.require(view.zoomPercent == 125 and not window.lens.isOpen())
    var commands: Commands.Catalog
    expect window.lens.registerCommands(ref commands)
    expect commands.run(Lens.ApplicationTarget, "scope.text.setZoom", ["percent: 100"])
    Swag.require(view.zoomPercent == 100)
}

// Every command of the window has a handle the console of the lens reads, shorter than its stable
// name, and no other command ends with the same segment as it does.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("txt/comprehensive.txt"), true)
    defer host.shutdown()

    let names = window.lens.commandNames()
    Swag.require(names.count > 10)
    for report in Lens.HandleReport.audit(CommandLine.argumentViews(names.toSlice()).toSlice())
    {
        Swag.require(report.hasShort and report.shared.isEmpty())
    }
}

// Every command of the window says what it is for, in words of its own: the lens shows that
// purpose under the command line, and a description that only repeats the title tells nothing.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("txt/comprehensive.txt"), true)
    defer host.shutdown()

    for info in window.lens.commandInfos()
    {
        Swag.require(not info.description.isEmpty() and info.description != info.title, info.name.toString())
    }
}

// Whatever the reader, every command of its window says what it is for: each family of viewer
// is opened, and the commands it adds are held to the same rule as those of the text reader.
#test
{
    let fixtures: [..] const string = ["json/sample.json", "csv/sample.csv", "md/comprehensive.md", "html/page.html",
                                       "xml/sample.xml", "gif/imageset-animation.gif", "jpg/icc-profile.jpg", "mid/groove.mid",
                                       "mp3/sample.mp3", "srt/sample.srt", "xlsx/chart-groups.xlsx", "pdf/document-outline.pdf",
                                       "gltf/cube.gltf", "ttf/arabic.ttf", "pptx/area-chart.pptx", "zip/archive.zip",
                                       "hex/sample.hex", "docx/anchored-text-box.docx", "cbz/sample.cbz", "epub/christmas-carol.epub",
                                       "exe/console.exe", "ipynb/field-display.ipynb", "eml/sample.eml", "dcm/deflated.dcm",
                                       "glb/avocado.glb", "mp4/ffmpeg-h264-baseline.mp4", "ass/sample.ass", "lrc/sample.lrc",
                                       "dxf/north-basin.dxf", "djvu/survey-bundle.djvu", "dds/imageset-array.dds", "svg/dense-solid.svg",
                                       "odt/christmas-carol.odt", "ods/chart-callouts.ods", "odp/drawing-paint.odp", "psd/imageset-layers-0.psd",
                                       "rtf/alternate-picture.rtf", "vsdx/north-basin.vsdx", "tar/field-kit.tar", "wav/sample.wav",
                                       "ogg/sample.ogg", "tiff/imageset-pages-raw.tiff"]
    var missing: String
    for fixture in fixtures
    {
        var host: Testing.HeadlessHost
        let window = framedViewerWindow(ref host, scopeTestFixturePath(fixture), true)
        for info in window.lens.commandInfos()
        {
            if info.description.isEmpty() or info.description == info.title
            {
                missing.append(info.name.toString())
                missing.append(" ")
            }
        }

        host.shutdown()
    }

    Swag.require(missing.isEmpty(), missing.toString())
}
