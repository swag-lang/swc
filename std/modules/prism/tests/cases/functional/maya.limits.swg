#global #[Swag.StrictSafety]
#global private

using Core, Core.Math, Pixel

// Every node of a file sits under one ancestor with a long name. Storing the path of each node
// would take that name once per node, hundreds of megabytes for this small file.
#test
{
    var name: String
    for _ in 64 * 1024
    {
        name += "n"
    }

    var text: String
    text += "//Maya ASCII 2024 scene\ncurrentUnit -l m;\n"
    text += Format.toString("createNode transform -n \"%\";\n", name)
    text += Format.toString("createNode transform -n \"persp\" -p \"%\";\n", name)
    for index in 4000
    {
        text += Format.toString("createNode transform -n \"child%\" -p \"|%\";\n", index, name)
    }

    text += "createNode mesh -n \"shape\" -p \"child3999\";\n"
    text += "    setAttr \".vt[0:2]\" 0 0 0 1 0 0 0 1 0;\n"
    text += "    setAttr \".ed[0:2]\" 0 1 0 1 2 0 2 0 0;\n"
    text += "    setAttr \".fc[0]\" -type \"polyFaces\" f 3 0 1 2;\n"
    text += Format.toString("createNode transform -n \"leaf\" -p \"|%|child3999\";\n", name)

    let scene = expect Scene.decode(text.toString(), "long.ma")
    Swag.require(scene.triangleCount() == 1 and scene.nodes.count == 3)

    text += "createNode transform -n \"child7\" -p \"persp\";\n"
    text += Format.toString("createNode transform -n \"child7\" -p \"|%\";\n", name)
    requireError(try Scene.decode(text.toString(), "twice.ma"), Errors.InvalidFormatError)
}

// A skinned source quad drawn by `meshes` visible shapes, through a cluster with `joints` joints.
func sharedSkin(meshes, joints: u64)->String
{
    var text: String
    text += "//Maya ASCII 2024 scene\ncurrentUnit -l m;\n"
    text += "createNode transform -n \"model\";\n"
    text += "createNode mesh -n \"rest\" -p \"model\";\n"
    text += "    setAttr \".io\" yes;\n"
    text += "    setAttr \".vt[0:3]\" 0 0 0 1 0 0 1 1 0 0 1 0;\n"
    text += "    setAttr \".ed[0:3]\" 0 1 1 1 2 1 2 3 1 3 0 1;\n"
    text += "    setAttr \".fc[0]\" -type \"polyFaces\" f 4 0 1 2 3;\n"
    text += "createNode skinCluster -n \"binding\";\n"
    text += "    setAttr \".wl[0].w[0]\" 1;\n"
    text += "connectAttr \"rest.worldMesh[0]\" \"binding.input[0].inputGeometry\";\n"
    for index in joints
    {
        text += Format.toString("createNode joint -n \"joint%\";\n", index)
        text += Format.toString("connectAttr \"joint%.worldMatrix[0]\" \"binding.matrix[%]\";\n", index, index)
    }

    for index in meshes
    {
        text += Format.toString("createNode mesh -n \"drawn%\" -p \"model\";\n", index)
        text += Format.toString("connectAttr \"binding.outputGeometry[0]\" \"drawn%.inMesh\";\n", index)
    }

    return text
}

// The shapes that draw one source through one cluster share its topology, weights and mesh.
// Each keeps its own skin, since the unweighted vertices follow the shape that draws them.
#test
{
    let text  = sharedSkin(3, 2)
    let scene = expect Scene.decode(text.toString(), "shared.ma")
    Swag.require(scene.meshes.count == 1 and scene.skins.count == 3 and scene.triangleCount() == 6)
    for index in 3
    {
        let name = Format.toString("drawn%", index)
        let node = nodeNamed(ref scene, name)
        Swag.require(scene.nodes[node].mesh == 0)
        let skin = ref scene.skins[scene.nodes[node].skin]
        Swag.require(skin.joints.count == 3 and skin.joints[2] == node)
    }
}

// Every drawing shape lists all the joints of its cluster, so their product has a bound.
#test
{
    let text = sharedSkin(2000, 600)
    requireError(try Scene.decode(text.toString(), "joints.ma"), Errors.OverflowError)
}

// Each cluster indexes every point of its source, so their product has a bound too.
#test
{
    var text: String
    text += "//Maya ASCII 2024 scene\ncurrentUnit -l m;\n"
    text += "createNode transform -n \"model\";\n"
    text += "createNode mesh -n \"rest\" -p \"model\";\n"
    text += "    setAttr \".io\" yes;\n"
    text += "    setAttr \".vt[0:19999]\""
    for index in 20000
    {
        text += Format.toString(" % % 0", index, index % 2)
    }

    text += ";\n    setAttr \".ed[0:2]\" 0 1 0 1 2 0 2 0 0;\n"
    text += "    setAttr \".fc[0]\" -type \"polyFaces\" f 3 0 1 2;\n"
    text += "createNode joint -n \"joint\";\n"
    for index in 850
    {
        text += Format.toString("createNode skinCluster -n \"binding%\";\n", index)
        text += Format.toString("createNode mesh -n \"drawn%\" -p \"model\";\n", index)
        text += Format.toString("connectAttr \"rest.worldMesh[0]\" \"binding%.input[0].inputGeometry\";\n", index)
        text += Format.toString("connectAttr \"joint.worldMatrix[0]\" \"binding%.matrix[0]\";\n", index)
        text += Format.toString("connectAttr \"binding%.outputGeometry[0]\" \"drawn%.inMesh\";\n", index, index)
    }

    requireError(try Scene.decode(text.toString(), "clusters.ma"), Errors.OverflowError)
}

// A cluster stores one list of weights by vertex: a second source geometry cannot read it.
#test
{
    var text = sharedSkin(1, 2)
    text += "createNode mesh -n \"otherRest\" -p \"model\";\n"
    text += "    setAttr \".io\" yes;\n"
    text += "    setAttr \".vt[0:2]\" 0 0 0 1 0 0 0 1 0;\n"
    text += "    setAttr \".ed[0:2]\" 0 1 0 1 2 0 2 0 0;\n"
    text += "    setAttr \".fc[0]\" -type \"polyFaces\" f 3 0 1 2;\n"
    text += "createNode mesh -n \"other\" -p \"model\";\n"
    text += "connectAttr \"otherRest.worldMesh[0]\" \"binding.input[1].inputGeometry\";\n"
    text += "connectAttr \"binding.outputGeometry[1]\" \"other.inMesh\";\n"

    let scene = expect Scene.decode(text.toString(), "two-sources.ma")
    Swag.require(scene.skins.count == 1)
    var noted = false
    for note in scene.ignoredExtensions
    {
        noted = noted or deref note == "Maya skin cluster input geometry"
    }

    Swag.require(noted)
}

// The two triangles of one face share a diagonal, and their texture coordinates mirror across it.
const MirroredQuad = #raw """
    //Maya ASCII 2024 scene
    currentUnit -l m;
    createNode transform -n "model";
    createNode mesh -n "shape" -p "model";
        setAttr ".vt[0:3]" 0 0 0 1 0 0 1 1 0 0 1 0;
        setAttr ".ed[0:3]" 0 1 1 1 2 1 2 3 1 3 0 1;
        setAttr ".uvst[0].uvsp[0:3]" -type "float2" 0 0 1 0 1 1 1 0;
        setAttr ".fc[0]" -type "polyFaces" f 4 0 1 2 3 mu 0 4 0 1 2 3;
    createNode lambert -n "Paint";
    createNode shadingEngine -n "PaintGroup";
    createNode file -n "Image";
        setAttr ".ftn" -type "string" "normal.png";
    createNode bump2d -n "Relief";
        setAttr ".bi" 1;
    connectAttr "Image.oa" "Relief.bv";
    connectAttr "Relief.o" "Paint.n";
    connectAttr "Paint.oc" "PaintGroup.ss";
    connectAttr "shape.iog" "PaintGroup.dsm" -na;
    """

// Tangent generation splits the vertices of the mirrored diagonal, within the same vertex budget.
#test
{
    let folder = makeTestPath("maya-tangent-budget")
    expect Directory.create(folder)
    defer discard catch Directory.delete(folder, recurse: true)
    let bitmap = Image.create(1, 1, .RGBA8, [128_u8, 128, 255, 255])
    expect bitmap.save(Path.combine(folder, "normal.png"))

    let scene = expect Scene.decode(MirroredQuad, "quad.ma", folder)
    let part  = ref scene.meshes[0].primitives[0]
    let split = part.positions.count
    Swag.require(part.tangents.count == split and split > 4)

    discard expect Scene.decode(MirroredQuad, "quad.ma", folder, {maxVertices: split})
    requireError(try Scene.decode(MirroredQuad, "quad.ma", folder, {maxVertices: split - 1}), Errors.OverflowError)
}
