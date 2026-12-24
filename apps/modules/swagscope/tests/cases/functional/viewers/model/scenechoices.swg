#global private

using Core, Gui, Pixel
using Viewers.Model

// Waits for the image of the last change to the camera or the scene of `view`, drawn with its own
// materials: a frame shown while their pipelines still compile holds the background alone.
func showCurrentCamera(host: *Testing.HeadlessHost, window: *ViewerWindow, view: *ModelView)->Image
{
    // Ready once nothing compiles and two frames were presented since: the first of them may have
    // been on its way before the last pipeline was there.
    var mark = view.framesShown
    Threading.waitUntil("the model view to prepare its scene", func|host, view, ref mark|()->bool
    {
        host.runFrames(1)
        let cooks = view.view!.cookStats()
        if view.collectedCamera != view.cameraRevision or
           cooks.shaders.cooking or
           cooks.pipelines.cooking
        {
            mark = view.framesShown
            return false
        }

        return view.framesShown >= mark + 2
    })

    return host.render(window)
}

// An orthographic camera, the material variants and a clip that animates a camera's magnification
// are chosen from the commands, which the options sheet and Lens list.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const Scene = #raw """
                     {
                       "asset": {"version": "2.0"},
                       "extensionsUsed": ["KHR_materials_variants", "KHR_animation_pointer"],
                       "extensions": {"KHR_materials_variants": {"variants": [{"name": "Red"}, {"name": "Blue"}]}},
                       "scene": 0,
                       "scenes": [{"nodes": [0, 1]}],
                       "nodes": [{"mesh": 0}, {"name": "Plan", "camera": 0, "translation": [0, 0, 5]}],
                       "cameras": [{"type": "orthographic", "orthographic": {"xmag": 2, "ymag": 2, "znear": 0.1, "zfar": 20}}],
                       "materials": [{"pbrMetallicRoughness": {"baseColorFactor": [1, 1, 1, 1], "metallicFactor": 0}},
                                     {"pbrMetallicRoughness": {"baseColorFactor": [1, 0, 0, 1], "metallicFactor": 0}},
                                     {"pbrMetallicRoughness": {"baseColorFactor": [0, 0, 1, 1], "metallicFactor": 0}}],
                       "meshes": [{"primitives": [{"attributes": {"POSITION": 0}, "material": 0,
                         "extensions": {"KHR_materials_variants": {"mappings": [{"variants": [0], "material": 1}, {"variants": [1], "material": 2}]}}}]}],
                       "animations": [{"samplers": [{"input": 1, "output": 2}], "channels": [{"sampler": 0, "target": {"path": "pointer",
                         "extensions": {"KHR_animation_pointer": {"pointer": "/cameras/0/orthographic/ymag"}}}}]}],
                       "accessors": [{"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3", "min": [-1, -1, 0], "max": [1, 1, 0]},
                                     {"bufferView": 1, "componentType": 5126, "count": 2, "type": "SCALAR", "min": [0], "max": [1]},
                                     {"bufferView": 2, "componentType": 5126, "count": 2, "type": "SCALAR"}],
                       "bufferViews": [{"buffer": 0, "byteLength": 36}, {"buffer": 0, "byteOffset": 36, "byteLength": 8}, {"buffer": 0, "byteOffset": 44, "byteLength": 8}],
                       "buffers": [{"byteLength": 52, "uri": "data:application/octet-stream;base64,AACAvwAAgL8AAAAAAACAPwAAgL8AAAAAAAAAAAAAgD8AAAAAAAAAAAAAgD8AAABAAACAQA=="}]
                     }
                     """
    let fileName = Testing.tempFilePath("scope-model-variants-", ".gltf")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, Scene)
    var host: Testing.HeadlessHost
    let window = openFramedViewerWindow(ref host, fileName, false)
    defer host.shutdown()
    let view = assume cast(*ModelView, window.currentView)
    discard showModelFrame(ref host, window, view)

    let cameras = expect window.lens.runMcpCommand(#raw """{"name":"scope.model.camera.get"}""")
    Swag.require(Utf8.contains(cameras, "Plan"), cameras)
    Swag.require(Utf8.contains(cameras, #raw """"orthographic":true"""), cameras)
    discard expect window.lens.runMcpCommand(#raw """{"name":"scope.model.camera.select","arguments":{"camera":1}}""")
    host.pump()
    Swag.require(view.selectedCamera == 1 and view.camera.isOrthographic())

    // The wheel narrows the view around the pointer and leaves the camera at its depth.
    let before = view.camera
    view.zoomCamera(before.target + before.axes().right, 1)
    Swag.require(view.camera.halfHeight < before.halfHeight and view.camera.distance == before.distance)
    let kept = view.camera.halfHeight / before.halfHeight
    Swag.require((view.camera.target - before.target - before.axes().right * (1 - kept)).length() < 1e-4)

    let variants = expect window.lens.runMcpCommand(#raw """{"name":"prism.scene.variant.get"}""")
    Swag.require(Utf8.contains(variants, "Red") and Utf8.contains(variants, "Blue"), variants)
    Swag.require(view.selectedVariant() == 0)
    let own = showCurrentCamera(ref host, window, view)
    discard expect window.lens.runMcpCommand(#raw """{"name":"prism.scene.variant.set","arguments":{"variant":2}}""")
    host.pump()
    Swag.require(view.selectedVariant() == 2 and view.variantLabel(2) == "Blue")
    let blue = showCurrentCamera(ref host, window, view)
    let rect = view.surfaceRect()
    let x    = cast(u32, rect.horzCenter())
    let y    = cast(u32, rect.vertCenter())
    let was  = own.pixelColor(x, y)
    let now  = blue.pixelColor(x, y)
    Swag.require(Math.abs(cast(s32, was.r) - cast(s32, was.b)) < 40)
    Swag.require(now.b > now.r + 60, "the variant does not show")

    // A number beyond the variants changes nothing.
    discard catch window.lens.runMcpCommand(#raw """{"name":"prism.scene.variant.set","arguments":{"variant":3}}""")
    host.pump()
    Swag.require(view.selectedVariant() == 2)
}
