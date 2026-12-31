#global #[Swag.StrictSafety]
#global internal
#global namespace X64

using Core

// Leaves to the addresses a part of the products that they add.
//
// ```text
// at = i * 36; x = data[at]     // at = i * 9; x = data[at * 4]
// ```
//
// An address multiplies its index by two, four or eight for nothing, and what is left is then often three, five or nine, that a sum
// computes in one cycle instead of three. These are the sizes of most of the small structures: following the links of a tree in an
// array waits for such a product at each step.
struct ProductScaler
{
    private
    {
        uses: Array!{u32}     // For each such product, the addresses that can scale it
    }
}

// Splits a factor in a small one, which it returns, and a power of two, whose exponent goes to `shift`. Returns zero for the other factors.
func splitFactor(factor: u64, shift: *u32)->u64
{
    if factor == 0
    {
        return 0
    }

    deref shift = cast(u32, Math.trailingZeros(factor))
    let rest = factor >> deref shift
    return rest == 3 or rest == 5 or rest == 9 ? rest : 0
}

// Tells whether a product by `factor` is a shift and one sum or one difference.
func isNearPower(factor: u64)->bool
{
    return factor > 5 and
           factor < 1_u64 << 31 and
           (Math.isPowerOf2(factor - 1) or Math.isPowerOf2(factor + 1))
}

impl ProductScaler
{
    // Changes the addresses of `body`, whose operations are final.
    mtd run(body: *Body)
        where ends .uses
    {
        var isFound = false
        for ref inst in body.insts where isProduct(body, inst)
        {
            if not isFound
            {
                isFound = true
                reset(ref .uses, body.values.count, 0)
            }

            .uses[inst.dst] = 1
        }

        if not isFound
        {
            return
        }

        // Every use must be an address that can: the other ones want the whole product.
        .visit(body, false)
        for ref inst in body.insts where isProduct(body, inst)
        {
            let count = ref .uses[inst.dst]
            deref count = deref count == body.values[inst.dst].uses + 1 ? 1 : 0
        }

        .visit(body, true)
        for ref inst in body.insts where isProduct(body, inst) and .uses[inst.dst] != 0
        {
            if inst.op == .Shl
            {
                inst.imm -= scaleOf(inst)
            }
            else
            {
                inst.imm >>= scaleOf(inst)
            }
        }
    }
}

// Tells whether `inst` is the only definition of a product that an address can scale.
private func isProduct(body: *const Body, inst: *const Inst)->bool
{
    return (inst.op == .Mul or inst.op == .Shl) and
           inst.type == .I64 and
           inst.form == .None and
           inst.flags == .ImmB and
           inst.dst != NoValue and
           body.values[inst.dst].defs == 1 and
           scaleOf(inst) != 0
}

// A shift by four leaves a doubling, which can read and write different registers in one instruction.
private func scaleOf(inst: *const Inst)->u32
{
    if inst.op == .Shl
    {
        return inst.imm == 4 ? 3 : 0
    }

    var shift: u32
    return splitFactor(inst.imm, ref shift) != 0 and shift <= 3 ? shift : 0
}

private impl ProductScaler
{
    // Counts the addresses that can scale each product, or changes them.
    mtd visit(body: *Body, isChange: bool)
    {
        for ref inst in body.insts
        {
            if usesTwoAddresses(inst)
            {
                .visitAddress(body, inst.a, isChange)
                .visitAddress(body, inst.c, isChange)
            }
            else if inst.op == .Add and inst.type == .I64 and inst.flags == .Zero and inst.form == .None and inst.a != inst.b
            {
                // A product shared by several sums can leave the power of two to each of their addresses.
                let second = .uses[inst.b] != 0
                let value  = second ? inst.b : inst.a
                if .uses[value] == 0
                {
                    continue
                }

                if isChange
                {
                    inst.a    = second ? inst.a : inst.b
                    inst.b    = value
                    inst.imm  = scaleOf(body.definition(value))
                    inst.form = .Scaled
                }
                else
                {
                    .uses[value] += 1
                }
            }
            else if usesAddress(inst)
            {
                .visitAddress(body, inst.c, isChange)
            }
        }
    }

    mtd visitAddress(body: *Body, index: u32, isChange: bool)
    {
        let address = ref body.addresses[index]
        if address.index == NoValue
        {
            return
        }

        if .uses[address.index] == 0
        {
            // Two terms that are both read as they are can change places.
            if address.kind != .Value or address.scale != 0 or .uses[address.base] == 0
            {
                return
            }

            let base = address.base
            address.base  = address.index
            address.index = base
        }

        // A product that is both terms keeps its factor: this counts one of its uses.
        let product = body.definition(address.index)
        if product.op == .Shl and address.kind != .Value
        {
            // Without a base register, scaling can lengthen the address and its dependency chain.
            return
        }

        let shift = scaleOf(product)
        if address.scale + shift > 3
        {
            return
        }

        if isChange
        {
            address.scale += cast(u8, shift)
        }
        else
        {
            .uses[address.index] += 1
        }
    }
}
