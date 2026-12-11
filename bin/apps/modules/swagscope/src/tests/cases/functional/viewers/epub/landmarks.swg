#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Gui.Testing, Viewers

// An EPUB landmark stays distinct in the outline and opens its spine destination.
#test
{
    var host: HeadlessHost
    let window = openFramedViewerWindow(ref host, scopeTestFixturePath("epub/navigation.epub"), true)
    let view   = assume cast(*Epub.Panel, window.currentView)

    Swag.require(view.contents.count == 4 and view.outline.headings.count == 4)
    let landmark = ref view.contents[2]
    Swag.require(landmark.landmark and landmark.title == "Not the contents" and landmark.chapter == 1)
    Swag.require(view.outline.headings[2].title == "Landmark: Not the contents")
    view.selectContents(2)
    completeQueuedViewerFile(ref host, window)
    Swag.require(view.chapter == 1 and view.chapterLabel.text() == Viewer.pageReading(.Chapter, 1, 2))
}
