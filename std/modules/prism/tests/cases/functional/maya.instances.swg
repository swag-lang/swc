#global private

using Core, Core.Math

const InstancedShape = #raw """
    //Maya ASCII 2024 scene
    currentUnit -l m -t film;
    createNode transform -n "First";
    createNode mesh -n "Shared" -p "First";
        setAttr ".vt[0:3]" 0 0 0 1 0 0 1 1 0 0 1 0;
        setAttr ".ed[0:3]" 0 1 0 1 2 0 2 3 0 3 0 0;
        setAttr ".fc[0]" -type "polyFaces" f 4 0 1 2 3;
        setAttr ".iog[1].og[5].gcl" -type "componentList" 1 "f[0]";
    createNode transform -n "Second";
        setAttr ".tx" 3;
    createNode transform -n "Third";
        setAttr ".tx" 6;
    parent -s -nc -r -add "|First|Shared" "Second";
    parent -shape -noConnections -relative -addObject "|Second|Shared" "Third";
    parent -shape -noConnections -relative -addObject "|First|Shared" "Second";
    createNode lambert -n "Red";
    createNode lambert -n "Green";
    createNode shadingEngine -n "RedSG";
    createNode shadingEngine -n "GreenSG";
    connectAttr "Red.oc" "RedSG.ss";
    connectAttr "Green.oc" "GreenSG.ss";
    connectAttr "|First|Shared.iog" "RedSG.dsm" -na;
    connectAttr "Second|Shared.iog[1].og[5]" "GreenSG.dsm" -na;
    connectAttr "Shared.iog[2]" "RedSG.dsm" -na;
    """

#test
{
    let scene = expect Scene.decode(InstancedShape, "shared.ma", options: {maxNodes: 6, maxInstances: 2, maxVertices: 8, maxIndices: 12})
    Swag.require(scene.nodes.count == 6 and scene.meshes.count == 2 and scene.materials.count == 2)
    Swag.require(scene.triangleCount() == 6)
    let first  = scene.nodes[scene.roots[0]].children[0]
    let second = scene.nodes[scene.roots[1]].children[0]
    let third  = scene.nodes[scene.roots[2]].children[0]
    let red    = scene.nodes[first].mesh
    let green  = scene.nodes[second].mesh
    Swag.require(red == scene.nodes[third].mesh and red != green)
    Swag.require(scene.meshes[red].primitives[0].material == 0)
    Swag.require(scene.meshes[green].primitives[0].material == 1)

    let world = scene.worldTransforms()
    Swag.require(world[first].transformPoint({}) == Vector3.Zero)
    Swag.require(world[second].transformPoint({}) == Vector3{3, 0, 0})
    Swag.require(world[third].transformPoint({}) == Vector3{6, 0, 0})
    requireError(try Scene.decode(InstancedShape, "shared.ma", options: {maxInstances: 1}), Errors.OverflowError)
    requireError(try Scene.decode(InstancedShape, "shared.ma", options: {maxNodes: 5}), Errors.OverflowError)
}

const InstancedBranch = #raw """
    //Maya ASCII 2024 scene
    currentUnit -l m -t film;
    createNode transform -n "First";
    createNode transform -n "Branch" -p "First";
        setAttr ".tx" 2;
    createNode transform -n "Second";
        setAttr ".ty" 7;
    parent -s -nc -r -add "|First|Branch" "Second";
    createNode mesh -n "Shared" -p "|Second|Branch";
        setAttr ".vt[0:2]" 0 0 0 1 0 0 0 1 0;
        setAttr ".ed[0:2]" 0 1 0 1 2 0 2 0 0;
        setAttr ".fc[0]" -type "polyFaces" f 3 0 1 2;
    createNode animCurveTL -n "BranchX";
        setAttr -s 2 ".ktv[0:1]" 1 200 25 400;
    connectAttr "BranchX.o" "|Second|Branch.tx";
    """

#test
{
    let scene = expect Scene.decode(InstancedBranch, "branch.ma", options: {maxVertices: 3, maxIndices: 3})
    Swag.require(scene.nodes.count == 6 and scene.meshes.count == 1 and scene.triangleCount() == 2)
    let first  = scene.nodes[scene.roots[0]].children[0]
    let second = scene.nodes[scene.roots[1]].children[0]
    let world  = scene.worldTransforms()
    Swag.require(world[first].transformPoint({}) == Vector3{2, 0, 0})
    Swag.require(world[second].transformPoint({}) == Vector3{2, 7, 0})
    Swag.require(scene.animations.count == 1 and scene.animations[0].channels.count == 2)
    var cycle = String.from(InstancedBranch)
    cycle += "parent -add \"First\" \"Branch\";"
    requireError(try Scene.decode(cycle, "cycle.ma"), Errors.InvalidFormatError)
}
