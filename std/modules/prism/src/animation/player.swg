#global #[Swag.StrictSafety]
#global public

using Core, Core.Math

// Plays one clip of an [[Prism.AnimationRig]]: which clip, where in it, how fast, and how much
// it counts when several players blend.
//
// A player is plain data: [[Prism.AnimationPlayer.advance]] moves its time, and an
// [[Prism.AnimationInstance]] samples every player it holds at its time. To cross-fade from one
// clip to another, give an instance two players and move weight from the first to the second.
struct AnimationPlayer
{
    public
    {
        clip:    u32  = NoAnimation     // Index of the clip in the rig, or `NoAnimation` for none.
        time:    f32                    // Position in the clip, in seconds.
        speed:   f32  = 1               // Clip seconds per real second; negative plays backward.
        weight:  f32  = 1               // Share of this player in the blended pose, zero to one.
        looping: bool = true            // Whether the clip starts over at its end, else holds its last pose.
        paused:  bool                   // Whether `advance` leaves the time unchanged.
    }
}

impl AnimationPlayer
{
    // Moves the time by `seconds` of real time, for a clip of `duration` seconds.
    //
    // A looping player wraps into the clip, in either direction; another one stops at the start
    // or the end. A clip of no duration keeps the time at zero.
    mtd advance(seconds, duration: f32)
    {
        if .paused or .clip == NoAnimation
        {
            return
        }

        .time += seconds * .speed
        .time = wrapTime(.time, duration, .looping)
    }

    // Reports whether the player contributes to a pose.
    mtd const isActive()->bool => .clip != NoAnimation and .weight > 0
}

// Returns `time` brought into a clip of `duration` seconds: wrapped when `looping`, else clamped.
internal func wrapTime(time, duration: f32, looping: bool)->f32
{
    if duration <= 0
    {
        return 0
    }

    if not looping
    {
        return Math.clamp(time, 0, duration)
    }

    let wrapped = time - Math.floor(time / duration) * duration
    return wrapped < duration ? wrapped : 0
}
