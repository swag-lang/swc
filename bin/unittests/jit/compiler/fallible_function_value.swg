#global private

alias Action  = func(*s32)
alias Value   = func(s32)->s32
alias Pointer = func()->maybe *u8

func increment(value: *s32) { deref value += 1 }
func twice(value: s32)->s32 => value * 2
func absent()->maybe *u8         => null

func checked!{T}(value: T)->T fail      => value
func action()->Action fail             => ref increment
func relay(value: Action)->Action fail => try checked(value)
func apply(value: Action, target: *s32) { value(target) }

#test
{
    var count: s32
    let callback = expect checked!{Action}(ref increment)
    callback(ref count)
    let zeroArguments = expect action()
    zeroArguments(ref count)
    let propagated = expect relay(callback)
    propagated(ref count)
    let caught = catch checked(callback) orelse ref increment
    caught(ref count)
    let parenthesized = (expect checked(callback))
    apply(value: (expect checked(callback)), target: ref count)
    parenthesized(ref count)
    Swag.require(count == 6)
}

#test
{
    let callback = expect checked!{Value}(ref twice)
    Swag.require(callback(21) == 42)
    let pointer = expect checked!{Pointer}(ref absent)
    Swag.require(pointer() == null)
}

struct CallbackValues
{
    action:  Action
    value:   Value
    pointer: Pointer
}

#test
{
    var callbacks: CallbackValues
    callbacks.action  = expect checked!{Action}(ref increment)
    callbacks.value   = expect checked!{Value}(ref twice)
    callbacks.pointer = expect checked!{Pointer}(ref absent)
    var count: s32
    defer Swag.require(count == 1)
    defer callbacks.action(ref count)
    Swag.require(callbacks.value(12) == 24)
    Swag.require(callbacks.pointer() == null)
}
