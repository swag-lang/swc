#global namespace ParallelWhere

struct Derived
{
    using base: Base
    bytes:      [countBytes()] u8
}

#[Swag.ConstExpr]
func countBytes()->u64 => 64
