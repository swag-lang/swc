#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

const LodSize = 128_u32

// Returns the mean difference of the three channels of `a` and `b`, from 0 to 255.
func meanDifference(a, b: Pixel.Image)->f32
{
    Swag.require(a.width == b.width and a.height == b.height)
    var sum = 0_f64
    for y in a.height
    {
        for x in a.width
        {
            let first  = a.pixelColor(x, y)
            let second = b.pixelColor(x, y)
            sum += Math.abs(cast(f64, first.r) - cast(f64, second.r))
            sum += Math.abs(cast(f64, first.g) - cast(f64, second.g))
            sum += Math.abs(cast(f64, first.b) - cast(f64, second.b))
        }
    }

    return cast(f32, sum / (3.0 * a.width * a.height))
}

// Settles the renderer on the levels of `world` seen by `camera`, then returns the frame; with
// `all`, once every level of every primitive is resident.
func settledFrame(rig: *GoldenRig, renderer: *Prism.Renderer, world: *const Prism.RenderWorld, camera: Prism.OrbitCamera, target: Prism.TargetHandle, all: bool)->Pixel.Image
{
    func whenFull(renderer: *Prism.Renderer)->bool
    {
        // A mesh cut into clusters draws its leaves from pages and never loads its classic
        // levels, so the settled stream is what says that it is ready. The others are ready when
        // every level is resident.
        for ref mesh in (unwrap renderer.meshStreaming).meshes where not mesh.cuts or mesh.packless
        {
            if mesh.resident != 0
            {
                return false
            }
        }

        return true
    }

    func always(_: *Prism.Renderer)->bool => true

    if all
    {
        drawMeshesUntil(renderer, world, camera, target, ref whenFull)
    }
    else
    {
        drawMeshesUntil(renderer, world, camera, target, ref always)
    }

    expect renderer.render(world, camera, target, {0, 0, 0, 1})
    return expect Prism.readTarget(rig.gpu, target)
}

// Three turned pieces seen from afar to close by, the camera zooming in by small steps: each step
// draws the levels the screen allows, one pixel of error, and is compared with the same step drawn
// from the finest level. A level never differs from it by more than a few levels of gray over the
// frame, and a step that changes level never moves the image more than the step does from the
// finest level: no frame of the zoom pops. The frames of three distances are the goldens.
#[Swag.TestTag("golden")]
#test
{
    var rig = expect GoldenRig.open()
    defer rig.close()
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    var scene = expect Prism.Scene.load(writeTurnedDocument(ref files, 3, 64).toString(), {deferMeshBuffers: true})
    var world: Prism.RenderWorld
    world.extract(ref scene)

    var renderer = expect Prism.Renderer.create(rig.gpu, {brdfTableSize: 64, brdfTableSamples: 128, cook: {directory: directory, racyWindow: 0}})
    renderer.settings = cpuRenderSettings()
    renderer.setMeshLevelFade(0)
    expect renderer.upload(ref scene)
    settleUploadedImages(ref renderer)
    let target = expect rig.gpu.createTarget({width: LodSize, height: LodSize})
    defer rig.gpu.destroyTarget(target)

    const Steps = 14
    var cameras: Array!{Prism.OrbitCamera}
    for step in Steps
    {
        // From four times the framing distance to half of it, geometrically.
        cameras.add(orbit(ref scene, 30, 18, 4 * Math.pow(0.5 / 4, cast(f32, step) / (Steps - 1))))
    }

    var lod, reference: Array!{Pixel.Image}
    var levels:         Array!{u64}
    for camera in cameras
    {
        lod.add(settledFrame(ref rig, renderer, ref world, camera, target, false))
        levels.add(renderer.meshStreamingStats().drawnTriangles)
    }

    renderer.setMeshLevelError(0)
    var finest = 0_u64
    for ref mesh in (unwrap renderer.meshStreaming).meshes
    {
        finest += mesh.levels[0].indexCount / 3
    }

    for camera, step in cameras
    {
        reference.add(settledFrame(ref rig, renderer, ref world, camera, target, true))

        // The three pieces are whole in the view at the farthest step.
        if not step
        {
            Swag.require(renderer.meshStreamingStats().drawnTriangles == finest, "the reference is not drawn from the finest level")
        }
    }

    var changes = 0_u32
    for step in Steps
    {
        let gap = meanDifference(lod[step], reference[step])
        Console.printf("lod zoom step %: % triangles, % levels of gray from the finest level\n", step, levels[step], gap)
        Swag.require(gap <= 2.0, "a level of the zoom differs from the finest level")
        if step
        {
            let moved = meanDifference(lod[step], lod[step - 1])
            let still = meanDifference(reference[step], reference[step - 1])
            if levels[step] != levels[step - 1]
            {
                changes += 1
            }

            Swag.require(moved <= still + 2.5, "a change of level popped between two steps of the zoom")
        }
    }

    Swag.require(changes >= 3, "the zoom changed level too few times to prove anything")
    goldenCheck(ref lod[0], "cpu/lod/far")
    goldenCheck(ref lod[Steps / 2], "cpu/lod/middle")
    goldenCheck(ref lod[Steps - 1], "cpu/lod/near")
}
