#global private

using Swag, Core

// Owns the signal that its own callbacks change while it runs.
struct SignalOwner
{
    changed: SigArray!{func||(*SignalOwner)}
    calls:   u32
    added:   u32
}

// A callback that registers others, or removes them all, leaves the running call on solid ground.
#test
{
    var owner: SignalOwner
    owner.changed += func(it)
    {
        it.calls += 1
        for _ in 100
        {
            it.changed += func(other) { other.added += 1 }
        }
    }

    owner.changed += func(it) { it.calls += 1 }
    owner.changed.call(ref owner)
    Swag.require(owner.calls == 2 and owner.added == 0)
    owner.changed.call(ref owner)
    Swag.require(owner.calls == 4 and owner.added == 100)

    owner         = {}
    owner.changed += func(it) { it.changed.clear() }
    owner.changed += func(it) { it.calls += 1 }
    owner.changed.call(ref owner)
    Swag.require(owner.changed.isEmpty() and owner.calls == 0)
}
