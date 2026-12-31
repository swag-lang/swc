#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

const Moving = #raw """
    //Maya ASCII 2024 scene
    currentUnit -l cm -a degree -t ntsc;
    createNode transform -n "joint";
    createNode mesh -n "triangle" -p "joint";
        setAttr ".vt[0:2]" 0 0 0 100 0 0 0 100 0;
        setAttr ".ed[0:2]" 0 1 0 1 2 0 2 0 0;
        setAttr ".fc[0]" -type "polyFaces" f 3 0 1 2;
    createNode camera -n "eye" -p "joint";
        setAttr ".vfa" 1;
    createNode animCurveTL -n "slide";
        setAttr ".tan" 3;
        setAttr ".ktv[1]" 30 200;
        setAttr ".ktv[0]" -30 0;
    createNode animCurveTA -n "turn";
        setAttr ".tangentType" 2;
        setAttr ".keyTimeValue[0:1]" -30 0 30 360;
    createNode animCurveTU -n "appear";
        setAttr ".tan" 5;
        setAttr -s 3 ".ktv[0:2]" -30 1 15 0 30 1;
    createNode animCurveTU -n "lens";
        setAttr ".tan" 2;
        setAttr ".ktv[0:1]" -30 25.4 30 50.8;
    connectAttr "slide.o" "joint.tx";
    connectAttr "turn.output" "joint.rotateZ";
    connectAttr "appear.o" "triangle.v";
    connectAttr "lens.o" "eye.fl";
    """

func findSampler(clip: *const Animation, path: AnimationPath)->*const AnimationSampler
{
    for channel in clip.channels where channel.path == path
    {
        return ref clip.samplers[channel.sampler]
    }

    Swag.require(false, "Maya animation channel is missing")
    return ref clip.samplers[0]
}

// The authored frames become seconds relative to the first key. Rotations over half a turn
// retain their path, and the renderer sees the visibility change at the original frame.
#test
{
    let scene = expect Scene.decode(Moving, "")
    Swag.require(scene.animations.count == 1 and scene.cameras.count == 1 and scene.meshes.count == 1)
    let clip = ref scene.animations[0]
    Swag.require(clip.duration() == 2)
    let translation = findSampler(clip, .Translation)
    Swag.require(translation.times[2] == 0.5 and translation.values[6] == 0.3125)
    let rotation = findSampler(clip, .Rotation)
    Swag.require(rotation.times.count >= 9)
    let fov = findSampler(clip, .VerticalFov)
    Swag.require(Math.abs(fov.values.front() - 2 * Math.atan(0.5_f32)) < 1e-5)
    Swag.require(Math.abs(fov.values.back() - 2 * Math.atan(0.25_f32)) < 1e-5)

    let rig = AnimationRig.create(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var instance = AnimationInstance.create(ref rig)
    instance.bind(ref world)
    instance.players.add({clip: 0, looping: false})

    instance.players[0].time = 1
    instance.evaluate(ref world)
    Swag.require(world.instanceCount() == 1)
    Swag.require(world.bounds().min.isEqualEpsilon({0, -1, 0}, 1e-5))
    Swag.require(world.bounds().max.isEqualEpsilon({1, 0, 0}, 1e-5))

    instance.players[0].time = 1.5
    instance.evaluate(ref world)
    Swag.require(world.instanceCount() == 0)

    instance.players[0].time = 2
    instance.evaluate(ref world)
    Swag.require(world.instanceCount() == 1)
    Swag.require(world.bounds().min.isEqualEpsilon({2, 0, 0}, 1e-5))
    Swag.require(world.bounds().max.isEqualEpsilon({3, 1, 0}, 1e-5))
}

struct MotionFixture
{
    bytes: Array!{u8}
}

impl MotionFixture
{
    mtd word!{T}(value: T)
    {
        let start = .bytes.count
        .bytes.resize(start + #sizeof(T))
        Math.writeBigEndian!{T}(.bytes.toSlice(), start, value)
    }

    mtd chunk(tag: string, payload: [..] const u8, form: string = "")
    {
        let length = form.count + payload.count
        .bytes.add(tag)
        .word(0_u32)
        .word(length)
        .bytes.add(form)
        .bytes.add(payload)
        let alignment = form.count == 0 ? 8_u64 : 4_u64
        .bytes.resize(.bytes.count + (alignment - length % alignment) % alignment)
    }

    func animated(keyRange = "ktv[0:1]")->MotionFixture
    {
        var transform: MotionFixture
        transform.chunk("CREA", "\x0CRoot\0")
        var camera: MotionFixture
        camera.chunk("CREA", "\x04Camera\0Root\0")
        var curve: MotionFixture
        curve.chunk("CREA", "\0Slide\0")
        var value: MotionFixture
        value.bytes.add(keyRange)
        value.bytes.add([0_u8, 0x20])
        value.word(cast #bit(u64, -141120000_s64))
        value.word(cast #bit(u64, 0_f64))
        value.word(141120000_u64)
        value.word(cast #bit(u64, 200_f64))
        curve.chunk("CMPD", value.bytes.toSlice())

        var route: MotionFixture
        route.chunk("CWFL", "\0Slide.o\0Root.tx\0")
        var connections: MotionFixture
        connections.chunk("FOR8", route.bytes.toSlice(), "CONN")
        var nodes: MotionFixture
        nodes.chunk("FOR8", transform.bytes.toSlice(), "XFRM")
        nodes.chunk("FOR8", camera.bytes.toSlice(), "DCAM")
        nodes.chunk("FOR8", curve.bytes.toSlice(), "PCTL")
        nodes.chunk("LIS8", connections.bytes.toSlice(), "CONS")
        var result: #returntype
        result.chunk("FOR8", nodes.bytes.toSlice(), "Maya")
        return result
    }
}

// Maya Binary keys carry signed 64-bit ticks and their values in Maya's internal units.
#test
{
    let fixture = MotionFixture.animated()
    let scene   = expect Scene.decode(fixture.bytes.toSlice(), "motion.mb")
    Swag.require(scene.animations.count == 1 and scene.cameras.count == 1)
    let clip  = ref scene.animations[0]
    let slide = findSampler(clip, .Translation)
    Swag.require(clip.duration() == 2 and slide.values[slide.values.count - 3] == 2)
    let malformed = MotionFixture.animated("ktv[0:2]")
    requireError(try Scene.decode(malformed.bytes.toSlice(), "motion.mb"), Errors.InvalidFormatError)
}

// A Maya-authored skin follows its retained joint hierarchy during playback.
#test
{
    let scene = expect Scene.load(testFixturePath("cylinder_anim_d.mb"))
    Swag.require(scene.meshes.count == 1 and scene.triangleCount() == 520)
    Swag.require(scene.skins.count == 1 and scene.skins[0].joints.count == 4)
    Swag.require(scene.animations.count == 1 and Math.abs(scene.animations[0].duration() - 89_f32 / 30) < 1e-5)

    let rig = AnimationRig.create(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var instance = AnimationInstance.create(ref rig)
    instance.bind(ref world)
    instance.players.add({clip: 0, looping: false})
    instance.evaluate(ref world)

    var rest: Array!{Vector4}
    rest.add(world.deformationData())
    Swag.require(rest.count == 12)

    instance.players[0].time = 1.3
    instance.evaluate(ref world)
    Swag.require(world.instanceCount() == 1 and world.deformationData() != rest.toSlice())
}
