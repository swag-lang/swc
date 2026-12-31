#global #[Swag.StrictSafety]
#global private

using Core, Gui, Pixel, Viewers

// Chart families, slide 1.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/chart-families.pptx"), false, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(0)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.charts.clustered.encre")
}

// Chart families, slide 2.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/chart-families.pptx"), true, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(1)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.charts.stacked.paper")
}

// Chart families, slide 3.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/chart-families.pptx"), false, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(2)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.charts.bar.encre")
}

// Chart families, slide 4.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/chart-families.pptx"), true, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(3)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.charts.barstacked.paper")
}

// Chart families, slide 5.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/chart-families.pptx"), false, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(4)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.charts.line.encre")
}

// Chart families, slide 6.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/chart-families.pptx"), true, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(5)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.charts.scatter.paper")
}

// Chart families, slide 7.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/chart-families.pptx"), false, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(6)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.charts.doughnut.encre")
}

// Chart families, slide 8.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/chart-families.pptx"), true, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(7)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.charts.pie.paper")
}

// Chart variants, slide 1.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/chart-variants.pptx"), true, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(0)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.charts.percent.paper")
}

// Chart variants, slide 2.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/chart-variants.pptx"), false, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(1)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.charts.smooth.encre")
}

// Chart variants, slide 3.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/chart-variants.pptx"), true, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(2)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.charts.area.paper")
}

// Chart variants, slide 4.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/chart-variants.pptx"), false, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(3)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.charts.areastacked.encre")
}

// Chart variants, slide 5.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/chart-variants.pptx"), true, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(4)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.charts.reversed.paper")
}

// Chart variants, slide 6.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/chart-variants.pptx"), false, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(5)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.charts.scatterlines.encre")
}

// Chart variants, slide 7.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/chart-variants.pptx"), true, 1100, 700)
    let view   = assume cast(*Pptx.Panel, window.currentView)
    view.showSlide(6)
    window.applyLayout()
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.pptx.charts.wrapped.paper")
}
