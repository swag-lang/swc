#global if #command == Swag.CompilerCommand.Test

using Swag, Core

private func buildConcavePath(path: *LinePath, count: u64)
{
    let step = (Math.ConstF64.Pi * 2.0) / cast(f64, count)
    for i in count
    {
        let angle  = cast(f32, cast(f64, i) * step)
        let radius = i % 2 == 0 ? 72_f32 : 54_f32
        let point  = Math.Vector2{96 + Math.cos(angle) * radius, 96 + Math.sin(angle) * radius}
        if i == 0
        {
            path.start(point.x, point.y)
        }
        else
        {
            path.lineTo(point.x, point.y)
        }
    }

    path.close()
}

private func buildRuleContours(paths: *LinePathList)
{
    let outer = paths.newPath()
    outer.start(4, 4)
    outer.lineTo(36, 4)
    outer.lineTo(36, 36)
    outer.lineTo(4, 36)
    outer.close()

    let inner = paths.newPath()
    inner.start(14, 14)
    inner.lineTo(26, 14)
    inner.lineTo(26, 26)
    inner.lineTo(14, 26)
    inner.close()
}

private func requireSamePoint(actual, expected: Math.Vector2)
{
    Swag.require(cast #bit (u32, actual.x) == cast #bit (u32, expected.x))
    Swag.require(cast #bit (u32, actual.y) == cast #bit (u32, expected.y))
}

#test
{
    var path: LinePath
    buildConcavePath(ref path, 256)

    var painter: Painter
    painter.begin()
    painter.fillPath(ref path, Color.fromArgb(Argb.Red))
    painter.end()

    Swag.require(not path.polygon.isConvex)
    Swag.require(path.triangleOffsets.count == path.triangles.vertices.count)
    Swag.require(painter.vertexBuffer.count >= path.triangles.vertices.count)
    for index in path.triangles.vertices.count
    {
        let expected = path.triangles.vertices[index] - path.triangleOffsets[index] * 0.5
        requireSamePoint(painter.vertexBuffer[index].pos, expected)
    }
}

private func verifyMeshInset(painter: *Painter, path: *LinePath, firstVertex: u64, inset: f32)
{
    Swag.require(path.triangleOffsets.count == path.triangles.vertices.count)
    Swag.require(painter.vertexBuffer.count >= firstVertex + path.triangles.vertices.count)
    for index in path.triangles.vertices.count
    {
        let expected = path.triangles.vertices[index] - path.triangleOffsets[index] * inset
        requireSamePoint(painter.vertexBuffer[firstVertex + index].pos, expected)
    }
}

#test
{
    var path: LinePath
    buildConcavePath(ref path, 256)
    var painter: Painter

    painter.begin()
    painter.fillPath(ref path, Color.fromArgb(Argb.Red))
    painter.end()
    verifyMeshInset(ref painter, ref path, 0, 0.5)

    painter.begin()
    painter.setTransform(Math.Transform2.createScale(2, 2, 0, 0))
    painter.fillPath(ref path, Color.fromArgb(Argb.Red))
    painter.end()
    verifyMeshInset(ref painter, ref path, 0, 0.25)

    painter.begin()
    painter.fillPath(ref path, Color.fromArgb(Argb.Red))
    painter.end()
    verifyMeshInset(ref painter, ref path, 0, 0.5)
}

#test
{
    var path: LinePath
    buildConcavePath(ref path, 128)
    var painter: Painter
    painter.begin()
    painter.fillPath(ref path, Color.fromArgb(Argb.Red))
    painter.end()
    verifyMeshInset(ref painter, ref path, 0, 0.5)
    Swag.require(path.triangles.vertices.count != 0)

    path.transform(Math.Transform2.createTranslation(9, 7))
    Swag.require(path.triangles.vertices.isEmpty())
    Swag.require(path.triangleOffsets.isEmpty())

    painter.begin()
    painter.fillPath(ref path, Color.fromArgb(Argb.Red))
    painter.end()
    verifyMeshInset(ref painter, ref path, 0, 0.5)
    Swag.require(path.triangles.vertices.count != 0)
}

#test
{
    var paths: LinePathList
    buildRuleContours(ref paths)
    var painter: Painter

    paths.flatten(.Normal)
    let nonZero = paths.normalizedFill(.NonZero, byDirection: false)
    painter.begin()
    painter.fillPath(ref paths, Color.fromArgb(Argb.Red), .NonZero)
    painter.end()
    let nonZeroMesh = nonZero.paths[nonZero.paths.count - 1]
    verifyMeshInset(ref painter, nonZeroMesh, 0, 0.5)
    let nonZeroVertices = nonZeroMesh.triangles.vertices.count

    let evenOdd = paths.normalizedFill(.EvenOdd, byDirection: false)
    painter.begin()
    painter.fillPath(ref paths, Color.fromArgb(Argb.Red), .EvenOdd)
    painter.end()
    let evenOddMesh = evenOdd.paths[evenOdd.paths.count - 1]
    verifyMeshInset(ref painter, evenOddMesh, 0, 0.5)
    Swag.require(evenOddMesh.triangles.vertices.count != 0)
    Swag.require(nonZeroVertices != 0)
}

private func verifyRawMeshVertices(painter: *Painter, path: *LinePath)
{
    Swag.require(painter.vertexBuffer.count >= path.triangles.vertices.count)
    for index in path.triangles.vertices.count
    {
        requireSamePoint(painter.vertexBuffer[index].pos, path.triangles.vertices[index])
    }
}

#[Swag.TestTag("nonconvex.inset.cache.fallback")]
#test
{
    var path: LinePath
    buildConcavePath(ref path, 128)
    var painter: Painter

    painter.begin()
    painter.fillPath(ref path, Color.fromArgb(Argb.Red))
    painter.end()
    verifyMeshInset(ref painter, ref path, 0, 0.5)

    painter.begin()
    painter.removeParams(.Antialiased)
    painter.fillPath(ref path, Color.fromArgb(Argb.Red))
    painter.end()
    verifyRawMeshVertices(ref painter, ref path)
}

#[Swag.TestTag("nonconvex.inset.cache.fallback")]
#test
{
    var path: LinePath
    buildConcavePath(ref path, 128)
    var painter: Painter

    painter.begin()
    painter.fillPath(ref path, Color.fromArgb(Argb.Red))
    painter.end()
    verifyMeshInset(ref painter, ref path, 0, 0.5)
    Swag.require(path.triangleOffsets.count == path.triangles.vertices.count)

    // Exercise the documented no-offset fallback after warming the candidate inset cache.
    path.triangleOffsets.clear()
    painter.begin()
    painter.fillPath(ref path, Color.fromArgb(Argb.Red))
    painter.end()
    Swag.require(path.triangleOffsets.isEmpty())
    verifyRawMeshVertices(ref painter, ref path)
}
