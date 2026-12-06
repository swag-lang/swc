#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Pixel

// Command-stream goldens for widget painting.
//
// The headless suites next to this file check structure, geometry and events; none of them ever
// looks at what a widget *draws*. Painting a window tree into a bare painter and snapshotting the
// commands closes that gap without a GPU: a background that disappears, a border that stops being
// emitted, a disabled state that no longer changes anything, or a theme lookup returning the wrong
// color all show up as a line of diff. See [[Pixel.Testing.assertGolden]].
//
// These goldens are recorded at 'Batches' level: they hold the command sequence, the size of each
// batch, its bounds and its colors, but no texture coordinates. Colors are what most widget states
// come down to -- a disabled button draws the very same geometry as an enabled one -- so leaving
// them out would make those goldens indistinguishable. Texture coordinates are left out because
// they depend on where a glyph sits in its atlas.
func assertPaintGolden(host: *Testing.HeadlessHost, name: string, loc = #callerlocation)
{
    var painter: Painter
    var bc = PaintContext{painter: ref painter, renderer: host.app.renderer}

    painter.begin()
    host.root.paint(ref bc)
    painter.end()

    Pixel.Testing.assertGolden(ref painter, name, .Batches, loc)
}

// The empty root window, which every other golden here starts with.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 80)
    assertPaintGolden(ref host, "widget.root.empty")
}

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 80)
    discard PushButton.create(ref host.root, "Ok", {20, 20, 160, 40})
    assertPaintGolden(ref host, "widget.pushbutton")
}

// A disabled widget must paint differently: the theme picks disabled colors and the paint context
// carries the state down. An identical golden would mean the state never reached the painter.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 80)
    let btn = PushButton.create(ref host.root, "Ok", {20, 20, 160, 40})
    btn.disable()
    assertPaintGolden(ref host, "widget.pushbutton.disabled")
}

// A hidden widget must paint nothing at all.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 80)
    let btn = PushButton.create(ref host.root, "Ok", {20, 20, 160, 40})
    btn.hide()
    assertPaintGolden(ref host, "widget.pushbutton.hidden")
}

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 80)
    discard Label.create(ref host.root, "Hello", {20, 20, 160, 24})
    assertPaintGolden(ref host, "widget.label")
}

// Checked and unchecked must not produce the same commands: the check mark is a separate glyph or
// icon batch.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 80)
    discard CheckButton.create(ref host.root, "On", {20, 20, 160, 24})
    assertPaintGolden(ref host, "widget.checkbutton.unchecked")
}

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 80)
    let chk = CheckButton.create(ref host.root, "On", {20, 20, 160, 24})
    chk.toggle()
    assertPaintGolden(ref host, "widget.checkbutton.checked")
}

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 80)
    discard RadioButton.create(ref host.root, "One", {20, 20, 160, 24})
    assertPaintGolden(ref host, "widget.radiobutton")
}

// The filled part of a progress bar is a second rectangle over the track, so an empty and a
// half-filled bar differ by one batch.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 60)
    discard ProgressBar.create(ref host.root, {20, 20, 200, 20})
    assertPaintGolden(ref host, "widget.progressbar.empty")
}

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 60)
    let bar = ProgressBar.create(ref host.root, {20, 20, 200, 20})
    bar.setValue(0.5)
    assertPaintGolden(ref host, "widget.progressbar.half")
}

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 60)
    discard Slider.create(ref host.root, {20, 20, 200, 20})
    assertPaintGolden(ref host, "widget.slider")
}

// The spinner is drawn, not blitted, so its golden is the one that proves the ring exists at all:
// the phase is pinned first, because the paint that records it also advances the animation.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(64, 64)
    let spin = Spinner.create(ref host.root, {20, 20, 24, 24})
    spin.animationPhase = 0.25
    assertPaintGolden(ref host, "widget.spinner")
}

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 60)
    discard EditBox.create(ref host.root, "text", {20, 20, 200, 24})
    assertPaintGolden(ref host, "widget.editbox")
}

// Siblings paint in z-order, so the golden records the order the tree is walked in.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 120)
    discard PushButton.create(ref host.root, "A", {10, 10, 100, 30})
    discard PushButton.create(ref host.root, "B", {10, 50, 100, 30})
    discard Label.create(ref host.root, "C", {130, 10, 100, 30})
    assertPaintGolden(ref host, "widget.siblings.zorder")
}

// A clipping parent must push a clipping rectangle before painting its children, and a child fully
// outside it must emit nothing.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 120)
    let view = Wnd.create!{Wnd}(ref host.root, {10, 10, 100, 50})
    view.wndFlags.add(.ClipChildren)
    discard PushButton.create(view, "In", {5, 5, 60, 20})
    discard PushButton.create(view, "Out", {5, 200, 60, 20})
    assertPaintGolden(ref host, "widget.clipchildren")
}

// The standard page transition records the incoming subtree into an opacity layer and composites
// it at its presentation offset. Sampling halfway protects that paint-only contract.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 200)
    host.setReducedMotion(false)

    let tab   = Tab.create(ref host.root, {10, 10, 300, 180})
    let first = Wnd.create!{Wnd}(tab)
    let next  = Wnd.create!{Wnd}(tab)
    first.backgroundStyle = .View
    next.backgroundStyle  = .View
    discard Label.create(first, "First", {20, 20, 120, 30})
    discard Label.create(next, "Next", {20, 20, 120, 30})
    tab.setPageTransitions(true)
    tab.addItem("One", view: first)
    tab.addItem("Two", view: next)
    tab.setSelectedIndex(1)
    host.advanceAnimations(tab.themeMetrics().motion_PageSeconds * 0.5)

    let image = host.render()
    Pixel.Testing.assertImageGolden(ref image, "animation.tab.page.half")
}
