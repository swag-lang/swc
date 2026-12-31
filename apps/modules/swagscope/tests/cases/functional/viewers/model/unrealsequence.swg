#global #[Swag.StrictSafety]
#global private

using Core, Viewers.Model.Unreal

// A float channel uses a padded tangent-weight mode before the key's interpolation byte.
func sequenceCurve(interpolation: u8, end: s32 = 200, channelRate: s32 = 60000, weighted = false)->Array!{u8}
{
    var bytes: Array!{u8}
    var curve = ByteStream.openWrite(ref bytes)
    curve.writeLittleEndian(4_u8)
    curve.writeLittleEndian(4_u8)
    curve.writeLittleEndian(4_u32)
    curve.writeLittleEndian(2_u32)
    curve.writeLittleEndian(-100_s32)
    curve.writeLittleEndian(end)
    curve.writeLittleEndian(28_u32)
    curve.writeLittleEndian(2_u32)
    for value, index in [2_f32, 6_f32]
    {
        curve.writeLittleEndian(value)
        curve.writeLittleEndian(0_f32)     // Arrive slope in units per tick.
        curve.writeLittleEndian(index == 0 ? 0.02_f32 : 0_f32)
        curve.writeLittleEndian(0_f32)     // Arrive weight.
        curve.writeLittleEndian(0_f32)     // Leave weight.
        curve.writeLittleEndian(weighted ? 2_u32 : 0_u32)     // Tangent weight mode and padding.
        curve.writeLittleEndian(interpolation)
        curve.writeLittleEndian(0_u8)      // Tangent mode.
        curve.writeLittleEndian(0_u16)
    }
    curve.writeLittleEndian(0_f32)
    curve.writeLittleEndian(0_u32)
    curve.writeLittleEndian(channelRate)
    curve.writeLittleEndian(1_s32)
    return #move bytes
}

#test
{
    for mode in [0_u8, 1_u8]
    {
        let bytes = sequenceCurve(mode)
        var reader = Archive{bytes: bytes.toSlice()}
        let sampler = expect readSequenceFloatCurve(ref reader, {-100, 300}, 0.01)
        Swag.require(sampler.interpolation == (mode ? Prism.Interpolation.Step : Prism.Interpolation.Linear))
        Swag.require(Slice.equals(sampler.times.toSlice(), [0_f32, 3_f32, 4_f32]))
        Swag.require(Slice.equals(sampler.values.toSlice(), [2_f32, 6_f32, 6_f32]))
    }
}

#test
{
    for variant in 4
    {
        let bytes = sequenceCurve(variant == 0 ? 2 : 0, variant == 1 ? -100 : 200, variant == 3 ? 0 : 60000, weighted: variant == 0)
        let raw = bytes.toSlice()
        var reader = Archive{bytes: variant == 2 ? raw[until raw.count - 2] : raw}
        var rejected = false
        catch
        {
            discard try readSequenceFloatCurve(ref reader, {-100, 300}, 0.01)
        }
        {
            rejected = true
        }
        Swag.require(rejected)
    }
}

#test
{
    var axes: [3] SequenceCurve
    axes[0].hasDefault = true
    axes[0].defaultValue = 15
    axes[1].sampler.times.add([0_f32, 0.4_f32, 1_f32])
    axes[1].sampler.values.add([-36_f32, 42_f32, 0_f32])
    axes[2].sampler.times.add([0_f32, 1_f32])
    axes[2].sampler.values.add([0_f32, 270_f32])
    var sampler = expect bakeSequenceTransform(axes, {}, .Rotation, {0, 100}, 0.01)
    Swag.require(sampler.times.count > 3 and sampler.times.back() == 1)

    var scene: Prism.Scene
    scene.nodes.add({})
    scene.roots.add(0)
    var clip: Prism.Animation
    clip.samplers.add(#move sampler)
    clip.channels.add({target: 0, path: .Rotation, sampler: 0})
    scene.animations.add(#move clip)
    let rig = Prism.AnimationRig.create(ref scene)
    var pose = Prism.AnimationInstance.create(ref rig)
    pose.players.add({clip: 0, looping: false})

    // Compare a source key and a point between unrelated axis keys. The yaw takes
    // the authored long way around rather than a single shortest quaternion arc.
    let pitches = [42_f32, 35_f32, 0_f32]
    for time, index in [0.4_f32, 0.5_f32, 1_f32]
    {
        pose.players[0].time = time
        pose.evaluateNodes()
        let pitch = pitches[index]
        let expected = unrealRotation({pitch, 270 * time, 15})
        Swag.require(Math.abs(pose.nodePose(0).rotation.dot(expected)) > 0.999999)
    }
}

#test
{
    let bytes = sequenceCurve(2)
    var reader = Archive{bytes: bytes.toSlice()}
    var sampler = expect readSequenceFloatCurve(ref reader, {-100, 300}, 0.01)
    Swag.require(sampler.interpolation == .CubicSpline)

    var scene: Prism.Scene
    scene.lights.add({kind: .Directional})
    var clip: Prism.Animation
    clip.samplers.add(#move sampler)
    clip.channels.add({target: 0, path: .LightIntensity, sampler: 0})
    scene.animations.add(#move clip)
    let rig = Prism.AnimationRig.create(ref scene)
    var pose = Prism.AnimationInstance.create(ref rig)

    // The source outgoing derivative is 0.02 per tick. The first interval is 300 ticks,
    // so the outgoing tangent adds 0.75 to the midpoint of the two values.
    pose.players.add({clip: 0, time: 1.5, looping: false})
    pose.evaluateNodes()
    Swag.require(Math.abs(pose.light(0).intensity - 4.75) < 0.0001)
    pose.players[0].time = 3.5
    pose.evaluateNodes()
    Swag.require(pose.light(0).intensity == 6)
}
