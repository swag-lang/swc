#global public

using Pixel, Core

// Animates a painted color toward its latest target on the application animation clock.
struct BlendColor
{
    public speed: f32 = 8     // Positive interpolation speed in units per second; non-positive values complete immediately.

    // Interpolation state owned by the application animator. Set a target with `apply` and read
    // the current value with `cur`.

    curVec4:   Math.Vector4           // Color of the current frame.
    destVec4:  Math.Vector4           // Color the interpolation runs to.
    themeCrc:  u32 = Swag.U32.Max     // Theme the endpoints were resolved against.
    #[Swag.View]
    targetWnd: maybe *Wnd             // Window borrowing this blend while a track is active.
}

// The color `value` with its channels scaled by its coverage.
private func premultiplied(value: Math.Vector4)->Math.Vector4 => {value.x * value.w, value.y * value.w, value.z * value.w, value.w}

// The color `value` with its channels as written; none is left where nothing covers.
private func straight(value: Math.Vector4)->Math.Vector4
{
    if value.w <= 0
    {
        return {}
    }

    return {value.x / value.w, value.y / value.w, value.z / value.w, value.w}
}

impl BlendColor
{
    // Retargets this blend toward `target` on the supplied window's animation clock.
    mtd apply(wnd: *Wnd, target: Color)
        where .targetWnd keeps wnd
        where ends any Application.animator.animations
    {
        let previousWnd = .targetWnd
        if previousWnd and previousWnd != wnd
        {
            .targetWnd = null
            if previousWnd.surface
            {
                previousWnd.app().animator.cancel(previousWnd, AnimationChannel.fromPointer(me))
            }
        }

        if wnd.app().dirtyTheme != .themeCrc
        {
            .themeCrc = wnd.app().dirtyTheme

            // A palette change is one atomic visual state, not an interaction inside the current
            // palette. Cancel any old track and resolve both endpoints in the new palette so a
            // control never drifts through colors that belong to neither theme.
            let activeWnd = .targetWnd
            .targetWnd = null
            if activeWnd and activeWnd.surface
            {
                activeWnd.app().animator.cancel(activeWnd, AnimationChannel.fromPointer(me))
            }

            .curVec4, .destVec4 = target.toVector4()
            return
        }

        let vec4 = target.toVector4()
        if .destVec4 == vec4
        {
            return
        }

        .destVec4 = vec4

        // A color fades as its ink does: its channels weigh as much as its coverage. Blended
        // apart from it, a faint tint met by an opaque ground flashes brighter than either end.
        let source      = premultiplied(.curVec4)
        let destination = premultiplied(vec4)

        var options: AnimationOptions
        if .speed > 0
        {
            options.duration = Time.Duration.fromSeconds(1.0 / .speed)
        }
        else
        {
            options.duration = {}
        }

        options.easing = .Linear
        options.preserveProgress = true
        .targetWnd     = null
        let handle = wnd.app().animator.animateVector4(wnd,
                                                       AnimationChannel.fromPointer(me),
                                                       source,
                                                       destination,
                                                       func|blend=me|(_, value)
                                                       {
                                                           blend.curVec4 = straight(value)
                                                       },
                                                       options,
                                                       func|blend=me, vec4, wnd|(result)
                                                       {
                                                           if blend.targetWnd != wnd
                                                           {
                                                               return
                                                           }

                                                           if result == .Completed
                                                           {
                                                               blend.curVec4 = vec4
                                                           }
                                                           else
                                                           {
                                                               blend.destVec4 = blend.curVec4
                                                           }

                                                           blend.targetWnd = null
                                                       })
        if wnd.app().animator.isActive(handle)
        {
            .targetWnd = wnd
        }
        else
        {
            .curVec4   = vec4
            .targetWnd = null
        }
    }

    // Stops the running blend where it stands and forgets the theme it was resolved against.
    mtd reset()
    {
        let wnd = .targetWnd
        .targetWnd = null
        .destVec4  = .curVec4
        if wnd and wnd.surface
        {
            wnd.app().animator.cancel(wnd, AnimationChannel.fromPointer(me))
        }

        .themeCrc = Swag.U32.Max
    }

    // Returns the current interpolated color.
    mtd cur()->Color => Color.fromVector4(.curVec4)
}
