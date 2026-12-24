#global private

using Core, Core.Math

const Epsilon = 1.0e-3_f32

const Tick = 46186158000_s64     // Units of time in one second.

// Flags of a key.
const Constant = 0x2_u32
const Linear   = 0x4_u32
const Cubic    = 0x8_u32
const Next     = 0x100_u32
const Tcb      = 0x200_u32
const User     = 0x400_u32
const Flat     = 0x1000_u32
const Even     = 0x2000_u32
const Clamped  = 0x4000_u32

const Geometry = """
                 Geometry: 10, "Geometry::G", "Mesh" {
                     Vertices: *12 {
                         a: 0,0,0,1,0,0,1,1,0,0,1,0
                     }
                     PolygonVertexIndex: *4 {
                         a: 0,1,2,-4
                     }
                 }

                 """

// The objects and connections of a document, one entry after another.
struct Builder
{
    objects: String
    links:   String
}

impl Builder
{
    mtd addModel(id, parent: s64, class: string, properties = "")
    {
        .objects.append(Format.toString("Model: %, \"Model::M%\", \"%\" {\nProperties70: {\n%\n}\n}\n", id, id, class, properties))
        .connect(id, parent)
    }

    mtd connect(child, parent: s64, property = "")
    {
        .links.append(property.count ? Format.toString("C: \"OP\",%,%, \"%\"\n", child, parent, property) :
                      Format.toString("C: \"OO\",%,%\n", child, parent))
    }

    // Adds stack 100 with its base layer 101.
    mtd addStack(properties = "")
    {
        .objects.append(Format.toString("AnimationStack: 100, \"AnimStack::Take\", \"\" {\nProperties70: {\n%\n}\n}\n", properties))
        .addLayer(101)
    }

    mtd addLayer(id: s64, properties = "")
    {
        .objects.append(Format.toString("AnimationLayer: %, \"AnimLayer::L\", \"\" {\nProperties70: {\n%\n}\n}\n", id, properties))
        .connect(id, 100)
    }

    // Adds curve node `id` of `layer` over `property` of `target`.
    mtd addNode(id, layer, target: s64, property: string, defaults = "")
    {
        .objects.append(Format.toString("AnimationCurveNode: %, \"AnimCurveNode::N\", \"\" {\nProperties70: {\n%\n}\n}\n", id, defaults))
        .connect(id, layer)
        .connect(id, target, property)
    }

    // Adds a curve with a key per second, or at the `seconds` given. Every key shares `flags`, both
    // `slopes` and the attribute `third`. `beyond` says what happens outside the keys.
    mtd addCurve(id, node: s64, component: string, values: [..] const f64, flags: u32, slopes: [2] f64 = [0, 0], third = 0_f64, seconds: [..] const s64 = [], beyond = "")
    {
        var times:   String
        var numbers: String
        for value, index in values
        {
            times.append(Format.toString(index ? ",%" : "%", (seconds.count ? seconds[index] : cast(s64, index)) * Tick))
            numbers.append(Format.toString(index ? ",%" : "%", value))
        }

        .objects.append(Format.toString("""
                                        AnimationCurve: %, "AnimCurve::", "" {
                                            KeyTime: *% {
                                                a: %
                                            }
                                            KeyValueFloat: *% {
                                                a: %
                                            }
                                            KeyAttrFlags: *1 {
                                                a: %
                                            }
                                            KeyAttrDataFloat: *4 {
                                                a: %,%,%,0
                                            }
                                            KeyAttrRefCount: *1 {
                                                a: %
                                            }
                                            %
                                        }

                                        """, id, values.count, times, values.count, numbers, flags, slopes[0], slopes[1], third, values.count, beyond))
        .connect(id, node, component)
    }

    mtd const load()->Scene fail
    {
        let text = Format.toString("; FBX 7.4.0 project file\nGlobalSettings: {\nProperties70: {\nP: \"UnitScaleFactor\", \"double\", \"Number\", \"\",100\n}\n}\nObjects: {\n%\n}\nConnections: {\n%\n}\n", .objects, .links)
        return try Scene.decode(cast([..] const u8, text.toString()), "clip.fbx")
    }
}

// Returns the sampler animating `path`, which the first clip must have.
func samplerOf(scene: *const Scene, path: AnimationPath)->*const AnimationSampler
{
    let clip = ref scene.animations[0]
    for channel in clip.channels where channel.path == path
    {
        return ref clip.samplers[channel.sampler]
    }

    Swag.require(false)
    return ref clip.samplers[0]
}

func valueAt(sampler: *const AnimationSampler, time: f32)->Vector3
{
    var result: [3] f32
    sampleValues(sampler, time, result)
    return {result[0], result[1], result[2]}
}

func near(a, b: Vector3)->bool => a.distanceTo(b) < Epsilon

// Returns a clip moving model 20 along X with one curve.
func moving(values: [..] const f64, flags: u32, slopes: [2] f64 = [0, 0], third = 0_f64, seconds: [..] const s64 = [])->Scene
{
    var builder: Builder
    builder.addModel(20, 0, "Null", "P: \"Lcl Translation\", \"\", \"\", \"A\",0,4,0")
    builder.addStack()
    builder.addNode(110, 101, 20, "Lcl Translation", "P: \"d|Z\", \"Number\", \"\", \"A\",7")
    builder.addCurve(120, 110, "d|X", values, flags, slopes, third, seconds)
    return expect builder.load()
}

// Requires the clip of `scene` to place model 20 at `x` after `time` seconds.
func requireX(scene: Scene, time, x: f32)
{
    Swag.require(near(valueAt(samplerOf(ref scene, .Translation), time), {x, 4, 7}))
}

#test
{
    // Straight segments keep their keys. A component without a curve takes the value of its curve
    // node, then the one at rest.
    let scene   = moving([0, 2, -2], Linear)
    let sampler = samplerOf(ref scene, .Translation)
    Swag.require(scene.animations.count == 1 and scene.animations[0].name == "Take")
    Swag.require(sampler.times.count == 3 and Math.abs(scene.animations[0].duration() - 2) < Epsilon)
    Swag.require(near(valueAt(sampler, 0.5), {1, 4, 7}) and near(valueAt(sampler, 1.5), {0, 4, 7}))
}

#test
{
    // A stepped curve holds its value up to the next key, or takes the one of that key at once.
    let held = moving([0, 2, 5], Constant)
    Swag.require(near(valueAt(samplerOf(ref held, .Translation), 0.99), {0, 4, 7}))
    Swag.require(near(valueAt(samplerOf(ref held, .Translation), 1.01), {2, 4, 7}))
    let early = moving([0, 2, 5], Constant | Next)
    Swag.require(near(valueAt(samplerOf(ref early, .Translation), 0.01), {2, 4, 7}))
    Swag.require(near(valueAt(samplerOf(ref early, .Translation), 1.01), {5, 4, 7}))
}

#test
{
    // Flat stated slopes ease in and out, and steep ones overshoot.
    let eased = moving([0, 2], Cubic | User)
    Swag.require(near(valueAt(samplerOf(ref eased, .Translation), 0.25), {0.3125, 4, 7}))
    let steep = moving([0, 0], Cubic | User, [4, -4])
    Swag.require(near(valueAt(samplerOf(ref steep, .Translation), 0.5), {1, 4, 7}))

    // Automatic slopes run along the neighbors, unless clamped at a peak.
    let smooth = moving([0, 2, 2, 0], Cubic)
    Swag.require(near(valueAt(samplerOf(ref smooth, .Translation), 1.5), {2.25, 4, 7}))
    let clamped = moving([0, 2, 2, 0], Cubic | Clamped)
    Swag.require(near(valueAt(samplerOf(ref clamped, .Translation), 1.5), {2, 4, 7}))
}

// The middle of a one-second segment lies at the mean of its ends, plus an eighth of the slope leaving
// it minus the one reaching its end.
#test
{
    // The bias of an automatic key pulls its slope toward the segment after it or before it. The
    // side before the key stores it with the opposite sign.
    let curve: [3] f64 = [0, 1, 4]
    requireX(moving(curve, Cubic), 0.5, 0.375)
    requireX(moving(curve, Cubic, [100, -100]), 0.5, 0.25)
    requireX(moving(curve, Cubic, [100, -100]), 1.5, 2.5)
    requireX(moving(curve, Cubic, [-100, 100]), 0.5, 0.5)
    requireX(moving(curve, Cubic, [-100, 100]), 1.5, 2.25)

    // The two sides can lean apart.
    requireX(moving(curve, Cubic, [100, 100]), 0.5, 0.5)
    requireX(moving(curve, Cubic, [100, 100]), 1.5, 2.5)

    // Past 500 percent the bias tilts even a flat curve, here by 40 per second.
    requireX(moving([0, 0, 0], Cubic, [600, -600]), 0.3, 3.36)
    requireX(moving([0, 0, 0], Cubic, [-600, 600]), 0.3, -3.36)

    // Keys at uneven distances weigh the segments beside them, unless the key says not to.
    requireX(moving([0, 1, 5], Cubic, seconds: [0, 1, 3]), 0.5, 0.4375)
    requireX(moving([0, 1, 5], Cubic | Even, seconds: [0, 1, 3]), 0.5, 0.416667)

    // A key beside one of nearly the same value is flat.
    requireX(moving([0, 1, 1.0005], Cubic | Flat), 0.5, 0.625)
}

#test
{
    // Tension shortens the tangents, continuity breaks them apart and bias leans them back.
    let curve: [3] f64 = [0, 1, 4]
    requireX(moving(curve, Cubic | Tcb), 0.5, 0.375)
    requireX(moving(curve, Cubic | Tcb, [0.5, 0]), 0.5, 0.4375)
    requireX(moving(curve, Cubic | Tcb, [0, 1]), 0.5, 0.125)
    requireX(moving(curve, Cubic | Tcb, [0, 1]), 1.5, 2.625)
    requireX(moving(curve, Cubic | Tcb, third: 1), 0.5, 0.375)
    requireX(moving(curve, Cubic | Tcb, third: 1), 1.5, 1.875)
}

#test
{
    // A turn longer than half a circle goes all the way around.
    var builder: Builder
    builder.addModel(20, 0, "Null", "P: \"RotationPivot\", \"\", \"\", \"\",1,0,0")
    builder.addStack()
    builder.addNode(110, 101, 20, "Lcl Rotation")
    builder.addCurve(120, 110, "d|Z", [0, 360], Linear)
    let scene = expect builder.load()
    let turns = samplerOf(ref scene, .Rotation)
    for quarter in 5
    {
        let time     = cast(f32, quarter) / 4
        let expected = Quaternion.fromAxisAngle(Vector3.UnitZ, Math.ConstF32.Pi / 2 * quarter)
        Swag.require(near(sampleRotation(turns, time).rotate(Vector3.UnitX), expected.rotate(Vector3.UnitX)))
    }

    // The origin circles around the pivot.
    Swag.require(near(valueAt(samplerOf(ref scene, .Translation), 0.5), {2, 0, 0}))
}

#test
{
    // The stack plays its own span, which starts the clip at zero.
    var builder: Builder
    builder.addModel(20, 0, "Null")
    builder.addStack(Format.toString("P: \"LocalStart\", \"KTime\", \"Time\", \"\",%\nP: \"LocalStop\", \"KTime\", \"Time\", \"\",%", Tick / 2, Tick * 3 / 2))
    builder.addNode(110, 101, 20, "Lcl Scaling")
    for name, index in ["d|X", "d|Y", "d|Z"]
    {
        builder.addCurve(120 + cast(s64, index), 110, name, [1, 3, 1], Linear)
    }

    let scene   = expect builder.load()
    let sampler = samplerOf(ref scene, .Scale)
    Swag.require(Math.abs(scene.animations[0].duration() - 1) < Epsilon)
    Swag.require(near(valueAt(sampler, 0), {2, 2, 2}) and near(valueAt(sampler, 0.5), {3, 3, 3}))
}

#test
{
    // An upper layer adds to the base one or overrides it, by its weight, and can be muted.
    func layered(properties: string)->Vector3
    {
        var builder: Builder
        builder.addModel(20, 0, "Null")
        builder.addStack()
        builder.addLayer(102, properties)
        builder.addNode(110, 101, 20, "Lcl Translation")
        builder.addNode(111, 102, 20, "Lcl Translation")
        builder.addCurve(120, 110, "d|X", [0, 4], Linear)
        builder.addCurve(121, 111, "d|X", [10, 10], Linear)
        let scene = expect builder.load()
        return valueAt(samplerOf(ref scene, .Translation), 0.5)
    }

    Swag.require(near(layered(""), {12, 0, 0}))
    Swag.require(near(layered("P: \"Weight\", \"Number\", \"\", \"A\",50"), {7, 0, 0}))

    // An override hides the lower layers whatever its weight, unless it lets them pass through.
    Swag.require(near(layered("P: \"Weight\", \"Number\", \"\", \"A\",50\nP: \"BlendMode\", \"enum\", \"\", \"\",1"), {10, 0, 0}))
    Swag.require(near(layered("P: \"Weight\", \"Number\", \"\", \"A\",50\nP: \"BlendMode\", \"enum\", \"\", \"\",2"), {6, 0, 0}))
    Swag.require(near(layered("P: \"Mute\", \"bool\", \"\", \"\",1"), {2, 0, 0}))
}

#test
{
    // The weight of a layer can be animated too, and its product with a moving value bends.
    var builder: Builder
    builder.addModel(20, 0, "Null")
    builder.addStack()
    builder.addLayer(102)
    builder.addNode(110, 101, 20, "Lcl Translation")
    builder.addNode(111, 102, 20, "Lcl Translation")
    builder.addNode(112, 102, 102, "Weight")
    builder.addCurve(120, 110, "d|X", [0, 4], Linear)
    builder.addCurve(121, 111, "d|X", [0, 10], Linear)
    builder.addCurve(122, 112, "d|Weight", [0, 100], Linear)
    let scene   = expect builder.load()
    let sampler = samplerOf(ref scene, .Translation)
    Swag.require(near(valueAt(sampler, 0.5), {4.5, 0, 0}) and near(valueAt(sampler, 1), {14, 0, 0}))
    Swag.require(valueAt(sampler, 0.25).distanceTo({1.625, 0, 0}) < 0.01)
}

// Returns where model 20 is after `time` seconds, in a clip from -3 to 4 seconds whose curve
// rises from 0 to 2 in the first second and goes on as `type` says on both sides, `count` times.
func beyond(type: string, count: s64, time: f32)->f32
{
    var builder: Builder
    builder.addModel(20, 0, "Null")
    builder.addStack(Format.toString("P: \"LocalStart\", \"KTime\", \"Time\", \"\",%\nP: \"LocalStop\", \"KTime\", \"Time\", \"\",%", Tick * -3, Tick * 4))
    builder.addNode(110, 101, 20, "Lcl Translation")
    let sides = Format.toString("Pre-Extrapolation: {\nType: %\nRepetition: %\n}\nPost-Extrapolation: {\nType: %\nRepetition: %\n}", type, count, type, count)
    builder.addCurve(120, 110, "d|X", [0, 2], Linear, beyond: sides)
    let scene = expect builder.load()
    return valueAt(samplerOf(ref scene, .Translation), time + 3).x
}

#test
{
    // Outside its keys a curve holds, goes straight on, or repeats: as it is, from the value it
    // reached, or back and forth.
    func requireBeyond(type: string, count: s64, before, after, later: f32)
    {
        Swag.require(Math.abs(beyond(type, count, -0.25) - before) < Epsilon)
        Swag.require(Math.abs(beyond(type, count, 1.25) - after) < Epsilon)
        Swag.require(Math.abs(beyond(type, count, 3.75) - later) < Epsilon)
    }

    requireBeyond("C", -1, 0, 2, 2)
    requireBeyond("K", -1, -0.5, 2.5, 7.5)
    requireBeyond("R", -1, 1.5, 0.5, 1.5)
    requireBeyond("A", -1, -0.5, 2.5, 7.5)
    requireBeyond("M", -1, 0.5, 1.5, 0.5)

    // After the last repetition the value stays.
    requireBeyond("R", 1, 1.5, 0.5, 2)
    requireBeyond("A", 1, -0.5, 2.5, 4)
    requireBeyond("M", 1, 0.5, 1.5, 0)
}

#test
{
    // A short curve repeated over a very long clip is refused rather than unrolled.
    var builder: Builder
    builder.addModel(20, 0, "Null")
    builder.addStack(Format.toString("P: \"LocalStop\", \"KTime\", \"Time\", \"\",%", 1_s64 << 60))
    builder.addNode(110, 101, 20, "Lcl Translation")
    builder.addCurve(120, 110, "d|X", [0, 2], Linear, beyond: "Post-Extrapolation: {\nType: R\nRepetition: -1\n}")
    requireError(try builder.load(), Errors.OverflowError)
}

// Returns a square bound to two bones, the second one moved after the binding.
func skinned(weights: string)->Builder
{
    var builder: Builder
    builder.objects.append(Geometry)
    builder.addModel(20, 0, "Mesh")
    builder.addModel(30, 0, "LimbNode")
    builder.addModel(31, 30, "LimbNode", "P: \"Lcl Translation\", \"\", \"\", \"A\",0,3,0")
    builder.objects.append("Deformer: 40, \"Deformer::S\", \"Skin\" {\n}\n")
    builder.objects.append("Deformer: 41, \"SubDeformer::A\", \"Cluster\" {\nIndexes: *2 { a: 0,1 }\nWeights: *2 { a: 1,1 }\nTransform: *16 { a: 1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1 }\n}\n")
    builder.objects.append(Format.toString("Deformer: 42, \"SubDeformer::B\", \"Cluster\" {\nIndexes: *2 { a: 1,2 }\nWeights: *2 { a: % }\nTransform: *16 { a: 1,0,0,0,0,1,0,0,0,0,1,0,0,-1,0,1 }\n}\n", weights))
    builder.connect(10, 20)
    builder.connect(40, 10)
    builder.connect(41, 40)
    builder.connect(42, 40)
    builder.connect(30, 41)
    builder.connect(31, 42)
    return builder
}

// Returns vertex `vertex` of the first primitive moved by its joints.
func deformed(scene: *const Scene, vertex: u32)->Vector3
{
    let worlds    = scene.worldTransforms()
    let primitive = ref scene.meshes[0].primitives[0]
    let skin      = ref scene.skins[0]
    var result: Vector3
    var total:  f32
    for set in primitive.influences
    {
        let weights: [4] f32 = [set.weights[vertex].x, set.weights[vertex].y, set.weights[vertex].z, set.weights[vertex].w]
        for weight, slot in weights where weight > 0
        {
            let joint = set.joints[vertex * 4 + cast(u32, slot)]
            let pose  = skin.inverseBindMatrices[joint].multiplied(worlds[skin.joints[joint]])
            result += pose.transformPoint(primitive.positions[vertex]) * weight
            total  += weight
        }
    }

    Swag.require(Math.abs(total - 1) < Epsilon)
    return result
}

#test
{
    // The second bone was bound at height one and is now at three. Weights are normalized, and a
    // vertex without a bone stays with the mesh.
    let builder = skinned("3,2")
    let scene   = expect builder.load()
    Swag.require(scene.skins.count == 1 and scene.skins[0].joints.count == 3)
    Swag.require(near(deformed(ref scene, 0), {0, 0, 0}))
    Swag.require(near(deformed(ref scene, 1), {1, 1.5, 0}))
    Swag.require(near(deformed(ref scene, 2), {1, 3, 0}))
    Swag.require(near(deformed(ref scene, 3), {0, 1, 0}))

    // A weight without its vertex is refused.
    let broken = skinned("3,2,1")
    requireError(try broken.load(), Errors.InvalidFormatError)
}

#test
{
    // A blend shape moves the control points it lists, by a weight in percent that is animated.
    var builder: Builder
    builder.objects.append(Geometry)
    builder.objects.append("Geometry: 11, \"Geometry::Up\", \"Shape\" {\nIndexes: *2 { a: 2,3 }\nVertices: *6 { a: 0,1,0,0,2,0 }\n}\n")
    builder.objects.append("Geometry: 12, \"Geometry::Side\", \"Shape\" {\nIndexes: *1 { a: 0 }\nVertices: *3 { a: 5,0,0 }\n}\n")
    builder.objects.append("Deformer: 40, \"Deformer::B\", \"BlendShape\" {\n}\n")
    builder.objects.append("Deformer: 41, \"SubDeformer::Up\", \"BlendShapeChannel\" {\nDeformPercent: 25\n}\n")
    builder.objects.append("Deformer: 42, \"SubDeformer::Side\", \"BlendShapeChannel\" {\nDeformPercent: 50\n}\n")
    builder.addModel(20, 0, "Mesh")
    builder.connect(10, 20)
    builder.connect(40, 10)
    builder.connect(41, 40)
    builder.connect(42, 40)
    builder.connect(11, 41)
    builder.connect(12, 42)
    builder.addStack()
    builder.addNode(110, 101, 41, "DeformPercent")
    builder.addCurve(120, 110, "d|DeformPercent", [0, 100], Linear)

    let scene = expect builder.load()
    let mesh  = ref scene.meshes[0]
    Swag.require(mesh.weights.count == 2 and mesh.weights[0] == 0.25 and mesh.weights[1] == 0.5)
    let targets = ref mesh.primitives[0].targets
    Swag.require(targets[0].positions[3] == Vector3{0, 2, 0} and targets[0].positions[0].isZero())
    Swag.require(targets[1].positions[0] == Vector3{5, 0, 0})

    let sampler = samplerOf(ref scene, .Weights)
    var weights: [2] f32
    sampleValues(sampler, 0.5, weights)
    Swag.require(sampler.components == 2 and Math.abs(weights[0] - 0.5) < Epsilon and weights[1] == 0.5)
}

// Returns a square with one blend shape channel, at `percent` at rest and from 0 to 100 percent in
// one second, that owns a shape for each of `heights`.
func inBetween(percent: f64, fullWeights: string, heights: [..] const f64)->Scene
{
    var builder: Builder
    builder.objects.append(Geometry)
    builder.objects.append("Deformer: 40, \"Deformer::B\", \"BlendShape\" {\n}\n")
    builder.objects.append(Format.toString("Deformer: 41, \"SubDeformer::Up\", \"BlendShapeChannel\" {\nDeformPercent: %\nFullWeights: *% { a: % }\n}\n", percent, Tokenize.split(fullWeights, ",").count, fullWeights))
    builder.addModel(20, 0, "Mesh")
    builder.connect(10, 20)
    builder.connect(40, 10)
    builder.connect(41, 40)
    for height, index in heights
    {
        let id = 50 + cast(s64, index)
        builder.objects.append(Format.toString("Geometry: %, \"Geometry::S\", \"Shape\" {\nIndexes: *2 { a: 2,3 }\nVertices: *6 { a: 0,%,0,0,%,0 }\n}\n", id, height, height))
        builder.connect(id, 41)
    }

    builder.addStack()
    builder.addNode(110, 101, 41, "DeformPercent")
    builder.addCurve(120, 110, "d|DeformPercent", [0, 100], Linear)
    return expect builder.load()
}

// Returns how high `weights` raise vertex `vertex` of the mesh of `scene`.
func raised(scene: *const Scene, weights: [..] const f32, vertex = 3_u32)->f32
{
    var result = 0_f32
    for target, index in scene.meshes[0].primitives[0].targets
    {
        result += target.positions[vertex].y * weights[index]
    }

    return result
}

#test
{
    // Shapes in between show alone at their percentage, whatever their order in the file.
    for sample in [[0_f64, 0], [25, 2], [50, 4], [75, 2.5], [100, 1], [150, -2]]
    {
        let scene = inBetween(sample[0], "100,50", [1, 4])
        Swag.require(scene.meshes[0].weights.count == 2)
        Swag.require(Math.abs(raised(ref scene, scene.meshes[0].weights.toSlice()) - cast(f32, sample[1])) < Epsilon)
        if sample[0] <= 100
        {
            var weights: [2] f32
            sampleValues(samplerOf(ref scene, .Weights), cast(f32, sample[0] / 100), weights)
            Swag.require(Math.abs(raised(ref scene, weights) - cast(f32, sample[1])) < Epsilon)
        }
    }

    // Blender writes the share each vertex takes in place of the percentages.
    let shared = inBetween(100, "50,100", [4])
    Swag.require(raised(ref shared, [1.0_f32], 2) == 2 and raised(ref shared, [1.0_f32], 3) == 4)
}

#test
{
    // A camera looks along the X axis of its model, and a light shines down its Y axis.
    var builder: Builder
    builder.addModel(20, 0, "Camera")
    builder.addModel(21, 0, "Light")
    builder.objects.append("""
                           NodeAttribute: 30, "NodeAttribute::", "Camera" {
                               Properties70: {
                                   P: "ApertureMode", "enum", "", "",0
                                   P: "FieldOfViewY", "FieldOfViewY", "", "A",60
                                   P: "NearPlane", "double", "Number", "",0.5
                                   P: "FarPlane", "double", "Number", "",50
                                   P: "FilmWidth", "double", "Number", "",2
                                   P: "FilmHeight", "double", "Number", "",1
                                   P: "FilmOffsetX", "Number", "", "A",0.5
                                   P: "FilmOffsetY", "Number", "", "A",-0.125
                               }
                           }
                           NodeAttribute: 31, "NodeAttribute::", "Light" {
                               Properties70: {
                                   P: "LightType", "enum", "", "",2
                                   P: "Color", "Color", "", "A",1,0.5,0
                                   P: "Intensity", "Number", "", "A",200
                                   P: "OuterAngle", "Number", "", "A",90
                               }
                           }

                           """)
    builder.connect(30, 20)
    builder.connect(31, 21)
    let scene  = expect builder.load()
    let worlds = scene.worldTransforms()
    for node, index in scene.nodes
    {
        let forward = worlds[index].transformPoint({0, 0, -1})
        Swag.require(node.camera == NoCamera or near(forward, Vector3.UnitX))
        Swag.require(node.light == NoLight or near(forward, {0, -1, 0}))
    }

    Swag.require(scene.cameras.count == 1 and Math.abs(scene.cameras[0].verticalFov.toDegrees() - 60) < Epsilon)
    Swag.require(scene.cameras[0].nearPlane == 0.5 and scene.cameras[0].farPlane == 50)
    Swag.require(scene.cameras[0].xShift == 0.5 and scene.cameras[0].yShift == -0.25)
    let light = ref scene.lights[0]
    Swag.require(light.kind == .Spot and light.intensity == 2 and light.color == Vector3{1, 0.5, 0})
    Swag.require(Math.abs(light.outerConeAngle.toDegrees() - 45) < Epsilon)
}

#test
{
    // Damaged curves are refused, and an animation too long to sample is not allocated.
    func errorOf(times, values: string)->Swag.Error
    {
        var builder: Builder
        builder.addModel(20, 0, "Null")
        builder.addStack()
        builder.addNode(110, 101, 20, "Lcl Translation")
        builder.objects.append(Format.toString("AnimationCurve: 120, \"AnimCurve::\", \"\" {\nKeyTime: *2 { a: % }\nKeyValueFloat: *2 { a: % }\nKeyAttrFlags: *1 { a: 8 }\nKeyAttrDataFloat: *4 { a: 0,0,0,0 }\nKeyAttrRefCount: *1 { a: 2 }\n}\n", times, values))
        builder.connect(120, 110, "d|X")
        var error: Swag.Error
        discard catch builder.load() into error
        return error
    }

    Swag.require(errorOf("5,5", "0,1").value() is Errors.InvalidFormatError)
    Swag.require(errorOf("0,9223372036854775807", "0,1").value() is Errors.InvalidFormatError)
    Swag.require(errorOf("0,5", "0,nan").value() is Errors.InvalidFormatError)
    Swag.require(errorOf("0,2000000000000000000", "0,1").value() == null)
}

#test
{
    // A visibility is held between its keys, and a hidden model can appear.
    var builder: Builder
    builder.addModel(20, 0, "Null", "P: \"Visibility\", \"Visibility\", \"\", \"A\",0")
    builder.addModel(21, 0, "Null")
    builder.addStack()
    builder.addNode(200, 101, 20, "Visibility")
    builder.addCurve(300, 200, "d|Visibility", [0_f64, 1, 1, 0], Constant)
    builder.addNode(201, 101, 21, "Visibility")
    builder.addCurve(301, 201, "d|Visibility", [1_f64, 1], Linear)
    let scene = expect builder.load()
    let clip  = ref scene.animations[0]
    Swag.require(clip.channels.count == 1 and clip.channels[0].path == .Visibility)
    Swag.require(not scene.nodes[clip.channels[0].target].visible)
    let sampler = samplerOf(ref scene, .Visibility)
    Swag.require(sampler.interpolation == .Step)
    for value, second in [0_f32, 1, 1, 0]
    {
        Swag.require(valueAt(sampler, cast(f32, second) + 0.01).x == value)
    }
}

#test
{
    // The levels of detail that a group hides stay hidden whatever their curves say.
    var builder: Builder
    builder.addModel(20, 0, "LodGroup")
    builder.addModel(21, 20, "Null")
    builder.addModel(22, 20, "Null")
    builder.addStack()
    builder.addNode(200, 101, 22, "Visibility")
    builder.addCurve(300, 200, "d|Visibility", [0_f64, 1], Constant)
    let scene = expect builder.load()
    Swag.require(scene.animations.isEmpty())
}

#test
{
    // Curves of a Phong material give the values Prism shades with, not the ones the file stores.
    var builder: Builder
    builder.objects.append(Geometry)
    builder.addModel(20, 0, "Mesh")
    builder.connect(10, 20)
    builder.objects.append("""
                           Material: 40, "Material::Paint", "" {
                               ShadingModel: "Phong"
                               Properties70: {
                                   P: "DiffuseColor", "Color", "", "A",1,0.5,0.25
                                   P: "DiffuseFactor", "Number", "", "A",0.5
                                   P: "ShininessExponent", "Number", "", "A",6
                                   P: "TransparencyFactor", "Number", "", "A",0
                                   P: "EmissiveFactor", "Number", "", "A",2
                               }
                           }

                           """)
    builder.connect(40, 20)
    builder.addStack()
    builder.addNode(200, 101, 40, "DiffuseColor")
    builder.addCurve(300, 200, "d|Y", [0.5_f64, 1], Linear)
    builder.addNode(201, 101, 40, "ShininessExponent")
    builder.addCurve(301, 201, "d|ShininessExponent", [6_f64, 0], Linear)
    builder.addNode(202, 101, 40, "TransparencyFactor")
    builder.addCurve(302, 202, "d|TransparencyFactor", [0_f64, 1], Linear)
    builder.addNode(203, 101, 40, "EmissiveColor")
    builder.addCurve(303, 203, "d|X", [0_f64, 3], Linear)
    let scene    = expect builder.load()
    let material = ref scene.materials[0]
    Swag.require(material.baseColor == Vector4{0.5, 0.25, 0.125, 1})

    // The surface clears during the clip, so it blends from its first frame.
    Swag.require(material.alphaMode == .Blend)
    let color = samplerOf(ref scene, .BaseColor)
    var last: [4] f32
    sampleValues(color, 1, last)
    Swag.require(Math.abs(last[0] - 0.5) < Epsilon and Math.abs(last[1] - 0.5) < Epsilon)
    Swag.require(Math.abs(last[2] - 0.125) < Epsilon and Math.abs(last[3]) < Epsilon)

    // The roughness bends between keys: an exponent of 3 is not halfway.
    let roughness = samplerOf(ref scene, .Roughness)
    for exponent, index in [6_f32, 3, 0]
    {
        Swag.require(Math.abs(valueAt(roughness, cast(f32, index) * 0.5).x - Math.pow(2 / (exponent + 2), 0.25)) < 0.01)
    }

    Swag.require(near(valueAt(samplerOf(ref scene, .Emissive), 0.5), {3, 0, 0}))
    Swag.require(scene.animations[0].channels.count == 3)
}

#test
{
    // The curves of a light follow its conversion: percents, full angles and file units.
    var builder: Builder
    builder.addModel(20, 0, "Light")
    builder.objects.append("""
                           NodeAttribute: 30, "NodeAttribute::Lamp", "Light" {
                               Properties70: {
                                   P: "LightType", "enum", "", "",2
                                   P: "Intensity", "Number", "", "A",100
                                   P: "OuterAngle", "Number", "", "A",60
                                   P: "InnerAngle", "Number", "", "A",20
                                   P: "EnableFarAttenuation", "bool", "", "",1
                                   P: "FarAttenuationEnd", "Number", "", "A",4
                               }
                           }

                           """)
    builder.connect(30, 20)
    builder.addStack()
    builder.addNode(200, 101, 30, "Intensity")
    builder.addCurve(300, 200, "d|Intensity", [100_f64, 300], Linear)
    builder.addNode(201, 101, 30, "Color", "P: \"d|Z\", \"Number\", \"\", \"A\",0.25")
    builder.addCurve(301, 201, "d|X", [1_f64, 0], Linear)
    builder.addNode(202, 101, 30, "OuterAngle")
    builder.addCurve(302, 202, "d|OuterAngle", [60_f64, 90], Linear)
    builder.addNode(203, 101, 30, "FarAttenuationEnd")
    builder.addCurve(303, 203, "d|FarAttenuationEnd", [4_f64, 8], Linear)

    // A second layer adds its own share.
    builder.addLayer(102, "P: \"Weight\", \"Number\", \"\", \"A\",50")
    builder.addNode(204, 102, 30, "Intensity")
    builder.addCurve(304, 204, "d|Intensity", [0_f64, 200], Linear)
    let scene = expect builder.load()
    Swag.require(scene.animations[0].channels.count == 4)
    Swag.require(Math.abs(valueAt(samplerOf(ref scene, .LightIntensity), 1).x - 4) < Epsilon)
    Swag.require(near(valueAt(samplerOf(ref scene, .LightColor), 1), {0, 1, 0.25}))
    Swag.require(Math.abs(valueAt(samplerOf(ref scene, .OuterConeAngle), 1).x - Math.toRadians(45_f32)) < Epsilon)
    Swag.require(Math.abs(valueAt(samplerOf(ref scene, .LightRange), 1).x - 8) < Epsilon)
}

#test
{
    // A lens length gives a field of view, and the zoom of an orthographic camera its extents.
    var builder: Builder
    for id in 30_s64 to 31
    {
        builder.addModel(id - 10, 0, "Camera")
        builder.objects.append(Format.toString("""
                                               NodeAttribute: %, "NodeAttribute::View", "Camera" {
                                                   Properties70: {
                                                       P: "AspectWidth", "double", "Number", "",2
                                                       P: "AspectHeight", "double", "Number", "",1
                                                       P: "ApertureMode", "enum", "", "",3
                                                       P: "FilmHeight", "Number", "", "A",1
                                                       P: "FocalLength", "Number", "", "A",25.4
                                                       P: "NearPlane", "double", "Number", "",1
                                                       P: "FarPlane", "double", "Number", "",100
                                                       P: "CameraProjectionType", "enum", "", "",%
                                                   }
                                               }

                                               """, id, id - 30))
        builder.connect(id, id - 10)
    }

    builder.addStack()
    builder.addNode(200, 101, 30, "FocalLength")
    builder.addCurve(300, 200, "d|FocalLength", [25.4_f64, 50.8], Linear)
    builder.addNode(201, 101, 31, "OrthoZoom")
    builder.addCurve(301, 201, "d|OrthoZoom", [1_f64, 2], Linear)
    builder.addNode(202, 101, 30, "FilmOffsetY")
    builder.addCurve(302, 202, "d|FilmOffsetY", [0_f64, 0.25], Linear)
    let scene = expect builder.load()
    Swag.require(scene.cameras[0].kind == .Perspective and scene.cameras[1].kind == .Orthographic)
    Swag.require(Math.abs(valueAt(samplerOf(ref scene, .YShift), 1).x - 0.5) < Epsilon)
    Swag.require(scene.cameras[1].xMagnify == 15 and scene.cameras[1].yMagnify == 7.5)
    Swag.require(scene.cameras[1].nearPlane == 1 and scene.cameras[1].farPlane == 100)
    Swag.require(Math.abs(valueAt(samplerOf(ref scene, .VerticalFov), 1).x - 2 * Math.atan(0.25_f32)) < Epsilon)
    Swag.require(Math.abs(valueAt(samplerOf(ref scene, .XMagnify), 1).x - 30) < Epsilon)
    Swag.require(Math.abs(valueAt(samplerOf(ref scene, .YMagnify), 1).x - 15) < Epsilon)
    Swag.require(scene.animations[0].channels.count == 4)
}
