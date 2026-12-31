#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// A source of numbers, `width` per value.
func numbers(id, values: string, count: u32, width: u32 = 1)->String
    => Format.toString("<source id=\"%\"><float_array id=\"%-a\">%</float_array><technique_common><accessor source=\"#%-a\" count=\"%\" stride=\"%\"/></technique_common></source>", id, id, values, id, count, width)

func names(id, values: string, count: u32, kind: string = "Name_array")->String
    => Format.toString("<source id=\"%\"><% id=\"%-a\">%</%><technique_common><accessor source=\"#%-a\" count=\"%\" stride=\"1\"/></technique_common></source>", id, kind, id, values, kind, id, count)

// One animation `id` of `target`, from its sources of times, values and interpolations.
func animation(id, target, times, values, modes: string, count: u32, width: u32 = 1, extra: string = "", inputs: string = "")->String
{
    var result = Format.toString("<animation id=\"%\">", id)
    result += numbers(Format.toString("%-t", id), times, count)
    result += numbers(Format.toString("%-v", id), values, count, width)
    result += names(Format.toString("%-m", id), modes, count)
    result += extra
    result += Format.toString("<sampler id=\"%-s\"><input semantic=\"INPUT\" source=\"#%-t\"/><input semantic=\"OUTPUT\" source=\"#%-v\"/><input semantic=\"INTERPOLATION\" source=\"#%-m\"/>%</sampler><channel source=\"#%-s\" target=\"%\"/></animation>", id, id, id, id, inputs, id, target)
    return result
}

func load(animations, nodes: string, extra: string = "")->Scene fail
    => try Scene.decode(Format.toString("<COLLADA><library_animations>%</library_animations>%<library_visual_scenes><visual_scene id=\"s\">%</visual_scene></library_visual_scenes></COLLADA>", animations, extra, nodes), "scene.dae")

// Returns the channel of `path` of the object `target`.
func samplerOf(clip: *const Animation, target: u32, path: AnimationPath)->*const AnimationSampler
{
    for channel in clip.channels where channel.drives(target, path)
    {
        return ref clip.samplers[channel.sampler]
    }

    Swag.require(false, "the property is not animated")
    return ref clip.samplers[0]
}

// Returns the value of a sampler at `time`, between two keys along a straight line.
func valueAt(sampler: *const AnimationSampler, time: f32)->Array!{f32}
{
    var key = 0_u64
    while key + 2 < sampler.times.count and sampler.times[key + 1] <= time
    {
        key += 1
    }

    let factor = (time - sampler.times[key]) / (sampler.times[key + 1] - sampler.times[key])
    var result: #returntype
    for part in cast(u64, sampler.components)
    {
        let from = sampler.values[key * sampler.components + part]
        let next = sampler.values[(key + 1) * sampler.components + part]
        result.add(from + (next - from) * factor)
    }

    return result
}

func isNear(a, b: f32, tolerance: f32 = 1e-3)->bool => Math.abs(a - b) <= tolerance

// Channels name one member, a whole element or one cell of a matrix. Straight curves keep their
// keys, and stepped ones jump.
#test
{
    const Nodes = "<node id=\"a\"><translate sid=\"t\">1 2 3</translate></node><node id=\"b\"><matrix sid=\"m\">1 0 0 0 0 1 0 0 0 0 1 0 0 0 0 1</matrix></node><node id=\"c\"><translate sid=\"t\">0 0 0</translate></node>"
    var body = animation("one", "a/t.Y", "0 2", "2 6", "LINEAR LINEAR", 2)
    body += animation("two", "b/m(3)(1)", "0 2", "0 8", "LINEAR LINEAR", 2)
    body += animation("three", "c/t", "0 1 2", "0 0 0 1 0 0 2 0 0", "STEP STEP STEP", 3, 3)
    let scene = expect load(body, Nodes)
    let clip  = ref scene.animations[0]
    let one   = samplerOf(clip, 0, .Translation)
    Swag.require(scene.animations.count == 1 and clip.channels.count == 3 and one.times.count == 2)
    Swag.require(Slice.equals(one.values.toSlice(), [1, 2, 3, 1, 6, 3]))
    Swag.require(isNear(valueAt(samplerOf(clip, 1, .Translation), 1)[1], 4))
    let three = samplerOf(clip, 2, .Translation)
    Swag.require(isNear(valueAt(three, 0.9)[0], 0) and
                 isNear(valueAt(three, 1.5)[0], 1) and
                 isNear(valueAt(three, 2)[0], 2))
}

// A turn over more than half a circle keeps its direction, and Euler angles follow their own path.
#test
{
    const Nodes = "<node id=\"a\"><rotate sid=\"x\">1 0 0 0</rotate></node><node id=\"b\"><rotate sid=\"z\">0 0 1 0</rotate><rotate sid=\"y\">0 1 0 0</rotate></node>"
    var body = animation("one", "a/x.ANGLE", "0 1", "0 720", "LINEAR LINEAR", 2)
    body += animation("two", "b/z.ANGLE", "0 1", "0 90", "LINEAR LINEAR", 2)
    body += animation("three", "b/y.ANGLE", "0 1", "0 90", "LINEAR LINEAR", 2)
    let scene = expect load(body, Nodes)
    let clip  = ref scene.animations[0]
    for step in 1 to 15
    {
        let time   = cast(f32, step) / 16
        let turned = valueAt(samplerOf(clip, 0, .Rotation), time)
        let spun   = Quaternion{turned[0], turned[1], turned[2], turned[3]}.normalized()
        Swag.require(Math.abs(spun.dot(Quaternion.fromAxisAngle(Vector3.UnitX, Math.toRadians(720 * time)))) > 0.9999)

        let mixed  = valueAt(samplerOf(clip, 1, .Rotation), time)
        let euler  = Quaternion{mixed[0], mixed[1], mixed[2], mixed[3]}.normalized()
        let half   = Math.toRadians(90 * time)
        let wanted = Quaternion.fromAxisAngle(Vector3.UnitZ, half).multiply(Quaternion.fromAxisAngle(Vector3.UnitY, half))
        Swag.require(Math.abs(euler.dot(wanted)) > 0.9999)
    }
}

// Bent curves go through their control points, given as such or as Hermite tangents.
#test
{
    const Nodes  = "<node id=\"a\"><translate sid=\"t\">0 0 0</translate></node>"
    const Inputs = "<input semantic=\"IN_TANGENT\" source=\"#in\"/><input semantic=\"OUT_TANGENT\" source=\"#out\"/>"
    for mode in ["BEZIER BEZIER", "HERMITE HERMITE"]
    {
        // Flat ends, at thirds of the time.
        let isBezier = mode == "BEZIER BEZIER"
        var tangents = numbers("in", isBezier ? "-1 0 2 10" : "3 0 3 0", 2, 2)
        tangents += numbers("out", isBezier ? "1 0 4 10" : "3 0 3 0", 2, 2)
        let scene   = expect load(animation("one", "a/t.X", "0 3", "0 10", mode, 2, extra: tangents, inputs: Inputs), Nodes)
        let sampler = samplerOf(ref scene.animations[0], 0, .Translation)
        Swag.require(sampler.times.count > 6)
        for step in 13
        {
            let share = cast(f32, step) / 12
            Swag.require(isNear(valueAt(sampler, share * 3)[0], 10 * share * share * (3 - 2 * share), 0.02), mode)
        }
    }
}

// A clip plays its own animations between its bounds, from zero, and the others make one more.
#test
{
    const Nodes = "<node id=\"a\"><translate sid=\"t\">0 0 0</translate></node><node id=\"b\"><translate sid=\"t\">0 0 0</translate></node>"
    const Clips = "<library_animation_clips><animation_clip name=\"Middle\" start=\"1\" end=\"3\"><instance_animation url=\"#group\"/></animation_clip></library_animation_clips>"
    var body = Format.toString("<animation id=\"group\">%</animation>", animation("one", "a/t.X", "0 4", "0 4", "LINEAR LINEAR", 2))
    body += animation("two", "b/t.X", "0 4", "0 4", "LINEAR LINEAR", 2)
    let scene = expect load(body, Nodes, Clips)
    let clip  = ref scene.animations[0]
    Swag.require(scene.animations.count == 2 and
                 clip.name == "Middle" and
                 clip.channels.count == 1 and
                 clip.duration() == 2)
    Swag.require(isNear(valueAt(samplerOf(clip, 0, .Translation), 0)[0], 1) and isNear(valueAt(samplerOf(clip, 0, .Translation), 2)[0], 3))
    Swag.require(scene.animations[1].channels.count == 1 and scene.animations[1].channels[0].target == 1)
}

// Lights, cameras and colors move too, as the values of a scene.
#test
{
    const Library = "<library_lights><light id=\"l\"><technique_common><spot><color sid=\"color\">1 1 1</color><falloff_angle sid=\"angle\">60</falloff_angle></spot></technique_common></light></library_lights><library_cameras><camera id=\"c\"><optics><technique_common><perspective><yfov sid=\"yfov\">40</yfov></perspective></technique_common></optics></camera></library_cameras>"
    var body = animation("one", "l/color", "0 1", "1 1 1 0 0.5 1", "LINEAR LINEAR", 2, 3)
    body += animation("two", "l/angle", "0 1", "60 20", "LINEAR LINEAR", 2)
    body += animation("three", "c/yfov", "0 1", "40 80", "LINEAR LINEAR", 2)
    let scene = expect load(body, "<node><instance_light url=\"#l\"/><instance_camera url=\"#c\"/></node>", Library)
    let clip  = ref scene.animations[0]
    Swag.require(Slice.equals(samplerOf(clip, 0, .LightColor).values.toSlice(), [1, 1, 1, 0, 0.5, 1]))
    Swag.require(isNear(samplerOf(clip, 0, .OuterConeAngle).values.back(), Math.toRadians(10_f32)))
    Swag.require(isNear(samplerOf(clip, 0, .VerticalFov).values.back(), Math.toRadians(80_f32)))
}

// A triangle whose base follows one joint and whose tip follows another, over two morph targets.
#test
{
    func triangle(id, positions: string)->String
        => Format.toString("<geometry id=\"%\"><mesh>%<vertices id=\"%-v\"><input semantic=\"POSITION\" source=\"#%-p\"/></vertices><triangles><input semantic=\"VERTEX\" source=\"#%-v\" offset=\"0\"/><p>0 1 2</p></triangles></mesh></geometry>", id, numbers(Format.toString("%-p", id), positions, 3, 3), id, id, id)

    var library = String.from("<library_geometries>")
    library += triangle("base", "0 0 0 1 0 0 0 1 0")
    library += triangle("wide", "0 0 0 3 0 0 0 1 0")
    library += triangle("tall", "0 0 0 1 0 0 0 5 0")
    library += "</library_geometries><library_controllers><controller id=\"morph\"><morph source=\"#base\" method=\"NORMALIZED\">"
    library += names("shapes", "wide tall", 2, "IDREF_array")
    library += numbers("weights", "0.5 0", 2)
    library += "<targets><input semantic=\"MORPH_TARGET\" source=\"#shapes\"/><input semantic=\"MORPH_WEIGHT\" source=\"#weights\"/></targets></morph></controller><controller id=\"skin\"><skin source=\"#morph\"><bind_shape_matrix>1 0 0 10 0 1 0 0 0 0 1 0 0 0 0 1</bind_shape_matrix>"
    library += names("joints", "root tip", 2)
    library += numbers("binds", "1 0 0 -10 0 1 0 0 0 0 1 0 0 0 0 1  1 0 0 -10 0 1 0 -1 0 0 1 0 0 0 0 1", 2, 16)
    library += numbers("shares", "1 0.25 0.75", 3)
    library += "<joints><input semantic=\"JOINT\" source=\"#joints\"/><input semantic=\"INV_BIND_MATRIX\" source=\"#binds\"/></joints><vertex_weights count=\"3\"><input semantic=\"JOINT\" source=\"#joints\" offset=\"0\"/><input semantic=\"WEIGHT\" source=\"#shares\" offset=\"1\"/><vcount>1 2 1</vcount><v>0 0 0 1 1 2 1 0</v></vertex_weights></skin></controller></library_controllers>"
    const Nodes = "<node id=\"j0\" sid=\"root\" type=\"JOINT\"><translate>10 0 0</translate><node id=\"j1\" sid=\"tip\" type=\"JOINT\"><translate sid=\"t\">0 1 0</translate></node></node><node id=\"body\"><instance_controller url=\"#skin\"><skeleton>#j0</skeleton></instance_controller></node>"
    var body = animation("one", "weights(1)", "0 1", "0 1", "LINEAR LINEAR", 2)
    body += animation("two", "j1/t.Y", "0 1", "1 3", "LINEAR LINEAR", 2)
    let scene = expect load(body, Nodes, library)
    let node  = ref scene.nodes[2]
    let mesh  = ref scene.meshes[node.mesh]
    let part  = ref mesh.primitives[0]
    let skin  = ref scene.skins[node.skin]
    Swag.require(Slice.equals(mesh.weights.toSlice(), [0.5, 0]) and part.targets.count == 2)
    Swag.require(part.targets[0].positions[1] == Vector3{2, 0, 0} and part.targets[1].positions[2] == Vector3{0, 4, 0})
    Swag.require(Slice.equals(skin.joints.toSlice(), [0, 1]) and part.influences.count == 1)
    Swag.require(part.influences[0].weights[1] == Vector4{0.75, 0.25, 0, 0} and part.influences[0].joints[4] == 1)

    // At rest, the joints leave the mesh where the bind shape puts it.
    let world = scene.worldTransforms()
    for joint, index in skin.joints
    {
        let matrix = skin.inverseBindMatrices[index].multiplied(world[joint])
        Swag.require(matrix.transformPoint({}).isEqualEpsilon({10, 0, 0}, 1e-5))
    }

    let clip = ref scene.animations[0]
    Swag.require(Slice.equals(samplerOf(clip, 2, .Weights).values.toSlice(), [0.5, 0, 0.5, 1]))
    Swag.require(samplerOf(clip, 1, .Translation).values.back() == 0 and samplerOf(clip, 1, .Translation).values[4] == 3)

    // A weight without its joint, and a target without its mesh.
    for change in [["<v>0 0", "<v>7 0"], [">wide tall<", ">wide none<"]]
    {
        var broken = String.from(library)
        broken.replace(change[0], change[1])
        var error: Swag.Error
        discard catch load(body, Nodes, broken) into error
        Swag.require(error.value() is Errors.InvalidFormatError)
    }
}

// The share of a weight on joint -1 stays where the mesh was bound, and the rest follows its joint.
// The bind shape matrix of a skin is the identity when the file leaves it out.
#test
{
    for bind in ["<bind_shape_matrix>1 0 0 0 0 1 0 0 0 0 1 0 0 0 0 1</bind_shape_matrix>", ""]
    {
        var library = String.from("<library_geometries><geometry id=\"g\"><mesh>")
        library += numbers("p", "0 0 0 1 0 0 0 1 0", 3, 3)
        library += "<vertices id=\"v\"><input semantic=\"POSITION\" source=\"#p\"/></vertices><triangles><input semantic=\"VERTEX\" source=\"#v\" offset=\"0\"/><p>0 1 2</p></triangles></mesh></geometry></library_geometries><library_controllers><controller id=\"skin\"><skin source=\"#g\">"
        library += bind
        library += names("joints", "root", 1)
        library += numbers("binds", "1 0 0 0 0 1 0 0 0 0 1 0 0 0 0 1", 1, 16)
        library += numbers("shares", "0.7 0.3", 2)
        library += "<joints><input semantic=\"JOINT\" source=\"#joints\"/><input semantic=\"INV_BIND_MATRIX\" source=\"#binds\"/></joints><vertex_weights count=\"3\"><input semantic=\"JOINT\" source=\"#joints\" offset=\"0\"/><input semantic=\"WEIGHT\" source=\"#shares\" offset=\"1\"/><vcount>2 1 1</vcount><v>-1 0 0 1 -1 0 0 1</v></vertex_weights></skin></controller></library_controllers>"
        const Nodes = "<node id=\"j0\" sid=\"root\" type=\"JOINT\"><translate>10 0 0</translate></node><node id=\"body\"><instance_controller url=\"#skin\"><skeleton>#j0</skeleton></instance_controller></node>"
        let scene = expect load("", Nodes, library)
        let node  = ref scene.nodes[1]
        let part  = ref scene.meshes[node.mesh].primitives[0]
        let skin  = ref scene.skins[node.skin]
        let world = scene.worldTransforms()

        // The joint moved by 10 from its bind pose: each vertex takes its share of that motion.
        for expected, vertex in [Vector3{3, 0, 0}, Vector3{1, 0, 0}, Vector3{10, 1, 0}]
        {
            var moved: Vector3
            for slot in 4_u32
            {
                let shares = part.influences[0].weights[vertex]
                let weights: [4] f32 = [shares.x, shares.y, shares.z, shares.w]
                let weight = weights[slot]
                if weight > 0
                {
                    let joint  = part.influences[0].joints[vertex * 4 + slot]
                    let matrix = skin.inverseBindMatrices[joint].multiplied(world[skin.joints[joint]])
                    moved += matrix.transformPoint(part.positions[vertex]) * weight
                }
            }

            Swag.require(moved.isEqualEpsilon(expected, 1e-5))
        }
    }
}

// The times, values and tangents of a curve are numbers, and only its modes are names.
#test
{
    const Nodes = "<node id=\"a\"><translate sid=\"t\">1 2 3</translate></node>"
    for semantic in ["INPUT", "OUTPUT", "IN_TANGENT"]
    {
        var body = numbers("t", "0 2", 2)
        body += names("m", "LINEAR LINEAR", 2)
        body += names("bad", "x y", 2)
        body += Format.toString("<sampler id=\"s\"><input semantic=\"%\" source=\"#bad\"/><input semantic=\"INPUT\" source=\"#t\"/><input semantic=\"OUTPUT\" source=\"#t\"/><input semantic=\"INTERPOLATION\" source=\"#m\"/></sampler><channel source=\"#s\" target=\"a/t.Y\"/>", semantic)
        let animations = Format.toString("<animation>%</animation>", body)
        var error: Swag.Error
        discard catch load(animations.toString(), Nodes) into error
        Swag.require(error.value() is Errors.InvalidFormatError, semantic)
        Swag.require(Utf8.contains(Errors.message(error.value()), "needs numbers"), semantic)
    }
}
