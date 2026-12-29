#global #[Swag.StrictSafety]
#global private
using Core

// What a callee calls runs a closure only when it can receive it.

#[Swag.Foreign("c", "sched_yield", callconv: Swag.CallConv.C)]
func sched_yield()->s32

func pause(times: u64)
{
    for _ in times
    {
        discard sched_yield()     // swc-expected-error {{strict_err_untrusted_operation}}
    }
}

func growsAfterAPause(all: *Array!{func||()}, call: func||())
    where all keeps call
    where ends all
{
    pause(2)
    all.add(call)
}

// The pause receives nothing that can lead to the closure.
func pausesOrGrows()
{
    var name = String.from("a")
    let text = name.toString()
    var all: Array!{func||()}
    growsAfterAPause(ref all, func|ref name|() { name.clear() })
    discard text.count
}

// A function of the runtime runs what it receives.
func catches(call: func||())
{
    discard Swag.catchPanic(call)
}

func byTheRuntime()
{
    var name = String.from("a")
    let text = name.toString()
    catches(func|ref name|() { name.clear() })
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}
