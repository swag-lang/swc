#global private

using Swag, Core, Pixel

struct FileTileFactsProbe
{
    using wnd:   Wnd
    tile:        Math.Rectangle = {20, 10, 180, 50}
    factsRect:   Math.Rectangle
    called:      bool
    showCaption: bool = true
}

impl IWnd for FileTileFactsProbe
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        var content = FileTile.Content{name: "Preview", facts: "Replaced", detail: "1280 x 800"}
        var options: FileTile.Options
        options.showCaption  = .showCaption
        options.factsPainter = func|probe = me|(_, painter, rect)
        {
            probe.called    = true
            probe.factsRect = rect

            // A hostile overdraw must not cover the caption, detail, or neighboring tile.
            painter.fillRect({0, 0, 240, 140}, Argb.Magenta)
        }

        FileTile.paint(me, evt.paintContext.painter, .tile, ref content, options)
    }
}

// A custom metadata mark stays in the space left by the trailing detail.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 140)
    let probe = Wnd.create!{FileTileFactsProbe}(ref host.root, {0, 0, 240, 140})
    let image = host.renderSettled()
    Swag.require(probe.called and probe.factsRect.width > 0)
    Swag.require(probe.factsRect.x == probe.tile.x)
    Swag.require(probe.factsRect.right() < probe.tile.right())
    let x = cast(s32, probe.factsRect.x + 1)
    let y = cast(s32, probe.factsRect.vertCenter())
    Swag.require(image.pixelColor(x, y).argb == cast(u32, Argb.Magenta))
    Swag.require(image.pixelColor(10, y).argb != cast(u32, Argb.Magenta))
    Swag.require(image.pixelColor(cast(s32, probe.tile.right() - 1), y).argb != cast(u32, Argb.Magenta))
    Swag.require(image.pixelColor(x, cast(s32, probe.factsRect.y - 1)).argb != cast(u32, Argb.Magenta))

    probe.called      = false
    probe.showCaption = false
    probe.invalidate()
    discard host.renderSettled()
    Swag.require(not probe.called)

    probe.called      = false
    probe.showCaption = true
    let font = host.theme.createDefaultFontFs(host.theme.metrics.fileTile_FactsFontSize)
    probe.tile.width = Painter.measureStringSnapped("1280 x 800", font, deviceScale: probe.deviceScale()) + 1
    probe.invalidate()
    discard host.renderSettled()
    Swag.require(not probe.called)
}

// At fractional scaling the detail ends at the tile edge and the name scrolls only past the tile.
#test
{
    var host: Testing.HeadlessHost
    host.setup(360, 180, dpiScale: 1.5)
    let probe = Wnd.create!{FileTileFactsProbe}(ref host.root, {0, 0, 360, 180})
    discard host.renderSettled()
    let mono  = host.theme.createDefaultFontFs(host.theme.metrics.fileTile_FactsFontSize)
    let width = Painter.measureStringSnapped("1280 x 800", mono, deviceScale: probe.deviceScale())
    Swag.require(Math.isEqualEpsilon(probe.factsRect.right() + host.theme.metrics.fileTile_Inset + width, probe.tile.right(), 0.01))
    let name = "Contact sheet.png"
    let room = Painter.measureStringSnapped(name, nnFont(probe.font().regular), deviceScale: probe.deviceScale()) + 1
    Swag.require(not FileTile.nameScrollTicks(probe, name, room))
    Swag.require(FileTile.nameScrollTicks(probe, name, room - 2) > 0)
}

struct FileTileStackProbe
{
    using wnd: Wnd
    kind:      FileTile.SpecimenKind
    painted:   bool
}

impl IWnd for FileTileStackProbe
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        var content = FileTile.Content{name: "report.pdf", facts: "PDF", detail: "1 KB"}
        content.specimen.kind = .kind
        FileTile.paint(me, evt.paintContext.painter, {10, 10, 180, 180}, ref content, {})
        .painted = true
    }
}

// A specimen whose count is not read yet draws its front sheet alone.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 200)
    let probe = Wnd.create!{FileTileStackProbe}(ref host.root, {0, 0, 200, 200})
    for kind in [FileTile.SpecimenKind.Pages, .Comic, .Slides]
    {
        probe.kind    = kind
        probe.painted = false
        probe.invalidate()
        discard host.renderSettled()
        Swag.require(probe.painted)
    }
}

struct FileTileArrivalProbe
{
    using wnd: Wnd
    picture:   Texture
    opacity:   f32 = 1
    folder:    bool
}

impl IWnd for FileTileArrivalProbe
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        var inside: [1] FileTile.FolderItem
        inside[0].texture = .picture
        var content = FileTile.Content{name: "Preview", texture: .folder ? Texture{} : .picture}
        content.folder = .folder
        content.held   = 1
        content.inside = inside[0 until 1]
        FileTile.paint(me, evt.paintContext.painter, {20, 10, 120, 90}, ref content, FileTile.Options{showCaption: false, imageOpacity: .opacity})
    }
}

// A picture comes in over its cell, alone or among what a folder holds.
#test
{
    var host: Testing.HeadlessHost
    host.setup(160, 120)
    defer host.shutdown()
    var pixels = Image.create(32, 32, .BGR8)
    pixels.fill(Argb.White)
    let probe = Wnd.create!{FileTileArrivalProbe}(ref host.root, {0, 0, 160, 120})
    probe.picture = host.app.renderer.addImage(pixels)
    for folder in [false, true]
    {
        probe.folder = folder
        var levels: [3] u8
        for opacity, index in [0.0, 0.5, 1.0]
        {
            probe.opacity = opacity
            probe.invalidate()
            let image = host.renderSettled()
            levels[index] = image.pixelColor(80, 60).g
        }

        Swag.require(levels[0] < levels[1] and levels[1] < levels[2])
    }

    host.app.renderer.removeTexture(ref probe.picture)
}
