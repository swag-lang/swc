#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

const Generators = #raw """
    //Maya ASCII 2024 scene
    currentUnit -l m;
    createNode transform -n "box";
    createNode mesh -n "boxShape" -p "box";
    createNode polyCube -n "boxSource";
        setAttr ".w" 2;
        setAttr ".h" 4;
        setAttr ".d" 6;
        setAttr ".sw" 2;
    createNode transform -n "sheet";
    createNode mesh -n "sheetShape" -p "sheet";
    createNode polyPlane -n "sheetSource";
        setAttr ".w" 8;
        setAttr ".h" 2;
        setAttr ".sw" 2;
        setAttr ".sh" 3;
        setAttr ".cuv" 0;
        setAttr ".ax" -type "double3" 0 0 1;
    connectAttr "boxSource.out" "boxShape.i";
    connectAttr "sheetSource.output" "sheetShape.inMesh";
    """

#test
{
    let scene = expect Scene.decode(Generators, "model.ma")
    Swag.require(scene.meshes.count == 2 and scene.triangleCount() == 32)
    let box = ref scene.meshes[0].primitives[0]
    Swag.require(box.triangleCount() == 20 and box.texCoords().count == 40)
    let bounds = box.bounds()
    Swag.require(bounds.min == Vector3{-1, -2, -3} and bounds.max == Vector3{1, 2, 3})
    Swag.require(box.normals[0] == Vector3.UnitZ)

    let sheet = ref scene.meshes[1].primitives[0]
    Swag.require(sheet.triangleCount() == 12 and sheet.texCoords().count == 0)
    Swag.require(sheet.normals[0].isEqualEpsilon(Vector3.UnitZ, 1e-5))
    let plane = sheet.bounds()
    Swag.require(plane.min.isEqualEpsilon({-4, -1, 0}, 1e-5))
    Swag.require(plane.max.isEqualEpsilon({4, 1, 0}, 1e-5))

    requireError(try Scene.decode(Generators, "model.ma", options: {maxIndices: 95}),
                 Errors.OverflowError)
}

const SkinnedCylinder = #raw """
    //Maya ASCII 2024 scene
    currentUnit -l m;
    createNode transform -n "cylinder";
    createNode mesh -n "visibleShape" -p "cylinder";
    createNode mesh -n "restShape" -p "cylinder";
        setAttr ".io" yes;
    createNode polyCylinder -n "constructor";
        setAttr ".radius" 2;
        setAttr ".height" 4;
        setAttr ".subdivisionsAxis" 4;
        setAttr ".subdivisionsCaps" 1;
        setAttr ".createUVs" 3;
    createNode joint -n "bone";
    createNode skinCluster -n "binding";
        setAttr ".pm[3]" -type "matrix" 1 0 0 0 0 1 0 0 0 0 1 0 0 0 0 1;
        setAttr ".wl[0].w[3]" 1;
    connectAttr "constructor.out" "restShape.i";
    connectAttr "restShape.worldMesh[0]" "binding.input[0].inputGeometry";
    connectAttr "binding.outputGeometry[0]" "visibleShape.inMesh";
    connectAttr "bone.worldMatrix[0]" "binding.matrix[3]";
    """

#test
{
    let scene = expect Scene.decode(SkinnedCylinder, "bound-cylinder.ma")
    requireCounts(scene, 3, 1, 0, 0, 16)
    Swag.require(scene.skins.count == 1 and scene.skins[0].joints.toSlice() == [2_u32, 1])

    let part = ref scene.meshes[0].primitives[0]
    Swag.require(part.positions[0].isEqualEpsilon({0, -2, -2}, 1e-5))
    Swag.require(part.positions[17] == part.positions[0])
    let set = ref part.influences[0]
    Swag.require(set.weights[0] == Vector4.UnitX and set.weights[17] == Vector4.UnitX)
    Swag.require(set.joints[0] == 0 and set.joints[17 * 4] == 0 and set.joints[4] == 1)
}
