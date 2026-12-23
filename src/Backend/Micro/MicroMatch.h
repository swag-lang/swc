#pragma once
#include "Backend/Micro/MicroInstr.h"

SWC_BEGIN_NAMESPACE();

// Recognizes one instruction and the operands it must carry. Each test takes the instruction with
// its operand list and accepts null for either, as a walk past the end of a function reports them.
// The operands follow the order of the layout.
namespace MicroMatch
{
    inline bool isInstruction(const MicroInstr* inst, const MicroInstrOperand* ops, MicroInstrOpcode op)
    {
        return inst && inst->op == op && ops;
    }

    // 'dst op= src'.
    inline bool isBinary(const MicroInstr* inst, const MicroInstrOperand* ops, MicroReg dst, MicroReg src, MicroOpBits bits, MicroOp op)
    {
        return isInstruction(inst, ops, MicroInstrOpcode::OpBinaryRegReg) &&
               ops[0].reg == dst && ops[1].reg == src && ops[2].opBits == bits && ops[3].microOp == op;
    }

    // 'reg op= value', for a value that fits 64 bits.
    inline bool isBinaryImm(const MicroInstr* inst, const MicroInstrOperand* ops, MicroReg reg, MicroOpBits bits, MicroOp op, uint64_t value)
    {
        return isInstruction(inst, ops, MicroInstrOpcode::OpBinaryRegImm) &&
               ops[0].reg == reg && ops[1].opBits == bits && ops[2].microOp == op && !ops[3].hasWideImmediateValue() && ops[3].valueU64 == value;
    }

    inline bool isCopy(const MicroInstr* inst, const MicroInstrOperand* ops, MicroReg dst, MicroReg src, MicroOpBits bits)
    {
        return isInstruction(inst, ops, MicroInstrOpcode::LoadRegReg) &&
               ops[0].reg == dst && ops[1].reg == src && ops[2].opBits == bits;
    }

    // A conditional copy, whatever its condition.
    inline bool isSelect(const MicroInstr* inst, const MicroInstrOperand* ops, MicroReg dst, MicroReg src, MicroOpBits bits)
    {
        return isInstruction(inst, ops, MicroInstrOpcode::LoadCondRegReg) &&
               ops[0].reg == dst && ops[1].reg == src && ops[3].opBits == bits;
    }

    inline bool isCompare(const MicroInstr* inst, const MicroInstrOperand* ops, MicroReg left, MicroReg right, MicroOpBits bits)
    {
        return isInstruction(inst, ops, MicroInstrOpcode::CmpRegReg) &&
               ops[0].reg == left && ops[1].reg == right && ops[2].opBits == bits;
    }

    // A comparison with a value that fits 64 bits.
    inline bool isCompareImm(const MicroInstr* inst, const MicroInstrOperand* ops, MicroReg reg, MicroOpBits bits, uint64_t value)
    {
        return isInstruction(inst, ops, MicroInstrOpcode::CmpRegImm) &&
               ops[0].reg == reg && ops[1].opBits == bits && !ops[2].hasWideImmediateValue() && ops[2].valueU64 == value;
    }

    // A load from an address formed with a full-width index, whatever the address.
    inline bool isIndexedLoad(const MicroInstr* inst, const MicroInstrOperand* ops, MicroReg dst, MicroOpBits bits)
    {
        return isInstruction(inst, ops, MicroInstrOpcode::LoadAmcRegMem) &&
               ops[0].reg == dst && ops[3].opBits == bits && ops[4].opBits == MicroOpBits::B64;
    }

    // The memory one indexed access reaches: 'bits' wide at 'base + index * scale + offset'. Two
    // equal cells are the same memory only while their registers hold.
    struct IndexedCell
    {
        MicroReg    base;
        MicroReg    index;
        MicroOpBits bits      = MicroOpBits::Zero;
        MicroOpBits indexBits = MicroOpBits::Zero;
        uint64_t    scale     = 0;
        uint64_t    offset    = 0;

        bool operator==(const IndexedCell& other) const = default;
    };

    // The cell read by an instruction laid out as 'LoadAmcRegMem'.
    inline IndexedCell loadedCell(const MicroInstrOperand* ops)
    {
        return {.base = ops[1].reg, .index = ops[2].reg, .bits = ops[3].opBits, .indexBits = ops[4].opBits, .scale = ops[5].valueU64, .offset = ops[6].valueU64};
    }

    // The cell reached by an instruction laid out as 'LoadAmcMemReg', a comparison with a register
    // and an update in place included.
    inline IndexedCell storedCell(const MicroInstrOperand* ops)
    {
        return {.base = ops[0].reg, .index = ops[1].reg, .bits = ops[4].opBits, .indexBits = ops[3].opBits, .scale = ops[5].valueU64, .offset = ops[6].valueU64};
    }

    // The cell read by a 'CmpAmcImm'.
    inline IndexedCell testedCell(const MicroInstrOperand* ops)
    {
        return {.base = ops[0].reg, .index = ops[1].reg, .bits = ops[2].opBits, .indexBits = ops[3].opBits, .scale = ops[4].valueU64, .offset = ops[5].valueU64};
    }
}

SWC_END_NAMESPACE();
