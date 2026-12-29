#global private

using Core, Core.Math

const BoundQuad = #raw """
//Maya ASCII 2024 scene
requires maya "2024";
currentUnit -l centimeter -a degree -t film;
createNode transform -n "model";
    setAttr ".t" -type "double3" 100 0 0;
createNode mesh -n "outputShape" -p "model";
createNode mesh -n "restShape" -p "model";
    setAttr ".io" yes;
    setAttr ".vt[0:3]" 0 0 0 100 0 0 100 100 0 0 100 0;
    setAttr ".ed[0:3]" 0 1 1 1 2 1 2 3 1 3 0 1;
    setAttr ".fc[0]" -type "polyFaces" f 4 0 1 2 3;
createNode transform -n "rig";
    setAttr ".t" -type "double3" 100 0 0;
createNode joint -n "base" -p "rig";
createNode joint -n "tip" -p "base";
    setAttr ".t" -type "double3" 0 100 0;
createNode groupParts -n "components";
createNode tweak -n "tweaks";
createNode skinCluster -n "binding";
    setAttr ".gm" -type "matrix" 1 0 0 0 0 1 0 0 0 0 1 0 100 0 0 1;
    setAttr ".pm[3]" -type "matrix" 1 0 0 0 0 1 0 0 0 0 1 0 -100 0 0 1;
    setAttr ".pm[8]" -type "matrix" 1 0 0 0 0 1 0 0 0 0 1 0 -100 -100 0 1;
    setAttr ".wl[0].w[3]" 1;
    setAttr ".wl[1].w[3]" 2;
    setAttr ".wl[1].w[8]" 6;
    setAttr ".wl[2].w[8]" 1;
connectAttr "restShape.worldMesh[0]" "components.inputGeometry";
connectAttr "components.outputGeometry" "tweaks.input[0].inputGeometry";
connectAttr "tweaks.outputGeometry[0]" "binding.input[0].inputGeometry";
connectAttr "binding.outputGeometry[0]" "outputShape.inMesh";
connectAttr "base.worldMatrix[0]" "binding.matrix[3]";
connectAttr "tip.worldMatrix[0]" "binding.matrix[8]";
"""

func boundPosition(scene: *const Scene, node: u32, part: *const Primitive, vertex: u32)->Vector3
{
    let skin   = ref scene.skins[scene.nodes[node].skin]
    let worlds = scene.worldTransforms()
    let point  = part.positions[vertex]
    var result: Vector3
    for ref set in part.influences
    {
        let weights = set.weights[vertex]
        let amounts = [weights.x, weights.y, weights.z, weights.w]
        for amount, index in amounts where amount > 0
        {
            let joint = set.joints[vertex * 4 + index]
            let pose  = skin.inverseBindMatrices[joint].multiplied(worlds[skin.joints[joint]])
            result += pose.transformPoint(point) * amount
        }
    }

    return result
}

// The separate rig hierarchy stays in the scene. The rest shape supplies the topology and binds
// before the visible shape is tessellated. Logical slots become dense and absent weights follow
// the mesh transform.
#test
{
    var scene = expect Scene.decode(BoundQuad, "bound.ma")
    Swag.require(scene.nodes.count == 5 and scene.meshes.count == 1 and scene.skins.count == 1)
    Swag.require(scene.nodes[1].name == "outputShape" and scene.nodes[1].skin == 0)
    let skin = ref scene.skins[0]
    Swag.require(skin.name == "binding" and skin.joints.toSlice() == [3_u32, 4, 1])
    Swag.require(skin.inverseBindMatrices[1].transformPoint({}) == Vector3{0, -1, 0})
    let part = ref scene.meshes[0].primitives[0]
    Swag.require(part.triangleCount() == 2 and part.influences.count == 1)
    let set = ref part.influences[0]
    Swag.require(set.weights[1] == Vector4{0.75, 0.25, 0, 0})
    Swag.require(set.joints[4] == 1 and set.joints[5] == 0 and set.joints[12] == 2)
    Swag.require(boundPosition(ref scene, 1, part, 1) == Vector3{2, 0, 0})
    scene.nodes[4].matrix.m[3, 1] += 1
    Swag.require(boundPosition(ref scene, 1, part, 1) == Vector3{2, 0.75, 0})
    Swag.require(boundPosition(ref scene, 1, part, 3) == Vector3{1, 1, 0})
}

#test
{
    var invalid = String.from(BoundQuad)
    invalid.replace("setAttr \".wl[0].w[3]\" 1", "setAttr \".wl[0].w[3]\" -1")
    var error: Swag.Error
    discard catch Scene.decode(invalid, "negative-weight.ma") into error
    Swag.require(error.value() is Errors.InvalidFormatError)

    var mixed = String.from(BoundQuad)
    mixed.replace("createNode skinCluster -n \"binding\";", "createNode skinCluster -n \"binding\"; setAttr \".en\" 0.5;")
    let scene = expect Scene.decode(mixed, "envelope.ma")
    let set   = ref scene.meshes[0].primitives[0].influences[0]
    Swag.require(set.joints[0] == 0 and set.joints[1] == 2 and set.weights[0] == Vector4{0.5, 0.5, 0, 0})
}

struct BinarySkinFixture
{
    bytes: Array!{u8}
    wide:  bool
}

impl BinarySkinFixture
{
    mtd word!{T}(value: T)
    {
        let start = .bytes.count
        .bytes.resize(start + #sizeof(T))
        Math.writeBigEndian!{T}(.bytes.toSlice(), start, value)
    }

    mtd chunk(tag: string, payload: [..] const u8, form: string = "")
    {
        let size = payload.count + form.count
        .bytes.add(tag)
        if .wide
        {
            .word(0_u32)
            .word(size)
        }
        else
        {
            .word(cast(u32, size))
        }

        .bytes.add(form)
        .bytes.add(payload)
        let alignment = .wide and not form.count ? 8_u64 : 4_u64
        .bytes.resize(.bytes.count + (alignment - size % alignment) % alignment)
    }

    mtd group(kind: string, child: *const BinarySkinFixture)
    {
        .chunk(.wide ? "FOR8" : "FOR4", child.bytes.toSlice(), kind)
    }

    mtd creation(name: string, parent: string = "")
    {
        var payload: Array!{u8}
        payload.add(0)
        payload.add(name)
        payload.add(0)
        if parent.count
        {
            payload.add(parent)
            payload.add(0)
        }

        .chunk("CREA", payload.toSlice())
    }

    mtd matrix(name: string, matrix: Matrix4x4)
    {
        var data: BinarySkinFixture
        data.bytes.add(name)
        data.bytes.add([0_u8, 0x20])
        for row in 4
        {
            for column in 4
            {
                data.word(cast #bit(u64, cast(f64, matrix.m[row, column])))
            }
        }

        .chunk("MATR", data.bytes.toSlice())
    }

    mtd connection(source, destination: string)
    {
        var entry = BinarySkinFixture{wide: .wide}
        var payload: Array!{u8}
        payload.add(0)
        payload.add(source)
        payload.add(0)
        payload.add(destination)
        payload.add(0)
        entry.chunk("CWFL", payload.toSlice())
        .group("CONN", ref entry)
    }

    func scene(wide: bool, truncated = false)->BinarySkinFixture
    {
        var forms = BinarySkinFixture{wide: wide}
        var group = BinarySkinFixture{wide: wide}
        group.creation("model")
        forms.group("XFRM", ref group)

        group.bytes.clear()
        group.creation("visible", "model")
        forms.group("DMSH", ref group)

        group.bytes.clear()
        group.creation("original", "model")
        var data: BinarySkinFixture
        data.bytes.add("io\0 ")
        data.word(cast #bit(u64, 1_f64))
        group.chunk("DBLE", data.bytes.toSlice())

        data.bytes.clear()
        data.bytes.add("o\0 ")
        data.word(9_u32)
        for value in [0_f32, 0, 0, 100, 0, 0, 0, 100, 0]
        {
            data.word(cast #bit(u32, value))
        }

        for word in [6_u32, 0, 1, 1, 2, 0, 2, 3, 0, 1, 0xE000_0002]
        {
            data.word(word)
        }

        group.chunk("MESH", data.bytes.toSlice())
        forms.group("DMSH", ref group)

        group.bytes.clear()
        group.creation("jointA")
        forms.group("JOIN", ref group)

        group.bytes.clear()
        group.creation("jointB", "jointA")
        forms.group("JOIN", ref group)

        group.bytes.clear()
        group.creation("binding")
        group.matrix("pm[2]", Matrix4x4.createIdentity())
        group.matrix("pm[6]", Matrix4x4.createIdentity())
        data.bytes.clear()
        data.bytes.add("wl[0:2].w\0\0")
        for point in 3
        {
            data.word(point == 1 ? 2_u32 : 1_u32)
            data.word(point == 2 ? 6_u32 : 2_u32)
            data.word(cast #bit(u64, point == 1 ? 0.25_f64 : 1_f64))
            if point == 1
            {
                data.word(6_u32)
                data.word(cast #bit(u64, 0.75_f64))
            }
        }

        if truncated
        {
            data.bytes.resize(data.bytes.count - 1)
        }

        group.chunk("DBLE", data.bytes.toSlice())
        forms.group("FSCL", ref group)

        group.bytes.clear()
        group.connection("original.w", "binding.ip[0].ig")
        group.connection("binding.og[0]", "visible.i")
        group.connection("jointA.wm", "binding.ma[2]")
        group.connection("jointB.wm", "binding.ma[6]")
        forms.group("CONS", ref group)

        var result = BinarySkinFixture{wide: wide}
        result.group("Maya", ref forms)
        return result
    }
}

// Maya Binary writes a sparse list of logical influence indices for each point.
#test
{
    for wide in [false, true]
    {
        let fixture = BinarySkinFixture.scene(wide)
        let scene   = expect Scene.decode(fixture.bytes.toSlice(), "bound.mb")
        Swag.require(scene.meshes.count == 1 and scene.skins.count == 1 and scene.nodes.count == 4)
        Swag.require(scene.skins[0].joints.toSlice() == [2_u32, 3])
        let part = ref scene.meshes[0].primitives[0]
        Swag.require(part.triangleCount() == 1 and part.influences.count == 1)
        Swag.require(part.influences[0].weights[1] == Vector4{0.75, 0.25, 0, 0})
        Swag.require(part.influences[0].joints[4] == 1 and part.influences[0].joints[5] == 0)

        let truncated = BinarySkinFixture.scene(wide, true)
        var error: Swag.Error
        discard catch Scene.decode(truncated.bytes.toSlice(), "truncated.mb") into error
        Swag.require(error.value() is Errors.InvalidFormatError)
    }
}

// The mesh transform is instanced next to itself and the instance moved: the two paths draw the
// same deformed object-space points, each under its own transform.
const InstancedBoundQuad = #raw """
createNode transform -n "copy";
    setAttr ".t" -type "double3" 500 0 0;
parent -shape -noConnections -relative -addObject "|model|outputShape" "copy";
createNode animCurveTL -n "bend";
    setAttr -s 2 ".ktv[0:1]" 1 100 25 200;
connectAttr "bend.o" "tip.ty";
"""

#test
{
    for upAxis in ["", "upAxis -ax z;\n"]
    {
        var source = String.from(BoundQuad)
        source.replace("createNode transform -n \"model\";", Format.toString("%createNode transform -n \"model\";", upAxis).toString())
        source += InstancedBoundQuad

        var scene = expect Scene.decode(source, "instanced.ma")
        var paths: Array!{u32}
        for ref node, index in scene.nodes where node.mesh != NoMesh
        {
            paths.add(cast(u32, index))
        }

        Swag.require(paths.count == 2 and scene.ignoredExtensions.isEmpty())
        let first  = paths[0]
        let second = paths[1]
        Swag.require(scene.nodes[first].skin != NoSkin and scene.nodes[second].skin != NoSkin)
        Swag.require(scene.nodes[first].skin != scene.nodes[second].skin)
        Swag.require(scene.nodes[first].mesh == scene.nodes[second].mesh)

        let part = ref scene.meshes[scene.nodes[first].mesh].primitives[0]
        let clip = ref scene.animations[0]
        var reached: [2] f32
        for pose in 2
        {
            for channel in clip.channels where channel.path == .Translation
            {
                let values = ref clip.samplers[channel.sampler].values
                let key    = pose == 0 ? 0_u64 : values.count - 3
                let node   = ref scene.nodes[channel.target]
                node.translation = {values[key], values[key + 1], values[key + 2]}
            }

            for vertex in cast(u32, part.positions.count)
            {
                let expected = boundPosition(ref scene, first, part, vertex) + Vector3{4, 0, 0}
                Swag.require(boundPosition(ref scene, second, part, vertex).isEqualEpsilon(expected, 1e-5))
            }

            let moved = boundPosition(ref scene, second, part, 2)
            reached[pose] = moved.y + moved.z
        }

        // The joint of the second influence moved between the two poses.
        Swag.require(Math.abs(reached[1] - reached[0]) > 0.5)
    }
}
