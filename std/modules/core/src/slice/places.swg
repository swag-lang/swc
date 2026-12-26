#global namespace Slice

using Swag, Memory

// Copies the elements of `source` to as many places that hold no value.
internal func copyElements!{T}(target: [..] T, source: [..] const T)
    where Reflection.canCopy(T)
    where target keeps source
    where ends target
{
    #static if Reflection.hasPostCopy(T) or Reflection.hasDynamicStorage(T)
    {
        initSlots(target)
        for ref place, index in target
        {
            deref place = #nodrop source[index]
        }
    }
    else
    {
        Swag.assert(target.count == source.count)
        #[Swag.Trusted("The two slices have the same count, and a copy of the bytes of 'T' is a copy of its value")]
        {
            Memory.copy(target.buffer, source.buffer, #sizeof(T) * target.count)
        }
    }
}

// Gives a value to places that hold none, where an assignment needs one.
#[Inline]
internal func initSlots!{T}(slots: [..] T)
{
    #static if Reflection.hasDrop(T) or
               Reflection.hasPostCopy(T) or
               Reflection.hasPostMove(T) or
               Reflection.hasDynamicStorage(T)
    {
        if slots.count
        {
            Swag.init(slots.buffer, slots.count)
        }
    }
}

// Gives a value to a place that holds none, where an assignment needs one.
#[Inline]
internal func initSlot!{T}(slot: *T)
{
    #static if Reflection.hasDrop(T) or
               Reflection.hasPostCopy(T) or
               Reflection.hasPostMove(T) or
               Reflection.hasDynamicStorage(T)
    {
        Swag.init(slot)
    }
}

// Moves the bytes of `num` elements of `values` from the index `from` to the index `to`. The values follow their bytes.
internal func moveBytes!{T}(values: [..] T, target, source, num: u64)
{
    let into = values[target until target + num]
    let from = values[source until source + num]
    #[Swag.Trusted("The two parts have the same count, and a value of 'T' has nothing to do when it moves")]
    {
        Memory.copyOverlapping(into.buffer, from.buffer, #sizeof(T) * num)
    }
}
