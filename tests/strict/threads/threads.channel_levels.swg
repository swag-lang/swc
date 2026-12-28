#global #[Swag.StrictSafety]
#global private
#global #[Swag.LevelOrder("Read", "Parsed", "Written")]
using Core

// 'Swag.Level' on what holds an end gives a level to its channel. Who receives from one channel sends to a higher one.

struct Parser
{
    #[Swag.Level("Read")]
    source: Swag.Receiver!{u32}
    #[Swag.Level("Parsed")]
    target: Swag.Sender!{u32}
}

func parsesDown(#[Swag.Level("Written")] source: #move Swag.Receiver!{u32}, #[Swag.Level("Read")] target: #move Swag.Sender!{u32}) fail
    where waits
{
    var from = #move source
    var into = #move target
    for _ in 4
    {
        let value = try from.receive()     // swc-expected-error {{strict_err_lock_order}}
        try into.send(value)     // swc-expected-error {{strict_err_lock_order}}
    }
}

func oneLevel(#[Swag.Level("Read")] source: #move Swag.Receiver!{u32}, #[Swag.Level("Read")] target: #move Swag.Sender!{u32}) fail
    where waits
{
    var from = #move source
    var into = #move target
    try into.send(1)     // swc-expected-error {{strict_err_lock_order}}
    discard try from.receive()     // swc-expected-error {{strict_err_lock_order}}
}

func onlyOneSaid(#[Swag.Level("Read")] source: #move Swag.Receiver!{u32}, target: #move Swag.Sender!{u32}) fail
    where waits
{
    var from = #move source
    var into = #move target
    try into.send(1)     // swc-expected-error {{strict_err_lock_order}}
    discard try from.receive()     // swc-expected-error {{strict_err_lock_order}}
}

func twoSources(#[Swag.Level("Read")] first: #move Swag.Receiver!{u32}, #[Swag.Level("Parsed")] second: #move Swag.Receiver!{u32})->u32 fail
    where waits
{
    // Who sends to both can wait for a place in the other one.
    var left  = #move first
    var right = #move second
    let value = try left.receive()         // swc-expected-error {{strict_err_lock_order}}
    return value + try right.receive()     // swc-expected-error {{strict_err_lock_order}}
}

// Right: the second stage of three.
func parses(parser: #move Parser) fail
    where waits
{
    var own = #move parser
    for _ in 4
    {
        try own.target.send(try own.source.receive() + 1)
    }
}

// Right: the first one.
func reads(#[Swag.Level("Read")] target: #move Swag.Sender!{u32}) fail
    where waits
{
    var own = #move target
    for i in 4
    {
        try own.send(cast(u32, i))
    }
}

// Right: the last one.
func writes(#[Swag.Level("Parsed")] source: #move Swag.Receiver!{u32})->u32
    where waits
{
    var own = #move source
    var sum = 0_u32
    for _ in 4
    {
        sum += catch own.receive() orelse 0
    }

    return sum
}

// Right: the second stage closes in the middle, and the two others end.
func parsesTwo(parser: #move Parser) fail
    where waits
{
    var own = #move parser
    for _ in 2
    {
        try own.target.send(try own.source.receive())
    }

    let done = #move own.target
    discard done
}

// Right: it still receives after the end of what it sends.
func parsesThenEmpties(parser: #move Parser) fail
    where waits
{
    var own = #move parser
    try own.target.send(try own.source.receive())
    scope
    {
        let done = #move own.target
        discard done
    }

    discard try own.source.receive()
}

// Right: who sends to several channels waits for each one in turn.
func sendsToBoth(first, second: #move Swag.Sender!{u32}) fail
    where waits
{
    var left  = #move first
    var right = #move second
    try left.send(1)
    try right.send(2)
}

func pipeline()->u32 fail
    where waits
{
    var (readTo, parseFrom)  = Swag.channel!{u32}(8)
    var (parseTo, writeFrom) = Swag.channel!{u32}(8)
    try reads(#move readTo)     // swc-expected-error {{strict_err_lock_order}}
    try parses(Parser{#move parseFrom, #move parseTo})     // swc-expected-error {{strict_err_lock_order}}
    return writes(#move writeFrom)
}

// The ends that one channel has go to two levels.
func disagrees()
    where waits
{
    var (sender, receiver) = Swag.channel!{u32}(8)
    keepsTarget(#move sender)
    discard writes(#move receiver)     // swc-expected-error {{strict_err_lock_order}}
}

func keepsTarget(#[Swag.Level("Read")] target: #move Swag.Sender!{u32})
{
    let own = #move target
    discard own
}

func losesItsLevel(#[Swag.Level("Read")] target: #move Swag.Sender!{u32})->Swag.Sender!{u32}
{
    return #move target     // swc-expected-error {{strict_err_lock_order}}
}

func anotherField(#[Swag.Level("Written")] source: #move Swag.Receiver!{u32}, #[Swag.Level("Parsed")] target: #move Swag.Sender!{u32}) fail
    where waits
{
    try parses(Parser{#move source, #move target})     // swc-expected-error {{strict_err_lock_order}}
}

func anotherVariable(#[Swag.Level("Read")] target: #move Swag.Sender!{u32})
{
    #[Swag.Level("Written")]
    let own = #move target     // swc-expected-error {{strict_err_lock_order}}
    discard own
}

func ofTwoPaths(isFirst: bool, #[Swag.Level("Read")] first: #move Swag.Sender!{u32}, #[Swag.Level("Written")] second: #move Swag.Sender!{u32})
{
    var own: Swag.Sender!{u32}
    if isFirst
    {
        own = #move first
        discard #move second
    }
    else
    {
        own = #move second
        discard #move first
    }

    keepsTarget(#move own)     // swc-expected-error {{strict_err_lock_order}}
}

// A circle of two channels: one of the two functions goes down.
func asks(#[Swag.Level("Parsed")] answers: #move Swag.Receiver!{u32}, #[Swag.Level("Read")] questions: #move Swag.Sender!{u32}) fail
    where waits
{
    var from = #move answers
    var into = #move questions
    try into.send(1)     // swc-expected-error {{strict_err_lock_order}}
    discard try from.receive()     // swc-expected-error {{strict_err_lock_order}}
}

// Right: this half goes up.
func answers(#[Swag.Level("Read")] questions: #move Swag.Receiver!{u32}, #[Swag.Level("Parsed")] answers: #move Swag.Sender!{u32}) fail
    where waits
{
    var from = #move questions
    var into = #move answers
    try into.send(try from.receive())
}

// Right: the variable tells it, and a task keeps it.
func inATask() fail
{
    #[Swag.Level("Read")]
    var (sender, receiver) = Swag.channel!{u32}(8)
    var group: Swag.TaskGroup
    group.spawn(func|#move sender|() { discard sender.isReady() })
    try group.join()
    discard #move receiver
}
