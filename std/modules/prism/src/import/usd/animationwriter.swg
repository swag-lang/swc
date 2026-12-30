#global namespace Usd

using Core, Core.Math

// A node property that the exported clip leaves alone.
const NoTrack = Swag.U32.Max

// Most samples a cubic segment is cut into, so a key held for hours stays small.
private const MaxSegmentSteps = 4096_f32

// The exported clip, indexed by node.
//
// USD interpolates linearly between time samples, spherically for quaternions. `Linear` keyframes
// are therefore stored as they are. A `Step` keyframe also stores the value it ends, just before
// it. A `CubicSpline` segment is sampled at every time code.
struct ClipTracks
{
    clip:      maybe *const Animation
    tracks:    Array!{#type [5] u32}     // Sampler driving the translation, rotation, scale, weights and visibility of each node, or `NoTrack`.
    codesRate: f64     // Time codes per second.
}

impl ClipTracks
{
    func create(scene: Scene, clip: maybe *const Animation, codesRate: f64)->ClipTracks
    {
        var result: #returntype
        result.clip      = clip
        result.codesRate = codesRate
        result.tracks.resize(scene.nodes.count)
        result.tracks.fill([NoTrack, NoTrack, NoTrack, NoTrack, NoTrack])
        if clip
        {
            for ref channel in clip.channels where channel.path.target() == .Node
            {
                result.tracks[channel.target][cast(u32, channel.path)] = channel.sampler
            }
        }

        return result
    }

    // Returns the keyframes that drive `path` of node `node`, or null.
    mtd const sampler(node: u32, path: AnimationPath)->maybe *const AnimationSampler
    {
        let index = .tracks[node][cast(u32, path)]
        return index == NoTrack ? null : ref .clip!.samplers[index]
    }

    // Reports whether the clip moves, turns or scales node `node`.
    mtd const moves(node: u32)->bool
    {
        let tracks = .tracks[node]
        return tracks[cast(u32, AnimationPath.Translation)] != NoTrack or
               tracks[cast(u32, AnimationPath.Rotation)] != NoTrack or
               tracks[cast(u32, AnimationPath.Scale)] != NoTrack
    }

    mtd const timeCode(seconds: f32)->f64 => cast(f64, seconds) * .codesRate

    // Appends the seconds at which `sampler` must be sampled for USD to reproduce it. `isBent`
    // tells that what USD stores is not in proportion to its values.
    mtd const addTimes(times: *Array!{f32}, sampler: *const AnimationSampler, isBent = false)
        where ends times
    {
        let isSampled     = isBent and sampler.interpolation == .Linear
        let interpolation = isSampled ? Interpolation.CubicSpline : sampler.interpolation
        let keys          = sampler.times.toSlice()
        for time, key in keys
        {
            if key
            {
                .addSegmentTimes(times, keys[key - 1], time, interpolation)
            }

            times.add(time)
        }
    }

    // Appends the time of every key of `sampler` and of every time code between them, for a value
    // that depends on it in another way than USD interpolates.
    mtd const addDenseTimes(times: *Array!{f32}, sampler: *const AnimationSampler)
        where ends times
    {
        let keys = sampler.times.toSlice()
        for time, key in keys
        {
            if key
            {
                .addSegmentTimes(times, keys[key - 1], time, sampler.interpolation == .Step ? .Step : .CubicSpline)
            }

            times.add(time)
        }
    }

    // Returns the transform of `node`, whose index is `index`, to its parent at `time`.
    mtd const localTransform(node: Node, index: u32, time: f32)->Matrix4x4
    {
        if not .moves(index)
        {
            return node.localTransform()
        }

        let translation = .sampler(index, .Translation)
        let rotation    = .sampler(index, .Rotation)
        let scale       = .sampler(index, .Scale)
        return Matrix4x4.createTRS(translation ? sampleVector(translation, time) : node.translation,
                                   rotation ? sampleRotation(rotation, time) : node.rotation,
                                   scale ? sampleVector(scale, time) : node.scale)
    }

    private mtd const addSegmentTimes(times: *Array!{f32}, start, end: f32, interpolation: Interpolation)
    {
        switch interpolation
        {
        case .Linear:
            break

        case .Step:

            // A hundredth of a time code, or what a 32-bit time still tells apart.
            let gap    = Math.max(cast(f32, 0.01 / .codesRate), Math.abs(end) * 2.5e-7)
            let before = Math.max(end - gap, start + (end - start) * 0.5)
            if before > start and before < end
            {
                times.add(before)
            }

        case .CubicSpline:
            let delta = end - start
            let steps = Math.clamp(Math.ceil(delta * cast(f32, .codesRate)), 1, MaxSegmentSteps)
            for step in 1 until cast(u32, steps)
            {
                times.add(start + delta * (cast(f32, step) / steps))
            }
        }
    }

    // Sorts `times` and removes the repeated ones, as time samples require.
    func order(times: *Array!{f32})
        where ends times
    {
        times.sort()
        var kept = 0_u64
        for index in times.count
        {
            if index and times[index] == times[kept - 1]
            {
                continue
            }

            times[kept] = times[index]
            kept        += 1
        }

        times.resize(kept)
    }
}

// Returns the vector `sampler` holds at `time`.
func sampleVector(sampler: *const AnimationSampler, time: f32)->Vector3
{
    var values: [3] f32
    sampleValues(sampler, time, values)
    return {values[0], values[1], values[2]}
}
