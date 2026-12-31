#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Three nodes called "x" and two chains ending in "b|x". Each `setAttr` moves the one node that
// its name resolves to, and does nothing when the name is ambiguous or unknown.
const Namesakes = #raw """
    //Maya ASCII 2024 scene
    currentUnit -l m -t film;
    createNode transform -n "a";
    createNode transform -n "b" -p "a";
    createNode transform -n "x" -p "a|b";
    createNode mesh -n "first" -p "a|b|x";
        setAttr ".vt[0:2]" 0 0 0 1 0 0 0 1 0;
        setAttr ".ed[0:2]" 0 1 0 1 2 0 2 0 0;
        setAttr ".fc[0]" -type "polyFaces" f 3 0 1 2;
    // One "b|x" so far.
    setAttr "b|x.ty" 1;
    createNode transform -n "c";
    createNode transform -n "b" -p "c";
    createNode transform -n "x" -p "c|b";
    createNode mesh -n "second" -p "c|b|x";
        setAttr ".vt[0:2]" 0 0 0 1 0 0 0 1 0;
        setAttr ".ed[0:2]" 0 1 0 1 2 0 2 0 0;
        setAttr ".fc[0]" -type "polyFaces" f 3 0 1 2;
    createNode transform -n "x";
    createNode mesh -n "third" -p "|x";
        setAttr ".vt[0:2]" 0 0 0 1 0 0 0 1 0;
        setAttr ".ed[0:2]" 0 1 0 1 2 0 2 0 0;
        setAttr ".fc[0]" -type "polyFaces" f 3 0 1 2;
    setAttr "x.tz" 9;
    setAttr "b|x.tz" 9;
    setAttr "d|b|x.tz" 9;
    setAttr "d|a|b|x.tz" 9;
    setAttr "a||x.tz" 9;
    setAttr "a|b|x.tx" 2;
    setAttr "c|b|x.tx" 3;
    setAttr "|x.tx" 4;
    """

#test
{
    let scene = expect Scene.decode(Namesakes, "namesakes.ma")
    Swag.require(scene.roots.count == 3)
    let first  = scene.nodes[scene.nodes[scene.roots[0]].children[0]].children[0]
    let second = scene.nodes[scene.nodes[scene.roots[1]].children[0]].children[0]
    let third  = scene.roots[2]
    let world  = scene.worldTransforms()
    Swag.require(world[first].transformPoint({}) == Vector3{2, 1, 0})
    Swag.require(world[second].transformPoint({}) == Vector3{3, 0, 0})
    Swag.require(world[third].transformPoint({}) == Vector3{4, 0, 0})
}

// The shape below "p|g" is also instanced below "q", and "p|g" itself below "r". The partial
// paths read before the instances are made also see them afterwards.
const InstancedSuffix = #raw """
    //Maya ASCII 2024 scene
    currentUnit -l m -t film;
    createNode transform -n "p";
    createNode transform -n "g" -p "p";
    createNode mesh -n "s" -p "p|g";
        setAttr ".vt[0:2]" 0 0 0 1 0 0 0 1 0;
        setAttr ".ed[0:2]" 0 1 0 1 2 0 2 0 0;
        setAttr ".fc[0]" -type "polyFaces" f 3 0 1 2;
    createNode transform -n "q";
        setAttr ".tx" 5;
    createNode transform -n "r";
    setAttr "p|g|s.v" yes;
    setAttr "p|g.ty" 1;
    parent -s -nc -r -add "|p|g|s" "q";
    parent -add "|p|g" "r";
    createNode lambert -n "Red";
    createNode lambert -n "Green";
    createNode shadingEngine -n "RedSG";
    createNode shadingEngine -n "GreenSG";
    connectAttr "Red.oc" "RedSG.ss";
    connectAttr "Green.oc" "GreenSG.ss";
    // A full path can go through a parent link to the source node.
    setAttr "|r|g.tz" 2;
    connectAttr "g|s.iog" "GreenSG.dsm" -na;
    connectAttr "q|s.iog" "RedSG.dsm" -na;
    """

#test
{
    let scene = expect Scene.decode(InstancedSuffix, "suffix.ma")
    Swag.require(scene.meshes.count == 2 and scene.materials.count == 2)
    let world = scene.worldTransforms()
    var placed, moved = 0_u32
    for ref node, index in scene.nodes
    {
        if node.mesh != NoMesh
        {
            placed += 1
            if world[index].transformPoint({}).x == 5
            {
                moved += 1
                Swag.require(world[index].transformPoint({}) == Vector3{5, 0, 0})
                Swag.require(scene.meshes[node.mesh].primitives[0].material == 0)
            }
            else
            {
                Swag.require(world[index].transformPoint({}) == Vector3{0, 1, 2})
                Swag.require(scene.meshes[node.mesh].primitives[0].material == NoMaterial)
            }
        }
    }

    Swag.require(placed == 3 and moved == 1)
}
