#global private

namespace Reflection
{
    // Mirror the public predicates so this file also exercises compiler-side folding.
    #[Swag.ConstExpr]
    func isPod(type: maybe typeinfo)->bool
    {
        if not type
        {
            return false
        }
        return type.flags & (Swag.TypeInfoFlags.HasDrop |
                             Swag.TypeInfoFlags.HasPostMove |
                             Swag.TypeInfoFlags.HasPostCopy |
                             Swag.TypeInfoFlags.HasDynamicStorage) ? false : true
    }

    #[Swag.ConstExpr]
    func canCopy(type: maybe typeinfo)->bool => type and (type.flags & Swag.TypeInfoFlags.CanCopy) ? true : false
}

// A missing descriptor is not the descriptor of the null-pointer type.
#test
{
    const Missing: maybe typeinfo = null
    #assert(not Reflection.isPod(null))
    #assert(not Reflection.isPod(Missing))
    #assert(not Reflection.isPod(cast(maybe typeinfo, null)))
    #assert(not Reflection.canCopy(null))
    #assert(not Reflection.canCopy(Missing))
    #assert(not Reflection.canCopy(cast(maybe typeinfo, null)))
    #assert(Reflection.isPod(#typeof(null)))
    #assert(Reflection.canCopy(u32))
    #assert(Reflection.isPod(u32))

    Swag.require(not Reflection.isPod(null))
    Swag.require(not Reflection.canCopy(null))
    Swag.require(Reflection.isPod(#typeof(null)))
}
