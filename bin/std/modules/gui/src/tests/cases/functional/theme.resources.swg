#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Pixel

// Public embedded typefaces read the same compressed defaults as theme setup.
#test
{
    let defaultFace = expect Gui.embeddedTypeFace(false, .Regular)
    let fixedFace   = expect Gui.embeddedTypeFace(true, .Regular)
    Swag.require(defaultFace.familyName() == "Inter")
    Swag.require(fixedFace.familyName() == "Roboto Mono")
    var host: Testing.HeadlessHost
    host.setup(80, 60)
    Swag.require(host.theme.res.defaultTypeFaceR == defaultFace and
                 host.theme.res.defaultFsTypeFaceR == fixedFace)
    Swag.require(host.theme.res.defaultSerifTypeFaceR.familyName() == "Liberation Serif")
}

// Warm the embedded cache first, then open the same resource folder after two different edits.
// The live first theme keeps its art while the next theme reads the replacement.
#test
{
    var original: Testing.HeadlessHost
    original.setup(80, 60)
    let originalWidth = original.theme.res.imgWidgets.width
    let originalAtlas = original.theme.res.icons.atlas

    let root   = Path.combine(Env.getSpecialDirectory(.Temp).toString(), Format.toString("gui_theme_%", Guid64.random()).toString())
    let folder = Path.combine(root.toString(), "theme")
    expect Directory.create(root)
    defer discard catch Directory.delete(root, recurse: true)
    expect Directory.create(folder)
    let widgetsPath = Path.combine(folder.toString(), "widgets.svg")
    let iconsPath   = Path.combine(folder.toString(), "icons.svg")

    const Red = #raw """<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24"><rect width="24" height="24" fill="#ff0000"/></svg>"""
    const Blue = #raw """<svg xmlns="http://www.w3.org/2000/svg" width="48" height="24"><rect width="48" height="24" fill="#0000ff"/></svg>"""
    discard expect File.writeAllText(widgetsPath, Red)
    discard expect File.writeAllText(iconsPath, Red)
    var first: Testing.HeadlessHost
    first.app.resources.addFolder(root.toString())
    first.setup(80, 60)
    Swag.require(first.theme.res.imgWidgets.width == 24)
    let firstIcon = first.theme.res.icons.icon(0, 24, 1)
    Swag.require(firstIcon.imageList!.frameCount == 1)
    let firstPixels = first.theme.res.icons.atlas!.image(24)
    Swag.require(firstPixels.pixelColor(12, 12).argb == 0xFFFF0000)

    discard expect File.writeAllText(widgetsPath, Blue)
    discard expect File.writeAllText(iconsPath, Blue)
    var second: Testing.HeadlessHost
    second.app.resources.addFolder(root.toString())
    second.setup(80, 60)
    Swag.require(second.theme.res.imgWidgets.width == 48)
    Swag.require(second.theme.res.icons.icon(0, 24, 1).imageList!.frameCount == 2)
    let secondPixels = second.theme.res.icons.atlas!.image(24)
    Swag.require(secondPixels.pixelColor(12, 12).argb == 0xFF0000FF)
    first.app.renderer.setCurrentContext(first.surface.rc)
    first.theme.ensureAtlasScale(first.app.renderer, 2)
    Swag.require(first.theme.res.imgWidgets.width == 48)
    Swag.require(firstPixels.pixelColor(12, 12).argb == 0xFFFF0000)
    Swag.require(original.theme.res.imgWidgets.width == originalWidth)
    Swag.require(original.theme.res.icons.atlas == originalAtlas)

    // Empty and malformed files both fall back, even after an override was cached elsewhere.
    discard expect File.writeAllText(widgetsPath, "")
    discard expect File.writeAllText(iconsPath, "<svg")
    var fallback: Testing.HeadlessHost
    fallback.app.resources.addFolder(root.toString())
    fallback.setup(80, 60)
    Swag.require(fallback.theme.res.imgWidgets.width == originalWidth)
    let fallbackIcons = fallback.theme.res.icons.atlas!.image(24)
    let originalIcons = originalAtlas!.image(24)
    Swag.require(fallbackIcons.width == originalIcons.width and fallbackIcons.height == originalIcons.height)
    Swag.require(Slice.equals(fallbackIcons.pixels.toSlice(), originalIcons.pixels.toSlice()))
}

// A theme-owned raster keeps its address while concurrent requests add other scales.
#[Swag.TestTag("prompt7.paint.cache")]
#test
{
    let root   = Path.combine(Env.getSpecialDirectory(.Temp).toString(), Format.toString("gui_theme_cache_%", Guid64.random()).toString())
    let folder = Path.combine(root.toString(), "theme")
    expect Directory.create(root)
    defer discard catch Directory.delete(root, recurse: true)
    expect Directory.create(folder)
    let widgetsPath = Path.combine(folder.toString(), "widgets.svg")
    const Widgets = #raw """<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24"><rect width="24" height="24" fill="#0000ff"/></svg>"""
    discard expect File.writeAllText(widgetsPath, Widgets)

    var host: Testing.HeadlessHost
    host.app.resources.addFolder(root.toString())
    host.setup(80, 60)

    let cache    = unwrap host.theme.images
    let borrowed = themeWidgetsImage(cache, 1)
    parallel for |cache| index in 10
    {
        let scale = cast(f32, index) + 2
        let image = themeWidgetsImage(cache, scale)
        Swag.require(image.width == cast(s32, scale) * 24)
    }

    Swag.require(themeWidgetsImage(cache, 1) == borrowed)
    Swag.require(borrowed.pixelColor(12, 12).argb == 0xFF0000FF)
}

// A logical font name cannot alias different disk payloads in the process typeface cache.
#test
{
    let root = Path.combine(Env.getSpecialDirectory(.Temp).toString(), Format.toString("gui_theme_font_%", Guid64.random()).toString())
    expect Directory.create(root)
    defer discard catch Directory.delete(root, recurse: true)
    let folder = Path.combine(root.toString(), "theme")
    expect Directory.create(folder)
    let path = Path.combine(folder.toString(), "inter-regular.ttf")
    const Regular = #include("../../../theme/inter-regular.ttf")
    const Bold    = #include("../../../theme/inter-bold.ttf")
    discard expect File.writeAllBytes(path, Regular)
    var first: Testing.HeadlessHost
    first.app.resources.addFolder(root.toString())
    first.setup(80, 60)
    let regular = first.theme.res.defaultTypeFaceR
    discard expect File.writeAllBytes(path, Bold)
    var second: Testing.HeadlessHost
    second.app.resources.addFolder(root.toString())
    second.setup(80, 60)
    let bold = second.theme.res.defaultTypeFaceR
    Swag.require(regular != bold)
    discard expect File.writeAllBytes(path, Regular)
    var third: Testing.HeadlessHost
    third.app.resources.addFolder(root.toString())
    third.setup(80, 60)
    Swag.require(third.theme.res.defaultTypeFaceR == regular)

    discard expect File.writeAllText(path, "invalid font")
    var fallback: Testing.HeadlessHost
    fallback.app.resources.addFolder(root.toString())
    fallback.setup(80, 60)
    Swag.require(fallback.theme.res.defaultTypeFaceR == (expect Gui.embeddedTypeFace(false, .Regular)))
}
