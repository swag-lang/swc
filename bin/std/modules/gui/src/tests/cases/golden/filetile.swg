#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Pixel

// One virtual surface paints every cell; no file owns a retained child window.
struct FileTileProbe
{
    using wnd: Wnd
    landscape: Texture
    portrait:  Texture
}

impl IWnd for FileTileProbe
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        let items = [FileTile.FolderItem{texture: .landscape}, FileTile.FolderItem{folder: true}, FileTile.FolderItem{texture: .portrait}, FileTile.FolderItem{icon: .theme().fileGlyph("notes.txt", false, 16)}]
        for index in 8
        {
            var rect    = Math.Rectangle{24 + cast(f32, index % 4) * 224, 24 + cast(f32, index / 4) * 238, 190, 140}
            var content = FileTile.Content{texture: .landscape, name: "A short name", facts: "2026 · image", detail: "16 KB"}
            var options: FileTile.Options
            switch index
            {
            case 0:
                content.name        = "Cover"
                content.captionIcon = .theme().fileGlyph("cover.png", false, 14)

            case 1:
                content.name    = "Whole image"
                options.fit     = .Contain
                options.hovered = true

            case 2:
                rect.height      = 180
                content.name     = "Landscape in a poster"
                content.badge    = "2:14"
                options.fit      = .Poster
                options.selected = true

            case 3:
                content.texture     = .portrait
                content.name        = "A long <literal> name & its complete ending.png"
                content.captionIcon = .theme().fileGlyph("photo.png", false, 14)
                content.facts       = "Long metadata stays clear of the size"
                options.hovered     = true
                options.selected    = true
                options.nameTick    = 70

            case 4:
                content.texture = {}
                content.folder  = true
                content.inside  = items
                content.held    = 12
                content.name    = "Documents"
                content.facts   = ""
                content.detail  = "12 items"

            case 5:
                content.texture     = .portrait
                options.showCaption = false
                options.selected    = true

            case 6:
                content.texture = {}
                content.folder  = true
                content.inside  = items[0 until 3]
                content.held    = 3
                content.name    = "Three inside"
                content.facts   = ""
                content.detail  = "3 items"
                options.hovered = true

            case 7:
                content.texture    = {}
                content.folder     = true
                content.held       = 0
                content.emptyLabel = "empty"
                content.name       = "Nothing yet"
                content.facts      = ""
                content.detail     = "empty"
                options.selected   = true
                options.focused    = true
            }

            let animate = FileTile.paint(me, evt.paintContext.painter, rect, ref content, options)
            Swag.require(animate == (index == 3))
        }
    }
}

// The renderer covers fitting, interaction and folder states once; application cases cover Papier.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(914, 470)
    var landscape = Image.create(79, 37, .RGB8)
    landscape.fillGradient(Color.fromArgb(0xFF316589), Color.fromArgb(0xFFE5B87A), Color.fromArgb(0xFF234D34), Color.fromArgb(0xFF793B68))
    var portrait = Image.create(37, 79, .RGB8)
    portrait.fillGradient(Color.fromArgb(0xFF793B68), Color.fromArgb(0xFFE5B87A))
    var wide = host.app.renderer.addImage(landscape)
    var tall = host.app.renderer.addImage(portrait)
    defer host.app.renderer.removeTexture(ref wide)
    defer host.app.renderer.removeTexture(ref tall)
    let probe = Wnd.create!{FileTileProbe}(ref host.root)
    probe.dockStyle = .Center
    probe.landscape = wide
    probe.portrait  = tall
    host.root.applyLayout()
    var image = host.render(ref host.root)
    Pixel.Testing.assertImageGolden(ref image, "filetile.ink")
}
