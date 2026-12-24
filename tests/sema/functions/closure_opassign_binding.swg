#global private

alias OpAssignClosure = func||(s32)->s32

struct CallbackList
{
    cb: maybe OpAssignClosure
}

impl CallbackList
{
    mtd opAssign!{op: Swag.Operator}(fn: OpAssignClosure)
    {
        #assert(op == .AddAssign)
        .cb = fn
    }
}

struct CallbackOwner
{
    callbacks: CallbackList
}

impl CallbackOwner
{
    mtd bind()
    {
        .callbacks += func||(value)
        {
            return value + 1
        }
    }
}

func semaTest001()
{
    var owner: CallbackOwner
    owner.bind()

    #assert(#typeof(owner.callbacks.cb) == maybe OpAssignClosure)
}
