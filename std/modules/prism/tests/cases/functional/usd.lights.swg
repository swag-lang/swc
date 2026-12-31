#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

func lightOf(body: string, metadata: string = "metersPerUnit = 1")->Light
{
    let scene = expect sceneOfUsda(Format.toString("def %", body), metadata)
    Swag.require(scene.lights.count == 1)
    return scene.lights[0]
}

func isClose(a, b: f32)->bool => Math.abs(a - b) <= Math.abs(b) * 1e-4

// The luminance of a surface becomes the unit of each kind of light.
#test
{
    const Pi = Math.ConstF32.Pi
    let rect = lightOf("RectLight \"A\" { float inputs:intensity = 100; float inputs:exposure = 1; float inputs:width = 2; float inputs:height = 4 }")
    Swag.require(rect.kind == .Rect and rect.intensity == 200 and rect.width == 2 and rect.height == 4)
    let even = lightOf("RectLight \"A\" { float inputs:intensity = 100; bool inputs:normalize = 1; float inputs:width = 2; float inputs:height = 4 }")
    Swag.require(isClose(even.intensity, 12.5))

    let disk = lightOf("DiskLight \"A\" { float inputs:intensity = 10; float inputs:radius = 2 }")
    Swag.require(disk.kind == .Disk and disk.intensity == 10 and disk.radius == 2)

    // A sphere has the luminance it was given, whatever way it is stated.
    let sphere = lightOf("SphereLight \"A\" { float inputs:intensity = 10; float inputs:radius = 2 }")
    Swag.require(sphere.kind == .Point and isClose(sphere.intensity, 40 * Pi) and isClose(sphere.luminance(), 10))
    let point = lightOf("SphereLight \"A\" { float inputs:intensity = 40; bool inputs:normalize = 1; float inputs:radius = 0; bool inputs:treatAsPoint = 1 }")
    Swag.require(point.radius == 0 and isClose(point.intensity, 10))

    let tube = lightOf("CylinderLight \"A\" { float inputs:intensity = 10; float inputs:radius = 0.5; float inputs:length = 3 }")
    Swag.require(tube.kind == .Tube and tube.length == 3 and isClose(tube.luminance(), 10))

    let sun = lightOf("DistantLight \"A\" { float inputs:intensity = 1000; float inputs:angle = 1 }")
    Swag.require(sun.kind == .Directional and
                 isClose(sun.luminance(), 1000) and
                 isClose(sun.angularDiameter.toDegrees(), 1))
    Swag.require(lightOf("DistantLight \"A\" { float inputs:intensity = 7; bool inputs:normalize = 1 }").intensity == 7)
    Swag.require(lightOf("DistantLight \"A\" { float intensity = 7; float angle = 0 }").intensity == 7)
}

// The size of a light follows the units of the stage and the scale of its node, and so does the
// light it gives: at the same distance in scene units, the same surface looks the same.
#test
{
    const Body = """
        SphereLight "A"
        {
            float inputs:intensity = 40
            bool inputs:normalize = 1
            float inputs:radius = 10
            float3 xformOp:scale = (2, 2, 2)
            uniform token[] xformOpOrder = ["xformOp:scale"]
        }
        """
    let light = lightOf(Body, "metersPerUnit = 0.01")
    Swag.require(isClose(light.radius, 0.2) and isClose(light.intensity, 10 * 1e-4))
}

// A cone turns a light into a spot of the same brightness along its axis.
#test
{
    let spot = lightOf("SphereLight \"A\" { float inputs:intensity = 4; bool inputs:normalize = 1; float inputs:radius = 0.1; float inputs:shaping:cone:angle = 40; float inputs:shaping:cone:softness = 0.25 }")
    Swag.require(spot.kind == .Spot and isClose(spot.intensity, 1) and isClose(spot.radius, 0.1))
    Swag.require(isClose(spot.outerConeAngle.toDegrees(), 40) and isClose(spot.innerConeAngle.toDegrees(), 30))
    let disk = lightOf("DiskLight \"A\" { float inputs:intensity = 4; float inputs:radius = 1; float inputs:shaping:cone:angle = 20 }")
    Swag.require(disk.kind == .Spot and isClose(disk.intensity, 4 * Math.ConstF32.Pi))
    Swag.require(lightOf("SphereLight \"A\" { float inputs:shaping:cone:angle = 90 }").kind == .Point)
}

// A temperature of 6500 K is white, lower ones redden and higher ones turn blue.
#test
{
    func colorOf(kelvin: u32)->Vector3
    {
        return lightOf(Format.toString("SphereLight \"A\" { bool inputs:enableColorTemperature = 1; float inputs:colorTemperature = % }", kelvin)).color
    }

    Swag.require(isNear(colorOf(6500), {1, 1, 1}, 1e-4))
    let warm = colorOf(2700)
    let cold = colorOf(9500)
    Swag.require(warm.x > warm.y and warm.y > warm.z and cold.z > cold.y and cold.y > cold.x)
    Swag.require(isNear(lightOf("SphereLight \"A\" { float inputs:colorTemperature = 2700; color3f inputs:color = (1, 0.5, 0) }").color, {1, 0.5, 0}))
}

// A camera keeps its field of view, and its distances become meters.
#test
{
    let scene = expect sceneOfUsda("""
        def Camera "Lens"
        {
            float focalLength = 10
            float horizontalAperture = 40
            float verticalAperture = 20
            float2 clippingRange = (10, 1000)
        }

        def Camera "Plan"
        {
            token projection = "orthographic"
            float horizontalAperture = 400
            float verticalAperture = 200
        }
        """, "metersPerUnit = 0.1")
    let lens  = ref scene.cameras[0]
    Swag.require(isClose(lens.verticalFov.toDegrees(), 90) and lens.aspect == 2)
    Swag.require(isClose(lens.nearPlane, 1) and isClose(lens.farPlane, 100))
    let plan = ref scene.cameras[scene.nodes[nodeNamed(ref scene, "Plan")].camera]
    Swag.require(plan.kind == .Orthographic and isClose(plan.xMagnify, 2) and isClose(plan.yMagnify, 1))
}

// Inputs that the scene cannot hold are listed, not dropped in silence.
#test
{
    func ignoredBy(body: string)->String
    {
        let scene = expect sceneOfUsda(body)
        return Format.toString("%", scene.ignoredExtensions)
    }

    let spline = ignoredBy("""
        def Xform "A"
        {
            float xformOp:rotateZ.spline = {
                1: 5; post held,
                24: 40,
            }
            uniform token[] xformOpOrder = ["xformOp:rotateZ"]
        }
        """)
    Swag.require(spline == "[USD spline animation]", spline.toString())

    let primvar = ignoredBy("""
        def Material "M"
        {
            token outputs:surface.connect = </M/S.outputs:surface>
            def Shader "S"
            {
                uniform token info:id = "UsdPreviewSurface"
                color3f inputs:diffuseColor.connect = </M/R.outputs:result>
                token outputs:surface
            }
            def Shader "R"
            {
                uniform token info:id = "UsdPrimvarReader_float3"
                string inputs:varname = "color"
                float3 outputs:result
            }
        }
        def Cube "C" (prepend apiSchemas = ["MaterialBindingAPI"])
        {
            rel material:binding = </M>
        }
        """)
    Swag.require(primvar == "[UsdShade reader of primvar color]", primvar.toString())

    let instancer = ignoredBy("""
        def PointInstancer "Set"
        {
            rel prototypes = </Set/Box>
            int[] protoIndices = [0, 0]
            point3f[] positions = [(0, 0, 0), (1, 0, 0)]
            color3f[] primvars:displayColor = [(1, 0, 0), (0, 1, 0)] (interpolation = "vertex")
            float primvars:whole = 1
            def Cube "Box" {}
        }
        """)
    Swag.require(instancer == "[UsdGeomPointInstancer per-instance primvars]", instancer.toString())

    let lights = ignoredBy("""
        def RectLight "A"
        {
            asset inputs:texture:file = @window.png@
            asset inputs:shaping:ies:file = @profile.ies@
            float inputs:shaping:focus = 2
            float inputs:diffuse = 0.5
        }
        def SphereLight "B"
        {
            float inputs:specular.timeSamples = { 0: 1, 24: 0 }
        }
        def DistantLight "C"
        {
            float inputs:diffuse = 1
            float inputs:specular = 1
            float inputs:shaping:focus = 0
        }
        """)
    for feature in ["UsdLuxRectLight texture", "UsdLuxShapingAPI ies", "UsdLuxShapingAPI focus", "UsdLuxLightAPI diffuse", "UsdLuxLightAPI specular"]
    {
        Swag.require(lights.contains(feature), lights.toString())
    }
}
