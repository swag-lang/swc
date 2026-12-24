#global #[Swag.StrictSafety]
#global private
#global #[Swag.LevelOrder("Requests", "Answers")]
using Core

// Who has an end of a channel owes what the other end waits for.

#[Swag.Level("Ui")]
var g_Ui: Swag.Executor

#[Swag.Level("Globals")]
var g_Lock: Swag.Mutex

#[Swag.GuardedBy("g_Lock")]
var g_Stash: Swag.Sender!{u32}     // swc-expected-error {{strict_err_not_sendable}}

func bothEnds(sender: #move Swag.Sender!{u32}, receiver: #move Swag.Receiver!{u32})
    where waits Requests
{
    sender.send(1)     // swc-expected-error {{strict_err_lock_order}}
    discard receiver.receive()
}

func waitsForLower(answers: #move Swag.Sender!{u32}, requests: #move Swag.Receiver!{u32})
    where waits Requests
{
    // Another task can have the end of 'Requests' and wait for 'Answers'.
    discard requests.receive()     // swc-expected-error {{strict_err_lock_order}}
    answers.send(1)
}

func underALock(receiver: *Swag.Receiver!{u32}, lock: *Swag.Mutex)
    where waits Requests
{
    Swag.scopedLock(lock)
    discard receiver.receive()     // swc-expected-error {{strict_err_lock_order}}
}

func fillsItsOwnChannel(sender: *Swag.Sender!{u32}, receiver: #move Swag.Receiver!{u32})
    where waits Requests
{
    // One place, and this task has the other end.
    sender.send(1)     // swc-expected-error {{strict_err_lock_order}}
    sender.send(2)     // swc-expected-error {{strict_err_lock_order}}
    discard receiver.receive()
}

func submitsAnObligation(sender: #move Swag.Sender!{u32}, receiver: *Swag.Receiver!{u32})
    where on g_Ui
{
    var task: Swag.Task!{void}
    task.submit(func|#move sender|() { sender.send(1); }, executor: ref g_Ui)
    discard receiver.receive()     // swc-expected-error {{strict_err_lock_order}}
}

// Right.
func waitsForHigher(requests: #move Swag.Sender!{u32}, answers: #move Swag.Receiver!{u32})
    where waits Answers
{
    requests.send(1)
    discard answers.receive()
}

// Right: the end is dropped before the wait, which closes the channel.
func closesFirst(answers: #move Swag.Sender!{u32}, requests: #move Swag.Receiver!{u32})
    where waits Requests
{
    scope
    {
        var own = #move answers
        own.send(1)
    }

    discard requests.receive()
}
