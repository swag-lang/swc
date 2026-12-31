#global #[Swag.StrictSafety]
#global internal

using Core

impl IrFunction
{
    // Adds to `code` an instruction that computes a new value, and returns this value.
    internal mtd compute(code: *Array!{IrInst}, inst: IrInst)->IrValue
        where ends .values
        where ends code
        where .values apart from code
    {
        let value = .addValue(traitsOf(inst.op) & .Compares ? .I8 : inst.type)
        let added = append(code)
        deref added = inst
        added.dst   = value
        return value
    }

    // Adds to `code` a constant, and returns its value.
    internal mtd constant(code: *Array!{IrInst}, type: IrType, bits: u64, position: u32)->IrValue
        where ends .values
        where ends code
        where .values apart from code => .compute(code, IrInst{.Const, type, NoValue, NoValue, NoValue, position, imm: bits})
}
