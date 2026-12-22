#global private

using Core, Core.Math

// Two meshes under one skeleton: one with five influences per point and joints in an order of
// its own, the other rigid. The animation drives two joints out of three and two blend shapes.
const Character = """
        #usda 1.0
        (
            endTimeCode = 34
            metersPerUnit = 1
            startTimeCode = 10
            timeCodesPerSecond = 24
        )

        def SkelRoot "Root"
        {
            def Skeleton "Skel" (
                prepend apiSchemas = ["SkelBindingAPI"]
            )
            {
                uniform matrix4d[] bindTransforms = [( (2.220446049250313e-16, 1, 0, 0), (-1, 2.220446049250313e-16, 0, 0), (0, 0, 1, 0), (0, 1, 0, 1) ), ( (2.220446049250313e-16, 1, 0, 0), (-1, 2.220446049250313e-16, 0, 0), (0, 0, 1, 0), (0, 2, 0, 1) ), ( (1, 0, 0, 0), (0, 0.7071067811865475, 0.7071067811865476, 0), (0, -0.7071067811865476, 0.7071067811865475, 0), (0, 3, 0, 1) )]
                uniform token[] joints = ["Hip", "Hip/Knee", "Hip/Knee/Foot"]
                uniform matrix4d[] restTransforms = [( (2.220446049250313e-16, 1, 0, 0), (-1, 2.220446049250313e-16, 0, 0), (0, 0, 1, 0), (0, 1, 0, 1) ), ( (0.9396926207859084, 0, -0.34202014332566877, 0), (0, 1, 0, 0), (0.34202014332566877, 0, 0.9396926207859084, 0), (1, 0, 0, 1) ), ( (0.984807753012208, 0.17364817766693033, 0, 0), (-0.17364817766693033, 0.984807753012208, 0, 0), (0, 0, 1, 0), (1, 0, 0, 1) )]
                rel skel:animationSource = </Root/Anim>
                double3 xformOp:translate = (0, 0, 5)
                uniform token[] xformOpOrder = ["xformOp:translate"]
            }

            def SkelAnimation "Anim"
            {
                uniform token[] blendShapes = ["smile", "blink"]
                float[] blendShapeWeights.timeSamples = {
                    10: [0, 1],
                    34: [1, 0.5],
                }
                uniform token[] joints = ["Hip/Knee", "Hip"]
                quatf[] rotations.timeSamples = {
                    10: [(1, 0, 0, 0), (0.70710677, 0, 0, 0.70710677)],
                    34: [(0.8660254, 0, 0.5, 0), (0.70710677, 0, 0, 0.70710677)],
                }
                half3[] scales = [(1, 1, 1), (1, 1, 1)]
                float3[] translations.timeSamples = {
                    10: [(1, 0, 0), (0, 1, 0)],
                    34: [(1, 0, 0.5), (0, 3, 0)],
                }
            }

            def Mesh "Body" (
                prepend apiSchemas = ["SkelBindingAPI"]
            )
            {
                int[] faceVertexCounts = [4]
                int[] faceVertexIndices = [0, 1, 2, 3]
                point3f[] points = [(0, 0, 0), (1, 0, 0), (1, 2, 0), (0, 2, 0)]
                matrix4d primvars:skel:geomBindTransform = ( (0.8660254037844387, 0.49999999999999994, 0, 0), (-0.49999999999999994, 0.8660254037844387, 0, 0), (0, 0, 1, 0), (0.5, 0.25, 0, 1) )
                int[] primvars:skel:jointIndices = [1, 0, 0, 0, 0, 1, 2, 0, 0, 0, 2, 0, 0, 0, 0, 0, 1, 2, 1, 2] (
                    elementSize = 5
                    interpolation = "vertex"
                )
                float[] primvars:skel:jointWeights = [1, 0, 0, 0, 0, 0.5, 0.5, 0, 0, 0, 0.75, 0.25, 0, 0, 0, 0.1, 0.2, 0.3, 0.1, 0.3] (
                    elementSize = 5
                    interpolation = "vertex"
                )
                uniform token[] skel:blendShapes = ["blink", "smile", "none"]
                rel skel:blendShapeTargets = [
                    </Root/Body/Blink>,
                    </Root/Body/Smile>,
                    </Root/Body/None>,
                ]
                uniform token[] skel:joints = ["Hip/Knee/Foot", "Hip", "Hip/Knee"]
                rel skel:skeleton = </Root/Skel>

                def BlendShape "Blink"
                {
                    uniform vector3f[] offsets = [(0, 0, 1), (0, 1, 0)]
                    uniform int[] pointIndices = [3, 1]
                }

                def BlendShape "Smile"
                {
                    uniform vector3f[] normalOffsets = [(0, 1, 0), (0, 1, 0), (0, 1, 0), (0, 1, 0)]
                    uniform vector3f[] offsets = [(1, 0, 0), (1, 0, 0), (1, 0, 0), (1, 0, 0)]
                }
            }

            def Mesh "Rigid" (
                prepend apiSchemas = ["SkelBindingAPI"]
            )
            {
                int[] faceVertexCounts = [3]
                int[] faceVertexIndices = [0, 1, 2]
                point3f[] points = [(0, 0, 0), (1, 0, 0), (1, 2, 0)]
                int[] primvars:skel:jointIndices = [2] (
                    elementSize = 1
                    interpolation = "constant"
                )
                float[] primvars:skel:jointWeights = [1] (
                    elementSize = 1
                    interpolation = "constant"
                )
                rel skel:skeleton = </Root/Skel>
            }
        }
        """

// Places every prim of the stage at the origin, but the skeleton, and builds one mesh per `Mesh`
// from its triangles, as the importer does.
func buildMeshes(builder: *Usd.SceneBuilder) fail
{
    let stage = builder.stage
    for ref prim, index in stage.prims
    {
        var node: Node
        node.name = prim.name
        if let offset = prim.property("xformOp:translate")
        {
            node.translation = {cast(f32, offset.value.number(0)), cast(f32, offset.value.number(1)), cast(f32, offset.value.number(2))}
        }

        if prim.typeName == "Mesh"
        {
            let indices = prim.property("faceVertexIndices")!.value.floats()
            let points  = prim.property("points")!.value.floats()
            var primitive: Primitive
            var pointOf:   Array!{u32}
            for number in indices
            {
                let point = cast(u32, number)
                pointOf.add(point)
                primitive.positions.add({points[point * 3], points[point * 3 + 1], points[point * 3 + 2]})
            }

            let influences = try Usd.readInfluences(builder, cast(u32, index), points.count / 3)
            if influences.isPresent()
            {
                try influences.deal(builder, cast(u32, index), ref primitive, pointOf.toSlice())
            }

            try Usd.addBlendShapes(builder, cast(u32, index), ref primitive, pointOf.toSlice())
            node.mesh = cast(u32, builder.scene.meshes.count)
            var mesh: Mesh
            mesh.primitives.add(#move primitive)
            builder.scene.meshes.add(#move mesh)
        }

        builder.primNodes[index] = cast(u32, index)
        builder.nodePrims.add(cast(u32, index))
        builder.scene.nodes.add(#move node)
        if index
        {
            builder.scene.nodes[prim.parent].children.add(cast(u32, index))
        }
    }

    builder.scene.roots.add(0)
}

// Moves the nodes of `scene` to `time` seconds.
func poseScene(scene: *Scene, time: f32)
{
    for ref clip in scene.animations
    {
        for channel in clip.channels
        {
            let sampler = ref clip.samplers[channel.sampler]
            let size    = cast(u64, sampler.components)
            let last    = sampler.times.count - 1
            let blend   = last ? (time - sampler.times[0]) / (sampler.times[last] - sampler.times[0]) : 0_f32
            var value: Array!{f32}
            for i in size
            {
                value.add(Math.lerp(sampler.values[i], sampler.values[last * size + i], blend))
            }

            let node = ref scene.nodes[channel.node]
            switch channel.path
            {
            case .Translation:
                node.translation = {value[0], value[1], value[2]}

            case .Scale:
                node.scale = {value[0], value[1], value[2]}

            case .Weights:
                node.weights = value

            case .Visibility:
                node.visible = value[0] >= 0.5

            case .Rotation:
                let first = sampler.values.toSlice()
                node.rotation = Quaternion.slerp({first[0], first[1], first[2], first[3]},
                                                 {first[last * 4], first[last * 4 + 1], first[last * 4 + 2], first[last * 4 + 3]},
                                                 blend)
            }
        }
    }
}

// Returns vertex `vertex` of mesh node `node`, morphed then skinned, in the world.
func deformed(scene: *const Scene, node: u32, vertex: u64)->Vector3
{
    let placed    = ref scene.nodes[node]
    let primitive = ref scene.meshes[placed.mesh].primitives[0]
    let skin      = ref scene.skins[placed.skin]
    let world     = scene.worldTransforms()
    var point     = primitive.positions[vertex]
    for ref target, index in primitive.targets where not target.positions.isEmpty()
    {
        point += target.positions[vertex] * placed.weights[index]
    }

    var result: Vector3
    for ref set in primitive.influences
    {
        let weights         = set.weights[vertex]
        let weight: [4] f32 = [weights.x, weights.y, weights.z, weights.w]
        for slot in 4 where weight[slot] > 0
        {
            let joint  = set.joints[vertex * 4 + slot]
            let matrix = skin.inverseBindMatrices[joint].multiplied(world[skin.joints[joint]])
            result += matrix.transformPoint(point) * weight[slot]
        }
    }

    return result
}

func requireNear(a, b: Vector3) => Swag.require((a - b).length() < 1e-4)

// The deformed points are the ones OpenUSD bakes from the same stage, at its time codes 10, 22
// and 34.
#test
{
    let body: [3] [4] Vector3 = [
        [{0.5, 0.25, 5}, {0.86603, 1.61603, 5}, {0.3488, 2.71755, 5.09156}, {-0.44007, 2.03483, 6.04269}],
        [{0.93301, 1.5, 5}, {1.42404, 2.673, 5.21262}, {0.61124, 3.89316, 4.78903}, {-0.05788, 3.54994, 5.76624}],
        [{1.36603, 2.75, 5}, {1.98205, 3.76226, 5.38726}, {0.87368, 4.64796, 4.38405}, {0.32432, 4.67951, 5.3175}]]
    let rigid: [3] [3] Vector3 = [
        [{2.08909, 3.36836, 7.12132}, {1.91544, 4.35317, 7.12132}, {0.52272, 4.1076, 5.70711}],
        [{2.08909, 5.2457, 6.40294}, {1.91544, 6.09857, 5.91053}, {0.52272, 5.17878, 4.80857}],
        [{2.08909, 6.5213, 5.37562}, {1.91544, 7.0137, 4.52275}, {0.52272, 5.66617, 4.02832}]]
    let stage   = parseStage(Character)
    var source: MemorySource
    var builder = createBuilder(ref stage, ref source)
    builder.timeStart = 10
    expect buildMeshes(ref builder)
    expect Usd.finishSkeletons(ref builder)

    let scene     = ref builder.scene
    let bodyNode  = stage.findPrim("/Root/Body")
    let rigidNode = stage.findPrim("/Root/Rigid")
    Swag.require(scene.skins.count == 2 and
                 scene.skins[0].joints.count == 3 and
                 scene.nodes.count == stage.prims.count + 3)
    Swag.require(scene.nodes[scene.skins[1].joints[1]].name == "Knee" and builder.nodePrims.count == scene.nodes.count)
    Swag.require(scene.meshes[scene.nodes[bodyNode].mesh].primitives[0].influences.count == 2)
    Swag.require(scene.meshes[scene.nodes[bodyNode].mesh].targetCount() == 3)

    // Joints and components that never change have no channel.
    Swag.require(scene.animations.count == 1 and
                 scene.animations[0].channels.count == 4 and
                 scene.animations[0].duration() == 1)
    for frame in 3_u64
    {
        // The first frame is the one the nodes hold.
        if frame
        {
            poseScene(scene, cast(f32, frame) / 2)
        }

        for point in 4_u64
        {
            requireNear(deformed(scene, bodyNode, point), body[frame][point])
        }

        for point in 3_u64
        {
            requireNear(deformed(scene, rigidNode, point), rigid[frame][point])
        }
    }
}

// The whole importer gives the same points, and an instance of the character has joints and an
// animation of its own.
#test
{
    var stage = parseStage(Character)
    let root  = stage.findPrim("/Root")
    let copy  = stage.addPrim(0, "Copy", "SkelRoot")
    let shift: [3] f64 = [10, 0, 0]
    stage.prims[copy].prototype = root
    stage.prims[copy].addAttribute("xformOp:translate", "double3", Usd.Value.ofElements!{f64}(.Vec3d, shift, false))
    var ops = Usd.Value{type: .Token, isArray: true}
    ops.strings.add("xformOp:translate")
    stage.prims[copy].addAttribute("xformOpOrder", "token[]", ops, uniform: true)

    var source: MemorySource
    let scene = expect Usd.buildScene(stage, ref source, {})
    Swag.require(scene.skins.count == 4 and
                 scene.animations.count == 1 and
                 scene.animations[0].channels.count == 8)

    // The last point of the body at the first frame; its rest position is (0, 2, 0).
    var found: [2] bool
    for ref node, index in scene.nodes where node.name == "Body"
    {
        for position, vertex in scene.meshes[node.mesh].primitives[0].positions where deref position == Vector3{0, 2, 0}
        {
            let point  = deformed(ref scene, cast(u32, index), vertex)
            let isCopy = point.x > 5
            requireNear(isCopy ? point - {10, 0, 0} : point, {-0.44007, 2.03483, 6.04269})
            found[isCopy ? 1 : 0] = true
        }
    }

    Swag.require(found[0] and found[1])
}

// Skinning properties come from an ancestor, parts bound alike share a skin, a sparse list of
// joints finds its parents, and the weights add up to one.
#test
{
    let stage   = parseStage("""
        #usda 1.0
        def SkelRoot "R"
        {
            rel skel:skeleton = </R/S>
            rel skel:animationSource = </R/A>
            def Skeleton "S"
            {
                uniform token[] joints = ["A/B/C", "A"]
                uniform matrix4d[] bindTransforms = [((1,0,0,0),(0,1,0,0),(0,0,1,0),(0,3,0,1)), ((2,0,0,0),(0,2,0,0),(0,0,2,0),(0,1,0,1))]
            }
            def SkelAnimation "A"
            {
                uniform token[] joints = ["A", "Other"]
                float3[] translations = [(5, 0, 0), (0, 0, 0)]
            }
            def Mesh "M"
            {
                point3f[] points = [(0,0,0), (1,0,0), (0,1,0)]
                int[] faceVertexIndices = [2, 1, 0]
                int[] primvars:skel:jointIndices = [0, 1, 1, 0, 0, 0] (
                    elementSize = 2
                    interpolation = "vertex"
                )
                float[] primvars:skel:jointWeights = [1, 3, 2, 0, 0, 0] (
                    elementSize = 2
                    interpolation = "vertex"
                )
            }
            def Mesh "N"
            {
                point3f[] points = [(0,0,0), (1,0,0), (0,1,0)]
                int[] faceVertexIndices = [0, 1, 2]
                int[] primvars:skel:jointIndices = [1] (
                    interpolation = "constant"
                )
                float[] primvars:skel:jointWeights = [1] (
                    interpolation = "constant"
                )
            }
        }
        """)
    var source: MemorySource
    var builder = createBuilder(ref stage, ref source)
    expect buildMeshes(ref builder)
    expect Usd.finishSkeletons(ref builder)
    let scene = ref builder.scene
    let skin  = ref scene.skins[0]
    let set   = ref scene.meshes[0].primitives[0].influences[0]
    Swag.require(scene.skins.count == 1 and
                 scene.nodes[stage.findPrim("/R/N")].skin == 0 and
                 scene.animations.isEmpty())
    Swag.require(scene.nodes[skin.joints[1]].children.count == 1 and scene.nodes[skin.joints[1]].children[0] == skin.joints[0])
    Swag.require(scene.nodes[skin.joints[0]].translation == Vector3{0, 1, 0} and scene.nodes[skin.joints[0]].scale == Vector3{0.5, 0.5, 0.5})
    Swag.require(scene.nodes[skin.joints[1]].translation == Vector3{5, 0, 0})

    // Vertex 0 is point 2, without weights; vertex 2 is point 0.
    Swag.require(set.weights[0] == Vector4{1, 0, 0, 0} and set.joints[0] == 0)
    Swag.require(set.weights[2] == Vector4{0.75, 0.25, 0, 0} and set.joints[8] == 1 and set.joints[9] == 0)
}

// Damaged skinning data fails with a message, and never reads out of bounds.
#test
{
    let changes: [9] { from: string, into: string } = [
        {"skel:jointIndices = [1, 0, 0",             "skel:jointIndices = [9, 0, 0"},
        {"skel:jointIndices = [1, 0, 0",             "skel:jointIndices = [-1, 0, 0"},
        {"0.1, 0.3] (",                              "0.1] ("},
        {"elementSize = 5",                          "elementSize = 0"},
        {"elementSize = 5",                          "elementSize = 10"},
        {"\"Hip\", \"Hip/Knee\", \"Hip/Knee/Foot\"", "\"Hip\", \"Hip\", \"Hip/Knee/Foot\""},
        {"\"Hip\", \"Hip/Knee\", \"Hip/Knee/Foot\"", "\"Hip\""},
        {"10: [(1, 0, 0), (0, 1, 0)]",               "10: [(1, 0, 0)]"},
        {"pointIndices = [3, 1]",                    "pointIndices = [3, 1, 0]"}]
    for change in changes
    {
        var text = String.from(Character)
        text.replace(change.from, change.into)
        Swag.require(text != Character)
        let stage   = parseStage(text)
        var source: MemorySource
        var builder = createBuilder(ref stage, ref source)
        var error:  Swag.Error
        catch
        {
            try buildMeshes(ref builder)
            try Usd.finishSkeletons(ref builder)
        } into error
        Swag.require(not error.isEmpty())
    }
}

// Any other damage either fails or gives a scene whose indices are all in range.
#test
{
    func visit(text: string)
    {
        let stage = catch Usd.readText(text, "test.usda") { return; }
        var source: MemorySource
        let scene = catch Usd.buildScene(stage, ref source, {}) { return; }
        for ref node in scene.nodes where node.skin != NoSkin
        {
            for vertex in scene.meshes[node.mesh].primitives[0].positions.count
            {
                for ref set in scene.meshes[node.mesh].primitives[0].influences
                {
                    Swag.require(set.joints[vertex * 4 + 3] < scene.skins[node.skin].joints.count)
                }
            }
        }

        for ref clip in scene.animations
        {
            for channel in clip.channels
            {
                let sampler = ref clip.samplers[channel.sampler]
                Swag.require(channel.node < scene.nodes.count and sampler.values.count == sampler.times.count * sampler.components)
            }
        }
    }

    forEachDamaged(Latin1.trim(Character), 600, ref visit)
}
