#global private

using Core, Core.Math

// Returns the direction of texel `column`, `row` of a panorama, from its top left, as
// [[Prism.EnvironmentBaker.bake]] documents it.
func directionOf(image: *const Pixel.Image, column, row: s32)->Vector3
{
    let phi   = ((cast(f32, column) + 0.5) / image.width - 0.5) * Math.ConstF32.TwoPi
    let theta = (cast(f32, row) + 0.5) / image.height * Math.ConstF32.Pi
    return {Math.sin(theta) * Math.cos(phi), Math.cos(theta), Math.sin(theta) * Math.sin(phi)}
}

func texelAt(image: *Pixel.Image, column, row: s32)->*Vector3
{
    let offset = cast(u64, image.height - 1 - row) * cast(u64, image.rowStride) + cast(u64, column) * 12
    return cast(*Vector3, image.pixels.storage() + offset)
}

// Returns a smooth sky whose radiance tells its direction: `direction / 2 + 1`.
//
// With `asUsd`, it is laid out as USD reads it: the center looks at +Z, with +X on its left.
func directionSky(width: s32, asUsd: bool)->Pixel.Image
{
    var result = Pixel.Image.create(width, width / 2, .RGBF32)
    for row in result.height
    {
        for column in result.width
        {
            let own       = directionOf(ref result, column, row)
            let direction = asUsd ? Vector3{-own.z, own.y, own.x} : own
            deref texelAt(ref result, column, row) = direction * 0.5 + 1
        }
    }

    return result
}

// Builds the scene of `body`, beside `sky.exr` and the gray `gray.png`.
func skyScene(body: string, upAxis = "Y", options: ImportOptions = {})->Scene fail
{
    var source: MemorySource
    let sky   = directionSky(64, asUsd: true)
    let bytes = try sky.encodeToBytes(".exr")
    source.names.add("sky.exr")
    source.files.add(bytes)
    source.addImage("gray.png", 2, 1, .Gray8, [188_u8, 0_u8])
    source.addText("damaged.exr", "not an image")

    let text  = Format.toString("#usda 1.0\n(\nmetersPerUnit = 0.01\nupAxis = \"%\"\n)\n%", upAxis, body)
    let layer = try Usd.readText(text.toString(), "test.usda")
    let assets: Usd.IAssetSource = ref source
    let stage = try Usd.compose(layer, assets)
    return try Usd.buildScene(stage.layer, assets, options)
}

// Requires the environment of `scene` to be the sky of [[directionSky]] turned so that the world
// axes see its directions `x`, `y` and `z`, times `scale`.
func requireSky(scene: *Scene, x, y, z: Vector3, scale = Vector3.One, tolerance = 0.01_f32)
{
    let image = ref scene.environment
    Swag.require(image.width == 64 and image.height == 32 and image.pixelFormat == .RGBF32)
    for row in image.height
    {
        for column in image.width
        {
            let world    = directionOf(image, column, row)
            let local    = x * world.x + y * world.y + z * world.z
            let expected = (local * 0.5 + 1) * scale
            Swag.require((deref texelAt(image, column, row) - expected).length() < tolerance)
        }
    }
}

// A dome light becomes the panorama the renderer reads, with its color, its level and its turn.
#test
{
    var plain = expect skyScene("""
        def DomeLight "Sky"
        {
            asset inputs:texture:file = @sky.exr@
            color3f inputs:color = (1, 0.5, 2)
            float inputs:intensity = 1.5
            float inputs:exposure = 1
        }
        """)
    Swag.require(plain.lights.isEmpty() and plain.ignoredExtensions.isEmpty())
    requireSky(ref plain, {1, 0, 0}, {0, 1, 0}, {0, 0, 1}, {3, 1.5, 6}, 1e-4)

    // A quarter turn around Y takes the +Z of the dome to the +X of the world.
    var turned = expect skyScene("""
        def Xform "Rig"
        {
            float xformOp:rotateY = 90
            uniform token[] xformOpOrder = ["xformOp:rotateY"]
            def DomeLight "Sky"
            {
                asset inputs:texture:file = @sky.exr@
                token inputs:texture:format = "latlong"
            }
        }
        """)
    requireSky(ref turned, {0, 0, 1}, {0, 1, 0}, {-1, 0, 0}, tolerance: 1e-4)

    // Around X, no column keeps its place: the +Y of the dome goes to +Z.
    var tilted = expect skyScene("""
        def DomeLight "Sky"
        {
            asset inputs:texture:file = @sky.exr@
            float xformOp:rotateX = 90
            uniform token[] xformOpOrder = ["xformOp:rotateX"]
        }
        """)
    requireSky(ref tilted, {1, 0, 0}, {0, 0, -1}, {0, 1, 0}, tolerance: 0.03)
}

// The pole of the dome follows the up axis of the stage for the newer schema only.
#test
{
    var aligned = expect skyScene("""
        def DomeLight_1 "Sky"
        {
            asset inputs:texture:file = @sky.exr@
        }
        """, "Z")
    requireSky(ref aligned, {1, 0, 0}, {0, 1, 0}, {0, 0, 1}, tolerance: 1e-4)

    // The +Y of a stage with Z up is the -Z of the scene.
    for sky in ["def DomeLight \"Sky\" {", "def DomeLight_1 \"Sky\" { uniform token poleAxis = \"Y\""]
    {
        let body  = Format.toString("%\nasset inputs:texture:file = @sky.exr@\n}", sky)
        var fixed = expect skyScene(body.toString(), "Z")
        requireSky(ref fixed, {1, 0, 0}, {0, 0, 1}, {0, -1, 0}, tolerance: 0.03)
    }
}

// Domes add up, one without a texture is a plain sky, and a hidden one gives no light. What cannot
// be read is named.
#test
{
    var plain = expect skyScene("""
        def DomeLight "A"
        {
            float inputs:intensity = 2
        }
        def DomeLight "B"
        {
            asset inputs:texture:file = @gray.png@
        }
        def DomeLight "C"
        {
            token visibility = "invisible"
        }
        def DomeLight "D"
        {
            asset inputs:texture:file = @sky.exr@
            token inputs:texture:format = "mirroredBall"
        }
        def DomeLight "E"
        {
            asset inputs:texture:file = @damaged.exr@
        }
        """)
    Swag.require(plain.ignoredExtensions.count == 2)
    Swag.require(plain.ignoredExtensions[0] == "UsdLuxDomeLight texture format mirroredBall")
    Swag.require(plain.ignoredExtensions[1] == "UsdLuxDomeLight texture that cannot be read")

    // 188 is half of the light in sRGB, and the left of the two texels has it. The columns closest
    // to the center of a texel are an eighth of the way to the other.
    let image    = ref plain.environment
    var least    = Swag.F32.Max
    var greatest = 0_f32
    for column in image.width
    {
        let texel = deref texelAt(image, column, 1)
        least    = Math.min(least, texel.x)
        greatest = Math.max(greatest, texel.x)
        Swag.require(texel.x == texel.y and texel.y == texel.z)
    }

    Swag.require(Math.abs(least - 2.0628) < 0.002 and Math.abs(greatest - 2.4396) < 0.003)

    let none = expect skyScene("def Xform \"X\" {}")
    Swag.require(not none.environment.isValid())
    let bounded = expect skyScene("def DomeLight \"S\" { asset inputs:texture:file = @sky.exr@\n}", options: {maxImageBytes: 1000})
    Swag.require(not bounded.environment.isValid() and bounded.ignoredExtensions.count == 1)
}

// The environment goes through a package unchanged.
#test
{
    var scene: Scene
    scene.nodes.add(Node{name: "Root"})
    scene.roots.add(0)
    scene.environment = directionSky(64, asUsd: false)
    let bytes = expect Usd.encode(scene, .Package)
    var read  = expect Scene.decode(bytes.toSlice(), ".usdz")
    requireSky(ref read, {1, 0, 0}, {0, 1, 0}, {0, 0, 1}, tolerance: 1e-5)
}

// The environment is still: a dome that changes, turns or goes out is named, whichever prim turns it.
#test
{
    const Bodies = ["def DomeLight \"S\" { float inputs:intensity.timeSamples = { 0: 1, 24: 2 } }",
                    "def DomeLight \"S\" { token visibility.timeSamples = { 0: \"inherited\", 24: \"invisible\" } }",
                    "def Xform \"Rig\" { float xformOp:rotateY.timeSamples = { 0: 0, 24: 90 }\nuniform token[] xformOpOrder = [\"xformOp:rotateY\"]\ndef DomeLight \"S\" {} }"]
    for body in Bodies
    {
        let scene = expect skyScene(body)
        Swag.require(scene.environment.isValid(), body)
        Swag.require(scene.ignoredExtensions.count == 1 and scene.ignoredExtensions[0] == "UsdLuxDomeLight.timeSamples", body)
    }

    let still = expect skyScene("def DomeLight \"S\" { float inputs:intensity.timeSamples = { 0: 1, 24: 1 } }")
    Swag.require(still.ignoredExtensions.isEmpty())
}
