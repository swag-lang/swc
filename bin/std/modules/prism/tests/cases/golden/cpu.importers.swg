#global private

using Core, Core.Math

// Importers: each fixture format, rendered on the CPU device through the one renderer, is a golden
// image. The images prove the decoders end to end: geometry, node transforms and materials.
#[Swag.TestTag("golden")]
#test
{
    var rig = expect GoldenRig.open()
    defer rig.close()

    const names: [?] string = ["cube.gltf", "nodes.gltf", "materialmaps.gltf", "transparency-mask.glb", "duo-split.glb"]
    var seen: Array!{Pixel.Image}
    for name in names
    {
        var scene = expect Prism.Scene.load(testFixturePath(name))
        var image = expect rig.shoot(ref scene, 64)
        goldenCheck(ref image, Format.toString("cpu/importers/%", Path.fileNameWithoutExtension(name)))
        endShaderChecks(rig.device)
        for other in seen
        {
            requireDifferent(image, other, 20, "two fixtures render the same image")
        }

        seen.add(#move image)
    }
}

// The tinted glass and the lights of a scene show the same image once written to USD and read back.
#[Swag.TestTag("golden")]
#test
{
    var rig = expect GoldenRig.open()
    defer rig.close()

    var scene = expect Prism.Scene.load(testFixturePath("duo-split.glb"))
    var read  = roundTripUsd(scene, .Package)
    let given = expect rig.shoot(ref scene, 64)
    endShaderChecks(rig.device)
    let image = expect rig.shoot(ref read, 64)
    Swag.require(countDifferent(given, image) == 0)
}

// The meshopt-compressed cube, with its buffers inlined, decodes into the same scene.
#[Swag.TestTag("golden")]
#test
{
    var rig = expect GoldenRig.open()
    defer rig.close()

    var json = expect File.readAllText(testFixturePath("meshopt-cube.gltf"))
    json.replace("../bin/meshopt-cube-compressed.bin", Format.toString("data:application/octet-stream;base64,%", Base64.encode((expect File.readAllBytes(testFixturePath("meshopt-cube-compressed.bin"))).toSlice())))
    json.replace("../bin/meshopt-cube-fallback.bin", Format.toString("data:application/octet-stream;base64,%", Base64.encode((expect File.readAllBytes(testFixturePath("meshopt-cube-fallback.bin"))).toSlice())))
    var scene = expect Prism.Scene.decode(json, "")
    var image = expect rig.shoot(ref scene, 64)
    goldenCheck(ref image, "cpu/importers/meshopt-cube")
    endShaderChecks(rig.device)

    // Without the extension every view comes from the fallback buffer: the same image.
    json.replace("KHR_meshopt_compression", "EXT_unknown_compression")
    var plain      = expect Prism.Scene.decode(json, "")
    let plainImage = expect rig.shoot(ref plain, 64)
    Swag.require(countDifferent(image, plainImage) == 0)
}

// OBJ, PLY and STL: concave polygons, smoothing groups, MTL materials and stored colors all show.
#[Swag.TestTag("golden")]
#test
{
    var rig = expect GoldenRig.open()
    defer rig.close()

    for name in ["star.obj", "torus.ply", "steps.stl"]
    {
        var scene = expect Prism.Scene.load(testFixturePath(name))
        var image = expect rig.shoot(ref scene, 96)
        goldenCheck(ref image, Format.toString("cpu/importers/%", Path.fileNameWithoutExtension(name)))
        endShaderChecks(rig.device)
    }
}

// The texture of a 3MF package stands upright on the face it colors, repeats as its file says, and
// turns with a mirrored part, which keeps its faces outside.
#[Swag.TestTag("golden")]
#test
{
    const Corners: [4] Pixel.Color = [Pixel.Color.fromRgb(255, 0, 0), Pixel.Color.fromRgb(0, 255, 0), Pixel.Color.fromRgb(0, 0, 255), Pixel.Color.fromRgb(255, 255, 0)]

    // Renders a wall seen from the front, whose texture has the colors `Corners` from its top left
    // to its bottom right, and returns the index of the color at each of `Side` by `Side` places.
    func looksOf(tile, item: string, side: u32)->String
    {
        // The first row of an image is its bottom one.
        var texels: Array!{u8}
        for y in 8
        {
            for x in 8
            {
                let color = Corners[(y < 4 ? 2_u32 : 0) + (x < 4 ? 0_u32 : 1)]
                texels.add([color.r, color.g, color.b])
            }
        }

        var picture = Pixel.Image.create(8, 8, .RGB8, texels.toSlice())

        let resources = Format.toString("""<m:texture2d id="7" path="/3D/a.png" contenttype="image/png"/>
                                           <m:texture2dgroup id="9" texid="7">
                                             <m:tex2coord u="0" v="0"/><m:tex2coord u="%" v="0"/><m:tex2coord u="%" v="%"/><m:tex2coord u="0" v="%"/>
                                           </m:texture2dgroup>
                                           <object id="1"><mesh><vertices>
                                             <vertex x="0" y="0" z="0"/><vertex x="10" y="0" z="0"/><vertex x="10" y="0" z="10"/><vertex x="0" y="0" z="10"/>
                                           </vertices><triangles>
                                             <triangle v1="0" v2="1" v3="2" pid="9" p1="0" p2="1" p3="2"/><triangle v1="0" v2="2" v3="3" pid="9" p1="0" p2="2" p3="3"/>
                                           </triangles></mesh></object>""", tile, tile, tile, tile)
        var package: TestPackage
        var encoded   = expect picture.encode("texture.png")
        package.addPart("_rels/.rels", TestRelationships3mf)
        package.addPart("3D/main.model", modelPart3mf("requiredextensions=\"m\"", resources, item))
        package.addPart("3D/a.png", encoded.toArray().toSlice())
        var scene = expect Prism.Scene.decode(package.finish().toSlice(), "part.3mf")
        for ref material in scene.materials
        {
            material.unlit = true
        }

        var rig = expect GoldenRig.open()
        defer rig.close()
        let image = expect rig.shoot(ref scene, 96, 0, 0)

        // Find the wall, then the color at the middle of each cell.
        var minimum = 96
        var maximum = -1
        for x in 96
        {
            let color = image.pixelColor(x, 48)
            if color.r or color.g or color.b
            {
                minimum = Math.min(minimum, x)
                maximum = Math.max(maximum, x)
            }
        }

        Swag.require(maximum - minimum > 40, "the wall does not show")
        var result: String
        let width = maximum - minimum + 1
        for row in side
        {
            for column in side
            {
                let x     = minimum + cast(s32, column * 2 + 1) * width / cast(s32, side * 2)
                let y     = 48 - width / 2 + cast(s32, row * 2 + 1) * width / cast(s32, side * 2)
                let color = image.pixelColor(x, y)
                result += color.r > 128 ? (color.g > 128 ? 'y' : 'r') : color.g > 128 ? 'g' : color.b > 128 ? 'b' : '-'
            }
        }

        return result
    }

    let plain    = looksOf("1", "<item objectid=\"1\"/>", 2)
    let tiled    = looksOf("2", "<item objectid=\"1\"/>", 4)
    let mirrored = looksOf("1", "<item objectid=\"1\" transform=\"-1 0 0 0 1 0 0 0 1 0 0 0\"/>", 2)
    Swag.require(plain == "rgby", plain)
    Swag.require(tiled == "rgrgbybyrgrgbyby", tiled)
    Swag.require(mirrored == "gryb", mirrored)
}

// A scene written as a USDZ package and read back renders the same image: geometry, node
// transforms, texture maps and a skin keep what the renderer reads.
#[Swag.TestTag("golden")]
#test
{
    var rig = expect GoldenRig.open()
    defer rig.close()

    for name in ["cube.gltf", "nodes.gltf", "materialmaps.gltf", "skin-eight-influences-animated.gltf"]
    {
        var scene = expect Prism.Scene.load(testFixturePath(name))
        let bytes = expect Prism.Usd.encode(scene, .Package)
        var back  = expect Prism.Scene.decode(bytes.toSlice(), "")
        let image = expect rig.shoot(ref scene, 64)
        let again = expect rig.shoot(ref back, 64)
        Swag.require(countDifferent(image, again) == 0, name)
        endShaderChecks(rig.device)
    }
}
