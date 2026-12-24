#global private

struct Holder
{
    value: *s32
}

func store(holder: *Holder, value: *s32)
{
    holder.value = value
}

// The destination is beyond the eight parameters of a packed borrow-pair summary.
func storeThroughWideCall(value: *s32, _, _, _, _, _, _, _: s32, holder: *Holder)
{
    store(holder, value)
}

#test
{
    var original    = 0
    var replacement = 17
    var holder      = Holder{ref original}
    storeThroughWideCall(ref replacement, 0, 0, 0, 0, 0, 0, 0, ref holder)
    Swag.require(deref holder.value == 17)
}
