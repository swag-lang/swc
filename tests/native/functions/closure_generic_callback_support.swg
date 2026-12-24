#global internal
using Swag

namespace ClosureGenericCallbackSupport
{
    struct ByteSet
    {
        values: [4] u8
        count:  u32
    }

    impl ByteSet
    {
        #[Swag.NoInline]
        mtd const contains(value: u8)->bool
        {
            for i in count
            {
                if values[i] == value
                {
                    return true
                }
            }

            return false
        }
    }

    #[Swag.NoInline]
    func invokeUnary(value: u8, cb: func||(u8)->bool)->bool
    {
        return cb(value)
    }

    #[Swag.NoInline]
    func invokeGeneric!{T}(value: T, cb: func||(T)->bool)->bool
    {
        return cb(value)
    }

    #[Swag.NoInline]
    func allOf!{T}(values: [..] const T, cb: func||(T)->bool)->bool
    {
        for v in values
        {
            if not cb(v)
            {
                return false
            }
        }

        return true
    }
}
