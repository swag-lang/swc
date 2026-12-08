#global if #command == Swag.CompilerCommand.Test

using Swag, Core

#[Swag.TestTag("bench.rect-record")]
#test
{
    const ShapeCount = 20_000
    var painter: Painter
    let color = Color.fromArgb(255_u8, 41_u8, 129_u8, 203_u8)
    var elapsed: [5] u64
    for pass in 5
    {
        painter.begin()
        var watch: Time.Stopwatch
        watch.start()
        for shape in ShapeCount
        {
            let x = cast(f32, (shape % 257) + 1)
            let y = cast(f32, ((shape / 257) % 181) + 1)
            painter.fillRect(x, y, 7, 9, color)
        }

        watch.stop()
        elapsed[pass] = watch.elapsedMicroseconds()
        painter.end()
    }

    let expectedVertices = ShapeCount * 6
    Swag.require(painter.vertexBuffer.count == expectedVertices)
    var drawBatches = 0
    for command in painter.commandBuffer
    {
        if command.op is .DrawTriangles
        {
            drawBatches += 1
            Swag.require(command.drawTriangles.start == 0)
            Swag.require(command.drawTriangles.count == expectedVertices)
            Swag.require(command.drawTriangles.bbMin == Math.Vector2{1, 1})
            Swag.require(command.drawTriangles.bbMax == Math.Vector2{264, 87})
            Swag.require(command.drawTriangles.fullCoverageRect)
        }
    }

    Swag.require(drawBatches == 1)
    let colorBits   = color.argb
    let expectedPos = [Math.Vector2{1, 1}, Math.Vector2{8, 1}, Math.Vector2{8, 10},
                       Math.Vector2{1, 1}, Math.Vector2{8, 10}, Math.Vector2{1, 10}]
    for index in 6
    {
        let v = painter.vertexBuffer[index]
        Swag.require(v.pos == expectedPos[index])
        Swag.require(v.uv == Math.Vector2{})
        Swag.require(v.color == colorBits)
        Swag.require(v.cov == 1)
    }

    var vertexHash: u64 = 14695981039346656037
    let vertexBytes     = cast([*] const u8, painter.vertexBuffer.storage())
    for byte in painter.vertexBuffer.count * #sizeof(VertexLayout)
    {
        vertexHash = (vertexHash ^ cast(u64, vertexBytes[byte])) * #wrap 1099511628211
    }

    for pass in 5
    {
        Console.printf("rect-record pass=% elapsed-us=%us commands=% vertices=% vertex-hash=%\n",
                       pass,
                       elapsed[pass],
                       painter.commandBuffer.count,
                       painter.vertexBuffer.count,
                       vertexHash)
    }

    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.Zero))
    painter.fillRect({2, 3, 8, 6}, color)
    painter.end()
    let image = renderCpu(16, 16, ref painter)
    assertPixel(image, 1, 3, Argb.Zero)
    assertPixel(image, 2, 3, color)
    assertPixel(image, 9, 8, color)
    assertPixel(image, 10, 8, Argb.Zero)
}
