#global namespace SoftGpu
#global #[Swag.StrictSafety]

using Swag, Core

// Measures rasterization of small triangles with many partially covered quads.
#[Swag.TestTag("stress")]
#test
{
    var target      = MemoryAttachment.create(128, 128, 1)
    var attachments = colorOnly(ref target)
    var runner      = SolidRunner{color: {1, 0, 0, 1}}
    var state:    RasterState
    var vertices: Array!{VertexOutput}
    for y in 16
    {
        for x in 16
        {
            let left = cast(f32, x * 8) + 0.17
            let top  = cast(f32, y * 8) + 0.31
            let a    = pixelVertex(left, top, 128)
            let b    = pixelVertex(left + 8, top, 128)
            let c    = pixelVertex(left + 8, top + 8, 128)
            let d    = pixelVertex(left, top + 8, 128)
            vertices.add(a)
            vertices.add(b)
            vertices.add(c)
            vertices.add(a)
            vertices.add(c)
            vertices.add(d)
        }
    }

    var watch: Time.Stopwatch
    watch.start()
    for _ in 1000
    {
        drawChecked(ref state, vertices.toSlice(), ref attachments, ref runner)
    }

    let micros = watch.elapsedMicroseconds()
    Swag.require(countWritten(ref target) == 128 * 128)
    Console.println(Format.toString("softgpu raster coverage: % us", micros))
}
