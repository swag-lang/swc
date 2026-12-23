#global private

using Core, Core.Math

func isNear(a, b: Vector4)->bool
    => Math.abs(a.x - b.x) < 1e-3 and
       Math.abs(a.y - b.y) < 1e-3 and
       Math.abs(a.z - b.z) < 1e-3 and
       Math.abs(a.w - b.w) < 1e-3

// Imports one triangle whose corners read the properties 0, 1 and 2 of the group 9. `texture` is
// stored as `3D/a.png`.
func loadColored(groups: string, texture: maybe *const Pixel.Image = null)->Scene fail
{
    var package: TestPackage
    let resources = Format.toString("%<object id=\"1\">%</object>", groups, ColoredMesh3mf)
    package.addPart("_rels/.rels", TestRelationships3mf)
    package.addPart("3D/main.model", modelPart3mf("requiredextensions=\"m\"", resources, "<item objectid=\"1\"/>"))
    if texture
    {
        var encoded = expect texture.encode("texture.png")
        package.addPart("3D/a.png", encoded.toArray().toSlice())
    }

    return try Scene.decode(package.finish().toSlice(), "part.3mf")
}

// A 2 by 2 image of one color.
func solidImage(color: Pixel.Color)->Pixel.Image
{
    var result = Pixel.Image.create(2, 2, .RGBA8)
    result.fill(color)
    return result
}

// Base materials give one dielectric material and one primitive each. A triangle without a
// property takes the one of its object, and an sRGB color becomes linear.
#test
{
    let resources = """<basematerials id="5"><base name="Red" displaycolor="#FF0000"/><base name="Glass" displaycolor="#8080807f"/><base name="Unused" displaycolor="#000000"/></basematerials>
                       <object id="1" pid="5" pindex="1"><mesh><vertices>
                         <vertex x="0" y="0" z="0"/><vertex x="1" y="0" z="0"/><vertex x="0" y="1" z="0"/>
                       </vertices><triangles>
                         <triangle v1="0" v2="1" v3="2"/><triangle v1="0" v2="1" v3="2" p1="0"/><triangle v1="2" v2="1" v3="0" pid="5" p1="1"/>
                       </triangles></mesh></object>"""
    let scene     = expect load3mf(modelPart3mf("", resources, "<item objectid=\"1\"/>"))
    Swag.require(scene.materials.count == 2 and scene.meshes[0].primitives.count == 2)
    let glass = scene.materials[scene.meshes[0].primitives[0].material]
    let red   = scene.materials[scene.meshes[0].primitives[1].material]
    Swag.require(glass.name == "Glass" and
                 glass.alphaMode == .Blend and
                 scene.meshes[0].primitives[0].triangleCount() == 2)
    Swag.require(isNear(glass.baseColor, {0.21586, 0.21586, 0.21586, 0.49804}))
    Swag.require(red.name == "Red" and red.alphaMode == .Opaque and red.metallic == 0)
    Swag.require(isNear(red.baseColor, {1, 0, 0, 1}))
}

// A color group gives one color per corner. Composite materials mix the colors of their base
// materials in proportion.
#test
{
    let colored = expect loadColored("<m:colorgroup id=\"9\"><m:color color=\"#ff0000\"/><m:color color=\"#00ff00\"/><m:color color=\"#0000ff10\"/></m:colorgroup>")
    let colors  = ref colored.meshes[0].primitives[0].colors
    Swag.require(colors.count == 3 and colored.materials.count == 1)
    Swag.require(isNear(colors[0], {1, 0, 0, 1}) and
                 isNear(colors[1], {0, 1, 0, 1}) and
                 isNear(colors[2], {0, 0, 1, 1}))

    let mixed = expect loadColored("""<basematerials id="5"><base name="r" displaycolor="#ff0000"/><base name="g" displaycolor="#00ff00"/></basematerials>
                                      <m:compositematerials id="9" matid="5" matindices="0 1">
                                        <m:composite values="0.25 0.75"/><m:composite values="0.5"/><m:composite values="0 0"/>
                                      </m:compositematerials>""")
    let mixes = ref mixed.meshes[0].primitives[0].colors
    Swag.require(isNear(mixes[0], {0.25, 0.75, 0, 1}) and
                 isNear(mixes[1], {1, 0, 0, 1}) and
                 isNear(mixes[2], {0.5, 0.5, 0, 1}))
}

const TextureGroup = """<m:texture2d id="6" path="/3D/a.png" contenttype="image/png" tilestyleu="mirror" tilestylev="clamp" filter="nearest"/>
                        <m:texture2dgroup id="7" texid="6"><m:tex2coord u="0" v="0"/><m:tex2coord u="1" v="0.25"/><m:tex2coord u="0" v="1"/></m:texture2dgroup>
                        <basematerials id="5"><base name="r" displaycolor="#ff0000"/></basematerials>"""

// A texture group gives texture coordinates from the top of the image, and its tiling and filter.
#test
{
    let image  = solidImage({r: 10, g: 20, b: 30, a: 255})
    var groups = String.from(TextureGroup)
    groups.replace("id=\"7\"", "id=\"9\"")
    let scene = expect loadColored(groups, ref image)
    let part  = ref scene.meshes[0].primitives[0]
    Swag.require(part.texCoords().count == 3 and part.colors.isEmpty())
    Swag.require(part.texCoords()[0].y == 1 and part.texCoords()[1].y == 0.75 and part.texCoords()[2].y == 0)
    Swag.require(scene.images.count == 1 and scene.images[0].width == 2)

    let reference = scene.materials[part.material].texture(.BaseColor)
    let sampler   = scene.samplerOf(reference)
    Swag.require(reference.isPresent() and scene.imageOf(reference) == 0)
    Swag.require(sampler.wrapS == .MirroredRepeat and
                 sampler.wrapT == .ClampToEdge and
                 sampler.magFilter == .Nearest)

    // A missing image fails, as does one of another type.
    requireError(try loadColored(groups), Errors.InvalidFormatError)
    groups.replace("image/png", "image/tiff")
    requireError(try loadColored(groups, ref image), Errors.UnsupportedFormatError)
}

// Returns a group that layers `pids`, whose corners read the last layer at 0, 1 and 0.
func layeredGroups(pids, methods: string)->String
{
    return Format.toString("""%<m:colorgroup id="8"><m:color color="#0000ff80"/><m:color color="#ffffff"/></m:colorgroup>
                              <m:multiproperties id="9" pids="%" blendmethods="%">
                                <m:multi pindices="0 0"/><m:multi pindices="0 1"/><m:multi pindices=""/>
                              </m:multiproperties>""", TextureGroup, pids, methods)
}

// Layers blend into vertex colors. An opaque texture hides the layers below it, a multiplied one
// is tinted by them, and one mixed through its transparency is a surface over them.
#test
{
    let opaque      = solidImage({r: 10, g: 20, b: 30, a: 255})
    let transparent = solidImage({r: 10, g: 20, b: 30, a: 100})

    let blended = expect loadColored(layeredGroups("5 8", ""))
    let share   = 128 / 255_f32
    Swag.require(isNear(blended.meshes[0].primitives[0].colors[0], {1 - share, 0, share, 1}))
    Swag.require(isNear(blended.meshes[0].primitives[0].colors[1], {1, 1, 1, 1}))

    let covered = expect loadColored(layeredGroups("5 7", ""), ref opaque)
    let cover   = covered.meshes[0].primitives[0]
    Swag.require(isNear(cover.colors[1], {1, 1, 1, 1}) and cover.texCoords()[1].y == 0.75)
    Swag.require(covered.textures.count == 1 and covered.ignoredExtensions.isEmpty())

    let tinted = expect loadColored(layeredGroups("5 7", "multiply"), ref transparent)
    let tint   = tinted.meshes[0].primitives[0]
    Swag.require(isNear(tint.colors[1], {1, 0, 0, 1}) and tint.texCoords()[1].y == 0.75)

    let covering = expect loadColored(layeredGroups("5 7", "mix"), ref transparent)
    let parts    = ref covering.meshes[0].primitives
    Swag.require(parts.count == 2 and covering.ignoredExtensions.isEmpty())
    Swag.require(isNear(parts[0].colors[1], {1, 0, 0, 1}) and parts[0].texCoords().count == 0)
    Swag.require(covering.materials[parts[0].material].alphaMode == .Opaque)
    Swag.require(isNear(parts[1].colors[1], {1, 1, 1, 1}) and parts[1].texCoords()[1].y == 0.75)
    Swag.require(covering.materials[parts[1].material].alphaMode == .Blend)
    Swag.require(parts[1].positions[1] == parts[0].positions[1])
}

// Colors over a texture are a surface with their alpha, and those that multiply apply to every surface
// below them. A second texture cannot multiply the first.
#test
{
    let transparent = solidImage({r: 10, g: 20, b: 30, a: 100})
    let groups      = """%<m:colorgroup id="8"><m:color color="#0000ff80"/><m:color color="#ff000080"/></m:colorgroup>
                         <m:colorgroup id="10"><m:color color="#ffff00"/></m:colorgroup>
                         <m:multiproperties id="9" pids="%" blendmethods="%">
                           <m:multi pindices="0 0 0 0"/><m:multi pindices="0 1 1 0"/><m:multi pindices=""/>
                         </m:multiproperties>"""
    let share       = 128 / 255_f32
    let scene       = expect loadColored(Format.toString(groups, TextureGroup, "5 7 8 10", "mix mix multiply"), ref transparent)
    let parts       = ref scene.meshes[0].primitives
    Swag.require(parts.count == 3 and scene.ignoredExtensions.isEmpty())
    Swag.require(isNear(parts[0].colors[1], {1, 0, 0, 1}))
    Swag.require(isNear(parts[1].colors[1], {1, 1, 0, 1}) and parts[1].texCoords()[1].y == 0.75)
    Swag.require(isNear(parts[2].colors[0], {0, 0, 0, share}) and isNear(parts[2].colors[1], {1, 0, 0, share}))
    Swag.require(parts[2].texCoords().count == 0)

    let lost = expect loadColored(Format.toString(groups, TextureGroup, "5 7 7 10", "mix multiply multiply"), ref transparent)
    Swag.require(lost.meshes[0].primitives.count == 2 and lost.ignoredExtensions.count == 1)
}

// A multiproperties list layers property groups. An image is none: only a group of coordinates over
// it says where it goes, so an official sample that lists the image itself is refused by name.
#test
{
    var error: Swag.Error
    discard catch loadColored(layeredGroups("5 6", "")) into error
    Swag.require(error.value() is Errors.InvalidFormatError)
    Swag.require(Utf8.indexOf(Errors.message(error.value()), "declares the resource 6 as texture but uses it as property group") != Swag.U64.Max)
}

// Property references outside their group, to a missing group, or in a circle fail.
#test
{
    for groups in ["",
                   "<m:colorgroup id=\"9\"><m:color color=\"#ff0000\"/><m:color color=\"#ff0000\"/></m:colorgroup>",
                   "<m:colorgroup id=\"9\"><m:color color=\"#ff00zz\"/></m:colorgroup>",
                   "<m:colorgroup id=\"9\"><m:color color=\"red\"/></m:colorgroup>",
                   "<m:colorgroup id=\"9\"/><m:colorgroup id=\"9\"/>",
                   "<m:multiproperties id=\"9\" pids=\"9\"><m:multi pindices=\"0\"/><m:multi pindices=\"0\"/><m:multi pindices=\"0\"/></m:multiproperties>",
                   "<m:multiproperties id=\"9\" pids=\"\"/>",
                   "<m:compositematerials id=\"9\" matid=\"9\" matindices=\"0\"/>",
                   "<m:texture2dgroup id=\"9\" texid=\"3\"><m:tex2coord u=\"0\" v=\"0\"/><m:tex2coord u=\"0\" v=\"0\"/><m:tex2coord u=\"0\" v=\"0\"/></m:texture2dgroup>"]
    {
        requireError(try loadColored(groups), Errors.InvalidFormatError)
    }
}
