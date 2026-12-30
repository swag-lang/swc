#global #[Swag.StrictSafety]
#global namespace SoftGpu.SoftGpuTests

using Swag, Core

// The results of one ray, by their place in the words of `rayquery.comp`.
struct RayResult
{
    words: [RayWords] u32
}

impl RayResult
{
    mtd const float(at: u32)->f32 => cast #bit (f32, .words[at])

    // Requires a committed triangle.
    mtd const requireTriangle(t, u, v: f32, front: bool, instance, geometry, primitive: u32, loc: Swag.SourceCodeLocation = #callerlocation)
    {
        requireWords(.words[until 6], [1, bits(t), bits(u), bits(v), front ? 1 : 0, instance], loc)
        requireWords(.words[8 until 10], [geometry, primitive], loc)
    }

    // Requires no committed intersection.
    mtd const requireMiss(loc: Swag.SourceCodeLocation = #callerlocation)
    {
        requireWords(.words[until 1], [0], loc)
    }

    // Requires the numbers of candidate triangles, of candidate boxes, and of opaque ones among these.
    mtd const requireCandidates(triangles, boxes, opaqueBoxes: u32, loc: Swag.SourceCodeLocation = #callerlocation)
    {
        requireWords(.words[40 until 43], [triangles, boxes, opaqueBoxes], loc)
    }

    // Requires the floats from word `at`.
    mtd const requireFloats(at: u32, expected: [..] const f32, loc: Swag.SourceCodeLocation = #callerlocation)
    {
        for value, index in expected
        {
            Swag.require(.float(at + cast(u32, index)) == value, "a float of the ray differs", loc)
        }
    }
}

// A square of side 4 at z = 0, opaque, and the same at z = 2, not opaque; and two boxes of side 1,
// one opaque at the origin and one not opaque two units behind it.
struct RayScene
{
    squares: Gpu.SoftGpu.Ray.BottomLevel
    boxes:   Gpu.SoftGpu.Ray.BottomLevel
    top:     Gpu.SoftGpu.Ray.TopLevel
}

impl RayScene
{
    mtd build()
        where ends .squares.geometries
        where ends .squares.primitives
        where ends .squares.hierarchy.nodes
        where ends .squares.hierarchy.order
        where ends .boxes.geometries
        where ends .boxes.primitives
        where ends .boxes.hierarchy.nodes
        where ends .boxes.hierarchy.order
    {
        for z in [0_f32, 2]
        {
            .squares.addGeometry(z == 0)
            .squares.addTriangle([0, 0, z], [4, 0, z], [0, 4, z])
            .squares.addTriangle([4, 0, z], [4, 4, z], [0, 4, z])
        }

        .squares.build(ref buildTree)
        for z in [0_f32, 2]
        {
            .boxes.addGeometry(z == 0, boxes: true)
            .boxes.addBox([0, 0, z], [1, 1, z + 1])
        }

        .boxes.build(ref buildTree)
    }

    // Adds an instance with a custom index of 100 and a hit offset of 200 more than its index.
    mtd add(level: *const Gpu.SoftGpu.Ray.BottomLevel, toWorld: [12] f32, mask: u32 = 0xFF, flags: u32 = 0)
        where ends .top.instances
        where .top.instances keeps level
    {
        let index = cast(u32, .top.instances.count)
        .top.addInstance({toWorld: toWorld, customIndex: 100 + index, mask: mask, hitOffset: 200 + index, flags: flags, level: level})
    }

    mtd trace(rays: [..] const TestRay, loc: Swag.SourceCodeLocation = #callerlocation)->Array!{RayResult}
        where ends .top.hierarchy.nodes
        where ends .top.hierarchy.order
    {
        .top.build(ref buildTree)
        let words = traceRays(ref .top, rays, loc)
        var result: #returntype
        for index in rays.count
        {
            var one: RayResult
            let first = index * RayWords
            Slice.copy(one.words, words.toSlice()[first until first + RayWords])
            result.add(one)
        }

        return result
    }
}

// The closest opaque triangle, its properties, and the misses around it.
#test
{
    var scene: RayScene
    scene.build()
    scene.add(ref scene.squares, placed(0, 0, 0))
    let rays = scene.trace([TestRay{origin: [1, 2, -3]},
                            TestRay{origin: [3, 2, 5], direction: [0, 0, -2]},
                            TestRay{origin: [5, 2, -3]},
                            TestRay{origin: [1, 2, -3], tMax: 3},
                            TestRay{origin: [1, 2, -3], tMin: 3, tMax: 3.5},
                            TestRay{origin: [1, 2, 0]}])

    // The geometry behind is not opaque, and the shader does not confirm it.
    rays[0].requireTriangle(3, 0.25, 0.5, false, 0, 0, 0)
    requireWords(rays[0].words[6 until 8], [100, 200])
    rays[0].requireFloats(10, [1, 2, -3, 0, 0, 1])
    rays[0].requireFloats(43, [0])
    rays[0].requireFloats(45, [1, 2, -3, 0, 0, 1])

    // The parameter counts lengths of the direction, which is not a unit vector.
    rays[1].requireTriangle(2.5, 0.25, 0.25, true, 0, 0, 1)
    rays[1].requireCandidates(1, 0, 0)
    rays[2].requireMiss()
    rays[2].requireCandidates(0, 0, 0)

    // Both ends of the interval are excluded.
    rays[3].requireMiss()
    rays[4].requireMiss()
    rays[5].requireMiss()
}

// What the shader does with the candidate triangles.
#test
{
    var scene: RayScene
    scene.build()
    scene.add(ref scene.squares, placed(0, 0, 0))
    let rays = scene.trace([TestRay{origin: [1, 2, 1], policy: ConfirmAll},
                            TestRay{origin: [1, 2, 1], policy: ConfirmOdd},
                            TestRay{origin: [3, 2, 1], policy: ConfirmOdd},
                            TestRay{origin: [1, 2, 1], policy: StopAtFirst},
                            TestRay{origin: [1, 2, 1]},
                            TestRay{origin: [1, 2, 3], direction: [0, 0, -1], policy: ConfirmAll}])
    rays[0].requireTriangle(1, 0.25, 0.5, false, 0, 1, 0)
    rays[0].requireCandidates(1, 0, 0)
    rays[1].requireMiss()
    rays[1].requireCandidates(1, 0, 0)
    rays[2].requireTriangle(1, 0.25, 0.25, false, 0, 1, 1)
    rays[3].requireTriangle(1, 0.25, 0.5, false, 0, 1, 0)
    rays[4].requireMiss()
    rays[5].requireTriangle(1, 0.25, 0.5, true, 0, 1, 0)
    for ref ray in rays
    {
        // A query that ended stays so.
        Swag.require(ray.words[51] == 0)
    }
}

// The flags of the ray. From below, a square shows its back.
#test
{
    using Gpu.SoftGpu.Ray
    var scene: RayScene
    scene.build()
    scene.add(ref scene.squares, placed(0, 0, 0))
    let below = TestRay{origin: [1, 2, -1]}

    func flagged(ray: TestRay, flags: u32, policy: u32 = ConfirmAll)->TestRay
    {
        var result = ray
        result.flags  = flags
        result.policy = policy
        return result
    }

    let above = TestRay{origin: [1, 2, 3], direction: [0, 0, -1]}
    let rays  = scene.trace([flagged(below, FlagCullBack), flagged(below, FlagCullFront), flagged(above, FlagCullFront), flagged(above, FlagCullBack),
                             flagged(below, FlagCullOpaque), flagged(above, FlagCullNoOpaque), flagged(below, FlagSkipTriangles),
                             flagged(above, FlagOpaque, 0), flagged(below, FlagNoOpaque, 0), flagged(below, FlagNoOpaque), flagged(below, FlagSkipBoxes),
                             flagged(above, FlagOpaque | FlagTerminateFirst, 0)])
    rays[0].requireMiss()
    rays[1].requireTriangle(1, 0.25, 0.5, false, 0, 0, 0)
    rays[2].requireMiss()
    rays[3].requireTriangle(1, 0.25, 0.5, true, 0, 1, 0)
    rays[4].requireTriangle(3, 0.25, 0.5, false, 0, 1, 0)
    rays[5].requireTriangle(3, 0.25, 0.5, true, 0, 0, 0)
    rays[6].requireMiss()
    rays[6].requireCandidates(0, 0, 0)
    rays[7].requireTriangle(1, 0.25, 0.5, true, 0, 1, 0)
    rays[7].requireCandidates(0, 0, 0)
    rays[8].requireMiss()
    rays[8].requireCandidates(2, 0, 0)
    rays[9].requireTriangle(1, 0.25, 0.5, false, 0, 0, 0)
    rays[10].requireTriangle(1, 0.25, 0.5, false, 0, 0, 0)

    // Any hit answers a ray that ends at the first one.
    Swag.require(rays[11].words[0] == 1)
    Swag.require(rays[11].words[44] == (FlagOpaque | FlagTerminateFirst))
}

// The masks, of which eight bits count, and the flags of the instances.
#test
{
    using Gpu.SoftGpu.Ray
    var scene: RayScene
    scene.build()
    scene.add(ref scene.squares, placed(0, 0, 0), mask: 1)
    scene.add(ref scene.squares, placed(0, 0, 4), mask: 0x82)
    scene.add(ref scene.squares, placed(10, 0, 0), flags: InstanceForceNoOpaque)
    scene.add(ref scene.squares, placed(20, 0, 0), flags: InstanceForceOpaque | InstanceCullDisable)
    scene.add(ref scene.squares, placed(30, 0, 0), flags: InstanceFlipFacing)
    let rays = scene.trace([TestRay{origin: [1, 2, -1], mask: 1},
                            TestRay{origin: [1, 2, -1], mask: 0x80},
                            TestRay{origin: [1, 2, -1], mask: 4},
                            TestRay{origin: [1, 2, -1], mask: 0xFFFF_FF00},
                            TestRay{origin: [11, 2, -1]},
                            TestRay{origin: [21, 2, 1], flags: FlagCullBack},
                            TestRay{origin: [31, 2, -1], flags: FlagCullBack},
                            TestRay{origin: [31, 2, -1], flags: FlagCullFront, policy: ConfirmAll}])
    rays[0].requireTriangle(1, 0.25, 0.5, false, 0, 0, 0)
    rays[1].requireTriangle(5, 0.25, 0.5, false, 1, 0, 0)
    rays[2].requireMiss()
    rays[3].requireMiss()
    rays[4].requireMiss()
    rays[4].requireCandidates(2, 0, 0)
    rays[5].requireTriangle(1, 0.25, 0.5, false, 3, 1, 0)
    rays[6].requireTriangle(1, 0.25, 0.5, true, 4, 0, 0)
    rays[7].requireMiss()
}

// Instance transforms: the ray in the space of the object, the matrices, and a mirror, which leaves
// the face of a triangle as it is in that space.
#test
{
    var scene: RayScene
    scene.build()
    scene.add(ref scene.squares, placed(10, 20, 30, 2))
    scene.add(ref scene.squares, [-1, 0, 0, -10, 0, 1, 0, 0, 0, 0, 1, 0])
    scene.add(ref scene.squares, [0, 0, 4, 0, 1, 0, 0, 50, 0, 1, 0, 0])
    let rays = scene.trace([TestRay{origin: [12, 24, 20], direction: [0, 0, 4]},
                            TestRay{origin: [-11, 2, -1]},
                            TestRay{origin: [-4, 51, 2], direction: [1, 0, 0]}])
    rays[0].requireTriangle(2.5, 0.25, 0.5, false, 0, 0, 0)
    rays[0].requireFloats(10, [1, 2, -5, 0, 0, 2])
    rays[0].requireFloats(16, [2, 0, 0, 0, 2, 0, 0, 0, 2, 10, 20, 30])
    rays[0].requireFloats(28, [0.5, 0, 0, 0, 0.5, 0, 0, 0, 0.5, -5, -10, -15])
    rays[0].requireFloats(45, [12, 24, 20, 0, 0, 4])
    rays[1].requireTriangle(1, 0.25, 0.5, false, 1, 0, 0)
    requireWords(rays[1].words[6 until 8], [101, 201])
    rays[2].requireTriangle(4, 0.25, 0.5, false, 2, 0, 0)
    rays[2].requireFloats(10, [1, 2, -1, 0, 0, 0.25])
    rays[2].requireFloats(16, [0, 1, 0, 0, 0, 1, 4, 0, 0, 0, 50, 0])
    rays[2].requireFloats(28, [0, 0, 0.25, 1, 0, 0, 0, 1, 0, -50, 0, 0])
}

// Boxes: candidates whether opaque or not, hits only where the shader generates them, and only in the
// interval of the ray, whose ends are included.
#test
{
    using Gpu.SoftGpu.Ray
    var scene: RayScene
    scene.build()
    scene.add(ref scene.boxes, placed(0, 0, 0))
    let rays = scene.trace([TestRay{origin: [0.5, 0.5, -1]},
                            TestRay{origin: [0.5, 0.5, -1], policy: ConfirmAll, generated: 1.5},
                            TestRay{origin: [0.5, 0.5, -1], policy: ConfirmAll, generated: 100},
                            TestRay{origin: [0.5, 0.5, 0.5], tMax: 0.25},
                            TestRay{origin: [0.5, 0.5, -1], tMax: 1},
                            TestRay{origin: [1, 1, -1], tMax: 0.5},
                            TestRay{origin: [1, 0, -1]},
                            TestRay{origin: [0.5, 0.5, -1], flags: FlagSkipBoxes},
                            TestRay{origin: [0.5, 0.5, -1], flags: FlagCullOpaque},
                            TestRay{origin: [0.5, 0.5, -1], flags: FlagCullBack | FlagOpaque},
                            TestRay{origin: [2, 0.5, -1]}])
    rays[0].requireMiss()
    rays[0].requireCandidates(0, 2, 1)

    // The hit hides the second box, which starts at 3.
    Swag.require(rays[1].words[0] == 2)
    rays[1].requireFloats(1, [1.5])
    rays[1].requireCandidates(0, 1, 1)
    Swag.require(rays[2].words[0] == 2)
    rays[2].requireFloats(1, [100])
    rays[2].requireCandidates(0, 2, 1)
    rays[3].requireCandidates(0, 1, 1)
    rays[4].requireCandidates(0, 1, 1)
    rays[5].requireCandidates(0, 0, 0)
    rays[6].requireCandidates(0, 2, 1)
    rays[7].requireCandidates(0, 0, 0)
    rays[8].requireCandidates(0, 1, 0)
    rays[9].requireCandidates(0, 2, 2)
    rays[10].requireCandidates(0, 0, 0)
}

// Triangles and boxes in one scene, an inactive instance, and an empty scene.
#test
{
    var scene: RayScene
    scene.build()
    scene.add(ref scene.squares, placed(0, 0, 1))
    scene.add(ref scene.boxes, placed(0, 0, 0))
    scene.add(ref scene.squares, placed(0, 0, 0, 0))
    scene.add(ref scene.squares, placed(Swag.F32.Inf, 0, 0))
    let rays = scene.trace([TestRay{origin: [0.5, 0.5, -1], policy: ConfirmAll, generated: 1.5}, TestRay{origin: [0.5, 0.5, -1]}])
    Swag.require(rays[0].words[0] == 2 and rays[0].words[5] == 1)
    rays[1].requireTriangle(2, 0.125, 0.125, false, 0, 0, 0)

    scene.top.clear()
    let empty = scene.trace([TestRay{origin: [0.5, 0.5, -1]}])
    empty[0].requireMiss()
}

// Rays that the helper lanes trace give the differences of the distances.
#test
{
    var slope: Gpu.SoftGpu.Ray.BottomLevel
    slope.addGeometry(true)
    slope.addTriangle([0, 0, 8], [16, 0, 16], [0, 16, 24])
    slope.build(ref buildTree)
    var top: Gpu.SoftGpu.Ray.TopLevel
    top.addInstance({toWorld: placed(0, 0, 0), mask: 1, level: ref slope})
    top.build(ref buildTree)

    var module = loadModule("rayquery-quad.spv", checked: true)
    var binds  = TestBindings{scene: ref top}
    var quad: Gpu.SoftGpu.Spirv.FragmentQuad
    for lane in 4_u32
    {
        quad.inputs[lane].helper      = lane != 0
        quad.inputs[lane].varyings[0] = bits(cast(f32, 2 + (lane & 1) * 2))
        quad.inputs[lane].varyings[1] = bits(cast(f32, 2 + (lane >> 1) * 2))
    }

    module.runFragmentQuad(unwrap module.entry("main"), ref binds, ref quad)
    requireNoFault(ref module)
    for value, component in [11_f32, 1, 2, 1]
    {
        Swag.require(colorF(ref quad.outputs[0], 0, cast(u32, component)) == value)
    }
}

// Runs case `which` of `rayquery-faults.comp`, over a triangle that is not opaque or over a box.
func runRayFaults(which: u32, flags: u32, value: f32, guarded, boxes: bool)->Gpu.SoftGpu.Spirv.Module
{
    var level: Gpu.SoftGpu.Ray.BottomLevel
    level.addGeometry(false, boxes)
    if boxes
    {
        level.addBox([-1, -1, 2], [1, 1, 3])
    }
    else
    {
        level.addTriangle([-1, -1, 2], [3, -1, 2], [-1, 3, 2])
    }

    level.build(ref buildTree)
    var top: Gpu.SoftGpu.Ray.TopLevel
    top.addInstance({toWorld: placed(0, 0, 0), mask: 1, level: ref level})
    top.build(ref buildTree)
    var module = loadModule("rayquery-faults.spv", checked: true)
    var binds  = TestBindings{scene: ref top}
    discard binds.addBuffer(0, 0, 0, [which, flags, bits(value)])
    discard binds.addZeroBuffer(0, 1, 0, 1)
    binds.setPush([guarded ? 1_u32 : 0])
    module.runCompute(unwrap module.entry("main"), ref binds, [1, 1, 1])
    return module
}

// Requires that a case reports one fault whose message holds `text`, and that its guard leaves none.
func requireRayFault(which: u32, text: string, flags: u32 = 0, value: f32 = 0, boxes: bool = false, kind: Gpu.SoftGpu.Spirv.FaultKind = .RayQuery, loc: Swag.SourceCodeLocation = #callerlocation)
{
    requireOneFault(runRayFaults(which, flags, value, false, boxes), kind, text, loc)
    requireNoFault(runRayFaults(which, flags, value, true, boxes), loc)
}

// A query without the state or the intersection that an instruction needs.
#test
{
    requireRayFault(0, "OpRayQueryProceedKHR: uses a ray query before its initialization")
    requireRayFault(1, "confirms without a candidate triangle")
    requireRayFault(2, "generates a hit outside the interval of the ray", value: 11, boxes: true)
    requireRayFault(2, "generates a hit outside the interval of the ray", value: Swag.F32.NaN, boxes: true)
    requireRayFault(3, "reads the committed intersection without one")
    requireRayFault(4, "reads the candidate intersection without one")
    requireRayFault(5, "reads a property of a triangle from a box", boxes: true)
    requireRayFault(6, "reads the distance of a candidate box", boxes: true)
    requireRayFault(7, "reads a candidate box without one")
}

// A ray, flags or a scene that are not valid.
#test
{
    using Gpu.SoftGpu.Ray
    requireRayFault(8, "traces a ray from (0, 0, 0) along (0, 0, 0) between 0 and 10")
    requireRayFault(8, "traces a ray from", value: Swag.F32.Inf)
    requireRayFault(9, "between -1 and 10", value: -1)
    requireRayFault(9, "between 11 and 10", value: 11)
    requireRayFault(10, "flags that exclude each other", flags: FlagOpaque | FlagNoOpaque)
    requireRayFault(10, "flags that exclude each other", flags: FlagCullBack | FlagCullFront)
    requireRayFault(10, "flags that exclude each other", flags: FlagSkipTriangles | FlagSkipBoxes)
    requireRayFault(11, "from a value that was never set", kind: .Unset)
    requireRayFault(12, "an acceleration structure that is not bound or not built")
}

// The positions of the hit triangle, another extension, stay refused.
#test
{
    var words = loadWords("rayquery.spv")

    // OpRayQueryGetIntersectionTriangleVertexPositionsKHR takes the operands of the distance.
    var at = findOp(words.toSlice(), 6018)

    words[at] = (words[at] & 0xFFFF_0000) | 5340
    let message = parseFailure(words.toSlice())
    Swag.require(message.contains("5340"))
}
