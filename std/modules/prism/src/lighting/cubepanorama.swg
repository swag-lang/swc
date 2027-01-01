#global public

using Core, Core.Math

// Directions of the world that three faces of a cubemap look at. The other three faces look the
// opposite way.
//
// The default reads six pictures taken from one place: the third pair holds the front and the back,
// the front along -Z as the camera of [[Prism.View]] starts, with +X at its right and +Y up.
// Nothing in the pictures is mirrored.
struct CubeAxes
{
    public
    {
        right: Vector3 = {1, 0, 0}      // World direction at the center of the +X face.
        top:   Vector3 = {0, 1, 0}      // World direction at the center of the +Y face.
        front: Vector3 = {0, 0, -1}     // World direction at the center of the +Z face.
    }
}

// The square of one face in an image that holds several, from its first stored column and row.
private struct CubeTile
{
    texels: [*] const Vector3
    stride: u64
    turned: bool     // Whether the picture is stored upside down.
}

private impl CubeTile
{
    // Returns the radiance at column `x` and row `y` of the face, counted from its top left.
    mtd const texel(x, y, size: s32)->Vector3
    {
        // The bottom row comes first in memory.
        let column = .turned ? size - 1 - x : x
        let row    = .turned ? y : size - 1 - y
        return .texels[cast(u64, row) * .stride + cast(u64, column)]
    }

    // Returns the radiance between the four nearest texels. The coordinates run from 0 to 1 and
    // stop at the edges of the face.
    mtd const sample(u, v: f32, size: s32)->Vector3
    {
        let x  = u * cast(f32, size) - 0.5
        let y  = v * cast(f32, size) - 0.5
        let x0 = Math.floor(x)
        let y0 = Math.floor(y)
        let fx = x - x0
        let fy = y - y0
        let last  = size - 1
        let left  = Math.clamp(cast(s32, x0), 0, last)
        let right = Math.clamp(cast(s32, x0) + 1, 0, last)
        let above = Math.clamp(cast(s32, y0), 0, last)
        let below = Math.clamp(cast(s32, y0) + 1, 0, last)
        let first  = .texel(left, above, size) * (1 - fx) + .texel(right, above, size) * fx
        let second = .texel(left, below, size) * (1 - fx) + .texel(right, below, size) * fx
        return first * (1 - fy) + second * fy
    }
}

// Side of the faces that `image` lays out, and how many squares it is wide, or zero.
private func cubeLayout(image: *const Pixel.Image)->struct {size, columns: s32}
{
    let layouts: [4] struct {columns, rows: s32} = [{6, 1}, {1, 6}, {4, 3}, {3, 4}]
    for layout in layouts
    {
        let size = image.width / layout.columns
        if size > 0 and image.width == size * layout.columns and image.height == size * layout.rows
        {
            return {size, layout.columns}
        }
    }

    return {0, 0}
}

private func bakePanorama(tiles: [..] const CubeTile, size: s32, axes: CubeAxes)->Pixel.Image
{
    let columns = size * 4
    let rows    = size * 2
    var result  = Pixel.Image.create(columns, rows, .RGBF32)
    let target  = Swag.makeSlice(cast([*] Vector3, result.pixels.storage()), cast(u64, columns) * cast(u64, rows))
    parallel for |tiles, size, ref axes, columns, target| row in rows
    {
        // The bottom row, which looks at the nadir, comes first in memory.
        let elevation = (cast(f32, row) + 0.5) / cast(f32, size * 2) * Math.ConstF32.Pi
        let radius    = Math.sin(elevation)
        for column in columns
        {
            let azimuth   = ((cast(f32, column) + 0.5) / cast(f32, columns) - 0.5) * Math.ConstF32.TwoPi
            let direction = Vector3{Math.cos(azimuth) * radius, -Math.cos(elevation), Math.sin(azimuth) * radius}

            // The face and its coordinates, as graphics devices look a cube texture up.
            let x = direction.dot(axes.right)
            let y = direction.dot(axes.top)
            let z = direction.dot(axes.front)
            let ax = Math.abs(x)
            let ay = Math.abs(y)
            let az = Math.abs(z)
            var face: u32
            var s, t: f32
            var major = ax
            if ax >= ay and ax >= az
            {
                face = x >= 0 ? 0 : 1
                s    = x >= 0 ? -z : z
                t    = -y
            }
            else if ay >= az
            {
                face  = y >= 0 ? 2 : 3
                s     = x
                t     = y >= 0 ? z : -z
                major = ay
            }
            else
            {
                face  = z >= 0 ? 4 : 5
                s     = z >= 0 ? x : -x
                t     = -y
                major = az
            }

            let scale = 0.5 / Math.max(major, 1e-6)
            target[cast(u64, row) * cast(u64, columns) + cast(u64, column)] = tiles[face].sample(s * scale + 0.5, t * scale + 0.5, size)
        }
    }

    return result
}

impl Environment
{
    // Returns whether `image` has the shape of a cubemap that [[Prism.Environment.cubePanorama]]
    // reads: six squares in a row or in a column, or a cross four squares by three, or three by four.
    func isCubeImage(image: Pixel.Image)->bool => cubeLayout(ref image).size != 0

    // Returns the equirectangular panorama of a cubemap held by one image, laid out as
    // [[Prism.EnvironmentBaker.bake]] reads it.
    //
    // A row or a column holds the faces +X, -X, +Y, -Y, +Z and -Z in this order, and a cross holds
    // them unfolded around the +Z face, with the -Z face upside down at the bottom of a tall one.
    // `axes` tells where the faces look. The image holds linear radiance, and the panorama has the
    // resolution of the faces along the horizon.
    // Fails when the image has none of these shapes.
    func cubePanorama(image: Pixel.Image, axes: CubeAxes = {})->Pixel.Image fail
    {
        let layout = cubeLayout(ref image)
        if not layout.size
        {
            fail Errors.BadParameterError{"a cubemap image is a row, a column or a cross of six square faces"}
        }

        // Squares of the faces, by column and by row from the top.
        let places: [6] struct {column, row: s32} =
            layout.columns == 6 ? [{0, 0}, {1, 0}, {2, 0}, {3, 0}, {4, 0}, {5, 0}] :
            layout.columns == 1 ? [{0, 0}, {0, 1}, {0, 2}, {0, 3}, {0, 4}, {0, 5}] :
            layout.columns == 4 ? [{2, 1}, {0, 1}, {1, 0}, {1, 2}, {1, 1}, {3, 1}] :
                                  [{2, 1}, {0, 1}, {1, 0}, {1, 2}, {1, 1}, {1, 3}]
        let source = image.convertedTo(.RGBF32)
        let texels = cast([*] const Vector3, source.pixels.storage())
        var tiles: Array!{CubeTile}
        for place, face in places
        {
            let row    = source.height - (place.row + 1) * layout.size
            let origin = cast(u64, row) * cast(u64, source.width) + cast(u64, place.column * layout.size)
            tiles.add({texels + origin, cast(u64, source.width), turned: layout.columns == 3 and face == 5})
        }

        return bakePanorama(tiles.toSlice(), layout.size, axes)
    }

    // Returns the equirectangular panorama of a cubemap given as six square images of the same size,
    // in the order +X, -X, +Y, -Y, +Z and -Z.
    //
    // The faces and the result are those of [[Prism.Environment.cubePanorama]] with one image.
    // Fails when the faces are not six squares of one size.
    func cubePanorama(faces: [..] const Pixel.Image, axes: CubeAxes = {})->Pixel.Image fail
    {
        if faces.count != 6 or faces[0].width < 1
        {
            fail Errors.BadParameterError{"a cubemap has six faces"}
        }

        let size = faces[0].width
        var sources: [6] Pixel.Image
        var tiles:   Array!{CubeTile}
        for ref face, index in faces
        {
            if face.width != size or face.height != size
            {
                fail Errors.BadParameterError{"the faces of a cubemap are squares of one size"}
            }

            sources[index] = face.convertedTo(.RGBF32)
            tiles.add({cast([*] const Vector3, sources[index].pixels.storage()), cast(u64, size)})
        }

        return bakePanorama(tiles.toSlice(), size, axes)
    }
}
