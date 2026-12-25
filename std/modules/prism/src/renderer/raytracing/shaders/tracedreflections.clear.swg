#global internal
#global namespace Shading

// The push constants of [[clearReflectionMisses]].
struct ReflectionClearPush
{
    misses: u32
}

// Resets the indirect arguments and the count of the compacted rays before tracing.
#[Swag.Shader(.Compute), Swag.Workgroup(1)]
func clearReflectionMisses(push: ReflectionClearPush)
{
    writableAt!{ReflectionMissHeader}(push.misses)[0] = {groupsY: 1, groupsZ: 1}
}
