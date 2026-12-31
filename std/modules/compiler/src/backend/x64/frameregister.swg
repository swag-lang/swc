#global #[Swag.StrictSafety]
#global internal
#global namespace X64

using Core

// Words of the frame where [[Emitter.frameReg]] can go.
const FrameWords = 256_u32

// Keeps in a register the address of a far place of the frame, for the code to reach what is around it with short
// instructions.
private impl Emitter
{
    // Tells whether the code uses the far places of the frame enough to give up a register for them.
    mtd needsFrameReg()->bool
    {
        const MinUses   = 12_u32
        const FirstSlot = 64_s32     // What usually comes before the slots
        if .slotUses.isEmpty() or .placeSlots(FirstSlot) <= 256
        {
            return false
        }

        .countFrameUses()
        return .bestFrameBias()[1] >= MinUses
    }

    // Takes a register that nothing else uses to reach more places of the frame with short instructions.
    mtd chooseFrameReg()
    {
        // Saving it, writing it and describing it takes about as much as five of these uses save.
        const MinUses = 6_u32
        .frameReg = NoReg
        let used = .saved & (1_u32 << Rbp) ? Rbx : Rbp
        if (.saved | .body.held) & (1_u32 << used)
        {
            return
        }

        .countFrameUses()
        for place, value in .allocator.places where place != NoPlace and place >= SpillBase and place < LoadedBase
        {
            let info = ref .body.values[value]
            .countFrameUse(.spillBase + cast(s64, place - SpillBase) * 8, info.uses + info.defs)
        }

        let best = .bestFrameBias()
        if best[1] >= MinUses
        {
            .frameReg  = used
            .frameBias = cast(s32, best[0])
            .saved     |= 1_u32 << used
        }
    }

    // Counts the uses of each word of the frame that is too far for a short displacement.
    mtd countFrameUses()
    {
        Memory.clear(ref .frameUses, #sizeof(.frameUses))
        for ref inst in .body.insts where inst.op != .Nop
        {
            if usesTwoAddresses(inst)
            {
                .countPlace(inst.a)
                .countPlace(inst.c)
            }
            else if usesAddress(inst)
            {
                .countPlace(inst.c)
            }
        }
    }

    mtd countPlace(index: u32)
    {
        if index < .body.addresses.count
        {
            let address = ref .body.addresses[index]
            if address.kind == .Slot
            {
                .countFrameUse(.slots[address.base] + address.disp, 1)
            }
        }
    }

    mtd countFrameUse(offset: s64, count: u32)
    {
        let word = (offset - 128) / 8
        if offset >= 128 and word < cast(s64, FrameWords)
        {
            .frameUses[word] += count
        }
    }

    // Returns the best distance from the stack pointer to the frame register, and the uses that it makes shorter.
    mtd const bestFrameBias()->[2] u32
    {
        const Reach = 32_u32     // Words that a displacement of one byte reaches
        var best: [2] u32
        var uses = 0_u32
        for i in FrameWords
        {
            uses += .frameUses[i]
            uses -= i >= Reach ? .frameUses[i - Reach] : 0
            if uses > best[1]
            {
                let first = i >= Reach ? i - Reach + 1 : 0
                best = [first * 8 + 256, uses]
            }
        }

        return best
    }
}
