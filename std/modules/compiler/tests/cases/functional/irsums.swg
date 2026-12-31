#global #[Swag.StrictSafety]
#global private

enum SumShape
{
    Late        // The third term is computed after the first sum
    Before      // It is a variable that is written before the sums
    Between     // It is a variable that is written between two sums
    Strict      // The sums keep their order
    Shared      // Something else reads the first product
}

// Builds `a * b - c * d + e`, where what `e` is depends on `shape`.
func buildSum(b: *IrBuilder, shape: SumShape)
{
    discard b.begin("sum", .F64, [.F64, .F64, .F64, .F64, .F64])
    let changed = b.value(.F64)
    if shape == .Before or shape == .Between
    {
        b.copy(changed, 4)
    }

    if shape == .Before
    {
        b.copy(changed, 3)
    }

    let first  = b.binary(.MulF, .F64, 0, 1)
    let second = b.binary(.MulF, .F64, 2, 3)
    let sum    = b.binary(.SubF, .F64, first, second)
    let held   = b.binary(.AddF, .F64, sum, shape == .Between ? changed : 4)
    if shape == .Between
    {
        b.copy(changed, 3)
    }

    let last  = shape == .Late ? b.unary(.SqrtF, .F64, 4) : shape == .Shared ? first : shape == .Strict ? 4_u32 : changed
    let total = b.binary(.AddF, .F64, held, last)
    b.ret(.F64, total)
    if shape == .Strict
    {
        roundFloats(b.current().code.toSlice())
    }
}

func order(shape: SumShape, text: string)
{
    var b: IrBuilder
    buildSum(ref b, shape)
    var orderer: SumOrderer
    let hasMoved = orderer.run(b.current())
    Swag.require(hasMoved == (text.count != 0))
    if hasMoved
    {
        requireFunction(ref b.module, 0, text)
    }
}

// Each product of a sum follows its other terms, and a sum moves after a term that comes later.
#test
{
    const Late = """
        func sum(v0: F64, v1: F64, v2: F64, v3: F64, v4: F64)->F64
        {
            b0:
                v6 = MulF.F64 v0, v1
                v7 = MulF.F64 v2, v3
                v10 = SqrtF.F64 v4
                v8 = AddF.F64 v4, v10
                v9 = AddF.F64 v8, v6
                v11 = SubF.F64 v9, v7
                Return.F64 v11
        }

        """
    order(.Late, Late)

    const Before = """
        func sum(v0: F64, v1: F64, v2: F64, v3: F64, v4: F64)->F64
        {
            b0:
                v5 = Copy.F64 v4
                v5 = Copy.F64 v3
                v6 = MulF.F64 v0, v1
                v7 = MulF.F64 v2, v3
                v8 = AddF.F64 v4, v5
                v9 = AddF.F64 v8, v6
                v10 = SubF.F64 v9, v7
                Return.F64 v10
        }

        """
    order(.Before, Before)
}

// A variable that changes between two sums keeps them in their order, like the strict ones. A product that something else
// reads is a term like another.
#test
{
    order(.Between, "")
    order(.Strict, "")
    order(.Shared, "")
}
