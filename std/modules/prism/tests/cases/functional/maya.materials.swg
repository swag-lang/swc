#global #[Swag.StrictSafety]
#global private

using Core, Core.Math, Pixel

const Painted = #raw """
    //Maya ASCII 2024 scene
    currentUnit -l m;
    createNode transform -n "room";
    createNode mesh -n "floor" -p "room";
        setAttr ".vt[0:3]" 0 0 0 1 0 0 1 1 0 0 1 0;
        setAttr ".ed[0:4]" 0 1 0 1 2 0 2 0 1 2 3 0 3 0 0;
        setAttr ".uvst[0].uvsp[0:3]" -type "float2" 0 0 1 0 1 1 0 1;
        setAttr ".fc[0:1]" -type "polyFaces" f 3 0 1 2 mu 0 3 0 1 2 f 3 -3 3 4 mu 0 3 0 2 3;
        setAttr ".iog[0].og[7].gcl" -type "componentList" 1 "f[0]";
    createNode lambert -n "Paint";
        setAttr ".dc" 0.75;
    createNode standardSurface -n "Metal";
        setAttr ".base" 1;
        setAttr ".baseColor" -type "float3" 0.1 0.2 0.3;
        setAttr ".metalness" 0.9;
        setAttr ".specularRoughness" 0.15;
    createNode shadingEngine -n "PaintGroup";
    createNode shadingEngine -n "MetalGroup";
    createNode file -n "Image";
        setAttr ".ftn" -type "string" "pattern.png";
    createNode place2dTexture -n "Coordinates";
        setAttr ".re" -type "double2" 2 0.5;
        setAttr ".of" -type "double2" 0.25 0.125;
    connectAttr "Image.oc" "Paint.c";
    connectAttr "Coordinates.o" "Image.uv";
    connectAttr "Paint.oc" "PaintGroup.ss";
    connectAttr "Metal.oc" "MetalGroup.ss";
    connectAttr "floor.iog" "MetalGroup.dsm" -na;
    connectAttr "floor.iog[0].og[7]" "PaintGroup.dsm" -na;
    """

#test
{
    let folder = makeTestPath("maya-materials")
    expect Directory.create(folder)
    defer discard catch Directory.delete(folder, recurse: true)
    let texturePath = Path.combine(folder, "pattern.png")
    let bitmap      = Image.create(1, 1, .RGBA8, [16_u8, 120, 220, 255])
    expect bitmap.save(texturePath)

    let scene = expect Scene.decode(Painted, "floor.ma", folder)
    requireCounts(scene, 2, 1, 2, 1, 2)
    let mesh = ref scene.meshes[0]
    Swag.require(mesh.primitives.count == 2 and mesh.primitives[0].triangleCount() == 1)
    Swag.require(mesh.primitives[1].triangleCount() == 1)

    let paint = ref scene.materials[mesh.primitives[0].material]
    let metal = ref scene.materials[mesh.primitives[1].material]
    Swag.require(paint.name == "Paint" and paint.baseColor == Vector4{0.75, 0.75, 0.75, 1})
    Swag.require(paint.roughness == 1 and paint.specular.factor == 0)
    Swag.require(metal.name == "Metal" and metal.baseColor.isEqualEpsilon({0.1, 0.2, 0.3, 1}, 1e-5))
    Swag.require(metal.metallic == 0.9 and metal.roughness == 0.15)
    let texture = paint.texture(.BaseColor)
    Swag.require(texture.isPresent() and texture.transform.apply({0, 1}) == Vector2{0.25, 0.875})
    Swag.require(scene.images[scene.imageOf(texture)].pixelColor(0, 0).g == 120)

    let deferred = expect Scene.decode(Painted, "floor.ma", folder, {deferImageFiles: true})
    Swag.require(deferred.imageFiles.count == 1 and not deferred.images[0].isValid())
    Swag.require(Path.equals(deferred.imageFiles[0].path, texturePath))

    let bounded = expect Scene.decode(Painted, "floor.ma", folder, {maxInputBytes: Painted.count})
    Swag.require(bounded.images.isEmpty() and bounded.triangleCount() == 2)
}
