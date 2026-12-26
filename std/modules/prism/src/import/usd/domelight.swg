#global namespace Usd

using Core, Core.Math

// Texels of the panorama made for dome lights of one color.
private const PlainWidth = 8_s32

// Largest distance to a whole number of columns for which a turned panorama is copied unchanged.
private const ColumnTolerance = 1e-3

// Bytes of a texel of a panorama: three 32-bit floats.
private const TexelBytes = 12_u64

// A dome light of the stage.
struct Dome
{
    image:    Pixel.Image     // Linear panorama in `RGBF32`, empty for a dome of one color.
    toLocal:  Affine          // World directions to those of the dome.
    radiance: Vector3         // Multiplies the panorama, in nits.
}

private impl Dome
{
    // Returns the texel at `column` and `row`, from the top left.
    #[Swag.Inline]
    mtd const texel(column, row: s32)->Vector3
    {
        let offset = cast(u64, .image.height - 1 - row) * cast(u64, .image.rowStride) + cast(u64, column) * TexelBytes
        return deref cast(*const Vector3, .image.pixels.storage() + offset)
    }

    // Returns the radiance that comes from the world direction `direction`.
    //
    // As in OpenEXR, the first row is the pole of +Y, the center column looks at +Z and the
    // columns before it toward +X.
    mtd const radianceAt(direction: [3] f64)->Vector3
    {
        if not .image.isValid()
        {
            return .radiance
        }

        var local: [3] f64
        for axis in 3
        {
            local[axis] = direction[0] * .toLocal.m[0, axis] + direction[1] * .toLocal.m[1, axis] + direction[2] * .toLocal.m[2, axis]
        }

        let length = Math.sqrt(local[0] * local[0] + local[1] * local[1] + local[2] * local[2])
        if length == 0 or not Math.isFinite(length)
        {
            return {}
        }

        let turn   = 0.5 - Math.atan2(local[0], local[2]) / Math.ConstF64.TwoPi
        let height = Math.acos(Math.clamp(local[1] / length, -1_f64, 1_f64)) / Math.ConstF64.Pi
        let x      = turn * .image.width - 0.5
        let y      = Math.clamp(height * .image.height - 0.5, 0_f64, cast(f64, .image.height - 1))
        let left   = cast(s32, Math.floor(x))
        let top    = cast(s32, y)
        let below  = Math.min(top + 1, .image.height - 1)
        let first  = wrapped(left, .image.width)
        let second = wrapped(left + 1, .image.width)
        let u      = cast(f32, x - Math.floor(x))
        let v      = cast(f32, y - top)
        let above  = .texel(first, top) * (1 - u) + .texel(second, top) * u
        let under  = .texel(first, below) * (1 - u) + .texel(second, below) * u
        return .radiance * (above * (1 - v) + under * v)
    }

    // Returns how many columns the dome is turned by around Y, to the right, or -1 when it is
    // placed otherwise or falls between two columns.
    mtd const columnShift()->s32
    {
        const Tolerance = 1e-6
        let m     = .toLocal.m
        let scale = .toLocal.axisScale(1)
        if not .image.isValid() or
           scale == 0 or
           m[1, 1] <= 0 or
           Math.abs(.toLocal.axisScale(0) / scale - 1) > Tolerance or
           Math.abs(.toLocal.axisScale(2) / scale - 1) > Tolerance or
           Math.abs(m[1, 0]) + Math.abs(m[1, 2]) + Math.abs(m[0, 1]) + Math.abs(m[2, 1]) > Tolerance * scale or
           .toLocal.determinant() < 0
        {
            return -1
        }

        // The panorama of a scene has +X at its center, a quarter of the width from +Z.
        let turn    = Math.atan2(m[0, 2], m[0, 0]) / Math.ConstF64.TwoPi - 0.25
        let columns = turn * .image.width
        let nearest = Math.round(columns)
        return Math.abs(columns - nearest) <= ColumnTolerance ? wrapped(cast(s32, nearest), .image.width) : -1
    }
}

private func wrapped(column, width: s32)->s32
{
    let rest = column % width
    return rest < 0 ? rest + width : rest
}

impl SceneReader
{
    // Records the dome light `prim`, placed by `world`, for `lightEnvironment`.
    mtd addDome(prim: u32, world: Affine)
    {
        let builder = .builder
        let element = ref builder.stage.prims[prim]
        let code    = builder.timeStart
        let level   = Math.max(inputAt(element, "intensity", code, 1), 0_f64) * Math.pow(2_f64, inputAt(element, "exposure", code, 0))
        var dome: Dome
        dome.radiance = emittedColor(element, code) * cast(f32, level)
        if not dome.radiance.isFinite()
        {
            return
        }

        // The pole of the older schema is +Y whatever the axes of the stage.
        let upAxis = builder.stage.field("upAxis")
        var pole   = element.typeName == "DomeLight_1" ? element.tokenAt("poleAxis", code, "scene") : "Y"
        if pole == "scene"
        {
            pole = upAxis != null and upAxis.text() == "Z" ? "Z" : "Y"
        }

        var placed = world
        if pole == "Z"
        {
            placed = Affine.ofPlacement(Placement{rotation: Rotation.ofAxis(0, 90)}).multiplied(world)
        }

        dome.toLocal = placed.inverted()
        let file = element.property("inputs:texture:file") orelse element.property("texture:file")
        let path = file == null ? null : file.valueAt(code)
        if path != null and path.text().count
        {
            let format = element.tokenAt("inputs:texture:format", code, element.tokenAt("texture:format", code, "automatic"))
            if format != "automatic" and format != "latlong"
            {
                builder.ignore(Format.toString("UsdLuxDomeLight texture format %", format))
                return
            }

            dome.image = .readPanorama(path.text())
            if not dome.image.isValid()
            {
                builder.ignore("UsdLuxDomeLight texture that cannot be read")
                return
            }
        }

        .domes.add(#move dome)
    }

    // Decodes the file `path` to linear light. Returns an empty image when it is missing, damaged
    // or over the limits.
    private mtd readPanorama(path: string)->Pixel.Image
    {
        let options = ref .builder.options
        let bytes   = catch .builder.source.read(path) { return {}; }
        if bytes.count > options.maxInputBytes
        {
            return {}
        }

        // A member of a package names its format by its own extension.
        let name   = Utf8.endsWith(path, "]") ? path[0 until path.count - 1] : path
        let limits = Pixel.DecodeOptions{maxInputBytes: options.maxInputBytes,
                                         maxPixels: options.maxImagePixels,
                                         maxDecodedBytes: options.maxImageBytes}
        let decoded = catch Pixel.Image.decode(name, bytes.toSlice(), limits) { return {}; }
        if cast(u64, decoded.width) * cast(u64, decoded.height) > options.maxImageBytes / TexelBytes
        {
            return {}
        }

        let isEncoded = not decoded.pixelFormat.isFloat()
        var result    = decoded.convertedTo(.RGBF32)
        for row in cast(u64, result.height)
        {
            let numbers = cast([*] f32, result.pixels.storage() + row * cast(u64, result.rowStride))
            for index in cast(u64, result.width) * 3
            {
                let number = isEncoded ? Shading.decodeSrgb(numbers[index]) : numbers[index]
                numbers[index] = Math.isFinite(number) ? Math.max(number, 0) : 0
            }
        }

        return result
    }

    // Adds up the dome lights in the environment of the scene, a panorama as large as the largest
    // of theirs.
    mtd lightEnvironment() fail
    {
        if .domes.isEmpty()
        {
            return
        }

        var width  = PlainWidth
        var height = PlainWidth / 2
        for ref dome in .domes where dome.image.isValid()
        {
            width  = Math.max(width, dome.image.width)
            height = Math.max(height, dome.image.height)
        }

        if cast(u64, width) * cast(u64, height) > .builder.options.maxImageBytes / TexelBytes
        {
            .builder.ignore("UsdLuxDomeLight")
            return
        }

        var panorama = Pixel.Image.create(width, height, .RGBF32)
        panorama.pixels.fill(0)
        for ref dome in .domes
        {
            // Turning by whole columns keeps every texel.
            let columns = dome.columnShift()
            if columns >= 0 and dome.image.width == width and dome.image.height == height
            {
                parallel for |ref panorama, dome, columns| index in height
                {
                    let row  = cast(s32, index)
                    let line = lineOf(ref panorama, row)
                    for column in dome.image.width
                    {
                        line[column] += dome.radiance * dome.texel(wrapped(column + columns, dome.image.width), row)
                    }
                }
            }
            else
            {
                parallel for |ref panorama, dome| row in height
                {
                    addRow(dome, ref panorama, cast(s32, row))
                }
            }

            try checkImportCancellation("USD")
        }

        .builder.scene.environment = #move panorama
        .domes.clear()
    }
}

// Returns row `row` of `image`, from the top.
private func lineOf(image: *Pixel.Image, row: s32)->[*] Vector3
{
    return cast([*] Vector3, image.pixels.storage() + cast(u64, image.height - 1 - row) * cast(u64, image.rowStride))
}

// Adds the light of `dome` to row `row` of `panorama`, laid out as
// [[Prism.EnvironmentBaker.bake]] reads it.
private func addRow(dome: *const Dome, panorama: *Pixel.Image, row: s32)
{
    let line  = lineOf(panorama, row)
    let theta = (cast(f64, row) + 0.5) / panorama.height * Math.ConstF64.Pi
    let sine  = Math.sin(theta)
    let up    = Math.cos(theta)
    for column in panorama.width
    {
        let phi = ((cast(f64, column) + 0.5) / panorama.width - 0.5) * Math.ConstF64.TwoPi
        line[column] += dome.radianceAt([sine * Math.cos(phi), up, sine * Math.sin(phi)])
    }
}

impl SceneWriter
{
    // Writes the environment of the scene as a dome light, whose texture is an OpenEXR panorama
    // with the same texels.
    mtd writeEnvironment() fail
    {
        let image = ref .scene.environment
        if not image.isValid()
        {
            return
        }

        var file: PackageFile
        file.path = Format.toString("%/%.exr", .textureDirectory, .claimName("textures", "environment"))
        let wide = image.pixelFormat.isFloat() ? deref image : image.convertedTo(.RGBF32)
        file.bytes = catch wide.encodeToBytes(".exr") as e
        {
            fail unsupportedError("USD cannot store the environment: %", Errors.message(e))
        }

        // The center of the panorama looks at +X for Prism, at +Z for USD.
        let index = .addPrim(.root, "Environment", "Environment", "DomeLight")
        let prim  = ref .layer.prims[index]
        var turn: Array!{String}
        turn.add("xformOp:rotateY")
        prim.author("xformOp:rotateY", "float", scalarValue!{f32}(.Float, 90))
        prim.author("xformOpOrder", "token[]", tokensValue(turn.toSlice())).uniform = true
        prim.author("inputs:texture:file", "asset", Value.ofString(.AssetPath, Format.toString("./%", file.path)))
        prim.authorToken("inputs:texture:format", "latlong")
        .textures.add(#move file)
    }
}
