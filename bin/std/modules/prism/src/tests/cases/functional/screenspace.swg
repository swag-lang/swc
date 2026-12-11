#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Returns the world to clip transform of a camera at `eye` looking at the origin.
func viewProjectionAt(eye: Vector3)->Matrix4x4
{
    let view       = Matrix4x4.createLookAt(eye, {}, {0, 1, 0})
    let projection = Matrix4x4.createPerspective(Angle.fromDegrees(60).radians, 16.0 / 9.0, 0.1, 100)
    return view.multiplied(projection)
}

// Returns a world that knows one mesh of one triangle, and places nothing.
func oneMeshWorld()->RenderWorld
{
    var scene: Scene
    var primitive: Primitive
    let corners: [3] Vector3 = [{0, 0, 0}, {1, 0, 0}, {0, 1, 0}]
    let indices: [3] u32     = [0, 1, 2]
    primitive.positions.add(corners)
    primitive.indices.add(indices)
    var mesh: Mesh
    mesh.primitives.add(#move primitive)
    scene.meshes.add(#move mesh)
    var result: #returntype
    result.extract(ref scene)
    return result
}

// Returns the normalized device coordinates of `point` through `transform`.
func ndcOf(transform: Matrix4x4, point: Vector3)->Vector3 => transform.transformPoint(point)

// The Halton sequence mirrors the digits of the index around the radix point.
#test
{
    Swag.require(TemporalState.halton(0, 2) == 0)
    Swag.require(TemporalState.halton(1, 2) == 0.5)
    Swag.require(TemporalState.halton(2, 2) == 0.25)
    Swag.require(TemporalState.halton(3, 2) == 0.75)
    Swag.require(Math.isEqualEpsilon(TemporalState.halton(1, 3), 1.0 / 3.0, 1e-6))
    Swag.require(Math.isEqualEpsilon(TemporalState.halton(5, 3), 7.0 / 9.0, 1e-6))
}

// The jitter stays within half a pixel, repeats after its phases, and averages near the pixel
// center over them.
#test
{
    let width  = 640_u32
    let height = 360_u32
    var sum: Vector2
    for frame in TemporalState.JitterPhases
    {
        let jitter = TemporalState.jitterOf(frame, width, height)
        Swag.require(Math.abs(jitter.x * width * 0.5) < 0.5 and Math.abs(jitter.y * height * 0.5) < 0.5)
        sum += {jitter.x * width * 0.5, jitter.y * height * 0.5}
        let again = TemporalState.jitterOf(frame + TemporalState.JitterPhases, width, height)
        Swag.require(again.x == jitter.x and again.y == jitter.y)
    }

    Swag.require(Math.abs(sum.x / TemporalState.JitterPhases) < 0.07 and Math.abs(sum.y / TemporalState.JitterPhases) < 0.07)
}

// A jittered projection moves the image by the same clip offset at every depth, and a frame
// without jitter draws with the transform it was given.
#test
{
    let viewProjection = viewProjectionAt({1, 2, 6})
    let jitter         = Vector2{0.01, -0.02}
    let shifted        = TemporalState.jittered(viewProjection, jitter)
    let points: [3] Vector3 = [{0, 0, 0}, {1, -1, -5}, {-2, 0.5, 3}]
    for point in points
    {
        let plain = ndcOf(viewProjection, point)
        let moved = ndcOf(shifted, point)
        Swag.require(Math.isEqualEpsilon(moved.x - plain.x, jitter.x, 1e-5))
        Swag.require(Math.isEqualEpsilon(moved.y - plain.y, jitter.y, 1e-5))
        Swag.require(Math.isEqualEpsilon(moved.z, plain.z, 1e-6))
    }

    var state: TemporalState
    let drawn = state.begin(viewProjection, 64, 64, 1, false)
    requireMatrix(drawn, viewProjection, 0)
    Swag.require(state.jitter.x == 0 and state.jitter.y == 0)
    let jittered = state.begin(viewProjection, 64, 64, 1, true)
    Swag.require(state.jitter.x != 0 and state.jitter.y != 0)
    requireMatrix(jittered, TemporalState.jittered(viewProjection, state.jitter))
}

// A frame is valid only after a finished frame of the same size; the previous view is the last
// frame's, and reprojection takes a static point from this frame's clip coordinates to the last.
#test
{
    var world: RenderWorld
    var state: TemporalState
    let first  = viewProjectionAt({0, 1, 5})
    let second = viewProjectionAt({0.5, 1, 5})
    discard state.begin(first, 320, 180, 1, false)
    Swag.require(not state.valid)
    requireMatrix(state.previousViewProjection, first, 0)
    state.finish(ref world)

    discard state.begin(second, 320, 180, 0.5, false)
    Swag.require(state.valid)
    requireMatrix(state.previousViewProjection, first, 0)
    Swag.require(state.previousExposure == 1 and state.exposure == 0.5)

    let point = Vector3{0.3, 0.2, -0.4}
    let clip  = second.transformVector({point.x, point.y, point.z, 1})
    let back  = state.reprojection().transformVector(clip)
    let then  = ndcOf(first, point)
    Swag.require(Math.isEqualEpsilon(back.x / back.w, then.x, 1e-4))
    Swag.require(Math.isEqualEpsilon(back.y / back.w, then.y, 1e-4))

    // A frame of another size starts over.
    state.finish(ref world)
    discard state.begin(second, 640, 360, 1, false)
    Swag.require(not state.valid)
    state.reset()
    discard state.begin(second, 640, 360, 1, false)
    Swag.require(not state.valid)
}

// An instance's previous transform is the one the last finished frame saw in its slot, unless
// the slot holds another instance since.
#test
{
    var world = oneMeshWorld()
    var state: TemporalState
    let start = Matrix4x4.createTranslation({1, 0, 0})
    let moved = Matrix4x4.createTranslation({2, 0, 0})
    let first = world.add(0, start)
    discard state.begin(viewProjectionAt({0, 0, 5}), 8, 8, 1, false)
    requireMatrix(state.previousTransform(ref world, first.slot), start, 0)
    state.finish(ref world)

    world.setTransform(first, moved)
    discard state.begin(viewProjectionAt({0, 0, 5}), 8, 8, 1, false)
    requireMatrix(state.previousTransform(ref world, first.slot), start, 0)
    requireMatrix(world.transforms[first.slot], moved, 0)
    state.finish(ref world)

    // The slot is reused by a new instance: it did not move.
    world.remove(first)
    let second = world.add(0, Matrix4x4.createTranslation({0, 5, 0}))
    Swag.require(second.slot == first.slot)
    discard state.begin(viewProjectionAt({0, 0, 5}), 8, 8, 1, false)
    requireMatrix(state.previousTransform(ref world, second.slot), world.transforms[second.slot], 0)

    // A slot past the previous frame's is new too.
    let third = world.add(0, Matrix4x4.createTranslation({0, 0, 1}))
    requireMatrix(state.previousTransform(ref world, third.slot), world.transforms[third.slot], 0)
}

// The hierarchical depth starts at half the next power of two, halves exactly, and ends at one
// texel along the longer axis.
#test
{
    let layout = HzbLayout.of(1920, 1080)
    Swag.require(layout.width == 1024 and layout.height == 1024 and layout.levels == 11)
    Swag.require(layout.levelSize(10).width == 1 and layout.levelSize(10).height == 1)
    Swag.require(HzbLayout.span(0) == 2 and HzbLayout.span(3) == 16)

    let wide = HzbLayout.of(1000, 4)
    Swag.require(wide.width == 512 and wide.height == 2 and wide.levels == 10)
    Swag.require(wide.levelSize(1).width == 256 and wide.levelSize(1).height == 1)
    Swag.require(wide.levelSize(9).width == 1 and wide.levelSize(9).height == 1)

    // Each level covers the whole image: its texels times their span reach past the last texel.
    for level in layout.levels
    {
        let size = layout.levelSize(level)
        Swag.require(size.width * HzbLayout.span(level) >= 1920 and size.height * HzbLayout.span(level) >= 1080)
    }

    let single = HzbLayout.of(1, 1)
    Swag.require(single.width == 1 and single.height == 1 and single.levels == 1)
}

// The slice integral of ground-truth ambient occlusion: an open slice facing the view sees
// everything, a wall rising to the view direction on one side hides half, and a normal tilted
// toward the open side sees more than one tilted toward the wall. An open slice of a tilted
// normal integrates to `cos n + n sin n`, which the weighting by projected normal length brings
// back to one over the slices.
#test
{
    let halfPi = Math.ConstF32.Pi * 0.5
    Swag.require(Math.isEqualEpsilon(AmbientOcclusion.sliceVisibility(0, -halfPi, halfPi, 1), 1, 1e-5))
    Swag.require(Math.isEqualEpsilon(AmbientOcclusion.sliceVisibility(0, -halfPi, 0, 1), 0.5, 1e-5))
    Swag.require(AmbientOcclusion.sliceVisibility(-0.4, -halfPi, 0, 1) > AmbientOcclusion.sliceVisibility(0.4, -halfPi, 0, 1))
    Swag.require(Math.isEqualEpsilon(AmbientOcclusion.sliceVisibility(-0.4, -halfPi, 0, 1), 0.76638, 1e-4))

    // Horizons past the hemisphere of the normal count as its edge.
    let open = Math.cos(0.3_f32) + 0.3 * Math.sin(0.3_f32)
    Swag.require(Math.isEqualEpsilon(AmbientOcclusion.sliceVisibility(0.3, -3, 3, 1), open, 1e-5))
    Swag.require(Math.isEqualEpsilon(AmbientOcclusion.sliceVisibility(0.3, -3, 3, 0.5), open * 0.5, 1e-5))
}

// Multiple bounces add light back in proportion to the albedo, never past full visibility.
#test
{
    for albedo in [0.0, 0.5, 1.0]
    {
        Swag.require(Math.isEqualEpsilon(AmbientOcclusion.multiBounce(1, albedo), 1, 1e-3))
        Swag.require(AmbientOcclusion.multiBounce(0, albedo) == 0)
    }

    Swag.require(Math.isEqualEpsilon(AmbientOcclusion.multiBounce(0.5, 0), 0.5, 0.02))
    Swag.require(AmbientOcclusion.multiBounce(0.5, 0.9) > AmbientOcclusion.multiBounce(0.5, 0.5))
    Swag.require(AmbientOcclusion.multiBounce(0.5, 0.5) > 0.5)
}

// Specular occlusion leaves a lobe inside the open cone whole, hides a lobe outside it, and
// hides more of a lobe as the cone narrows.
#test
{
    Swag.require(AmbientOcclusion.specular(1, 1, 0.1) == 1)
    Swag.require(AmbientOcclusion.specular(1, 0.5, 0.1) == 1)
    Swag.require(AmbientOcclusion.specular(-1, 0.3, 0.1) == 0)
    let wide   = AmbientOcclusion.specular(0.6, 0.8, 0.5)
    let narrow = AmbientOcclusion.specular(0.6, 0.3, 0.5)
    Swag.require(wide > narrow and narrow >= 0 and wide <= 1)
}
