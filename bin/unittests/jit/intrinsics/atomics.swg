#global private

#[Swag.Strict]
alias AtomicStrictS32 = s32

#[Swag.Strict]
alias AtomicStrictU32 = u32

#test
{
    #[Swag.NoInline]
    func atomAddS32(ptr: *s32, value: s32)->s32 => Swag.atomicAdd(ptr, value)
    #[Swag.NoInline]
    func atomAndU32(ptr: *u32, value: u32)->u32 => Swag.atomicAnd(ptr, value)
    #[Swag.NoInline]
    func atomOrU32(ptr: *u32, value: u32)->u32 => Swag.atomicOr(ptr, value)
    #[Swag.NoInline]
    func atomXorU32(ptr: *u32, value: u32)->u32 => Swag.atomicXor(ptr, value)
    #[Swag.NoInline]
    func atomXchgU32(ptr: *u32, value: u32)->u32 => Swag.atomicExchange(ptr, value)
    #[Swag.NoInline]
    func atomCmpXchgS32(ptr: *s32, compareTo, exchangeWith: s32)->s32 => Swag.atomicCompareExchange(ptr, compareTo, exchangeWith)
    #[Swag.NoInline]
    func atomAddStrictS32(ptr: *s32, value: AtomicStrictS32)->AtomicStrictS32 => Swag.atomicAdd(ptr, value)
    #[Swag.NoInline]
    func atomOrStrictU32(ptr: *u32, value: AtomicStrictU32)->AtomicStrictU32 => Swag.atomicOr(ptr, value)
    #[Swag.NoInline]
    func atomCmpXchgStrictS32(ptr: *s32, compareTo, exchangeWith: AtomicStrictS32)->AtomicStrictS32 => Swag.atomicCompareExchange(ptr, compareTo, exchangeWith)
    #[Swag.NoInline]
    func atomGetU32(ptr: *u32)->u32 => Swag.atomicLoad(ptr)

    // The result is discarded on purpose: the exchange is the effect.
    #[Swag.NoInline]
    func publishIfZero(ptr: *u32, value: u32)
    {
        discard Swag.atomicCompareExchange(ptr, 0, value)
    }

    #[Swag.NoInline]
    func runAtomAdd()->bool
    {
        var x = 0_s32
        let a = atomAddS32(ref x, 1)
        let b = atomAddS32(ref x, 2)
        return a == 0 and b == 1 and x == 3
    }

    #[Swag.NoInline]
    func runAtomAnd()->bool
    {
        var x = 0xFF_u32
        let a = atomAndU32(ref x, 3)
        let b = atomAndU32(ref x, 2)
        return a == 0xFF and b == 3 and x == 2
    }

    #[Swag.NoInline]
    func runAtomOr()->bool
    {
        var x = 0_u32
        let a = atomOrU32(ref x, 1)
        let b = atomOrU32(ref x, 2)
        return a == 0 and b == 1 and x == 3
    }

    #[Swag.NoInline]
    func runAtomXor()->bool
    {
        var x = 7_u32
        let a = atomXorU32(ref x, 3)
        let b = atomXorU32(ref x, 4)
        return a == 7 and b == 4 and x == 0
    }

    #[Swag.NoInline]
    func runAtomXchg()->bool
    {
        var x = 10_u32
        let a = atomXchgU32(ref x, 20)
        return a == 10 and x == 20
    }

    #[Swag.NoInline]
    func runAtomCmpXchg()->bool
    {
        var x = 7_s32
        let a = atomCmpXchgS32(ref x, 7, 3)
        let b = atomCmpXchgS32(ref x, 3, 5)
        let c = atomCmpXchgS32(ref x, 66, 66)
        return a == 7 and b == 3 and c == 5 and x == 5
    }

    #[Swag.NoInline]
    func runAtomStrictAlias()->bool
    {
        var sx = 0_s32
        let a  = atomAddStrictS32(ref sx, cast(AtomicStrictS32, 2))
        let b  = atomCmpXchgStrictS32(ref sx, cast(AtomicStrictS32, 2), cast(AtomicStrictS32, 5))

        var ux = 1_u32
        let c  = atomOrStrictU32(ref ux, cast(AtomicStrictU32, 4))

        #assert(#typeof(a) == AtomicStrictS32)
        #assert(#typeof(b) == AtomicStrictS32)
        #assert(#typeof(c) == AtomicStrictU32)

        return a == cast(AtomicStrictS32, 0) and
               b == cast(AtomicStrictS32, 2) and
               sx == 5 and
               c == cast(AtomicStrictU32, 1) and
               ux == 5
    }

    #[Swag.NoInline]
    func runAtomGet()->bool
    {
        var x = 0_u32
        publishIfZero(ref x, 5)
        let a = atomGetU32(ref x)
        publishIfZero(ref x, 9)
        let b = atomGetU32(ref x)
        return a == 5 and b == 5 and x == 5
    }

    const A = #run runAtomAdd()
    const B = #run runAtomAnd()
    const C = #run runAtomOr()
    const D = #run runAtomXor()
    const E = #run runAtomXchg()
    const F = #run runAtomCmpXchg()
    const G = #run runAtomStrictAlias()
    const H = #run runAtomGet()

    #assert(A)
    #assert(B)
    #assert(C)
    #assert(D)
    #assert(E)
    #assert(F)
    #assert(G)
    #assert(H)
}

#test
{
    var flag    = 0x100_u32
    let isClear = func|flag = ref flag|()->bool => not Swag.atomicLoad(flag)

    Swag.require(not isClear())
    flag = 0
    Swag.require(isClear())
    flag = 1
    Swag.require(not isClear())

    let waitForFlag = func|flag = ref flag|()->u32
    {
        var turns = 0_u32
        while not Swag.atomicLoad(flag)
        {
            turns += 1
            if turns == 3
            {
                break
            }
            Swag.atomicStore(flag, 0x100_u32)
        }
        return turns
    }

    flag = 0
    Swag.require(waitForFlag() == 1)
}
