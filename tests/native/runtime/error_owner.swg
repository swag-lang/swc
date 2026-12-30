#global private

using Swag

func failOwnedInteger(value: s64) fail
{
    fail value
}

func ownedIntegerEquals(owner: *const Error, expected: s64)->bool
{
    var errorOutcome: Swag.Error
    catch owner.raise() into errorOutcome
    let error = errorOutcome.value()
    if error is s64 as value
    {
        return deref value == expected
    }
    return false
}

private var reentrantCaptureEnabled   = false
private var reentrantReplacementDrops = 0

private struct ReentrantReplacementPayload {}

impl ReentrantReplacementPayload
{
    mtd opDrop() { reentrantReplacementDrops += 1 }
}

private func failReentrantReplacement() fail
{
    fail ReentrantReplacementPayload{}
}

private struct ReentrantCapturePayload
{
    owner: maybe *Error
}

impl ReentrantCapturePayload
{
    mtd opDrop()
    {
        if reentrantCaptureEnabled
        {
            reentrantCaptureEnabled = false
            let owner = unwrap .owner
            catch failReentrantReplacement() as e { owner.capture(e) }
        }
    }
}

private func failReentrantCapture(owner: *Error) fail
{
    fail ReentrantCapturePayload{owner}
}

// Empty owners copy, reset and raise without manufacturing a failure.
#test
{
    var owner: Error
    Swag.require(owner.isEmpty())
    var copied = owner
    owner.reset()
    owner.capture(null)
    var errorOutcome: Swag.Error
    catch copied.raise() into errorOutcome
    let error = errorOutcome.value()
    Swag.require(error == null)
    copied.reset()
    copied.reset()
    Swag.require(copied.isEmpty())
}

// Resetting detaches the current record before dropping its payload. A capture performed by that
// payload's destructor is a later owner mutation and must remain retained after reset returns.
#test
{
    var probe: ErrorStorageProbe
    probe.open(32)
    defer probe.close()

    let baseline = probe.allocator.stats().countAlloc
    var owner: Error
    reentrantReplacementDrops = 0
    reentrantCaptureEnabled   = false
    scope
    {
        catch failReentrantCapture(ref owner) as e { owner.capture(e) }
    }
    reentrantCaptureEnabled = true
    owner.reset()
    let replacement     = owner.value()
    let keptReplacement = replacement is ReentrantReplacementPayload
    owner.reset()

    scope
    {
        catch failReentrantCapture(ref owner) as e { owner.capture(e) }
    }
    reentrantCaptureEnabled = true
    scope
    {
        catch failOwnedInteger(42) as e { owner.capture(e) }
    }
    let captured = owner.value()
    let keptReentrantCapture = captured is ReentrantReplacementPayload
    owner.reset()
    let isEmpty = owner.isEmpty()
    let drops   = reentrantReplacementDrops
    probe.context.releaseErrorStorage()
    Swag.require(keptReplacement)
    Swag.require(keptReentrantCapture)
    Swag.require(isEmpty)
    Swag.require(drops == 4)
    Swag.require(probe.allocator.stats().countAlloc == baseline)
}

// Capturing snapshots a dynamic value. Owner copies, moves and replacements retain their own
// references, and repeated raises preserve the type without consuming the saved failure.
#test
{
    var probe: ErrorStorageProbe
    probe.open(32)
    defer probe.close()

    let baseline = probe.allocator.stats().countAlloc
    var valid    = true
    for _ in 64
    {
        var owner: Error
        scope
        {
            catch failOwnedInteger(41) as e { owner.capture(e) }
        }
        owner = owner
        var copied = owner
        var moved  = #move copied
        scope
        {
            catch failOwnedInteger(73) as e { owner.capture(e) }
        }
        valid = valid and ownedIntegerEquals(ref owner, 73) and ownedIntegerEquals(ref moved, 41)
        scope
        {
            var dropped = owner
            owner.capture(null)
            valid = valid and
                    owner.isEmpty() and
                    ownedIntegerEquals(ref dropped, 73) and
                    ownedIntegerEquals(ref moved, 41)
        }
        moved.reset()
        moved.reset()
        valid = valid and probe.allocator.stats().countAlloc == baseline
    }
    let finalCount = probe.allocator.stats().countAlloc
    Swag.require(valid)
    Swag.require(finalCount == baseline)
}
