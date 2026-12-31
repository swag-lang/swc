#global #[Swag.StrictSafety]
#global private

using Core, Gui, Pixel

// Results found below the folder in Details: the name, a file fact and the scope as chips, the location beside
// each name, a hidden item faded, and the skipped places at the end of the foot. Encre.
#[Swag.TestTag("golden")]
#test
{
    let root = Testing.tempFilePath("scope-search-golden-", "")
    expect Directory.create(root)
    defer discard catch Directory.delete(root, recurse: true)
    var host: Testing.HeadlessHost
    host.setup(960, 560)
    shipFrame(host)
    registerAppStrings(ref host.app.resources)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.onlineMovies    = false
    window.onlineMusic     = false
    window.showHiddenItems = true
    window.openExplorer(root)
    let explorer = unwrap window.explorer
    defer host.shutdown()
    completeExplorerCapture(ref host, explorer)
    explorer.setSearchBelow(true, "jconfig size:<1MB")
    completeSearch(ref host, explorer)

    // The traversal itself is measured elsewhere: these rows do not depend on this machine.
    for location, index in ["", "src", "src", "src/simd/x86_64", "build"]
    {
        let names = ["jconfig", "jconfig.h.in", "jconfigint.h.in", "jconfig-simd.asm", ".jconfig.cache"]
        explorer.entries.add({name: names[index], path: names[index], location: location, directory: index == 0,
                              size: 1_200 * index, when: {2026, 10, 12, 14, 26, 0, 0}, attempted: true})
    }

    explorer.search.progress.skipped = 2
    explorer.address.breadcrumb.clear()
    explorer.address.breadcrumb.addItem("Z:/", tag: "Z:/")
    explorer.address.breadcrumb.addItem("libjpeg-turbo", hasArrow: false, tag: "Z:/libjpeg-turbo")
    explorer.address.setText("Z:/libjpeg-turbo")
    explorer.address.refreshPath()
    explorer.fill()
    window.applyLayout()
    Swag.require(explorer.shown.count == 5 and explorer.scopeChip.isLocallyVisible())
    var image = host.render(window)
    Pixel.Testing.assertImageGolden(ref image, "explorer.search.results.encre")
}

// A filter that leaves nothing offers its two ways out under the sentence. Papier.
#[Swag.TestTag("golden")]
#test
{
    let root = Testing.tempFilePath("scope-search-empty-", "")
    expect Directory.create(Path.combine(root, "src"), recurse: true)
    defer discard catch Directory.delete(root, recurse: true)
    var host: Testing.HeadlessHost
    host.setup(880, 480)
    shipFrame(host)
    registerAppStrings(ref host.app.resources)
    host.theme.setLight()
    host.notify(.ThemeChanged)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.onlineMovies = false
    window.onlineMusic  = false
    window.openExplorer(root)
    let explorer = unwrap window.explorer
    defer host.shutdown()
    completeExplorerCapture(ref host, explorer)
    explorer.filter.setText("jconfig")
    explorer.address.breadcrumb.clear()
    explorer.address.breadcrumb.addItem("Z:/", tag: "Z:/")
    explorer.address.breadcrumb.addItem("libjpeg-turbo", hasArrow: false, tag: "Z:/libjpeg-turbo")
    explorer.address.setText("Z:/libjpeg-turbo")
    explorer.address.refreshPath()
    window.applyLayout()
    var image = host.render(window)
    Pixel.Testing.assertImageGolden(ref image, "explorer.search.empty.paper")
}
