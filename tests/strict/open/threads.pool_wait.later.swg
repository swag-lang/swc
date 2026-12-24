#global #[Swag.StrictSafety]
#global private
using Core

// What occupies its thread while it waits does not run in the pool: the type of a child has no 'waits'.

func takesOne(receiver: *Swag.Receiver!{u32})
    where waits Requests
{
    discard receiver.receive()
}

func inThePool(receiver: *Swag.Receiver!{u32}) fail
{
    var group: Swag.TaskGroup
    group.spawn(func|receiver|() { takesOne(receiver); })     // swc-expected-error {{strict_err_missing_clause}}
    try group.join()
}
