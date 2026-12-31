#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// A square of two triangles drawn through the history `groupParts -> tweak -> blendShape ->
// skinCluster`. The first target has an in-between at half its weight and a mask, the second one is
// a connected mesh. An animation curve drives the first weight.
const FaceRig = #raw """
//Maya ASCII 2024 scene
requires maya "2024";
currentUnit -l centimeter -a degree -t film;
createNode transform -n "model";
createNode mesh -n "faceShape" -p "model";
    setAttr ".iog[0].og[0].gcl" -type "componentList" 1 "f[0]";
    setAttr ".iog[0].og[1].gcl" -type "componentList" 1 "f[1]";
createNode mesh -n "restShape" -p "model";
    setAttr ".io" yes;
    setAttr ".vt[0:3]" 0 0 0 100 0 0 100 100 0 0 100 0;
    setAttr ".ed[0:4]" 0 1 1 1 2 1 2 0 1 2 3 1 3 0 1;
    setAttr ".fc[0:1]" -type "polyFaces" f 3 0 1 2 f 3 -3 3 4;
createNode mesh -n "frownShape" -p "model";
    setAttr ".io" yes;
    setAttr ".vt[0:3]" 0 0 0 100 0 0 100 100 0 0 100 100;
    setAttr ".ed[0:4]" 0 1 1 1 2 1 2 0 1 2 3 1 3 0 1;
    setAttr ".fc[0:1]" -type "polyFaces" f 3 0 1 2 f 3 -3 3 4;
createNode joint -n "bone";
createNode groupParts -n "components";
createNode tweak -n "tweaks";
createNode blendShape -n "shapes";
    addAttr -ci true -h true -sn "aal" -ln "attributeAliasList" -dt "attributeAlias";
    setAttr -s 2 ".w";
    setAttr ".w[0]" 0.75;
    setAttr ".w[1]" 0.5;
    setAttr ".it[0].bw[2]" 0.5;
    setAttr ".it[0].itg[0].iti[6000].ipt" -type "pointArray" 2 0 0 100 1 0 0 200 1;
    setAttr ".it[0].itg[0].iti[6000].ict" -type "componentList" 1 "vtx[1:2]";
    setAttr ".inputTarget[0].inputTargetGroup[0].inputTargetItem[5500].inputPointsTarget" -type "pointArray" 2
         0 0 80 1 0 0 80 1;
    setAttr ".inputTarget[0].inputTargetGroup[0].inputTargetItem[5500].inputComponentsTarget" -type "componentList"
         2 "vtx[1]" "vtx[2]";
    setAttr ".aal" -type "attributeAlias" {"smile","weight[0]","frown","weight[1]"} ;
createNode skinCluster -n "binding";
    setAttr ".pm[0]" -type "matrix" 1 0 0 0 0 1 0 0 0 0 1 0 0 0 0 1;
    setAttr ".wl[0:3].w[0]" 1 1 1 1;
createNode animCurveTU -n "smileCurve";
    setAttr ".tan" 2;
    setAttr -s 2 ".ktv[0:1]" 1 0 25 1;
createNode lambert -n "red";
createNode lambert -n "blue";
createNode shadingEngine -n "redGroup";
createNode shadingEngine -n "blueGroup";
connectAttr "red.outColor" "redGroup.surfaceShader";
connectAttr "blue.outColor" "blueGroup.surfaceShader";
connectAttr "faceShape.iog.og[0]" "redGroup.dagSetMembers[0]";
connectAttr "faceShape.iog.og[1]" "blueGroup.dagSetMembers[0]";
connectAttr "restShape.worldMesh[0]" "components.inputGeometry";
connectAttr "components.outputGeometry" "tweaks.input[0].inputGeometry";
connectAttr "tweaks.outputGeometry[0]" "shapes.input[0].inputGeometry";
connectAttr "frownShape.worldMesh[0]" "shapes.inputTarget[0].inputTargetGroup[1].inputTargetItem[6000].inputGeomTarget";
connectAttr "smileCurve.output" "shapes.weight[0]";
connectAttr "shapes.outputGeometry[0]" "binding.input[0].inputGeometry";
connectAttr "binding.outputGeometry[0]" "faceShape.inMesh";
connectAttr "bone.worldMatrix[0]" "binding.matrix[0]";
"""

func hasNote(scene: *const Scene, note: string)->bool
{
    for known in scene.ignoredExtensions where deref known == note
    {
        return true
    }

    return false
}

// Each primitive vertex at `rest` takes the offset the target gives its source vertex.
func requireOffset(part: *const Primitive, target: u32, rest, offset: Vector3)
{
    var found = false
    for position, index in part.positions where deref position == rest
    {
        found = true
        Swag.require(part.targets[target].positions[index].isEqualEpsilon(offset, 1e-5))
    }

    Swag.require(found)
}

#test
{
    let scene = expect Scene.decode(FaceRig, "face.ma")
    Swag.require(scene.ignoredExtensions.isEmpty())
    Swag.require(scene.meshes.count == 1 and scene.skins.count == 1)
    let mesh = ref scene.meshes[0]
    Swag.require(mesh.primitives.count == 2 and mesh.targetCount() == 3)

    // In-between, full shape and connected shape, at weights 0.75 and 0.5.
    Swag.require(mesh.weights.toSlice() == [0.5_f32, 0.5, 0.5])
    let node = scene.animations[0].channels[0].target
    Swag.require(scene.nodes[node].skin == 0)

    let lower = ref mesh.primitives[0]
    requireOffset(lower, 0, {1, 0, 0}, {0, 0, 0.8})
    requireOffset(lower, 1, {1, 0, 0}, {0, 0, 1})
    requireOffset(lower, 0, {1, 1, 0}, {0, 0, 0.4})
    requireOffset(lower, 1, {1, 1, 0}, {0, 0, 1})
    requireOffset(lower, 2, {1, 1, 0}, {})
    let upper = ref mesh.primitives[1]
    requireOffset(upper, 1, {1, 1, 0}, {0, 0, 1})
    requireOffset(upper, 2, {0, 1, 0}, {0, 0, 1})
    Swag.require(upper.influences.count == 1 and upper.targets[0].positions.count == upper.positions.count)

    // The curve plays the first weight, with a key where it passes the in-between.
    Swag.require(scene.animations.count == 1 and scene.animations[0].channels.count == 1)
    Swag.require(scene.animations[0].channels[0].path == .Weights)
    let sampler = ref scene.animations[0].samplers[0]
    Swag.require(sampler.components == 3 and sampler.times.count == 3)
    Swag.require(Math.abs(sampler.times[1] - 0.5) < 1e-4 and Math.abs(sampler.times[2] - 1) < 1e-4)

    // Each key holds the in-between, the full shape and the connected shape.
    let expected = [0_f32, 0, 0.5, 1, 0, 0.5, 0, 1, 0.5]
    Swag.require(sampler.values.count == 9)
    for value, index in sampler.values
    {
        Swag.require(Math.abs(value - expected[index]) < 1e-4)
    }
}

// A shape applied after the skin cluster moves posed vertices, which morph targets cannot do.
#test
{
    var text = String.from(FaceRig)
    text.replace("connectAttr \"tweaks.outputGeometry[0]\" \"shapes.input[0].inputGeometry\";",
                 "connectAttr \"tweaks.outputGeometry[0]\" \"binding.input[0].inputGeometry\";")
    text.replace("connectAttr \"shapes.outputGeometry[0]\" \"binding.input[0].inputGeometry\";",
                 "connectAttr \"binding.outputGeometry[0]\" \"shapes.input[0].inputGeometry\";")
    text.replace("connectAttr \"binding.outputGeometry[0]\" \"faceShape.inMesh\";",
                 "connectAttr \"shapes.outputGeometry[0]\" \"faceShape.inMesh\";")

    let scene = expect Scene.decode(text.toString(), "downstream.ma")
    Swag.require(hasNote(ref scene, "Maya blend shape shapes after the skin cluster on mesh faceShape"))
    Swag.require(scene.skins.count == 1 and scene.meshes[0].targetCount() == 0)
}

// A deformer the import does not apply names the mesh and keeps the skin and the shapes around it.
#test
{
    var text = String.from(FaceRig)
    text.replace("connectAttr \"binding.outputGeometry[0]\" \"faceShape.inMesh\";",
                 "connectAttr \"binding.outputGeometry[0]\" \"lattice.input[0].inputGeometry\";")
    text += "connectAttr \"lattice.outputGeometry[0]\" \"faceShape.inMesh\";\n"

    let scene = expect Scene.decode(text.toString(), "lattice.ma")
    Swag.require(hasNote(ref scene, "Maya unsupported deformer lattice on mesh faceShape"))
    Swag.require(scene.skins.count == 1 and scene.meshes[0].targetCount() == 3)
}

// Blend shapes need no skin, and a target's points must match its component list.
#test
{
    var text = String.from(FaceRig)
    text.replace("connectAttr \"binding.outputGeometry[0]\" \"faceShape.inMesh\";",
                 "connectAttr \"shapes.outputGeometry[0]\" \"faceShape.inMesh\";")
    let scene = expect Scene.decode(text.toString(), "unskinned.ma")
    Swag.require(scene.skins.isEmpty() and scene.meshes[0].targetCount() == 3)

    text.replace("\"vtx[1:2]\"", "\"vtx[1]\"")
    requireError(try Scene.decode(text.toString(), "short.ma"), Errors.InvalidFormatError)
}
