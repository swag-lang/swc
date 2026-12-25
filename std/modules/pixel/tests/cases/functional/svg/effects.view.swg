#global private

using Swag, Core, Core.Math

// Paints a document of 100 by 100 units through `view`, and compares the pixels where points of it land.
func requireView(source: string, view: Transform2, expected: [..] const ExpectedPixel)
{
    let drawing = expect Svg.Drawing.parse(source)
    var cpu:      RenderCpu
    let renderer: IRenderer = ref cpu
    cpu.begin(100, 100)
    var target  = renderer.createRenderTarget(100, 100)
    var painter = Painter.create(renderer)
    painter.begin()
    painter.bindRenderTarget(ref target)
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.White))
    painter.setTransform(view)
    drawing.paint(ref painter, 0, 0)
    painter.unbindRenderTarget()
    painter.end()
    expect renderer.draw(ref painter)
    let image = renderer.readRenderTarget(ref target, 0, 0, 100, 100)
    renderer.deleteRenderTarget(ref target)
    renderer.end()

    for pixel in expected
    {
        let point  = view.transformPoint(Vector2{cast(f32, pixel.x) + 0.5, cast(f32, pixel.y) + 0.5})
        let actual = image.pixelColor(cast(s32, point.x), cast(s32, point.y))
        let wanted = Color.fromArgb(pixel.argb)
        Swag.require(Math.abs(cast(s32, actual.r) - wanted.r) <= 3 and
                     Math.abs(cast(s32, actual.g) - wanted.g) <= 3 and
                     Math.abs(cast(s32, actual.b) - wanted.b) <= 3,
                     Format.toString("point %, % is % instead of %", pixel.x, pixel.y, actual, wanted).toString())
    }
}

// A mask and a filter follow the view that turns, mirrors or slants the drawing. The colors are those of
// Chromium over white.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='100' height='100'>\
        <mask id='m' maskUnits='userSpaceOnUse' x='10' y='10' width='50' height='40'><rect width='100' height='100' fill='white'/><circle cx='30' cy='30' r='8' fill='#444'/></mask>\
        <g mask='url(#m)'><rect x='15' y='15' width='60' height='30' fill='red'/></g>\
        <filter id='f' x='0' y='0' width='1.5' height='1.5' color-interpolation-filters='sRGB'><feDropShadow dx='14' dy='6' stdDeviation='0' flood-color='blue'/></filter>\
        <g filter='url(#f)'><rect x='15' y='60' width='40' height='16' fill='lime'/></g>\
        </svg>
        """

    const Expected: [?] ExpectedPixel = [
        {12, 30, 0xFFFFFFFF},
        {20, 20, 0xFFFF0000},
        {30, 30, 0xFFFFBBBB},
        {55, 40, 0xFFFF0000},
        {65, 30, 0xFFFFFFFF},
        {30, 65, 0xFF00FF00},
        {18, 72, 0xFF00FF00},
        {59, 78, 0xFF0000FF},
        {50, 79, 0xFF0000FF},
        {66, 75, 0xFF0000FF},
        {20, 80, 0xFFFFFFFF}]

    requireView(Source, Transform2.Identity, Expected)
    requireView(Source, Transform2.createRotation(Math.toRadians(30.0_f32), 50, 50), Expected)
    requireView(Source, Transform2.createRotation(Math.toRadians(90.0_f32), 50, 50), Expected)
    requireView(Source, Transform2{-1, 0, 0, 1, 100, 0}, Expected)
    requireView(Source, Transform2{0.6, 0.1, 0.3, 0.7, 0, 5}, Expected)
}

// An element that is turned inside the drawing turns its filter with it.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='100' height='100'>\
        <filter id='f' x='-.5' y='-.5' width='2' height='2' color-interpolation-filters='sRGB'><feOffset dx='20' result='o'/><feMerge><feMergeNode in='o'/><feMergeNode in='SourceGraphic'/></feMerge></filter>\
        <rect width='16' height='30' fill='red' filter='url(#f)' transform='translate(60 10) rotate(90)'/>\
        <rect width='16' height='30' fill='blue' filter='url(#f)' transform='translate(40 55) scale(-1 1)'/></svg>
        """

    const Expected: [?] ExpectedPixel = [
        {45, 15, 0xFFFF0000},
        {45, 28, 0x00000000},
        {45, 40, 0x00000000},
        {45, 49, 0x00000000},
        {35, 60, 0xFF0000FF},
        {22, 60, 0x00000000},
        {10, 60, 0x00000000},
        {30, 82, 0xFF0000FF}]
    requirePixels(Source, 100, 100, Expected)
}
