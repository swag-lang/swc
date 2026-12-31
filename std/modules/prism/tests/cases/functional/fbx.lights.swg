#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

const Epsilon = 1.0e-4_f32

func isClose(a, b: f32)->bool => Math.abs(a - b) <= Math.max(Math.abs(b), 1) * Epsilon

// Returns the scene of light 31, with the properties `light`, on model 21 under model 20. The file is
// in centimeters.
func lightScene(light, parent, child: string, extra = "", links = "")->Scene
{
    let text = Format.toString("""

        ; FBX 7.4.0 project file
        GlobalSettings: {
         Properties70: {
             P: "UnitScaleFactor", "double", "Number", "",1
         }
        }
        Objects: {
         Model: 20, "Model::Rig", "Null" {
             Properties70: {
                 %
             }
         }
         Model: 21, "Model::Panel", "Light" {
             Properties70: {
                 %
             }
         }
         NodeAttribute: 31, "NodeAttribute::", "Light" {
             Properties70: {
                 %
             }
         }
         %
        }
        Connections: {
         C: "OO",20,0
         C: "OO",21,20
         C: "OO",31,21
         %
        }


        """, parent, child, light, extra, links)
    return expect Scene.decode(cast([..] const u8, text.toString()), "light.fbx")
}

func scaling(x, y, z: f32)->String => Format.toString("P: \"Lcl Scaling\", \"\", \"\", \"A\",%,%,%", x, y, z)

// An area light is one unit of the file wide, as large as the models above it make it, and lights
// what is in front of it like a point light.
#test
{
    const Area = "P: \"LightType\", \"enum\", \"\", \"\",3\nP: \"Intensity\", \"Number\", \"\", \"A\",300"
    let small = lightScene(Area, "", "")
    let face  = ref small.lights[0]
    Swag.require(face.kind == .Rect and face.name == "Panel")
    Swag.require(isClose(face.width, 0.01) and isClose(face.height, 0.01))
    Swag.require(isClose(face.intensity * face.area(), 3))

    // The face lies along X and Z of its model, and shines down Y.
    let scene = lightScene(Area, scaling(2, 2, 2), scaling(100, 7, 50))
    let large = ref scene.lights[0]
    Swag.require(isClose(large.width, 2) and isClose(large.height, 1) and isClose(large.intensity, 1.5))
    let worlds = scene.worldTransforms()
    for node, index in scene.nodes where node.light != NoLight
    {
        Swag.require(worlds[index].transformDirection({0, 0, -1}).y < 0)
        Swag.require(isClose(Math.abs(worlds[index].transformDirection(Vector3.UnitY).z), 1))
    }

    // A model without extent holds a light that emits nothing.
    Swag.require(lightScene(Area, "", scaling(0, 1, 1)).lights[0].intensity == 0)
}

// The other shape is a sphere, whose diameter is the unit.
#test
{
    const Sphere = "P: \"LightType\", \"enum\", \"\", \"\",3\nP: \"AreaLightShape\", \"enum\", \"\", \"\",1\nP: \"Intensity\", \"Number\", \"\", \"A\",300"
    let light = lightScene(Sphere, "", scaling(40, 40, 40)).lights[0]
    Swag.require(light.kind == .Point and isClose(light.radius, 0.2) and isClose(light.intensity, 3))
}

// Each placement of an animated area light divides the curve by its own area.
#test
{
    const Animated = """

        AnimationStack: 100, "AnimStack::Take", "" {
         Properties70: {
             P: "LocalStop", "KTime", "Time", "",46186158000
         }
        }
        AnimationLayer: 101, "AnimLayer::Base", "" {
        }
        AnimationCurveNode: 200, "AnimCurveNode::Intensity", "" {
        }
        AnimationCurve: 300, "AnimCurve::", "" {
         KeyTime: *2 {
             a: 0,46186158000
         }
         KeyValueFloat: *2 {
             a: 100,300
         }
         KeyAttrFlags: *1 {
             a: 4
         }
         KeyAttrDataFloat: *4 {
             a: 0,0,0,0
         }
         KeyAttrRefCount: *1 {
             a: 2
         }
        }
        Model: 22, "Model::Other", "Light" {
         Properties70: {
             P: "Lcl Scaling", "", "", "A",200,1,200
         }
        }

        """
    const Links    = "C: \"OO\",22,0\nC: \"OO\",31,22\nC: \"OO\",101,100\nC: \"OO\",200,101\nC: \"OP\",200,31,\"Intensity\"\nC: \"OP\",300,200,\"d|Intensity\""
    let scene = lightScene("P: \"LightType\", \"enum\", \"\", \"\",3\nP: \"Intensity\", \"Number\", \"\", \"A\",100", "", scaling(100, 1, 100), Animated, Links)
    Swag.require(scene.lights.count == 2 and scene.animations.count == 1)
    let clip = ref scene.animations[0]
    Swag.require(clip.channels.count == 2)
    for channel in clip.channels
    {
        var value: [1] f32
        sampleValues(ref clip.samplers[channel.sampler], 1, value)
        Swag.require(channel.path == .LightIntensity)
        Swag.require(isClose(value[0] * scene.lights[channel.target].area(), 3))
    }
}

// A light that does not cast light emits nothing, during a clip too.
#test
{
    const Off = "P: \"LightType\", \"enum\", \"\", \"\",0\nP: \"Intensity\", \"Number\", \"\", \"A\",300\nP: \"CastLight\", \"bool\", \"\", \"\",0"
    Swag.require(lightScene(Off, "", "").lights[0].intensity == 0)

    const Animated = """

        AnimationStack: 100, "AnimStack::Take", "" {
         Properties70: {
             P: "LocalStop", "KTime", "Time", "",46186158000
         }
        }
        AnimationLayer: 101, "AnimLayer::Base", "" {
        }
        AnimationCurveNode: 200, "AnimCurveNode::CastLight", "" {
        }
        AnimationCurve: 300, "AnimCurve::", "" {
         KeyTime: *2 {
             a: 0,46186158000
         }
         KeyValueFloat: *2 {
             a: 1,0
         }
         KeyAttrFlags: *1 {
             a: 2
         }
         KeyAttrDataFloat: *4 {
             a: 0,0,0,0
         }
         KeyAttrRefCount: *1 {
             a: 2
         }
        }

        """
    const Links = "C: \"OO\",101,100\nC: \"OO\",200,101\nC: \"OP\",200,31,\"CastLight\"\nC: \"OP\",300,200,\"d|CastLight\""
    let scene   = lightScene("P: \"Intensity\", \"Number\", \"\", \"A\",300", "", "", Animated, Links)
    Swag.require(scene.lights[0].intensity == 3 and scene.animations.count == 1)
    let clip    = ref scene.animations[0]
    let sampler = ref clip.samplers[clip.channels[0].sampler]
    Swag.require(clip.channels.count == 1 and clip.channels[0].path == .LightIntensity)
    Swag.require(sampler.values[0] == 3 and sampler.values.back() == 0)
}

// The geometric transform of a model places its light, as it places its mesh.
#test
{
    const Offset = "P: \"GeometricTranslation\", \"Vector3D\", \"Vector\", \"\",100,200,300\nP: \"GeometricRotation\", \"Vector3D\", \"Vector\", \"\",90,0,0"
    let scene  = lightScene("P: \"LightType\", \"enum\", \"\", \"\",2", "", Offset)
    let worlds = scene.worldTransforms()
    for node, index in scene.nodes where node.light != NoLight
    {
        // Centimeters. A light shines down -Y, which the turn brings to -Z.
        Swag.require(worlds[index].transformPoint({}).isEqualEpsilon({1, 2, 3}, 1e-4))
        Swag.require(worlds[index].transformDirection({0, 0, -1}).normalized().isEqualEpsilon({0, 0, -1}, 1e-4))
    }
}

// What a scene cannot hold is named.
#test
{
    const Patch = "Geometry: 40, \"Geometry::Sail\", \"Patch\" {\n}\nGeometry: 41, \"Geometry::Flag\", \"Patch\" {\n}\nGeometry: 42, \"Geometry::Rope\", \"Line\" {\nPoints: *6 {\na: 0,0,0,1,0,0\n}\nPointsIndex: *2 {\na: 0,-2\n}\n}\n"
    let scene = lightScene("P: \"LightType\", \"enum\", \"\", \"\",4", "", "", Patch, "C: \"OO\",40,20\nC: \"OO\",41,20\nC: \"OO\",42,20")
    Swag.require(scene.lights.isEmpty() and scene.ignoredExtensions.count == 2)
    Swag.require(scene.ignoredExtensions.contains("FBX volume light") and scene.ignoredExtensions.contains("FBX Patch geometry"))
}
