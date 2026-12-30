#global #[Swag.StrictSafety]
#global private

using Swag, Core

tls var SigArrayTestTotal:      s32
tls var SigArrayTestTrace:      [3] u8
tls var SigArrayTestTraceCount: u32

func recordSigArrayTestCallback(value: u8)
{
    Swag.require(SigArrayTestTraceCount < SigArrayTestTrace.count)
    SigArrayTestTrace[SigArrayTestTraceCount] = value
    SigArrayTestTraceCount += 1
}

// A callback without arguments has no reflected parameter slice.
#test
{
    var signal: SigArray!{func||()}
    SigArrayTestTotal = 0
    signal += func() { SigArrayTestTotal += 1 }
    signal.call()
    Swag.require(SigArrayTestTotal == 1)
    signal.disable()
    signal.call()
    Swag.require(SigArrayTestTotal == 1)
    signal.enable()
    signal.call()
    Swag.require(SigArrayTestTotal == 2)
}

func sigArrayTestAdd(_: *s32)
{
    SigArrayTestTotal += 1
}

func sigArrayTestAddDelta(_: *s32, delta: s32)
{
    SigArrayTestTotal += delta
}

func sigArrayTestAppendA(value: *s32)
{
    deref value += 1
    recordSigArrayTestCallback('A')
}

// A signal calls every registered callback, and disabling nests: each `disable` needs its own `enable`.
#test
{
    var signal: SigArray!{func||(*s32)}
    Swag.require(signal.isEmpty())

    signal += ref sigArrayTestAdd
    signal += func(_: *s32) { SigArrayTestTotal += 10 }
    Swag.require(not signal.isEmpty())
    Swag.require(signal.count() == 2)

    var value = 3
    SigArrayTestTotal = 0
    signal.call(ref value)
    Swag.require(SigArrayTestTotal == 11)

    signal.disable()
    signal.disable()
    Swag.require(signal.isDisabled())
    signal.call(ref value)
    Swag.require(SigArrayTestTotal == 11)

    signal.enable()
    Swag.require(signal.isDisabled())

    signal.enable()
    Swag.require(not signal.isDisabled())
    value = 4
    signal.call(ref value)
    Swag.require(SigArrayTestTotal == 22)

    signal.clear()
    Swag.require(signal.isEmpty())
    Swag.require(not signal.isDisabled())
}

// A callback with several parameters receives every argument.
#test
{
    var signal: SigArray!{func||(*s32, s32)}
    signal += ref sigArrayTestAddDelta
    signal += func(_: *s32, delta: s32)
    {
        SigArrayTestTotal += delta * 10
    }

    var value = 5
    SigArrayTestTotal = 0
    signal.call(ref value, 3)
    Swag.require(SigArrayTestTotal == 33)
}

// Three differently typed parameters are forwarded in their declared order.
#test
{
    var signal: SigArray!{func||(*s32, s16, bool)}
    signal += func(value: *s32, delta: s16, enabled: bool)
    {
        if enabled
        {
            deref value += cast(s32, delta)
        }
    }

    var value = 0
    signal.call(ref value, 7_s16, false)
    signal.call(ref value, 21_s16, true)
    Swag.require(value == 21)
}

// Callbacks run in registration order, each one seeing what the previous one wrote.
#test
{
    var signal: SigArray!{func||(*s32)}
    signal += ref sigArrayTestAppendA
    signal += func(value: *s32)
    {
        deref value *= 3
        recordSigArrayTestCallback('B')
    }

    signal += func(value: *s32)
    {
        deref value -= 2
        recordSigArrayTestCallback('C')
    }

    var value = 4
    SigArrayTestTraceCount = 0
    signal.call(ref value)

    Swag.require(value == 13)
    Swag.require(cast(string, SigArrayTestTrace[until SigArrayTestTraceCount]) == "ABC")
}
