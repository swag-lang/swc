#global #[Swag.StrictSafety]
#global private

/**
# The 'defer' Statement
The 'defer' statement registers an expression that executes automatically
when the current scope is exited. The registration is resolved at compile time,
so there is no runtime bookkeeping: the compiler emits the deferred code on every
exit path. This keeps cleanup and finalization close to the acquisition that needs
them.

Each deferred statement or block has its own local scope. Names it declares,
including a 'catch ... as error' capture, stay inside that body; their cleanup
runs before the next deferred action.
*/
#test
{
    var v = 0
    defer Swag.require(v == 1)     // Ensures v equals 1 on scope exit.
    v += 1     // Increment v.

    // When the scope ends, the deferred expression executes here.
}

/**
# Deferring a Block
A 'defer' can also enclose multiple expressions within a block. This allows
you to group operations that should all run when leaving the scope.
*/
#test
{
    var v = 0
    defer
    {
        v += 10
        Swag.require(v == 15)
    }

    v += 5

    // Upon scope exit, the defer block executes, ensuring v == 15.
}

/**
# 'defer' and Control Flow
The deferred expression executes every time a scope exits, even when leaving
via 'return', 'break', or 'continue'. This guarantees proper cleanup in all
control flow paths.
*/
#test
{
    var G = 0
    for _ in 10
    {
        defer G += 1     // Increment G at end of each iteration, even if broken.

        if G == 2
        {
            break
        }     // Exiting early still triggers the defer expression.
    }

    Swag.require(G == 3)
}

/**
The deferred code runs while its scope is already being left, so it cannot
decide where control goes next: 'return', and a 'break' or 'continue' that would
leave the deferred body, are errors inside a 'defer'. A loop written entirely
inside the deferred body may still use them. Raising an error is not control
flow: a deferred 'fail' makes the scope fail, or replaces its error.
*/
#test
{
    var drained = 0
    scope
    {
        defer
        {
            for _ in 10
            {
                if drained == 4
                {
                    break
                }     // Leaves the loop inside the defer, not the defer.
                drained += 1
            }
        }
    }

    Swag.require(drained == 4)
}

/**
# Temporary State
Save the original value before changing it, then use 'defer' to restore it.
The return expression is evaluated before the deferred assignment runs.
Put the temporary change in a smaller 'scope' when following work needs the
original value.
*/
#test
{
    func readTemporary(state: *s32, replacement: s32)->s32
    {
        let saved = deref state
        deref state = replacement
        defer deref state = saved
        return deref state
    }

    var state = 3
    let value = readTemporary(ref state, 11)
    Swag.require(value == 11)
    Swag.require(state == 3)
}

/**
# Deferred Execution Order
When multiple 'defer' statements exist, they execute in reverse declaration
order. The most recent defer runs first when the scope ends.
*/
#test
{
    var x = 1
    defer Swag.require(x == 2)     // Executes second
    defer x *= 2     // Executes first

    // Execution order is reversed for predictable cleanup flow.
}

/**
# Example: Resource Management
'defer' is ideal for resource handling — ensuring that allocation and
release logic stay close together and cleanup always happens.
*/
#test
{
    func createResource() => true

    func releaseResource(resource: *bool) { deref resource = false }

    func isResourceCreated(b: bool) => b

    var resource = false
    for index in 10
    {
        resource = createResource()
        defer
        {
            Swag.require(resource.isResourceCreated())
            releaseResource(ref resource)
        }

        if index == 2
        {
            break
        }     // Defer ensures cleanup even on early exit.
    }

    Swag.require(not resource.isResourceCreated())
}

/**
# Example: Error Handling
'defer' ensures reliable cleanup even in functions that may return early due
to errors. This pattern creates robust, error-resilient code.
*/
#test
{
    func createResource() => true

    func releaseResource(resource: *bool)
    {
        deref resource = false
    }

    func isResourceCreated(b: bool) => b

    func performTask()->bool
    {
        var resource = createResource()
        defer releaseResource(ref resource)     // Always release resource.

        if not resource.isResourceCreated()
        {
            // Early return still triggers defer.
            return false
        }

        // Perform work...
        return true
    }

    let success = performTask()
    Swag.require(success)
}
