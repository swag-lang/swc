#global if #command == Swag.CompilerCommand.Test
#global private

using Core

// A contour enters and leaves the scissor. The omitted segments must preserve its visible
// joins and the antialiasing of the contour whose flat end remains on screen.
#test
{
    var source: LinePathList
    with let crossing = source.newPath()
    {
        .start(-120, 10)
        .lineTo(-50, 20)
        .lineTo(28, 29)
        .lineTo(48, 41)
        .lineTo(120, 21)
        .lineTo(160, 32)
    }

    with let entering = source.newPath()
    {
        .start(150, 50)
        .lineTo(120, 41)
        .lineTo(44, 49)
        .lineTo(38, 58)
    }

    with let hidden = source.newPath()
    {
        .start(10, -70)
        .lineTo(50, -65)
    }

    var pen = Pen.createSolid(Color.fromArgb(Argb.Red), 2)
    pen.begCapStyle = .None
    pen.endCapStyle = .None
    pen.joinStyle   = .MiterBevel

    var frames:   [2] Image
    var vertices: [2] u64
    for index in frames.count
    {
        var paths = source
        var renderer: RenderCpu
        renderer.begin(96, 72)
        let render: IRenderer = ref renderer
        var painter = Painter.create(render)
        painter.begin()
        painter.clear(Color.fromArgb(Argb.White))
        painter.setColorMaskColor()
        painter.pushClippingSurfaceRect({9, 8, 77, 58})
        painter.setAntialiased()
        painter.drawPath(ref paths, pen, clipSegments: index != 0)
        painter.popClippingRect()
        painter.end()
        Swag.require(paths.paths[2].isFlatten == (index == 0))
        vertices[index] = painter.vertexBuffer.count
        expect render.draw(ref painter)
        render.end()
        frames[index] = renderer.surfaceImage()
    }

    Swag.require(vertices[1] < vertices[0])
    Swag.require(Slice.equals(frames[0].pixels.toSlice(), frames[1].pixels.toSlice()))
}
