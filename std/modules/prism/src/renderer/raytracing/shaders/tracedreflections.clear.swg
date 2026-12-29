#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// The push constants of [[clearReflectionMisses]].
struct ReflectionClearPush
{
    misses:   Elements!{ReflectionMissHeader}
    finalize: u32
}

// Resets the miss list before compaction or finishes its indirect grid afterward.
#[Swag.Shader.Compute(1)]
func clearReflectionMisses(push: ReflectionClearPush)
{
    if push.finalize != 0
    {
        finishReflectionMisses(ref push.misses[0])
    }
    else
    {
        push.misses[0] = {groupsY: 1, groupsZ: 1}
    }
}
