#global private

using Core, Gui, Pixel

// Copies of Prism's scene fixtures, kept under the same relative names so sidecar buffers resolve.
func prismSceneFixture(name: string)->String
{
    return Path.combine(testSourceRoot(), "fixtures", name)
}

func checkPrismScene(name: string, triangles = 0_u64, clips = 0_u64, eye: maybe *const Math.Vector3 = null)
{
    let path = prismSceneFixture(name)
    if not File.exists(path)
    {
        Swag.check(false, Format.toString("%: the Prism fixture is missing", name))
        return
    }

    var host: Testing.HeadlessHost
    let window = openFramedViewerWindow(ref host, path, false, width: 640, height: 480)
    let index  = window.activeChoiceIndex
    if index >= window.choices.count or window.choices[index].key != "model"
    {
        Swag.check(false, Format.toString("%: the file did not select the model viewer", name))
        return
    }

    let session = ref window.instances[index]
    if not session.failureReason.isEmpty() or not (window.currentView is Viewers.Model.ModelView)
    {
        Swag.check(false, Format.toString("%: could not open the model viewer: %", name, session.failureReason))
        return
    }

    let view = assume cast(*Viewers.Model.ModelView, window.currentView)
    view.setSwitch(.Grid, false)
    Swag.check(view.nodeCount > 0 and
               view.meshCount > 0 and
               view.triangleCount > 0 and
               (not triangles or view.triangleCount == triangles),
               Format.toString("%: imported % nodes, % meshes, % triangles", name, view.nodeCount, view.meshCount, view.triangleCount))
    Swag.check(view.clipNames.count >= clips, Format.toString("%: expected at least % animation clips, found %", name, clips, view.clipNames.count))
    if eye
    {
        Swag.check((view.camera.position() - deref eye).length() < 0.01, Format.toString("%: the authored camera was not used", name))
        let lighting = Viewers.Model.renderSettings(view.prism.render, ref view.settings, view.hasSceneLights, .None, sunlight: view.sunlight)
        Swag.check(view.hasSceneLights and lighting.autoExposure.enabled,
                   Format.toString("%: the authored light rig lost its automatic exposure", name))
        Swag.check(lighting.toneMapper == Prism.HighQualitySettings.toneMapper and
                   not lighting.solarSky.enabled and
                   lighting.environmentIntensity >= 0.35,
                   Format.toString("%: the opening view needs Prism's default tone mapping and HDR fill over the authored lights", name))
    }

    discard host.render(window)
    Threading.waitUntil("the scene to present a frame", func|host = ref host, window, view|()->bool
    {
        if window.currentView != cast(*Wnd, view) or view.texture.isValid()
        {
            return true
        }

        host.runFrames(1)
        return false
    })

    if not session.failureReason.isEmpty()
    {
        Swag.check(false, Format.toString("%: %", name, session.failureReason))
        return
    }

    if window.currentView != cast(*Wnd, view) or not view.texture.isValid()
    {
        Swag.check(false, Format.toString("%: no frame was presented", name))
        return
    }

    // Interactive frames can omit meshes while their shaders compile. Sample the model after
    // the real material has produced coverage, with the background left at the theme color.
    let rect    = view.surfaceRect()
    let ground  = view.themeColors().view_Bk
    var covered = modelCoverage(host.renderSettled(window), rect, ground)
    Threading.waitUntil("the model to cover the picture", func|host = ref host, window, view, ref covered, rect, ground|()->bool
    {
        if covered >= 8 or window.currentView != cast(*Wnd, view)
        {
            return true
        }

        host.runFrames(1)
        covered = modelCoverage(host.render(window), rect, ground)
        return false
    })

    Swag.check(covered >= 8, Format.toString("%: only % sampled pixels differed from the background", name, covered))
}

func modelCoverage(image: Image, rect: Math.Rectangle, ground: Color)->u32
{
    var covered = 0_u32
    for y in 48
    {
        for x in 64
        {
            let pixel = image.pixelColor(cast(s32, rect.x + rect.width * (x + 1) / 65),
                                         cast(s32, rect.y + rect.height * (y + 1) / 49))
            let difference = Math.abs(cast(s32, pixel.r) - ground.r) +
                             Math.abs(cast(s32, pixel.g) - ground.g) +
                             Math.abs(cast(s32, pixel.b) - ground.b)
            if difference > 8
            {
                covered += 1
            }
        }
    }

    return covered
}

// Standalone binaries, embedded data URIs and an external buffer.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    for name in ["glb/cube.glb", "gltf/cube.gltf"]
    {
        checkPrismScene(name, triangles: 12)
    }

    checkPrismScene("gltf/nodes.gltf", triangles: 36)
    checkPrismScene("gltf/materialmaps.gltf", triangles: 2)
}

// Repository-generated PBR materials render in the model viewer.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    checkPrismScene("glb/pbr-material-gallery.glb")
}

// A generated skin imports its local animation clip in the model viewer.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    checkPrismScene("gltf/skin-eight-influences-animated.gltf", clips: 1)
}

// Alpha mask and blend, including depth, multiple layers and lit transparency.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    for name in ["depth", "intersection", "layering", "lighting", "mask", "overdraw"]
    {
        checkPrismScene(Format.toString("glb/transparency-%.glb", name))
    }
}

// Recognized but damaged files keep their structured diagnostic in the viewer shell.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    for name in ["gltf/badaccessor.gltf", "gltf/shortbuffer.gltf"]
    {
        let path = prismSceneFixture(name)
        Swag.require(File.exists(path), path)
        var host: Testing.HeadlessHost
        let window = openFramedViewerWindow(ref host, path, false, width: 640, height: 480)
        let index  = window.activeChoiceIndex
        Swag.require(index < window.choices.count and window.choices[index].key == "model", name)
        let session = ref window.instances[index]
        Swag.check(window.currentView is ViewerErrorView and
                   session.failureDiagnostic.kind == .InvalidContent and
                   not session.failureReason.isEmpty(),
                   name)
    }
}
