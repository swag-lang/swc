#global #[Swag.StrictSafety]
#global namespace SoftGpu.Spirv

using Swag, Core

impl Machine
{
    // Checks an `Ins.Int64` instruction, `[op, sub, d, a, b, lanes, bStride]`.
    mtd checkInt64(mod: *const Module, lane: *Lane, rec: [..] const u32)
        where ends .faults
    {
        let op     = cast(Wide, rec[1])
        let d      = rec[2]
        let a      = rec[3]
        let b      = rec[4]
        let bStep  = rec[6]
        let mem    = lane.mem.toSlice()
        let unset  = lane.unset.toSlice()
        let narrow = op == Wide.ZeroExtend or op == Wide.SignExtend or op == Wide.FToS or op == Wide.FToU
        let unary  = narrow or
                     op == Wide.Neg or
                     op == Wide.SAbs or
                     op == Wide.SSign or
                     op == Wide.BitCount or
                     op == Wide.Truncate or
                     op == Wide.SToF or
                     op == Wide.UToF
        let compare = op >= Wide.IEq and op <= Wide.SLe
        let short   = compare or op == Wide.BitCount or op == Wide.Truncate or op == Wide.SToF or op == Wide.UToF
        for i in rec[5]
        {
            var missing = narrow ? unset[a + i] != 0 : Slice.loadAt!{u64}(unset, a + i * 2) != 0
            if not unary and not missing
            {
                let first = b + i * bStep
                missing = bStep == 2 ? Slice.loadAt!{u64}(unset, first) != 0 : anyUnset(unset, first, bStep) != 0
            }

            if not missing
            {
                switch op
                {
                case Wide.UDiv, Wide.UMod, Wide.SDiv, Wide.SRem, Wide.SMod:
                    let y      = readScalar(mem, b + i * bStep, .U64, 0)
                    let signed = op != Wide.UDiv and op != Wide.UMod
                    .checkDivision(mod, lane, y == 0, signed and y == Swag.U64.Max and readScalar(mem, a, .U64, i) == 0x8000_0000_0000_0000)

                case Wide.Shl, Wide.ShrL, Wide.ShrA:
                    .checkShift(mod, lane, bStep == 2 ? readScalar(mem, b, .U64, i) : mem[b + i], 64)

                default:
                    break
                }
            }

            if short
            {
                unset[d + i] = missing ? NoValue : 0_u32
            }
            else
            {
                Slice.storeAt(unset, d + i * 2, missing ? Swag.U64.Max : 0_u64)
            }
        }
    }
}
