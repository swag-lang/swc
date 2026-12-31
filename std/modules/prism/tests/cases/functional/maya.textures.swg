#global #[Swag.StrictSafety]
#global private

using Core, Core.Math, Pixel

// Two meshes of one material: the chooser links the floor to its second UV set only.
const Sampled = #raw """
    //Maya ASCII 2024 scene
    currentUnit -l m -a degree;
    createNode transform -n "room";
    createNode mesh -n "floor" -p "room";
        setAttr ".vt[0:2]" 0 0 0 1 0 0 1 1 0;
        setAttr ".ed[0:2]" 0 1 0 1 2 0 2 0 0;
        setAttr ".uvst[0].uvsp[0:2]" -type "float2" 0 0 1 0 1 1;
        setAttr ".uvst[1].uvsp[0:2]" -type "float2" 0.5 0.5 0.75 0.5 0.75 0.75;
        setAttr ".fc[0]" -type "polyFaces" f 3 0 1 2 mu 0 3 0 1 2 mu 1 3 0 1 2;
    createNode lambert -n "Paint";
        setAttr ".dc" 0.8;
    createNode aiStandardSurface -n "Arnold";
    createNode shadingEngine -n "PaintGroup";
    createNode shadingEngine -n "ArnoldGroup";
    createNode file -n "Color";
        setAttr ".ftn" -type "string" "pattern.png";
        setAttr ".cg" -type "float3" 0.5 1 0.25;
    createNode place2dTexture -n "Coordinates";
        setAttr ".re" -type "double2" 2 3;
        setAttr ".of" -type "double2" 0.1 0.2;
        setAttr ".r" 90;
        setAttr ".wu" no;
        setAttr ".mv" yes;
        setAttr ".c" -type "double2" 1 1;
    createNode uvChooser -n "uvChooser1";
    createNode file -n "Tiled";
        setAttr ".ftn" -type "string" "tile.<UDIM>.png";
        setAttr ".uvt" 3;
        setAttr ".cs" -type "string" "Raw";
    createNode ramp -n "Gradient";
    createNode file -n "Absent";
        setAttr ".ftn" -type "string" "absent.png";
    connectAttr "floor.uvst[1].uvsn" "uvChooser1.uvs[0]" -na;
    connectAttr "uvChooser1.ouv" "Coordinates.uv";
    connectAttr "Coordinates.o" "Color.uv";
    connectAttr "Color.oc" "Paint.c";
    connectAttr "Gradient.oc" "Paint.ic";
    connectAttr "Tiled.oc" "Arnold.base_color";
    connectAttr "Absent.oar" "Arnold.specular_roughness";
    connectAttr "Absent.oar" "Arnold.transmission";
    connectAttr "Paint.oc" "PaintGroup.ss";
    connectAttr "Arnold.oc" "ArnoldGroup.ss";
    connectAttr "floor.iog" "PaintGroup.dsm" -na;
    """

func hasNote(scene: *const Scene, note: string)->bool
{
    for ref known in scene.ignoredExtensions where known.toString() == note
    {
        return true
    }

    return false
}

#test
{
    let folder = makeTestPath("maya-textures")
    expect Directory.create(folder)
    defer discard catch Directory.delete(folder, recurse: true)
    let bitmap = Image.create(1, 1, .RGBA8, [16_u8, 120, 220, 255])
    expect bitmap.save(Path.combine(folder, "pattern.png"))
    expect bitmap.save(Path.combine(folder, "tile.1001.png"))

    let scene  = expect Scene.decode(Sampled, "sampled.ma", folder)
    let paint  = ref scene.materials[0]
    let arnold = ref scene.materials[1]
    Swag.require(paint.name == "Paint" and arnold.name == "Arnold")

    // The second set of the floor is read, turned about the center of the tile before the repeat.
    let color = paint.texture(.BaseColor)
    Swag.require(color.isPresent() and color.texCoord == 1)
    Swag.require(color.transform.apply({0.25, 0.25}).isEqualEpsilon({0.6, 0.05}, 1e-5))
    let sampler = scene.samplers[scene.textures[color.texture].sampler]
    Swag.require(sampler.wrapS == .ClampToEdge and sampler.wrapT == .MirroredRepeat)
    Swag.require(paint.baseColor.isEqualEpsilon({0.4, 0.8, 0.2, 1}, 1e-5))

    // A tiled image keeps its first tile.
    let tiled = arnold.texture(.BaseColor)
    Swag.require(tiled.isPresent() and tiled.texCoord == 0 and scene.imageOf(tiled) != NoImage)
    Swag.require(hasNote(ref scene, "Maya UDIM and UV tiles after the first"))
    Swag.require(hasNote(ref scene, "Maya color space Raw of texture Tiled"))
    Swag.require(hasNote(ref scene, "Maya shading graph into ic of shader Paint"))
    Swag.require(hasNote(ref scene, "Maya texture file absent.png missing or unreadable"))
    Swag.require(hasNote(ref scene, "Maya transmission input of shader Arnold"))
}
