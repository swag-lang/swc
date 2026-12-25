#global #[Swag.StrictSafety]
#global private
#global #[Swag.LevelOrder("Ui", "Globals")]
using Core

// Who has an end of a channel owes what the other end waits for: a value, or a free place. It waits for nothing but this other end.

#[Swag.Level("Ui")]
var g_Ui: Swag.Executor

#[Swag.Level("Globals")]
var g_Lock: Swag.Mutex

#[Swag.GuardedBy("g_Lock")]
var g_Stash: Swag.Sender!{u32}     // swc-expected-error {{strict_err_not_sendable}}

struct Stage
{
    source: Swag.Receiver!{u32}
    target: Swag.Sender!{u32}
}

func sends(sender: *Swag.Sender!{u32})
    where waits
{
    catch { try sender.send(1); }
}

func receives(receiver: *Swag.Receiver!{u32})->u32
    where waits
{
    return catch receiver.receive() orelse 0
}

func bothEnds()
{
    var (sender, receiver) = Swag.channel!{u32}(1)
    catch { try sender.send(1); }     // swc-expected-error {{strict_err_lock_order}}
    discard catch receiver.receive() orelse 0     // swc-expected-error {{strict_err_lock_order}}
}

func twoChannels(requests: #move Swag.Sender!{u32}, answers: #move Swag.Receiver!{u32})
    where waits
{
    // The other task can wait for a place in 'answers' while this one waits for a place in 'requests'.
    var asked = #move requests
    var known = #move answers
    catch { try asked.send(1); }     // swc-expected-error {{strict_err_lock_order}}
    discard catch known.receive() orelse 0     // swc-expected-error {{strict_err_lock_order}}
}

func inAStruct(stage: #move Stage)
    where waits
{
    var own = #move stage
    discard catch own.source.receive() orelse 0     // swc-expected-error {{strict_err_lock_order}}
}

func owesAPromise(giver: #move Swag.Promise!{u32}, receiver: #move Swag.Receiver!{u32})
    where waits
{
    var own = #move receiver
    giver.give(catch own.receive() orelse 0)     // swc-expected-error {{strict_err_lock_order}}
}

func waitsForAPromise(receiver: #move Swag.Receiver!{u32}, promised: *const Swag.Promised!{u32})
    where waits
{
    // Who gives the promise can wait for a place.
    let own = #move receiver
    discard catch promised.wait() orelse 0     // swc-expected-error {{strict_err_lock_order}}
    discard own
}

func waitsInACall(sender: #move Swag.Sender!{u32})
    where waits
{
    // Nothing tells the caller that the call only waits for this channel.
    var own = #move sender
    sends(ref own)     // swc-expected-error {{strict_err_lock_order}}
}

func underALock(receiver: *Swag.Receiver!{u32}, lock: *Swag.Mutex)
    where waits
{
    Swag.scopedLock(lock)
    discard receives(receiver)     // swc-expected-error {{strict_err_lock_order}}
    discard catch receiver.receive() orelse 0     // swc-expected-error {{strict_err_lock_order}}
}

func onAnExecutor(receiver: *Swag.Receiver!{u32})
    where on g_Ui
    where waits
{
    // The task that sends can be behind this one.
    discard catch receiver.receive() orelse 0     // swc-expected-error {{strict_err_lock_order}}
}

func inAGlobal(sender: #move Swag.Sender!{u32})
{
    Swag.scopedLock(ref g_Lock)
    g_Stash = #move sender     // swc-expected-error {{strict_err_not_sendable}}
}

func behindAPointer(receiver: #move Swag.Receiver!{u32}, place: *Swag.Receiver!{u32})
{
    deref place = #move receiver     // swc-expected-error {{strict_err_not_sendable}}
}

func goesBack(_: #move Swag.Sender!{u32})
{     // swc-expected-error {{strict_err_lock_order}}
}

func sendsAView(sender: *Swag.Sender!{string}, text: string)
    where waits
{
    catch { try sender.send(text); }     // swc-expected-error {{strict_err_not_sendable}}
}

func sendsAnEnd(sender: *Swag.Sender!{Swag.Sender!{u32}})
    where waits
{
    var (inner, _) = Swag.channel!{u32}(1)
    catch { try sender.send(#move inner); }     // swc-expected-error {{strict_err_not_sendable}}
}

func usedAfter(sender: #move Swag.Sender!{u32}) fail
{
    var group: Swag.TaskGroup
    group.spawn(func|#move sender|() { discard sender.isReady(); })
    discard sender.isReady()     // swc-expected-error {{strict_err_moved_value}}
    try group.join()
}

func inEachTurn(sender: #move Swag.Sender!{u32})
{
    var own = #move sender
    parallel for |ref own| 4
    {
        discard own.isReady()
    }
}

// Right: each end waits for the other one.
func sendsAll(sender: #move Swag.Sender!{u32}, count: u32) fail
    where waits
{
    var own = #move sender
    for i in count
    {
        try own.send(i)
    }
}

// Right.
func receivesAll(receiver: #move Swag.Receiver!{u32})->u32
    where waits
{
    var own = #move receiver
    var sum = 0_u32
    for 4
    {
        sum += catch own.receive() orelse 0
    }

    return sum
}

// Right: the end that sends goes to a task, which never waits, so that the join ends with the other one still here.
func fromAChild()->bool fail
{
    var (sender, receiver) = Swag.channel!{u32}(1)
    var group: Swag.TaskGroup
    group.spawn(func|#move sender|() { discard sender.isReady(); })
    let value = catch receiver.receive() orelse 7
    try group.join()
    return value == 7
}

// Right: the end is dropped before the wait, which closes the channel.
func closesFirst(answers: #move Swag.Sender!{u32}, requests: #move Swag.Receiver!{u32})->u32 fail
    where waits
{
    scope
    {
        let own = #move answers
        discard own
    }

    var own = #move requests
    return try own.receive()
}

// Right.
func sendsUnderNoLock(sender: *Swag.Sender!{String}, text: string)
    where waits
{
    var copy = String.from(text)
    catch { try sender.send(#move copy); }
}
