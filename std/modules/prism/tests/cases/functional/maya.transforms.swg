#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

const TransformHeader = "//Maya ASCII 2024 scene\ncurrentUnit -l m -a degree -t ntsc;\n"

// One triangle under the node named `parent`.
func addTriangle(text: *String, parent: string)
{
    deref text += Format.toString("createNode mesh -n \"%Shape\" -p \"%\";\n", parent, parent)
    deref text += "    setAttr \".vt[0:2]\" 0 0 0 1 0 0 0 1 0;\n"
    deref text += "    setAttr \".ed[0:2]\" 0 1 0 1 2 0 2 0 0;\n"
    deref text += "    setAttr \".fc[0]\" -type \"polyFaces\" f 3 0 1 2;\n"
}

func worldOf(scene: *const Scene, name: string)->Matrix4x4
{
    let transforms = scene.worldTransforms()
    return transforms[nodeNamed(scene, name)]
}

func requirePoint(matrix: Matrix4x4, point, expected: Vector3)
{
    let found = matrix.transformPoint(point)
    Swag.require(found.isEqualEpsilon(expected, 1e-4), Format.toString("% % %", found.x, found.y, found.z))
}

// The offset parent matrix applies between the local matrix of a node and its parent: a point is
// turned by the node, then moved by the offset, then by the parent.
#test
{
    var text: String = TransformHeader
    text += "createNode transform -n \"parent\";\n    setAttr \".s\" -type \"double3\" 2 1 1;\n"
    text += "createNode transform -n \"child\" -p \"parent\";\n"
    text += "    setAttr \".r\" -type \"double3\" 0 0 90;\n"
    text += "    setAttr \".offsetParentMatrix\" -type \"matrix\" 1 0 0 0 0 1 0 0 0 0 1 0 3 4 5 1;\n"
    addTriangle(ref text, "child")
    let scene = expect Scene.decode(text.toString(), "offset.ma")
    requirePoint(worldOf(ref scene, "child"), {1, 0, 0}, {6, 5, 5})
    Swag.require(scene.ignoredExtensions.isEmpty())
}

// A connected offset is driven by another graph, and the file holds no value for it.
#test
{
    var text: String = TransformHeader
    text += "createNode transform -n \"child\";\n"
    addTriangle(ref text, "child")
    text += "connectAttr \"driver.matrixSum\" \"child.opm\";\n"
    let scene = expect Scene.decode(text.toString(), "driven.ma")
    Swag.require(noted(ref scene, "Maya connected offsetParentMatrix"))
}

func noted(scene: *const Scene, what: string)->bool
{
    for note in scene.ignoredExtensions
    {
        if deref note == what
        {
            return true
        }
    }

    return false
}

// Two joints, as Maya writes them: the scale of the first feeds the inverse scale of the second.
func jointChain(parentScale: string, childAttributes: string, extra: string = "")->String
{
    var text: String = TransformHeader
    text += "createNode joint -n \"upper\";\n"
    text += Format.toString("    setAttr \".s\" -type \"double3\" %;\n", parentScale)
    text += "createNode joint -n \"lower\" -p \"upper\";\n"
    text += childAttributes
    addTriangle(ref text, "lower")
    text += "connectAttr \"upper.s\" \"lower.is\";\n"
    text += extra
    return text
}

// Segment scale compensation removes the parent scale from the child, after its rotation and
// before its translation: matrix = S * RA * R * JO * IS * T.
#test
{
    let attributes = "    setAttr \".t\" -type \"double3\" 1 0 0;\n    setAttr \".r\" -type \"double3\" 0 0 90;\n"
    var text  = jointChain("2 1 1", attributes)
    var scene = expect Scene.decode(text.toString(), "joints.ma")
    requirePoint(worldOf(ref scene, "lower"), {1, 0, 0}, {2, 1, 0})
    requirePoint(worldOf(ref scene, "lower"), {0, 1, 0}, {1, 0, 0})
    Swag.require(scene.ignoredExtensions.isEmpty())

    text  = jointChain("-2 4 1", attributes)
    scene = expect Scene.decode(text.toString(), "mirrored.ma")
    requirePoint(worldOf(ref scene, "lower"), {1, 0, 0}, {-2, 1, 0})
    requirePoint(worldOf(ref scene, "lower"), {0, 1, 0}, {-3, 0, 0})

    text  = jointChain("2 1 1", Format.toString("%    setAttr \".ssc\" no;\n", attributes))
    scene = expect Scene.decode(text.toString(), "uncompensated.ma")
    requirePoint(worldOf(ref scene, "lower"), {1, 0, 0}, {2, 1, 0})
    requirePoint(worldOf(ref scene, "lower"), {0, 1, 0}, {0, 0, 0})
}

// Maya documents no place for the compensation beside pivots: the node is named instead.
#test
{
    let text  = jointChain("2 1 1", "    setAttr \".sp\" -type \"double3\" 1 0 0;\n")
    let scene = expect Scene.decode(text.toString(), "pivot.ma")
    Swag.require(noted(ref scene, "Maya segment scale compensation on a joint with pivots or shear"))
}

// The world bounds of the only mesh, at `time` of the first clip.
func boundsAt(scene: *const Scene, time: f32)->Bounds
{
    let rig = AnimationRig.create(scene)
    var world: RenderWorld
    world.extract(scene)
    var instance = AnimationInstance.create(ref rig)
    instance.bind(ref world)
    instance.players.add({clip: 0, looping: false})
    instance.players[0].time = time
    instance.evaluate(ref world)
    return world.bounds()
}

func requireSameBounds(animated: *const Scene, time: f32, text: String)
{
    let scene = expect Scene.decode(text.toString(), "pose.ma")
    var world: RenderWorld
    world.extract(ref scene)
    let expected = world.bounds()
    let found    = boundsAt(animated, time)
    Swag.require(found.min.isEqualEpsilon(expected.min, 2e-3) and found.max.isEqualEpsilon(expected.max, 2e-3),
                 Format.toString("% % % / % % %", found.min.x, found.min.y, found.min.z, expected.min.x, expected.min.y, expected.min.z))
}

// Keys at frames 0 and 30, one second apart.
func ramp(curve, node, attribute: string, start, finish: f64, kind: string = "animCurveTL")->String
{
    var text: String
    text += Format.toString("createNode % -n \"%\";\n    setAttr \".tan\" 2;\n", kind, curve)
    text += Format.toString("    setAttr \".ktv[0:1]\" 0 % 30 %;\n", start, finish)
    text += Format.toString("connectAttr \"%.o\" \"%.%\";\n", curve, node, attribute)
    return text
}

// A sheared node keeps its animation: every sampled pose is the one the same values give at rest.
#test
{
    func sheared(tx, rz, sx: f64, extra: string)->String
    {
        var text: String = TransformHeader
        text += "upAxis -ax z;\ncreateNode transform -n \"model\";\n"
        text += "    setAttr \".sh\" -type \"double3\" 0.75 0.25 -0.5;\n"
        text += Format.toString("    setAttr \".s\" -type \"double3\" % -2 3;\n", sx)
        text += Format.toString("    setAttr \".t\" -type \"double3\" % 2 0;\n", tx)
        text += Format.toString("    setAttr \".r\" -type \"double3\" 20 0 %;\n", rz)
        text += "    setAttr \".sp\" -type \"double3\" 1 2 3;\n    setAttr \".rp\" -type \"double3\" -1 0 1;\n"
        addTriangle(ref text, "model")
        text += extra
        return text
    }

    var curves: String
    curves += ramp("slide", "model", "tx", 0, 4)
    curves += ramp("turn", "model", "rz", 0, 80, "animCurveTA")
    curves += ramp("grow", "model", "sx", 1, 3, "animCurveTU")
    let text     = sheared(0, 0, 1, curves.toString())
    let animated = expect Scene.decode(text.toString(), "shear.ma")
    Swag.require(animated.animations.count == 1 and animated.ignoredExtensions.isEmpty())
    requireSameBounds(ref animated, 0, sheared(0, 0, 1, ""))
    requireSameBounds(ref animated, 0.5, sheared(2, 40, 2, ""))
    requireSameBounds(ref animated, 1, sheared(4, 80, 3, ""))
}

// The offset parent matrix stays in place while the node below it moves.
#test
{
    func offset(tx: f64, extra: string)->String
    {
        var text: String = TransformHeader
        text += "createNode transform -n \"model\";\n"
        text += Format.toString("    setAttr \".t\" -type \"double3\" % 0 0;\n", tx)
        text += "    setAttr \".opm\" -type \"matrix\" 0 2 0 0 -1 0 0 0 0 0 1 0 3 4 5 1;\n"
        addTriangle(ref text, "model")
        text += extra
        return text
    }

    let curve    = ramp("slide", "model", "tx", 0, 4)
    let text     = offset(0, curve.toString())
    let animated = expect Scene.decode(text.toString(), "offset.ma")
    requireSameBounds(ref animated, 0.5, offset(2, ""))
}

// An animated parent scale drives the compensation of the joint below, uniform or not.
#test
{
    const Attributes = "    setAttr \".t\" -type \"double3\" 1 0 0;\n"
    for axis in ["sx", "s"]
    {
        var curves: String
        curves += ramp("turn", "lower", "rz", 0, 90, "animCurveTA")
        if axis == "sx"
        {
            curves += ramp("grow", "upper", "sx", 2, 4, "animCurveTU")
        }
        else
        {
            for attribute in ["sx", "sy", "sz"]
            {
                curves += ramp(Format.toString("grow%", attribute).toString(), "upper", attribute, 2, 4, "animCurveTU")
            }
        }

        let other    = axis == "sx" ? "1 1" : "2 2"
        let text     = jointChain(Format.toString("2 %", other).toString(), Attributes, curves.toString())
        let animated = expect Scene.decode(text.toString(), "chain.ma")
        Swag.require(animated.ignoredExtensions.isEmpty())
        for step in 3
        {
            let time  = step * 0.5_f32
            let value = 2 + step
            let scale = axis == "sx" ? Format.toString("% 1 1", value) : Format.toString("% % %", value, value, value)
            let pose  = Format.toString("%    setAttr \".r\" -type \"double3\" 0 0 %;\n", Attributes, step * 45)
            requireSameBounds(ref animated, time, jointChain(scale.toString(), pose.toString()))
        }
    }
}
