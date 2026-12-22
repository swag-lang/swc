#global private

using Core, Core.Math

func isNear(a, b: f32)->bool => Math.abs(a - b) < 1e-3

func isNear(a, b: Vector3)->bool => isNear(a.x, b.x) and isNear(a.y, b.y) and isNear(a.z, b.z)

// Imports a solid tetrahedron with legs of one meter, whose first face reads the property 1 of the
// group 9. The others read the property 0. `images` are stored as `3D/0.png`, `3D/1.png`, ...
func loadSolid(groups: string, images: [..] const Pixel.Image = [])->Scene fail
{
    var package: TestPackage
    let resources = Format.toString("""%<object id="1" pid="9" pindex="0"><mesh><vertices>
                                         <vertex x="0" y="0" z="0"/><vertex x="1" y="0" z="0"/><vertex x="0" y="1" z="0"/><vertex x="0" y="0" z="1"/>
                                       </vertices><triangles>
                                         <triangle v1="0" v2="2" v3="1" p1="1"/><triangle v1="0" v2="1" v3="3"/><triangle v1="0" v2="3" v3="2"/><triangle v1="1" v2="2" v3="3"/>
                                       </triangles></mesh></object>""", groups)
    package.addPart("_rels/.rels", TestRelationships3mf)
    package.addPart("3D/main.model", modelPart3mf("unit=\"meter\"", resources, "<item objectid=\"1\"/>"))
    for image, index in images
    {
        var encoded = expect image.encode("image.png")
        package.addPart(Format.toString("3D/%.png", index), encoded.toArray().toSlice())
    }

    return try Scene.decode(package.finish().toSlice(), "part.3mf")
}

const Bases = "<basematerials id=\"9\" displaypropertiesid=\"3\"><base name=\"Gold\" displaycolor=\"#FFFF00\"/><base name=\"\" displaycolor=\"#FF0000\"/></basematerials>"

// Metallic properties follow the order of the base materials, and can be declared after them.
// Official samples refer to them from a base material and give their elements an undeclared prefix.
#test
{
    const Metals = """<m:pbmetallicdisplayproperties id="3">
                        <m:pbmetallic name="Shiny" metallicness="1" roughness="0.25"/><ms:pbmetallic name="Dull" metallicness="0.5" roughness="7"/>
                      </m:pbmetallicdisplayproperties>"""
    let single = "<basematerials id=\"9\"><base name=\"Gold\" displaycolor=\"#FFFF00\" displaypropertiesid=\"3\"/><base name=\"Red\" displaycolor=\"#FF0000\"/></basematerials>"
    for groups in [Bases, single]
    {
        let scene = expect loadSolid(Format.toString("% %", groups, Metals))
        let parts = ref scene.meshes[0].primitives
        let gold  = ref scene.materials[parts[1].material]
        let red   = ref scene.materials[parts[0].material]
        Swag.require(scene.materials.count == 2 and scene.ignoredExtensions.isEmpty())
        Swag.require(gold.name == "Gold" and
                     gold.metallic == 1 and
                     gold.roughness == 0.25 and
                     gold.baseColor == Vector4{1, 1, 0, 1})
        Swag.require(red.baseColor == Vector4{1, 0, 0, 1})
        Swag.require(groups == single ? red.metallic == 0 and red.roughness == 1 : red.name == "Dull" and red.metallic == 0.5 and red.roughness == 1)
    }
}

// A reflectance becomes the specular color that gives it, and a glossiness its complement.
#test
{
    let scene = expect loadSolid(Format.toString("""%<m:pbspeculardisplayproperties id="3">
                                                       <m:pbspecular name="Lacquer" specularcolor="#FF0000" glossiness="0.75"/><m:pbspecular name="Plain"/>
                                                     </m:pbspeculardisplayproperties>""", Bases))
    let shiny = ref scene.materials[scene.meshes[0].primitives[1].material]
    let plain = ref scene.materials[scene.meshes[0].primitives[0].material]
    Swag.require(shiny.metallic == 0 and shiny.roughness == 0.25 and isNear(shiny.specular.color, {25, 0, 0}))

    // The default reflectance is that of a dielectric.
    Swag.require(plain.roughness == 1 and Math.abs(plain.specular.color.x - 1) < 0.02)
}

// A translucent material transmits light, which fades by its attenuation over the thickness of the
// solid, four times its volume over its area.
#test
{
    let scene    = expect loadSolid(Format.toString("""%<m:translucentdisplayproperties id="3">
                                                         <m:translucent name="Resin" attenuation="1 2 4" refractiveindex="1.4 1.5 1.6" roughness="0.1"/>
                                                         <m:translucent name="Clear" attenuation="0 0 0" refractiveindex="1 1 1"/>
                                                       </m:translucentdisplayproperties>""", Bases))
    let resin    = ref scene.materials[scene.meshes[0].primitives[1].material]
    let clear    = ref scene.materials[scene.meshes[0].primitives[0].material]
    let area     = 1.5 + Math.sqrt(3.0_f32) / 2
    let distance = resin.volume.attenuationDistance
    let color    = resin.volume.attenuationColor
    Swag.require(resin.transmission == 1 and
                 resin.roughness == 0.1 and
                 resin.baseColor == Vector4{1, 1, 1, 1} and
                 resin.alphaMode == .Opaque)
    Swag.require(isNear(resin.volume.thickness, 4.0 / 6 / area) and
                 resin.ior == 1.5 and
                 isNear(resin.dispersion, 8))
    Swag.require(isNear({Math.pow(color.x, 1 / distance), Math.pow(color.y, 1 / distance), Math.pow(color.z, 1 / distance)}, {0.36788, 0.13534, 0.01832}))
    Swag.require(clear.name == "Clear" and
                 clear.volume.attenuationDistance == Swag.F32.Inf and
                 clear.ior == 1 and
                 clear.dispersion == 0)
}

// Members with display properties do not form gradients: each color of a group gives a material. A
// reference that names no such properties is recorded, and the colors draw as usual.
#test
{
    const Colors = "<m:colorgroup id=\"9\" displaypropertiesid=\"3\"><m:color color=\"#ff0000\"/><m:color color=\"#00ff0010\"/></m:colorgroup>"
    let metals = expect loadSolid(Format.toString("%<m:pbmetallicdisplayproperties id=\"3\"><m:pbmetallic metallicness=\"1\"/><m:pbmetallic metallicness=\"1\"/></m:pbmetallicdisplayproperties>", Colors))
    let green  = ref metals.materials[metals.meshes[0].primitives[0].material]
    Swag.require(metals.materials.count == 2 and green.baseColor == Vector4{0, 1, 0, 1} and green.metallic == 1)
    Swag.require(metals.meshes[0].primitives[0].colors.isEmpty())

    let lost = expect loadSolid(Colors)
    Swag.require(lost.materials.count == 1 and
                 lost.meshes[0].primitives[0].colors.count == 12 and
                 lost.ignoredExtensions.count == 1)
}

const Coordinates = """<m:texture2d id="20" path="/3D/0.png" contenttype="image/png" tilestyleu="clamp"/><m:texture2d id="21" path="/3D/1.png" contenttype="image/png"/>
                       <m:texture2d id="22" path="/3D/2.png" contenttype="image/png"/>
                       <m:texture2dgroup id="9" texid="20" displaypropertiesid="3"><m:tex2coord u="0" v="0"/><m:tex2coord u="1" v="0"/></m:texture2dgroup>"""

func solid(color: Pixel.Color)->Pixel.Image
{
    var result = Pixel.Image.create(2, 2, .RGBA8)
    result.fill(color)
    return result
}

// Textured properties read their images with the coordinates and the tiling of the base image.
// Metalness and roughness share one image, from their red channels, or from those of a single one.
#test
{
    let images = [solid({r: 200, g: 100, b: 50, a: 255}), solid({r: 10, g: 20, b: 30, a: 40}), solid({r: 60, g: 70, b: 80, a: 90})]
    let apart  = expect loadSolid(Format.toString("%<m:pbmetallictexturedisplayproperties id=\"3\" name=\"Worn\" metallictextureid=\"21\" roughnesstextureid=\"22\" basecolorfactor=\"#FF0000\" roughnessfactor=\"0.5\"/>", Coordinates), images)
    let worn   = ref apart.materials[apart.meshes[0].primitives[0].material]
    let packed = apart.images[apart.imageOf(worn.texture(.MetallicRoughness))].pixelColor(0, 0)
    Swag.require(worn.name == "Worn" and
                 worn.metallic == 1 and
                 worn.roughness == 0.5 and
                 worn.baseColor == Vector4{1, 0, 0, 1})
    Swag.require(packed.g == 60 and packed.b == 10 and apart.images.count == 2)
    Swag.require(apart.samplerOf(worn.texture(.MetallicRoughness)).wrapS == .ClampToEdge)

    let shared = expect loadSolid(Format.toString("%<m:pbmetallictexturedisplayproperties id=\"3\" metallictextureid=\"21\" roughnesstextureid=\"21\"/>", Coordinates), images)
    let both   = shared.images[shared.imageOf(shared.materials[shared.meshes[0].primitives[0].material].texture(.MetallicRoughness))].pixelColor(0, 0)
    Swag.require(both.g == 10 and both.b == 20)

    // A glossiness gives a roughness, from the alpha channel of the image of the reflectance here.
    let glossy   = expect loadSolid(Format.toString("%<m:pbspeculartexturedisplayproperties id=\"3\" speculartextureid=\"22\" glossinesstextureid=\"22\" glossinessfactor=\"0.5\"/>", Coordinates), images)
    let material = ref glossy.materials[glossy.meshes[0].primitives[0].material]
    let rough    = glossy.images[glossy.imageOf(material.texture(.MetallicRoughness))].pixelColor(0, 0).g
    Swag.require(material.metallic == 0 and
                 material.roughness == 1 and
                 isNear(material.specular.color, {25, 25, 25}))
    Swag.require(rough == 210 and glossy.images[glossy.imageOf(material.texture(.SpecularColor))].pixelColor(0, 0).g == 70)
}

// Layers draw with the display properties of the first one. Those over a translucent layer cover it
// like paint, which is recorded.
#test
{
    let layers = """<m:colorgroup id="8"><m:color color="#0000ff80"/></m:colorgroup><m:multiproperties id="9" pids="%"><m:multi pindices="0 0"/><m:multi pindices="1 0"/></m:multiproperties>"""
    var bases  = String.from(Bases)
    bases.replace("id=\"9\"", "id=\"7\"")
    let metal = "<m:pbmetallicdisplayproperties id=\"3\"><m:pbmetallic name=\"A\" metallicness=\"1\" roughness=\"0.5\"/><m:pbmetallic name=\"B\" metallicness=\"0\" roughness=\"1\"/></m:pbmetallicdisplayproperties>"
    let glass = "<m:translucentdisplayproperties id=\"3\"><m:translucent attenuation=\"1 1 1\"/><m:translucent attenuation=\"1 1 1\"/></m:translucentdisplayproperties>"

    let coated = expect loadSolid(Format.toString("% % %", bases, metal, Format.toString(layers, "7 8")))
    let first  = ref coated.meshes[0].primitives[1]
    Swag.require(coated.materials[first.material].metallic == 1 and coated.materials[first.material].roughness == 0.5)
    Swag.require(first.colors.count == first.positions.count and
                 first.colors[0].z > 0.4 and
                 coated.ignoredExtensions.isEmpty())

    let clear = expect loadSolid(Format.toString("% % %", bases, glass, Format.toString(layers, "7")))
    Swag.require(clear.materials[clear.meshes[0].primitives[0].material].transmission == 1 and clear.meshes[0].primitives[0].colors.isEmpty())

    let painted = expect loadSolid(Format.toString("% % %", bases, glass, Format.toString(layers, "7 8")))
    Swag.require(painted.materials[painted.meshes[0].primitives[0].material].transmission == 0 and painted.ignoredExtensions.count == 1)
}
