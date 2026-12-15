#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math, Gui, Pixel

// Every interior pixel of a solid surface is covered, including after reusing the GPU target.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let path = Testing.tempFilePath("scope-opaque-thumbnail-", ".obj")
    defer discard catch File.delete(path)
    discard expect File.writeAllText(path, "v -1 -1 0\nv 1 -1 0\nv 1 1 0\nv -1 1 0\nf 1 2 3 4\n")
    var worker: Viewers.Model.ThumbnailWorker
    for 2
    {
        let image = expect worker.render(path, 320)
        Swag.require(image.width == 320 and image.height == 320)
        var holes = 0
        for y in 120 until 200
        {
            for x in 120 until 200 where image.pixelColor(x, y).a != 255
            {
                holes += 1
            }
        }

        Swag.require(holes == 0, Format.toString("% interior pixels lost coverage", holes))
    }
}

// The cold Khronos gallery renders models through the workspace worker and keeps going past
// a damaged scene encountered before the other files.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let folder = Path.combine(Testing.tempFilePath("scope-model-gallery-", ""), "khronos")
    expect Directory.create(folder, recurse: true)
    defer discard catch Directory.delete(unwrap Path.directoryName(folder), recurse: true)

    let fixtures = Path.combine(testSourceRoot(#curlocation), "../../../../../std/modules/prism/src/tests/fixtures/glb/khronos")
    let models   = expect Directory.enumerate(fixtures, {})
    Swag.require(models.count == 18)
    for ref model in models
    {
        let name  = unwrap Path.fileName(model.fullName)
        let bytes = expect File.readAllBytes(model.fullName)
        expect File.writeAllBytes(Path.combine(folder, name), bytes.toSlice())
    }

    expect File.writeAllText(Path.combine(folder, "00-broken.gltf"), "{")
    expect File.writeAllText(Path.combine(folder, "zz-triangle.obj"), "v -1 -1 0\nv 1 -1 0\nv 0 1 0\nf 1 2 3\n")

    var host: Testing.HeadlessHost
    host.setup(1440, 900)
    defer host.shutdown()
    let workspace = ViewerWorkspace.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let window    = workspace.primary
    window.onlineMovies = false
    window.onlineMusic  = false
    window.openExplorer(folder)
    let explorer = unwrap window.explorer
    explorer.setMode(.Names)
    completeExplorer(ref host, explorer)
    Swag.require(explorer.entries.count == models.count + 2)
    for ref entry in explorer.entries
    {
        let key = expect ThumbnailCache.key(entry.path, settings: ThumbnailSettings.cacheIdentity("", entry.path))
        Swag.require(not File.exists(key), entry.name.toString())
    }

    explorer.setMode(.Medium)
    window.applyLayout()
    explorer.requestPreview()

    let deadline = Time.monotonicMilliseconds() + 60_000
    while Time.monotonicMilliseconds() < deadline
    {
        host.pump()
        var pending = false
        for preview in explorer.previews where preview.started
        {
            pending = true
            break
        }

        if not pending
        {
            break
        }

        Threading.Thread.sleep(1_ms)
    }

    var rendered: u64
    for ref entry in explorer.entries
    {
        Swag.require(entry.attempted, entry.name.toString())
        let key    = expect ThumbnailCache.key(entry.path, settings: ThumbnailSettings.cacheIdentity("", entry.path))
        let cached = ThumbnailCache.read(key)
        if entry.name == "00-broken.gltf"
        {
            Swag.require(not entry.texture.isValid() and entry.previewFailure == .Error)
            Swag.require(cachedThumbnailFailure(ref cached) == .Error)
        }
        else if entry.texture.isValid()
        {
            Swag.require(entry.framing.contain and cached.isValid(), entry.name.toString())
            rendered += 1
        }
        else
        {
            Swag.require(entry.name != "zz-triangle.obj", "the gallery did not recover after the damaged model")
        }
    }

    Swag.require(rendered >= models.count, Format.toString("only % model thumbnails rendered", rendered))
}

// Explorer's dispatcher renders the placed geometry of both built-in scene formats.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let obj = Testing.tempFilePath("scope-model-thumbnail-", ".obj")
    defer discard catch File.delete(obj)
    discard expect File.writeAllText(obj, "v -1 -1 0\nv 1 -1 0\nv 0 1 0\nf 1 2 3\n")
    let reversed = Testing.tempFilePath("scope-model-thumbnail-back-", ".obj")
    defer discard catch File.delete(reversed)
    discard expect File.writeAllText(reversed, "v -1 -1 0\nv 1 -1 0\nv 0 1 0\nf 3 2 1\n")
    let glb = scopeTestFixturePath("glb/scene.glb")

    var service: ThumbnailService
    for path in [glb, obj, reversed]
    {
        let image = expect service.render(path.toString())
        Swag.require(image.width == 320 and image.height == 320)
        Swag.require(image.pixelColor(0, 0).a == 0)

        var covered = 0
        for y in 80 until 240
        {
            for x in 80 until 240 where image.pixelColor(x, y).a > 0
            {
                covered += 1
            }
        }

        Swag.require(covered > 100, path.toString())
    }
}

// Two separated placements fit in the frame and an authored camera and light leave it identical.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const Scene            = """
                  {
                    "asset": {"version": "2.0"},
                    "scene": 0,
                    "scenes": [{"nodes": [%]}],
                    "nodes": [
                      {"mesh": 0, "translation": [-3, 0, 0]},
                      {"mesh": 0, "translation": [3, 0, 0]}%
                    ],
                    "meshes": [{"primitives": [{"attributes": {"POSITION": 0}, "material": 0}]}],
                    "materials": [{"pbrMetallicRoughness": {"metallicFactor": 0}}],
                    "accessors": [{"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3", "min": [-1, -1, 0], "max": [1, 1, 0]}],
                    "bufferViews": [{"buffer": 0, "byteLength": 36}],
                    "buffers": [{"byteLength": 36, "uri": "data:application/octet-stream;base64,AACAvwAAgL8AAAAAAACAPwAAgL8AAAAAAAAAAAAAgD8AAAAA"}]%
                  }
                  """
    const AuthoredNodes    = """
                          , {"camera": 0, "translation": [100, 0, 3]},
                          {"extensions": {"KHR_lights_punctual": {"light": 0}}}
                          """
    const AuthoredSettings = """
                             , "cameras": [{"type": "perspective", "perspective": {"yfov": 1, "znear": 0.1}}],
                             "extensionsUsed": ["KHR_lights_punctual"],
                             "extensions": {"KHR_lights_punctual": {"lights": [{"type": "directional", "color": [1, 0, 0], "intensity": 100}]}}
                             """
    let fileName = Testing.tempFilePath("scope-model-thumbnail-studio-", ".gltf")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, Format.toString(Scene, "0, 1", "", ""))

    var worker: Viewers.Model.ThumbnailWorker
    var service = ThumbnailService{models: ref worker}
    let image   = expect service.render(fileName)
    Swag.require(image.width == 320 and image.height == 320)
    Swag.require(ThumbnailFraming.fromImage(ref image).contain)
    var left, right: u32
    for y in 320
    {
        for x in 320 where image.pixelColor(x, y).a
        {
            Swag.require(x >= 16 and x < 304 and y >= 16 and y < 304)
            left  += x < 120 ? 1 : 0
            right += x > 200 ? 1 : 0
        }
    }

    Swag.require(left > 100 and right > 100)
    discard expect File.writeAllText(fileName, Format.toString(Scene, "0, 1, 2, 3", AuthoredNodes, AuthoredSettings))
    let authored = expect service.render(fileName)
    Swag.require(Slice.equals(image.pixels.toSlice(), authored.pixels.toSlice()))
}

// A translucent glTF material keeps its authored emission and straight alpha.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const Triangle = """
                     {
                       "asset": {"version": "2.0"},
                       "scene": 0,
                       "scenes": [{"nodes": [0]}],
                       "nodes": [{"mesh": 0}],
                       "meshes": [{"primitives": [{"attributes": {"POSITION": 0}, "material": 0}]}],
                       "materials": [{
                         "alphaMode": "BLEND",
                         "emissiveFactor": [1, 0, 0],
                         "pbrMetallicRoughness": {"baseColorFactor": [0, 0, 0, 0.5]}
                       }],
                       "accessors": [{"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3", "min": [-1, -1, 0], "max": [1, 1, 0]}],
                       "bufferViews": [{"buffer": 0, "byteLength": 36}],
                       "buffers": [{"byteLength": 36, "uri": "data:application/octet-stream;base64,AACAvwAAgL8AAAAAAACAPwAAgL8AAAAAAAAAAAAAgD8AAAAA"}]
                     }
                     """
    let fileName = Testing.tempFilePath("scope-alpha-model-thumbnail-", ".gltf")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, Triangle)

    var service: ThumbnailService
    let image = expect service.render(fileName)
    Swag.require(image.width == 320 and image.height == 320)
    let center = image.pixelColor(160, 160)
    Swag.require(center.a > 120 and center.a < 136)
    Swag.require(center.r > 180 and center.g < 100 and center.b < 100)
}

// Explorer displays diffuse color, independent opacity and the lighting change from a height map.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const Quad = """
                 mtllib assets/%.mtl
                 v -1 -1 0
                 v 1 -1 0
                 v 1 1 0
                 v -1 1 0
                 vt 0 0
                 vt 1 0
                 vt 1 1
                 vt 0 1
                 usemtl Paint
                 f 1/1 2/2 3/3 4/4
                 """
    let folder = Testing.tempFilePath("scope-obj-texture-", "")
    let assets = Path.combine(folder, "assets")
    expect Directory.create(assets, recurse: true)
    defer discard catch Directory.delete(folder, recurse: true)
    const Paint = "newmtl Paint\nd 0.75\nmap_Kd -clamp on paint.png\nmap_d -imfchan g -s 2 1 -o -0.5 0 -clamp on opacity.png\n"
    discard expect File.writeAllText(Path.combine(folder, "paint.obj"), Format.toString(Quad, "paint"))
    discard expect File.writeAllText(Path.combine(folder, "relief.obj"), Format.toString(Quad, "relief"))
    discard expect File.writeAllText(Path.combine(assets, "paint.mtl"), Paint)
    var reliefLibrary = String.from(Paint)
    reliefLibrary += "bump -bm 4 -clamp on height.png\n"
    discard expect File.writeAllText(Path.combine(assets, "relief.mtl"), reliefLibrary)

    // Pixel buffers start at the bottom, so the first row is blue and the upper row red.
    let pixels: [16] u8 = [0, 0, 255, 255, 0, 0, 255, 255, 255, 0, 0, 255, 255, 0, 0, 255]
    let paint = Image.create(2, 2, .RGBA8, pixels)
    expect paint.save(Path.combine(assets, "paint.png"))
    let opacity = Image.create(2, 1, .RGBA8, [255_u8, 0, 255, 255, 255, 192, 255, 255])
    let height  = Image.create(2, 1, .Gray8, [0_u8, 255])
    expect opacity.save(Path.combine(assets, "opacity.png"))
    expect height.save(Path.combine(assets, "height.png"))

    var host: Testing.HeadlessHost
    host.setup(640, 480)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(folder)
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    explorer.setMode(.Medium)
    window.applyLayout()
    explorer.requestPreview()
    for preview in explorer.previews where preview.started
    {
        preview.task.wait()
    }

    host.pump()
    var flat, relief: Color
    var found = 0
    for ref entry in explorer.entries where entry.name == "paint.obj" or entry.name == "relief.obj"
    {
        let texture = entry.texture
        Swag.require(texture.isValid() and texture.width == 320 and texture.height == 320)
        let rgba   = host.app.renderer.readTexturePixels(texture, .RGBA8)
        let image  = Image.create(texture.width, texture.height, .RGBA8, rgba.toSlice())
        let top    = image.pixelColor(205, 120)
        let bottom = image.pixelColor(205, 200)
        Swag.require(image.pixelColor(112, 160).a < 8)
        Swag.require(top.a >= 137 and top.a <= 150 and top.r > top.b)
        Swag.require(bottom.a >= 137 and bottom.a <= 150 and bottom.b > bottom.r)
        if entry.name == "paint.obj"
        {
            flat = top
        }
        else
        {
            relief = top
        }

        found += 1
    }

    Swag.require(found == 2 and flat.a == relief.a)
    Swag.require(Math.abs(cast(s32, flat.r) - relief.r) > 8)
}
