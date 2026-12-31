#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// A shot references a rig, which references a prop in a folder of its own.
const Shot = #raw """
    //Maya ASCII 2024 scene
    file -rdi 1 -ns "rig" -rfn "rigRN" -typ "mayaAscii" "C:/show/assets/rig.ma";
    file -rdi 2 -ns "prop" -rfn "rig:propRN" -typ "mayaAscii" "parts/prop.ma";
    file -r -ns "rig" -dr 0 -rfn "rigRN" -typ "mayaAscii" "C:/show/assets/rig.ma";
    currentUnit -l m -t film;
    createNode transform -n "set";
        setAttr ".tz" 4;
    createNode mesh -n "ground" -p "set";
        setAttr ".vt[0:2]" 0 0 0 1 0 0 0 1 0;
        setAttr ".ed[0:2]" 0 1 0 1 2 0 2 0 0;
        setAttr ".fc[0]" -type "polyFaces" f 3 0 1 2;
    createNode reference -n "rigRN";
        setAttr ".ed" -type "dataReferenceEdits"
            "rigRN"
            "rigRN" 0
            "rigRN" 4
            2 "|rig:prop:handle" "translate" " -type \"double3\" 7 0 0"
            2 "rig:prop:handle" "translateY" " 2"
            0 "|rig:prop:handle" "|rig:root" "-s -r "
            5 4 "rigRN" "|rig:prop:handle|rig:prop:blade.instObjGroups"
            "rigRN.placeHolderList[1]" "";
    createNode lambert -n "Gold";
    createNode shadingEngine -n "GoldSG";
    connectAttr "Gold.oc" "GoldSG.ss";
    connectAttr "rigRN.phl[1]" "GoldSG.dsm" -na;
    """

const Rig = #raw """
    //Maya ASCII 2024 scene
    file -r -ns "prop" -rfn "propRN" -typ "mayaAscii" "parts/prop.ma";
    currentUnit -l m -t film;
    createNode transform -n "root";
    createNode mesh -n "plate" -p "root";
        setAttr ".vt[0:2]" 0 0 0 1 0 0 0 1 0;
        setAttr ".ed[0:2]" 0 1 0 1 2 0 2 0 0;
        setAttr ".fc[0]" -type "polyFaces" f 3 0 1 2;
    createNode reference -n "propRN";
        setAttr ".ed" -type "dataReferenceEdits"
            "propRN"
            "propRN" 2
            2 "|prop:handle" "translate" " -type \"double3\" 1 1 1"
            2 "|prop:handle" "scale" " -type \"double3\" 2 2 2";
    """

const Prop = #raw """
    //Maya ASCII 2024 scene
    currentUnit -l m -t film;
    createNode transform -n "handle";
    createNode mesh -n "blade" -p "handle";
        setAttr ".vt[0:2]" 0 0 0 1 0 0 0 1 0;
        setAttr ".ed[0:2]" 0 1 0 1 2 0 2 0 0;
        setAttr ".fc[0]" -type "polyFaces" f 3 0 1 2;
    createNode lambert -n "Red";
    createNode shadingEngine -n "RedSG";
    connectAttr "Red.oc" "RedSG.ss";
    connectAttr "blade.iog" "RedSG.dsm" -na;
    """

func writeScene(folder: String, name: string, text: string)
{
    let path = Path.combine(folder.toString(), name)
    expect File.writeAllText(path, text)
}

func findNode(scene: *const Scene, name: string)->u32
{
    for ref node, index in scene.nodes where node.name.toString() == name
    {
        return cast(u32, index)
    }

    Swag.require(false, "Maya node is missing")
    return 0
}

func noted(scene: *const Scene, note: string)->bool
{
    for ref known in scene.ignoredExtensions where known.toString() == note
    {
        return true
    }

    return false
}

// The namespaces nest, the prop is read from the folder of the rig, the shot edits the value the
// rig had already edited, and its material assignment reaches the referenced shape.
#test
{
    let folder = makeTestPath("maya-references")
    expect Directory.create(folder)
    expect Directory.create(Path.combine(folder.toString(), "parts"))
    defer discard catch Directory.delete(folder, recurse: true)
    writeScene(folder, "rig.ma", Rig)
    writeScene(folder, "parts/prop.ma", Prop)

    let scene = expect Scene.decode(Shot, "shot.ma", folder)
    let world = scene.worldTransforms()
    let blade = findNode(ref scene, "rig:prop:blade")
    let part  = ref scene.meshes[scene.nodes[blade].mesh].primitives[0]
    Swag.require(scene.materials[part.material].name == "Gold")
    Swag.require(noted(ref scene, "Maya reference edits other than attribute values and connections"))
    Swag.require(world[blade].transformPoint({1, 0, 0}) == Vector3{9, 2, 0})
    let ground = findNode(ref scene, "ground")
    Swag.require(world[ground].transformPoint({}) == Vector3{0, 0, 4})

    requireError(try Scene.decode(Shot, "shot.ma", folder, {maxInputBytes: Shot.count + 100}), Errors.OverflowError)

    // Without a folder, the referenced files are not read and the own geometry of the shot stays.
    let alone = expect Scene.decode(Shot, "shot.ma")
    Swag.require(alone.meshes.count == 1)
    Swag.require(noted(ref alone, "Maya reference C:/show/assets/rig.ma missing or unreadable"))
}

// `-dr 1` unloads a reference: with its nested ones when it is the rig, alone when the shot
// declares the prop of the rig so.
#test
{
    let folder = makeTestPath("maya-unloaded-references")
    expect Directory.create(folder)
    expect Directory.create(Path.combine(folder.toString(), "parts"))
    defer discard catch Directory.delete(folder, recurse: true)
    writeScene(folder, "rig.ma", Rig)
    writeScene(folder, "parts/prop.ma", Prop)

    var unloaded = String.from(Shot)
    unloaded.replace("-dr 0 -rfn \"rigRN\"", "-dr 1 -rfn \"rigRN\"")
    let without = expect Scene.decode(unloaded.toString(), "shot.ma", folder)
    Swag.require(without.meshes.count == 1)
    Swag.require(noted(ref without, "Maya unloaded reference C:/show/assets/rig.ma"))

    var nested = String.from(Shot)
    nested.replace("-rfn \"rig:propRN\"", "-rfn \"rig:propRN\" -dr 1")
    let partial = expect Scene.decode(nested.toString(), "shot.ma", folder)
    Swag.require(partial.meshes.count == 2)
    discard findNode(ref partial, "rig:plate")
    Swag.require(noted(ref partial, "Maya unloaded reference parts/prop.ma"))
}

const Broken = #raw """
    //Maya ASCII 2024 scene
    file -r -ns "gone" -rfn "goneRN" -typ "mayaAscii" "gone.ma";
    file -r -ns "loop" -rfn "loopRN" -typ "mayaAscii" "loop.ma{1}";
    file -r -ns "feet" -rfn "feetRN" -typ "mayaAscii" "feet.ma";
    file -r -ns "bin" -rfn "binRN" -typ "mayaBinary" "asset.mb";
    file -r -ns "out" -rfn "outRN" -typ "mayaAscii" "../secret.ma";
    currentUnit -l m -t film;
    createNode transform -n "set";
    createNode mesh -n "ground" -p "set";
        setAttr ".vt[0:2]" 0 0 0 1 0 0 0 1 0;
        setAttr ".ed[0:2]" 0 1 0 1 2 0 2 0 0;
        setAttr ".fc[0]" -type "polyFaces" f 3 0 1 2;
    createNode transform -n "hook" -p "|gone:root";
    """

const Loop = #raw """
    //Maya ASCII 2024 scene
    file -r -ns "again" -rfn "againRN" -typ "mayaAscii" "loop.ma";
    currentUnit -l m -t film;
    createNode transform -n "anchor";
    """

// Every reference left out is named with its path, and the rest of the scene is imported.
#test
{
    let folder = makeTestPath("maya-broken-references")
    expect Directory.create(folder)
    expect Directory.create(Path.combine(folder.toString(), "scene"))
    defer discard catch Directory.delete(folder, recurse: true)
    let directory = Path.combine(folder.toString(), "scene")
    writeScene(directory, "loop.ma", Loop)
    writeScene(directory, "feet.ma", "//Maya ASCII 2024 scene\ncurrentUnit -l ft;\ncreateNode transform -n \"a\";\n")
    writeScene(directory, "asset.mb", "FOR4\0\0\0\x04Maya")
    writeScene(folder, "secret.ma", Prop)

    let scene = expect Scene.decode(Broken, "broken.ma", directory)
    Swag.require(scene.meshes.count == 1 and scene.triangleCount() == 1)
    Swag.require(noted(ref scene, "Maya reference gone.ma missing or unreadable"))
    Swag.require(noted(ref scene, "Maya cyclic reference loop.ma"))
    Swag.require(noted(ref scene, "Maya reference feet.ma with other units, up axis or frame rate"))
    Swag.require(noted(ref scene, "Maya Binary referenced file asset.mb"))
    Swag.require(noted(ref scene, "Maya reference ../secret.ma missing or unreadable"))
    Swag.require(noted(ref scene, "Maya node hook parented under an unread reference"))
}
