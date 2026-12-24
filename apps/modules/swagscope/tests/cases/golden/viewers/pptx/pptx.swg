#global private

using Core, Gui, Pixel, Viewers

func assertWholeSlideReadout(view: *Pptx.Panel)
{
    let label = view.slideLabel
    let group = unwrap label.parent
    Swag.require(label.text() == Viewer.pageReading(.Slide, view.slide, view.presentation.slides.count))
    Swag.require(label.position.width >= Math.ceil(label.itf.measureContent({}).x))
    Swag.require(label.position.right() <= group.clientRect().right())
}

// A presentation's slide text in Papier.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("pptx/sample.pptx"), true, "viewer.pptx.slide")
}

// A presentation with an embedded photo in Encre.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("pptx/pictures.pptx"), false, "viewer.pptx.picture")
}

// Cached chart categories and values stay visible in Encre.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("pptx/chart.pptx"), false, "viewer.pptx.chart")
}

// Cached column categories and values stay visible in Encre.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("pptx/column-chart.pptx"), false, "viewer.pptx.column-chart")
}

// Table cells retain their row and column rhythm in Encre.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("pptx/table.pptx"), false, "viewer.pptx.table")
}

// Aligned and styled presentation text in Papier.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("pptx/formatted.pptx"), true, "viewer.pptx.formatted")
}

// An authored widescreen slide retains its text, photograph and master decoration in Encre.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("pptx/geometry.pptx"), false, "viewer.pptx.geometry.encre")
}

// The real producer's inherited title layout is visible beside its slide list in Papier.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/poi-sample.pptx"), true, 1000, 680)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    Swag.require(view.outline.headings.count == 2)
    window.sendCommandEvent(ViewerCommands.Outline)
    window.applyLayout()
    host.finishAnimations()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.inherited-layout.paper")
}

// A slide from the licensed real-world lecture deck retains its comparison diagrams.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/cluster-analysis.pptx"), false, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(9)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.cluster-analysis.encre")
}

// The lecture deck's callouts and clustered point markers render in Papier.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/cluster-analysis.pptx"), true, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(3)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.cluster-analysis.callouts.paper")
}

// Three cached distance matrices and their point table retain their authored geometry.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/chap2-data.pptx"), false, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(52)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertWholeSlideReadout(view)
    assertScopeImageGolden(ref image, "viewer.pptx.chap2-data.minkowski.encre")
}

// The OLE-backed graph and HTML-link slide stays inert and readable in the canvas.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/chap2-data.pptx"), false, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(15)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.chap2-data.graph-data.encre")
}

// The attribute/object annotations keep their authored curly braces in the slide canvas.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/chap2-data.pptx"), false, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(12)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.chap2-data.data-matrix-braces.encre")
}

// The OLE-backed coordinate plot omission stays explicit beside the native distance tables.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/chap2-data.pptx"), true, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(49)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.chap2-data.euclidean-distance.paper")
}

// The licensed Noise slide keeps its chart pair and Noisy measurement arrow on the canvas.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/chap2-data.pptx"), false, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(23)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.chap2-data.noise.encre")
}

// Text groups and their green band retain the source presentation's canvas arrangement.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/cluster-analysis.pptx"), true, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(6)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.cluster-analysis.exclusions.paper")
}

// The licensed density-cluster slide applies its source crop to the embedded diagram.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/cluster-analysis.pptx"), false, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(18)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertWholeSlideReadout(view)
    assertScopeImageGolden(ref image, "viewer.pptx.cluster-analysis.crop.encre")
}

// The second widescreen slide's three cards stay aligned at a narrower window size.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/geometry.pptx"), true, 800, 560)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(1)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.cards.paper")
}

// Theme-aware text reading keeps styled content legible without canvas-relative type sizes.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/poi-sample.pptx"), false, 820, 540)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(1)
    view.setTextMode(true)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.text.encre")
}

// The visual slide index beside an authored deck, with its second slide selected.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, width: 980, height: 590)
    defer host.shutdown()
    let window = workspace.primary
    window.openFile(scopeTestFixturePath("pptx/geometry.pptx"), remember: false)
    completeQueuedViewerFile(ref host, window)
    let deck = assume cast(*Pptx.Panel, window.currentView)
    deck.openPages()
    deck.showSlide(1)
    let image = host.renderSettled(ref host.surfaceWnd)
    assertScopeImageGolden(ref image, "viewer.pptx.thumbnails.encre")
}

// Opening a cell's slide index leaves its neighbor reading a different presentation.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host, light: true, width: 1280, height: 660)
    defer host.shutdown()
    workspace.openScene([scopeTestFixturePath("pptx/poi-sample.pptx"), scopeTestFixturePath("pptx/geometry.pptx")], .SideBySide)
    openViews(ref host, workspace)
    let scene = unwrap workspace.scene()
    let deck  = assume cast(*Pptx.Panel, scene.views[0].document!.currentView)
    deck.openPages()
    let image = host.renderSettled(ref host.surfaceWnd)
    assertScopeImageGolden(ref image, "viewer.pptx.thumbnails.grid.paper")
}

// Elbow connectors keep the preset route through flips, adjustments and turns in Encre.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/slide-transforms.pptx"), false, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(0)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.connectors.elbow.encre")
}

// Scaled and mirrored groups keep their authored text and stroke size in Encre.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/slide-transforms.pptx"), false, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(2)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.groups.scale.encre")
}

// Titles and bodies take their vertical anchor from the layout and master, and the layout's centered
// title and subtitle sit where Impress puts them, in Papier.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/text-anchor.pptx"), true, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(0)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.anchor.layout.paper")
}

// A title and a body placeholder keep the master's anchors in Encre.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/text-anchor.pptx"), false, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(1)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.anchor.inherited.encre")
}

// Text boxes and shapes anchor their text at the top, middle and bottom as authored, in Papier.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/text-anchor.pptx"), true, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(2)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.anchor.boxes.paper")
}

// Dashed straight connectors of every preset pattern keep their marks and gaps in Papier.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/connector-dashes.pptx"), true, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(0)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.connectors.dashes.paper")
}

// Dashed elbow connectors follow their preset path with the dash pattern running along it in Encre.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/connector-dashes.pptx"), false, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(1)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.connectors.dashes.elbow.encre")
}

// Adjusted preset outlines carry their gradients, dashes, shades and text areas in Papier.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/drawing/shapes.pptx"), true, 1100, 700)
    var image  = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.shapes.presets.paper")
}

// Custom outlines and curved connectors keep their curves and arrowheads in Encre.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/drawing/shapes.pptx"), false, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(1)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.shapes.curves.encre")
}

// A saved diagram drawing, a diagram known by its texts and a named omission share one slide in Papier.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/drawing/shapes.pptx"), true, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(2)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.shapes.diagram.paper")
}
