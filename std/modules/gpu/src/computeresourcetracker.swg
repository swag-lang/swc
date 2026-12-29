#global #[Swag.StrictSafety]
#global public

using Core

// Describes a compute pass's read or write of a buffer or texture.
#[Swag.Opaque]
struct ComputeAccess
{
    change:        Barrier
    mipDescriptor: Descriptor
    mipGeneration: u64
}

impl ComputeAccess
{
    // Reads a buffer through the shader without writing it.
    func read(buffer: BufferHandle)->ComputeAccess
    {
        return {Barrier.ofBuffer(buffer, .AnyRead, .AnyRead)}
    }

    // Writes a buffer through the shader. The same pass may also read it.
    func write(buffer: BufferHandle)->ComputeAccess
    {
        return {Barrier.ofBuffer(buffer, .AnyRead, .ShaderWrite)}
    }

    // Reads a texture through the shader without writing it.
    func read(texture: TextureHandle)->ComputeAccess
    {
        return {Barrier.ofTexture(texture, .ShaderRead, .ShaderRead)}
    }

    // Writes a texture through the shader. The same pass may also read it.
    func write(texture: TextureHandle)->ComputeAccess
    {
        return {Barrier.ofTexture(texture, .ShaderRead, .ShaderWrite)}
    }
}

// Orders consecutive compute passes in one graphics-queue command list.
//
// Supply all buffer and texture accesses of each pass, in pass order. Resources initially have
// their resting state, `AnyRead` for buffers and `ShaderRead` for textures. Describe the entire
// resource. Use explicit [[Gpu.Barrier]] commands for overlapping heap allocations, subresources,
// resources already in other states and queue ownership transfers.
//
// Record the barriers immediately before each pass. Call [[Gpu.ComputeResourceTracker.restore]]
// before unrelated commands or submission. Keep resources alive through completion of the list.
#[Swag.Opaque, Swag.NoCopy]
struct ComputeResourceTracker
{
    // A restoration for each resource that is still in ShaderWrite.
    written: Array!{Barrier}
}

impl ComputeResourceTracker
{
    // Orders the resources before the compute pass. Multiple uses of a resource in one pass merge.
    //
    // Consecutive reads in the resting state add no barrier. A write is ordered after any earlier
    // use, and a read after a write returns the resource to its resting state.
    mtd transition(commands: *CommandList, accesses: [..] const ComputeAccess)
        where ends commands.commands
        where ends .written
        where ends commands.barrierData
    {
        .transitionScopes(commands, accesses, false)
    }

    // Opt into subresources only after checking the actual shader bindings.
    internal mtd transitionScopes(commands: *CommandList, accesses: [..] const ComputeAccess, preciseMips: bool)
        where ends commands.commands
        where ends .written
        where ends commands.barrierData
    {
        var promoted: Array!{Barrier}
        if preciseMips
        {
            promoted = .promotedMips(accesses)
        }
        for use, index in accesses
        {
            var change = use.change
            if change.resourceId() == 0
            {
                continue
            }

            if isMip(change)
            {
                change = preciseMips ? .enclosingScope(change, accesses, promoted.toSlice()) : wholeTexture(change)
            }

            var seen = false
            for earlier in accesses[until index] where containsScope(change, earlier.change)
            {
                seen = true
                break
            }

            if seen
            {
                continue
            }

            for later in accesses[index + 1 until accesses.count] where containsScope(change, later.change) and later.change.after.isWrite()
            {
                change.after = later.change.after
                break
            }

            // Restore narrower writes before transitioning their containing scope as one.
            let restored = change.resource == .Texture and not isLayerRange(change) and .restoreNarrower(commands, change)
            var active = .written.count
            for recorded, place in .written where containsScope(change, deref recorded)
            {
                active = place
                break
            }

            if change.after.isWrite()
            {
                if active < .written.count
                {
                    change.before = .ShaderWrite
                }
                else
                {
                    var restore    = change
                    restore.before = change.after
                    restore.after  = change.before
                    .written.add(restore)
                }

                if restored
                {
                    commands.separateBarrier(change)
                }
                else
                {
                    commands.barrier(change)
                }
            }
            else if active < .written.count
            {
                commands.barrier(.written[active])
                .written.removeAt(active)
            }
        }
    }

    // Discover promotions before recording any dependency. A third range at the same mip
    // could be disjoint from both overlapping ranges and appear first in the declarations.
    private mtd const promotedMips(accesses: [..] const ComputeAccess)->Array!{Barrier}
    {
        var result: #returntype
        for use, index in accesses where isLayerRange(use.change)
        {
            for later in accesses[index + 1 until accesses.count] where overlappingRanges(use.change, later.change)
            {
                result.add(wholeMip(use.change))
                break
            }
            for written in .written where overlappingRanges(use.change, deref written)
            {
                result.add(wholeMip(use.change))
                break
            }
        }
        return result
    }

    private mtd const enclosingScope(change: Barrier, accesses: [..] const ComputeAccess, promoted: [..] const Barrier)->Barrier
    {
        var covered = change
        for mip in promoted
        {
            covered = enclose(covered, mip)
        }
        for use in accesses
        {
            covered = enclose(covered, use.change)
        }
        for written in .written
        {
            covered = enclose(covered, deref written)
        }
        return covered
    }

    private mtd restoreNarrower(commands: *CommandList, covered: Barrier)->bool
        where ends commands.commands
        where ends commands.barrierData
        where ends .written
    {
        var restored = false
        var index: u64
        while index < .written.count
        {
            let change = .written[index]
            if containsScope(covered, change) and not containsScope(change, covered)
            {
                commands.barrier(change)
                .written.removeAt(index)
                restored = true
            }
            else
            {
                index += 1
            }
        }
        return restored
    }

    // Takes a tracked buffer straight into its terminal copy. The caller restores it after the copy.
    internal mtd transitionBufferToCopySource(commands: *CommandList, source: BufferHandle)
        where ends commands.commands
        where ends .written
        where ends commands.barrierData
    {
        var before = ResourceState.AnyRead
        for change, index in .written where change.resource == .Buffer and change.buffer == source
        {
            before = change.before
            .written.removeAt(index)
            break
        }
        commands.barrier(Barrier.ofBuffer(source, before, .CopySource))
    }

    // Restores written resources to their resting read states and forgets the recorded accesses.
    mtd restore(commands: *CommandList)
        where ends commands.commands
        where ends commands.barrierData
        where ends .written
    {
        for barrier in .written
        {
            commands.barrier(deref barrier)
        }

        .written.clear()
    }

    // Forgets a recording that will be discarded without submitting it.
    mtd clear()
        where ends .written
    {
        .written.clear()
    }
}

private func sameResource(left, right: Barrier)->bool
{
    return left.resource == right.resource and left.resourceId() == right.resourceId()
}

private func isMip(change: Barrier)->bool => change.resource == .Texture and change.levelCount == 1

private func isLayerRange(change: Barrier)->bool => isMip(change) and change.faceCount != 0

private func overlappingRanges(left, right: Barrier)->bool
{
    return isLayerRange(left) and isLayerRange(right) and sameResource(left, right) and left.level == right.level and
           (left.face != right.face or left.faceCount != right.faceCount) and
           left.face < cast(u64, right.face) + right.faceCount and right.face < cast(u64, left.face) + left.faceCount
}

private func wholeMip(change: Barrier)->Barrier
{
    var result = change
    result.face, result.faceCount = 0
    return result
}

private func wholeTexture(change: Barrier)->Barrier
{
    var result = change
    result.level, result.levelCount = 0
    result.face, result.faceCount = 0
    return result
}

private func containsScope(primary, other: Barrier)->bool
{
    return sameResource(primary, other) and
           (not isMip(primary) or
            (isMip(other) and primary.level == other.level and
             (not isLayerRange(primary) or (primary.face == other.face and primary.faceCount == other.faceCount))))
}

private func enclose(covered, other: Barrier)->Barrier
{
    if not containsScope(other, covered) or containsScope(covered, other)
    {
        return covered
    }
    if not isMip(other)
    {
        return wholeTexture(covered)
    }

    return wholeMip(covered)
}
