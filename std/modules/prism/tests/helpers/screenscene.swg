#global internal

using Core, Core.Math

// How the camera got where it is.
enum SceneCamera
{
    Moved
    Turned     // In place.
    Still
}

// What the screen-space passes read of a small scene, a floor with balls and the sky above, computed without a renderer.
//
// The camera moves a little between the previous frame and this one.
#[Swag.NoCopy]
struct ScreenScene
{
    view:     Shading.ScreenView
    depth:    Array!{f32}               // Stored depth of the G-buffer.
    normals:  Array!{Shading.F32x4}     // Octahedral normal, roughness and metallicity.
    motion:   Array!{Shading.F32x4}     // Of the texture coordinates, then the logarithm of the previous depth.
    previous: Array!{f32}               // Linear depth of the previous frame.
}

impl ScreenScene
{
    const Width  = 96_u32
    const Height = 64_u32

    // First level of the hierarchical depth, half of the next power of two of each side.
    const PyramidWidth  = 64_u32
    const PyramidHeight = 32_u32

    // Returns the bytes of a matrix as the shaders have them.
    private func columnsOf(matrix: Matrix4x4)->Shading.Columns4x4
    {
        var result: #returntype
        Memory.copy(ref result, ref matrix, #sizeof(Matrix4x4))
        return result
    }

    private func viewOf(eye: Vector3, target: Vector3 = {0, 0.5, 0})->Matrix4x4 => Matrix4x4.createLookAt(eye, target, {0, 1, 0})

    private func projectionOf(isOrthographic: bool)->Matrix4x4
    {
        let aspect = cast(f32, Width) / cast(f32, Height)
        return isOrthographic ? Matrix4x4.createOrthographic(-2 * aspect, 2 * aspect, -2, 2, 0.1, 50) : Matrix4x4.createPerspective(0.9, aspect, 0.1, 50)
    }

    func create(isOrthographic = false, camera = SceneCamera.Moved)->ScreenScene
    {
        var result: #returntype
        let eye        = Vector3{2.5, 2, 4}
        let before     = camera == .Moved ? Vector3{2.45, 2.02, 4.01} : eye
        let target     = camera == .Turned ? Vector3{0.15, 0.45, 0} : Vector3{0, 0.5, 0}
        let projection = projectionOf(isOrthographic)
        const Jitter: Shading.F32x2 = [0.004, -0.006]

        let view = viewOf(eye)
        let viewProjection = TemporalState.jittered(view.multiplied(projection), {Jitter.x, Jitter.y})
        result.view.viewProjection         = columnsOf(viewProjection)
        result.view.inverseViewProjection  = columnsOf(viewProjection.inverted())
        result.view.view                   = columnsOf(view)
        result.view.inverseView            = columnsOf(view.inverted())
        result.view.previousViewProjection = columnsOf(viewOf(before, target).multiplied(projection))
        result.view.projection             = [projection.m[0, 0], projection.m[1, 1], projection.m[2, 2], projection.m[3, 2]]
        result.view.viewport               = [cast(f32, Width), cast(f32, Height), 1 / cast(f32, Width), 1 / cast(f32, Height)]
        result.view.jitter                 = [Jitter.x, Jitter.y, -0.003, 0.002]
        result.view.camera                 = [eye.x, eye.y, eye.z, 7]
        result.view.exposure               = [1.2, 1.0, 1.2, 50]
        result.view.samplers               = [ShaderTwins.SamplerIndex, ShaderTwins.SamplerIndex, 0, 0]
        if isOrthographic
        {
            result.view.lens = [0.1, 49.9, 0.1, 49.9]
        }

        for y in Height
        {
            for x in Width
            {
                result.addPixel([cast(s32, x), cast(s32, y)])
            }
        }

        return result
    }

    // Computes what a pixel sees.
    private mtd addPixel(pixel: Shading.S32x2)
    {
        const Balls: [3] Shading.F32x4 = [[0, 0.7, 0, 0.7], [1.3, 0.3, 0.8, 0.3], [-1.5, 0.9, -1, 0.9]]
        let uv      = Shading.texelCenter(pixel, .view.viewport.xy)
        let near    = .view.worldPosition(uv, 0)
        let ray     = Shading.normalize(.view.worldPosition(uv, 1) - near)
        var nearest = 40.0_f32
        var hit     = false
        var normal: Shading.F32x3 = [0, 1, 0]
        var rough   = 0.6_f32
        if ray.y < 0 and -near.y / ray.y < nearest
        {
            nearest = -near.y / ray.y
            hit     = true
        }

        for ball, i in Balls
        {
            let offset = near - ball.xyz
            let half   = Swag.vecDot(offset, ray)
            let root   = half * half - Swag.vecDot(offset, offset) + ball.w * ball.w
            if root > 0 and -half - Math.sqrt(root) > 0 and -half - Math.sqrt(root) < nearest
            {
                nearest = -half - Math.sqrt(root)
                hit     = true
                normal  = Shading.normalize(offset + ray * nearest)
                rough   = cast(f32, i) * 0.2
            }
        }

        if not hit
        {
            .depth.add(1)
            .normals.add([0.5, 0.5, 1, 0])
            .motion.add([0, 0, 5, 0])
            .previous.add(50)
            return
        }

        let world  = near + ray * nearest
        let packed = Shading.encodeOctahedral(normal)
        let past   = .view.previousDepth(world)
        let motion = uv - .view.jitter.xy * 0.5 - .view.previousCoordinates(world)
        .depth.add(.view.projectWorld(world).z)
        .normals.add([packed.x, packed.y, rough, rough == 0 ? 1.0_f32 : 0])
        .motion.add([motion.x, motion.y, Math.log2(past), 0])
        .previous.add(past)
    }
}

// Returns the levels of the hierarchical depth of a scene, the largest first, as [[reduceDepth]] makes them.
func pyramidOf(scene: *const ScreenScene, levels: u32)->Array!{Shading.F32x4}
{
    var result: #returntype
    var width  = ScreenScene.PyramidWidth
    var height = ScreenScene.PyramidHeight
    var before = 0_u64
    for level in levels
    {
        let start = result.count
        for y in height
        {
            for x in width
            {
                var range: Shading.F32x4 = [1, 0, 0, 0]
                for corner in 4_u32
                {
                    let u = x * 2 + (corner & 1)
                    let v = y * 2 + (corner >> 1)
                    if level == 0
                    {
                        let depth = scene.depth[cast(u64, Swag.min(v, ScreenScene.Height - 1)) * ScreenScene.Width + Swag.min(u, ScreenScene.Width - 1)]
                        range = [Swag.min(range.x, depth), Swag.max(range.y, depth), 0, 0]
                    }
                    else
                    {
                        let child = result[before + cast(u64, v) * width * 2 + u]
                        range = [Swag.min(range.x, child.x), Swag.max(range.y, child.y), 0, 0]
                    }
                }

                result.add(range)
            }
        }

        before = start
        width  = Swag.max(width / 2, 1)
        height = Swag.max(height / 2, 1)
    }

    return result
}

// Returns a guide at the resolution of the rays, as [[writeGuide]] makes it.
func guideOf(scene: *const ScreenScene, scale: u32)->Array!{Shading.F32x4}
{
    var result: #returntype
    let offset = scene.view.signalOffset(scale)
    for y in ScreenScene.Height / scale
    {
        for x in ScreenScene.Width / scale
        {
            let p      = scene.view.signalPixel([cast(s32, x), cast(s32, y)], scale, offset)
            let index  = cast(u64, p.y) * ScreenScene.Width + cast(u64, p.x)
            let stored = scene.depth[index]
            let normal = scene.normals[index]
            result.add([stored >= 1 ? 0.0_f32 : scene.view.linearDepth(stored), normal.x, normal.y, normal.z])
        }
    }

    return result
}
