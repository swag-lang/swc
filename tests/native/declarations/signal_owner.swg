#global private

// '#[Swag.Signal]': a callback connected through 'owner.field' receives that owner with its own
// type, whatever the callback type declares.

#[Swag.Signal]
struct OwnerSignal!{T}
{
    first, second, third: maybe T
}

impl OwnerSignal
{
    mtd opAssign!{op: Swag.Operator}(fn: T)
    {
        #assert(op == .AddAssign)
        .add(fn)
    }

    mtd add(fn: T)
    {
        if not .first
        {
            .first = fn
        }
        else if not .second
        {
            .second = fn
        }
        else
        {
            .third = fn
        }
    }
}

struct SignalWnd
{
    id:         s32
    sigPressed: OwnerSignal!{func||(*SignalWnd)}
}

impl SignalWnd
{
    mtd press()
    {
        if .sigPressed.first
        {
            .sigPressed.first(me)
        }
        if .sigPressed.second
        {
            .sigPressed.second(me)
        }
        if .sigPressed.third
        {
            .sigPressed.third(me)
        }
    }
}

struct SignalQuickButton
{
    using wnd: SignalWnd
    quick:     s32 = 7
}

func signalCountAny(wnd: *SignalWnd)
{
    wnd.id += 100
}

var g_SignalQuick: SignalQuickButton
var g_SignalSeen:  s32

#test
{
    g_SignalQuick.sigPressed += func(button) { g_SignalSeen = button.quick }
    g_SignalQuick.sigPressed.add(func(button) { g_SignalSeen += button.quick })
    g_SignalQuick.sigPressed += ref signalCountAny
    g_SignalQuick.press()
    Swag.require(g_SignalSeen == 14)
    Swag.require(g_SignalQuick.id == 100)
}
