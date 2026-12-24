#global #[Swag.StrictSafety]
#global private
using Core

// A promise has one end that gives, and an end that is dropped closes it, so that nobody waits for nothing.

func givenByAChild()->u32 fail
{
    let giver, receiver = Swag.promise!{u32}()
    var group: Swag.TaskGroup
    group.spawn(func|#move giver|() { giver.give(1); })
    let value = receiver.wait()
    try group.join()
    return value else 0
}

func bothEndsInOneTask()->u32
{
    let giver, receiver = Swag.promise!{u32}()
    let value = receiver.wait()     // swc-expected-error {{strict_err_lock_order}}
    giver.give(1)
    return value else 0
}

// Right.
func givenBefore()->u32
{
    let giver, receiver = Swag.promise!{u32}()
    giver.give(1)
    return receiver.wait() else 0
}
