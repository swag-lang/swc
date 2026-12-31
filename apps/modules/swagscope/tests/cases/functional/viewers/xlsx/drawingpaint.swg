#global #[Swag.StrictSafety]
#global private

using Core, Gui, Gui.Testing, Pixel, Viewers

// Pictures keep their crop, flips, rotation, frame and opacity. Picture fills stretch, tile and leave margins,
// patterns repeat, and strokes keep their dashes.
#test
{
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("xlsx/drawings/pictures-and-strokes.xlsx"), true, 1100, 560)
    let panel  = assume cast(*Xlsx.Panel, window.currentView)
    let grid   = unwrap panel.grid
    let sheet  = unwrap grid.sheet
    Swag.require(not sheet.omittedDrawings and not sheet.simplifiedDrawings)

    const Red    = 0xFFC82832_u32
    const Blue   = 0xFF285AC8_u32
    const Green  = 0xFF28A046_u32
    const Yellow = 0xFFEBB428_u32
    const White  = 0xFFFFFFFF_u32
    let marks = [
        {name: "plain",              x: 40.0_f32,  y: 40.0_f32,  ink: Red},
        {name: "cropped",            x: 125.0_f32, y: 75.0_f32,  ink: Blue},
        {name: "turned",             x: 252.0_f32, y: 32.0_f32,  ink: Red},
        {name: "turned corner",      x: 222.0_f32, y: 22.0_f32,  ink: White},
        {name: "flipped",            x: 340.0_f32, y: 40.0_f32,  ink: Blue},
        {name: "flipped and turned", x: 440.0_f32, y: 35.0_f32,  ink: Red},
        {name: "flipped and turned", x: 480.0_f32, y: 35.0_f32,  ink: Green},
        {name: "oval frame",         x: 522.0_f32, y: 22.0_f32,  ink: White},
        {name: "oval frame",         x: 560.0_f32, y: 20.0_f32,  ink: 0xFF303030},
        {name: "oval picture",       x: 545.0_f32, y: 40.0_f32,  ink: Red},
        {name: "padded",             x: 726.0_f32, y: 50.0_f32,  ink: White},
        {name: "padded",             x: 745.0_f32, y: 40.0_f32,  ink: Red},
        {name: "grouped",            x: 875.0_f32, y: 40.0_f32,  ink: Blue},
        {name: "picture fill",       x: 80.0_f32,  y: 165.0_f32, ink: Yellow},
        {name: "star fill",          x: 155.0_f32, y: 145.0_f32, ink: Red},
        {name: "star fill",          x: 125.0_f32, y: 125.0_f32, ink: White},
        {name: "inset fill",         x: 230.0_f32, y: 130.0_f32, ink: White},
        {name: "inset fill",         x: 250.0_f32, y: 158.0_f32, ink: Green},
        {name: "tile",               x: 324.0_f32, y: 124.0_f32, ink: 0xFF783CA0},
        {name: "tile",               x: 332.0_f32, y: 124.0_f32, ink: 0xFFFAEBC8},
        {name: "tile",               x: 340.0_f32, y: 140.0_f32, ink: 0xFF783CA0},
        {name: "pattern",            x: 841.0_f32, y: 121.0_f32, ink: 0xFFC02030},
        {name: "pattern",            x: 846.0_f32, y: 122.0_f32, ink: 0xFFF0E8D0},
        {name: "solid line",         x: 40.0_f32,  y: 220.0_f32, ink: 0xFF204080},
        {name: "dash",               x: 24.0_f32,  y: 232.0_f32, ink: 0xFF204080},
        {name: "dash gap",           x: 36.0_f32,  y: 232.0_f32, ink: White},
        {name: "dash",               x: 46.0_f32,  y: 232.0_f32, ink: 0xFF204080}]
    let data  = grid.dataRect()
    let frame = host.render(window)
    for mark in marks
    {
        let point = grid.localToSurface(Math.Point{data.x + mark.x, data.y + mark.y})
        let ink   = frame.pixelColor(cast(s32, point.x), cast(s32, point.y)).argb
        Swag.require(ink == mark.ink, Format.toString("% % %: %x", mark.name, mark.x, mark.y, ink))
    }

    // The picture at 40% opacity lets the sheet through.
    let point = grid.localToSurface(Math.Point{data.x + 640, data.y + 40})
    let faded = frame.pixelColor(cast(s32, point.x), cast(s32, point.y))
    Swag.require(faded.r > 225 and faded.g > 160 and faded.g < 180)
}
