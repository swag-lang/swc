#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

const Mesh = "<library_geometries><geometry id=\"g\"><mesh><source id=\"p\"><float_array id=\"pa\">0 0 0 1 0 0 0 1 0</float_array><technique_common><accessor source=\"#pa\" count=\"3\" stride=\"3\"/></technique_common></source><source id=\"t\"><float_array id=\"ta\">0 0 1 0 0 1</float_array><technique_common><accessor source=\"#ta\" count=\"3\" stride=\"2\"/></technique_common></source><vertices id=\"v\"><input semantic=\"POSITION\" source=\"#p\"/></vertices><triangles material=\"skin\"><input semantic=\"VERTEX\" source=\"#v\" offset=\"0\"/><input semantic=\"TEXCOORD\" source=\"#t\" offset=\"0\" set=\"0\"/><input semantic=\"TEXCOORD\" source=\"#t\" offset=\"0\" set=\"3\"/><p>0 1 2</p></triangles></mesh></geometry></library_geometries>"

func joined(parts: string...)->String
{
    var result: #returntype
    for part in parts
    {
        result += part
    }

    return result
}

// Loads the material whose effect has the common profile `profile`, on a triangle with two sets.
func loadMaterial(profile: string, images: string = "", bind: string = "", directory: maybe string = null)->Scene fail
    => try Scene.decode(materialText(profile, images, bind), "scene.dae", directory)

func materialText(profile: string, images: string = "", bind: string = "")->String
    => Format.toString("<COLLADA>%<library_images>%</library_images><library_effects><effect id=\"e\"><profile_COMMON>%</profile_COMMON></effect></library_effects><library_materials><material id=\"m\" name=\"Paint\"><instance_effect url=\"#e\"/></material></library_materials><library_visual_scenes><visual_scene><node><instance_geometry url=\"#g\"><bind_material><technique_common><instance_material symbol=\"skin\" target=\"#m\">%</instance_material></technique_common></bind_material></instance_geometry></node></visual_scene></library_visual_scenes></COLLADA>", Mesh, images, profile, bind)

func technique(surface: string)->String => Format.toString("<technique sid=\"common\">%</technique>", surface)

func isNear(a, b: f32)->bool => Math.abs(a - b) < 1e-4

// The colors and the shininess of an effect become those of a scene material.
#test
{
    let scene = expect loadMaterial(technique("<phong><emission><color>0.1 0.2 0.3 1</color></emission><diffuse><color>0.5 0.6 0.7 1</color></diffuse><specular><color>0.2 0.3 0.4 1</color></specular><shininess><float>6</float></shininess><index_of_refraction><float>1.3</float></index_of_refraction></phong><extra><technique profile=\"GOOGLEEARTH\"><double_sided>1</double_sided></technique></extra>"))
    let paint = ref scene.materials[scene.meshes[0].primitives[0].material]
    Swag.require(paint.name == "Paint" and paint.baseColor == Vector4{0.5, 0.6, 0.7, 1} and paint.metallic == 0)
    Swag.require(paint.emissive == Vector3{0.1, 0.2, 0.3} and paint.specular.color == Vector3{0.2, 0.3, 0.4})
    Swag.require(isNear(paint.roughness * paint.roughness, 0.5) and
                 paint.ior == 1.3 and
                 paint.doubleSided and
                 paint.alphaMode == .Opaque)

    // Parameters stand for values, and a constant surface shows its emission alone.
    let flat = expect loadMaterial(joined("<newparam sid=\"glow\"><float4>1 0.5 0 1</float4></newparam>", technique("<constant><emission><param ref=\"glow\"/></emission></constant>").toString()))
    Swag.require(flat.materials[0].unlit and flat.materials[0].baseColor == Vector4{1, 0.5, 0, 1})
}

// Each opaque mode reads the opacity its own way, and a surface that would show nothing is opaque.
#test
{
    struct Case
    {
        mode:    string
        color:   string
        factor:  string
        opacity: f32
    }

    let cases = [Case{"", "0 0 0 0.25", "1", 0.25}, Case{" opaque=\"A_ONE\"", "1 1 1 0.5", "0.5", 0.25},
                 Case{" opaque=\"RGB_ZERO\"", "0.25 0.25 0.25 1", "1", 0.75}, Case{" opaque=\"RGB_ZERO\"", "0 0 0 1", "1", 1},
                 Case{" opaque=\"RGB_ZERO\"", "1 1 1 1", "1", 1}, Case{" opaque=\"RGB_ONE\"", "0.5 0.5 0.5 1", "1", 0.5},
                 Case{" opaque=\"A_ZERO\"", "0 0 0 0.25", "1", 0.75}, Case{"", "1 1 1 1", "0", 1}]
    for item in cases
    {
        let scene = expect loadMaterial(technique(Format.toString("<lambert><transparent%><color>%</color></transparent><transparency><float>%</float></transparency></lambert>", item.mode, item.color, item.factor)))
        let paint = ref scene.materials[0]
        Swag.require(isNear(paint.baseColor.w, item.opacity), item.color)
        Swag.require(paint.alphaMode == (item.opacity < 1 ? AlphaMode.Blend : AlphaMode.Opaque))
    }
}

// Textures go through a sampler and a surface to an image of the document or of its directory, and
// the instance binds their coordinates to a set of the mesh.
#test
{
    const Texels: [16] u8 = [10, 20, 30, 128, 10, 20, 30, 128, 10, 20, 30, 128, 10, 20, 30, 128]
    let image = Pixel.Image.create(2, 2, .RGBA8, Texels)
    let bytes = expect image.encode(".png")
    var hex: String
    for value in bytes.toArray()
    {
        hex += Format.toString("%{X02}", value)
    }

    const Parameters = "<newparam sid=\"surf\"><surface type=\"2D\"><init_from>i</init_from></surface></newparam><newparam sid=\"samp\"><sampler2D><source>surf</source><wrap_s>CLAMP</wrap_s><wrap_t>MIRROR</wrap_t></sampler2D></newparam>"
    const Surface    = "<phong><diffuse><texture texture=\"samp\" texcoord=\"UVMap\"><extra><technique profile=\"MAYA\"><repeatU>2</repeatU><repeatV>4</repeatV><offsetU>0.25</offsetU><offsetV>0.5</offsetV></technique></extra></texture></diffuse><transparent opaque=\"A_ONE\"><texture texture=\"samp\" texcoord=\"UVMap\"/></transparent></phong>"
    const Bind       = "<bind_vertex_input semantic=\"UVMap\" input_semantic=\"TEXCOORD\" input_set=\"3\"/>"
    let profile = joined(Parameters, technique(Surface).toString())
    let folder  = CookDirectory.create("prism-collada-textures")
    expect File.writeAllBytes(folder.file("a b.png"), bytes)
    for embedded in [true, false]
    {
        let source = embedded ? Format.toString("<image id=\"i\"><data>%</data></image>", hex) : String.from("<image id=\"i\"><init_from>file:///C:/old/A%20b.png</init_from></image>")
        let scene  = expect loadMaterial(profile, source, Bind, folder.path)
        let paint  = ref scene.materials[0]
        let base   = paint.texture(.BaseColor)
        Swag.require(base.isPresent() and
                     base.texCoord == 1 and
                     paint.alphaMode == .Blend and
                     paint.baseColor == Vector4{1, 1, 1, 1})
        Swag.require(base.transform.scale == Vector2{2, 4} and base.transform.offset == Vector2{0.25, -3.5})
        let sampler = scene.samplerOf(base)
        Swag.require(sampler.wrapS == .ClampToEdge and sampler.wrapT == .MirroredRepeat)
        Swag.require(scene.images[scene.imageOf(base)].pixelColor(0, 0) == Pixel.Color.fromArgb(128, 10, 20, 30))
    }

    // Without the directory, the material keeps its colors.
    let lost = expect loadMaterial(profile, "<image id=\"i\"><init_from>a%20b.png</init_from></image>", Bind)
    Swag.require(lost.materials[0].textureMask() == 0 and lost.materials[0].alphaMode == .Opaque)
}

// Faces without a symbol show the material of the instance when it binds a single one.
#test
{
    var text = materialText(technique("<lambert><diffuse><color>1 0 0 1</color></diffuse></lambert>"))
    text.replace("<triangles material=\"skin\">", "<triangles>")
    let scene = expect Scene.decode(text, "scene.dae")
    Swag.require(scene.materials.count == 1 and scene.meshes[0].primitives[0].material == 0)
}

const PackagedImage   = "<image id=\"i\"><init_from>../textures/a%20b.png</init_from></image>"
const PackagedProfile = "<newparam sid=\"surf\"><surface type=\"2D\"><init_from>i</init_from></surface></newparam><newparam sid=\"samp\"><sampler2D><source>surf</source></sampler2D></newparam><technique sid=\"common\"><phong><diffuse><texture texture=\"samp\" texcoord=\"UVMap\"/></diffuse><transparent opaque=\"RGB_ONE\"><texture texture=\"samp\" texcoord=\"UVMap\"/></transparent></phong></technique>"

// A package holding a document, an image beside it and, unless it is empty, a manifest.
func packageOf(manifest: string, deflate: bool = false)->Array!{u8}
{
    let image = Pixel.Image.create(1, 1, .RGB8, [40_u8, 40, 40])
    let bytes = (expect image.encode(".png")).toArray()
    var package: TestPackage
    package.addPart("textures/A b.png", bytes.toSlice())
    package.addPart("models/scene one.dae", materialText(PackagedProfile, PackagedImage), deflate)
    if manifest.count
    {
        package.addPart("manifest.xml", manifest, deflate)
    }

    return package.finish()
}

func requirePackageFailure!{T}(bytes: Array!{u8}, reason: string, location = #callerlocation)
{
    var error: Swag.Error
    discard catch Scene.decode(bytes.toSlice(), "scene.zae") into error
    Swag.require(error.value() is T, reason, location)
    let message = Errors.message(error.value())
    Swag.require(Utf8.contains(message, reason), message, location)
}

// A package shows the document its manifest names, or its first one, with the textures it holds.
#test
{
    for manifest in ["<?xml version=\"1.0\"?><dae_root>./models/scene%20one.dae#scene</dae_root>",
                     "<dae_root xmlns=\"http://www.collada.org/2008/03/COLLADASchema\">\n models/scene&#x20;one.dae </dae_root>",
                     ""]
    {
        for deferred in [false, true]
        {
            let scene = expect Scene.decode(packageOf(manifest, deferred).toSlice(), "scene.zae", options: {deferImageFiles: deferred})
            let paint = ref scene.materials[0]
            let base  = paint.texture(.BaseColor)
            let cover = paint.texture(.Opacity)
            Swag.require(base.isPresent() and cover.isPresent() and scene.images.count == 2)
            Swag.require(scene.images[scene.imageOf(base)].pixelColor(0, 0) == Pixel.Color.fromArgb(255, 40, 40, 40))
            Swag.require(scene.imageFiles.count == (deferred ? 2 : 0))
        }
    }

    requirePackageFailure!{Errors.InvalidFormatError}(packageOf("<dae_root>other.dae</dae_root>"), "no document \"other.dae\"")
    requirePackageFailure!{Errors.InvalidFormatError}(packageOf("<dae_root>../../scene.dae#x"), "manifest.xml")
    requirePackageFailure!{Errors.InvalidFormatError}(packageOf("<root>models/scene%20one.dae</root>"), "no document \"\"")

    var empty, nested: TestPackage
    empty.addPart("readme.txt", "hello")
    requirePackageFailure!{Errors.InvalidFormatError}(empty.finish(), "no .dae document")
    nested.addPart("inner.zae", packageOf("").toSlice())
    nested.addPart("manifest.xml", "<dae_root>inner.zae</dae_root>")
    requirePackageFailure!{Errors.UnsupportedFormatError}(nested.finish(), "inner.zae")
}

// Wherever a package is damaged or cut, the import ends with a scene or a failure.
#test
{
    let bytes = packageOf("<dae_root>models/scene%20one.dae</dae_root>", deflate: true)
    for index in bytes.count
    {
        discard catch Scene.decode(bytes.toSlice()[until index], "scene.zae")
        for mask in [0xFF_u8, 0x01]
        {
            var damaged = bytes
            damaged[index] ^= mask
            discard catch Scene.decode(damaged.toSlice(), "scene.zae")
        }
    }
}
