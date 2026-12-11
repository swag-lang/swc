#include "pch.h"
#include "Backend/Micro/Passes/Pass.AccumulateRecursion.h"
#include "Backend/ABI/CallConv.h"
#include "Backend/Encoder/Encoder.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroInstr.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/MicroRelocation.h"
#include "Backend/Micro/MicroStorage.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    // `call self ; c = ret ; [copies] ; s op= c ; ret = s ; add sp, K ; ret`, or
    // the same with the call result as the destination of the operation.
    struct RecursiveReturn
    {
        MicroInstrRef callRef;
        MicroInstrRef resultRef;
        MicroInstrRef opRef;
        MicroInstrRef returnCopyRef;
        MicroInstrRef releaseRef;
        MicroInstrRef retRef;
        MicroReg      accumulated;
    };

    // `ret = v` or `ret = imm`, then `add sp, K ; ret`.
    struct PlainReturn
    {
        MicroInstrRef defRef;
        bool          immediate;
    };

    // The value `x` with `x op y == y` for every y, for the operations that are
    // associative and commutative over wrapping integers.
    bool identityOf(const MicroOp op, const MicroOpBits bits, uint64_t& out)
    {
        switch (op)
        {
            case MicroOp::Add:
            case MicroOp::Or:
            case MicroOp::Xor:
                out = 0;
                return true;
            case MicroOp::MultiplySigned:
            case MicroOp::MultiplyUnsigned:
                out = 1;
                return true;
            case MicroOp::And:
                out = getBitsMask(bits);
                return true;
            default:
                return false;
        }
    }

    bool isStackAdjust(const MicroInstr* inst, const MicroOperandStorage& operands, const MicroReg sp, const MicroOp op, const uint64_t amount)
    {
        if (!inst || inst->op != MicroInstrOpcode::OpBinaryRegImm)
            return false;
        const MicroInstrOperand* ops = inst->ops(operands);
        return ops && ops[0].reg == sp && ops[1].opBits == MicroOpBits::B64 && ops[2].microOp == op && !ops[3].hasWideImmediateValue() &&
               ops[3].valueU64 == amount;
    }

    bool isPhysical(const MicroReg reg)
    {
        return reg.isValid() && !reg.isVirtual();
    }

    struct RecursiveArgument
    {
        MicroInstrRef address;
        MicroInstrRef firstCopy;
        MicroInstrRef call;
        MicroReg      value;
        int64_t       adjustment;
    };

    const MicroInstrOperand* operandsFor(const MicroStorage& storage, const MicroOperandStorage& operands, MicroInstrRef ref, MicroInstrOpcode opcode)
    {
        const auto* inst = ref.isValid() ? storage.ptr(ref) : nullptr;
        return inst && inst->op == opcode ? inst->ops(operands) : nullptr;
    }

    // Recognize an unchecked `self(n - step)` with a single qword argument.
    std::optional<RecursiveArgument> matchRecursiveArgument(const MicroPassContext& context, MicroInstrRef address, MicroReg parameter, MicroReg input, MicroReg preserve)
    {
        const auto& storage  = *context.instructions;
        const auto& operands = *context.operands;
        const auto* addr     = operandsFor(storage, operands, address, MicroInstrOpcode::LoadAddrRegMem);
        if (!addr || addr[1].reg != input || addr[2].opBits != MicroOpBits::B64 || !addr[0].reg.isVirtualInt() ||
            addr[0].reg == input || addr[0].reg == preserve)
            return {};

        const auto adjustment = static_cast<int64_t>(addr[3].valueU64);
        if (adjustment >= 0 || adjustment < -128)
            return {};

        MicroReg            value = addr[0].reg;
        const MicroInstrRef first = storage.findNextInstructionRef(address);
        for (MicroInstrRef ref = first; ref.isValid(); ref = storage.findNextInstructionRef(ref))
        {
            const auto* copy = operandsFor(storage, operands, ref, MicroInstrOpcode::LoadRegReg);
            if (!copy || copy[1].reg != value || copy[2].opBits != MicroOpBits::B64)
                return {};
            const MicroReg dest = copy[0].reg;
            if (dest == parameter)
            {
                const MicroInstrRef call = storage.findNextInstructionRef(ref);
                const auto*         ops  = operandsFor(storage, operands, call, MicroInstrOpcode::CallLocal);
                if (!ops || ops[0].callConv != context.callConvKind || ops[1].valueU32 != 1)
                    return {};
                return RecursiveArgument{address, first, call, addr[0].reg, adjustment};
            }
            if (!dest.isVirtualInt() || dest == input || dest == preserve || dest == addr[0].reg)
                return {};
            value = dest;
        }
        return {};
    }

    struct NestedRecursion
    {
        RecursiveArgument first;
        RecursiveArgument second;
        MicroInstrRef     result;
        MicroInstrRef     compare;
        MicroInstrRef     sumCopy;
        MicroCond         baseCondition;
        MicroCond         continueCondition;
    };

    // A one-argument recurrence with no work besides a base test, two decrementing
    // self-calls, and their sum. The exact instruction order excludes observable
    // operations that would need to be cloned or repeated by the inner loop.
    std::optional<NestedRecursion> matchNestedRecursion(const MicroPassContext& context, const CallConv& conv, MicroInstrRef entry, const PlainReturn& plain, const RecursiveReturn& tail, std::span<const MicroInstrRef> selfCalls)
    {
        const auto& storage  = *context.instructions;
        const auto& operands = *context.operands;
        if (storage.count() > 25 || plain.immediate || selfCalls.size() != 2 || context.builder->codeRelocations().size() != 2 ||
            conv.intArgRegs.empty())
            return {};

        const auto* input = operandsFor(storage, operands, entry, MicroInstrOpcode::LoadRegReg);
        if (!input || input[1].reg != conv.intArgRegs[0] || input[2].opBits != MicroOpBits::B64 || !input[0].reg.isVirtualInt())
            return {};
        const MicroReg      n          = input[0].reg;
        const MicroReg      parameter  = input[1].reg;
        const MicroInstrRef compareRef = storage.findNextInstructionRef(entry);
        const auto*         compare    = operandsFor(storage, operands, compareRef, MicroInstrOpcode::CmpRegImm);
        if (!compare || compare[0].reg != n || compare[1].opBits != MicroOpBits::B64 || compare[2].hasWideImmediateValue() ||
            compare[2].valueU64 > INT32_MAX)
            return {};
        const MicroInstrRef branchRef = storage.findNextInstructionRef(compareRef);
        const auto*         branch    = operandsFor(storage, operands, branchRef, MicroInstrOpcode::JumpCond);
        if (!branch || (branch[0].cpuCond != MicroCond::Greater && branch[0].cpuCond != MicroCond::GreaterOrEqual) ||
            storage.findNextInstructionRef(branchRef) != plain.defRef || storage.ptr(plain.defRef)->ops(operands)[1].reg != n)
            return {};
        const auto          exitCondition = branch[0].cpuCond == MicroCond::Greater ? MicroCond::LessOrEqual : MicroCond::Less;
        const MicroInstrRef release       = storage.findNextInstructionRef(plain.defRef);
        const MicroInstrRef ret           = storage.findNextInstructionRef(release);
        const MicroInstrRef body          = storage.findNextInstructionRef(ret);
        const auto*         label         = operandsFor(storage, operands, body, MicroInstrOpcode::Label);
        if (!label || label[0].valueU64 != branch[2].valueU64)
            return {};

        const auto first = matchRecursiveArgument(context, storage.findNextInstructionRef(body), parameter, n, MicroReg::invalid());
        if (!first || first->call == tail.callRef || !std::ranges::contains(selfCalls, first->call))
            return {};
        const MicroInstrRef firstResult = storage.findNextInstructionRef(first->call);
        const auto*         result      = operandsFor(storage, operands, firstResult, MicroInstrOpcode::LoadRegReg);
        if (!result || result[1].reg != conv.intReturn || result[2].opBits != MicroOpBits::B64 || !result[0].reg.isVirtualInt() ||
            result[0].reg == n || result[0].reg == first->value)
            return {};
        const auto second = matchRecursiveArgument(context, storage.findNextInstructionRef(firstResult), parameter, n, result[0].reg);
        if (!second || second->call != tail.callRef || first->adjustment <= second->adjustment)
            return {};

        const MicroInstrRef copyRef = storage.findNextInstructionRef(tail.resultRef);
        const auto*         copy    = operandsFor(storage, operands, copyRef, MicroInstrOpcode::LoadRegReg);
        if (!copy || copy[0].reg != tail.accumulated || copy[1].reg != result[0].reg || copy[2].opBits != MicroOpBits::B64 ||
            storage.findNextInstructionRef(copyRef) != tail.opRef || storage.findNextInstructionRef(tail.retRef).isValid() ||
            storage.ptr(tail.resultRef)->ops(operands)[0].reg == result[0].reg)
            return {};
        return NestedRecursion{*first, *second, firstResult, compareRef, copyRef, exitCondition, branch[0].cpuCond};
    }

    void insertNestedGuard(MicroPassContext& context, MicroInstrRef before, MicroInstrRef compare, MicroReg reg, MicroCond condition, uint64_t label)
    {
        auto&             storage  = *context.instructions;
        auto&             operands = *context.operands;
        const auto*       original = storage.ptr(compare)->ops(operands);
        MicroInstrOperand test[3]  = {{}, original[1], original[2]};
        test[0].reg                = reg;
        storage.insertDerivedBefore(operands, before, MicroInstrOpcode::CmpRegImm, test);
        MicroInstrOperand branch[3] = {};
        branch[0].cpuCond           = condition;
        branch[1].opBits            = MicroOpBits::B32;
        branch[2].valueU64          = label;
        storage.insertDerivedBefore(operands, before, MicroInstrOpcode::JumpCond, branch);
    }

    // Expand the remaining self-call into its accumulating loop. Both loops can
    // add directly to the outer accumulator because unchecked addition wraps.
    void expandNestedRecursion(MicroPassContext& context, const NestedRecursion& nested, MicroReg accumulator, MicroReg nextArgument)
    {
        auto&               storage  = *context.instructions;
        auto&               operands = *context.operands;
        const MicroInstrRef before   = nested.first.firstCopy;
        const uint64_t      topId    = context.builder->createLabel().get();
        const uint64_t      exitId   = context.builder->createLabel().get();
        const MicroReg      inner    = nested.first.value;
        const MicroReg      value    = storage.ptr(nested.result)->ops(operands)[0].reg;

        insertNestedGuard(context, before, nested.compare, inner, nested.baseCondition, exitId);
        MicroInstrOperand label[1] = {};
        label[0].valueU64          = topId;
        storage.insertDerivedBefore(operands, before, MicroInstrOpcode::Label, label);

        MicroInstrOperand address[4] = {};
        address[0].reg               = nextArgument;
        address[1].reg               = inner;
        address[2].opBits            = MicroOpBits::B64;
        address[3].valueU64          = static_cast<uint64_t>(nested.first.adjustment);
        storage.insertDerivedBefore(operands, before, MicroInstrOpcode::LoadAddrRegMem, address);
        storage.ptr(before)->ops(operands)[1].reg = nextArgument;

        const MicroInstrRef after  = storage.findNextInstructionRef(nested.result);
        MicroInstrOperand   add[4] = {};
        add[0].reg                 = accumulator;
        add[1].reg                 = value;
        add[2].opBits              = MicroOpBits::B64;
        add[3].microOp             = MicroOp::Add;
        storage.insertDerivedBefore(operands, after, MicroInstrOpcode::OpBinaryRegReg, add);
        address[0].reg      = inner;
        address[3].valueU64 = static_cast<uint64_t>(nested.second.adjustment);
        storage.insertDerivedBefore(operands, after, MicroInstrOpcode::LoadAddrRegMem, address);
        insertNestedGuard(context, after, nested.compare, inner, nested.continueCondition, topId);
        label[0].valueU64 = exitId;
        storage.insertDerivedBefore(operands, after, MicroInstrOpcode::Label, label);
        add[1].reg = inner;
        storage.insertDerivedBefore(operands, after, MicroInstrOpcode::OpBinaryRegReg, add);
    }

    // Keep the original guarded base return, and start the two loops below it.
    // The outer back edge updates a virtual register instead of re-entering
    // through the ABI argument register used by an actual call.
    void formNestedRecursion(MicroPassContext& context, const NestedRecursion& nested, const PlainReturn& plain, const RecursiveReturn& tail, MicroInstrRef entry, MicroReg accumulator, MicroReg nextArgument)
    {
        auto&               storage                       = *context.instructions;
        auto&               operands                      = *context.operands;
        const MicroReg      input                         = storage.ptr(entry)->ops(operands)[1].reg;
        const MicroReg      n                             = storage.ptr(entry)->ops(operands)[0].reg;
        const MicroInstrRef body                          = nested.first.address;
        storage.ptr(nested.compare)->ops(operands)[0].reg = input;
        storage.ptr(plain.defRef)->ops(operands)[1].reg   = input;
        storage.moveBefore(entry, body);

        MicroInstrOperand init[3] = {};
        init[0].reg               = accumulator;
        init[1].opBits            = MicroOpBits::B64;
        storage.insertDerivedBefore(operands, body, MicroInstrOpcode::LoadRegImm, init);
        MicroInstrOperand label[1] = {};
        label[0].valueU64          = context.builder->createLabel().get();
        storage.insertDerivedBefore(operands, body, MicroInstrOpcode::Label, label);
        expandNestedRecursion(context, nested, accumulator, nextArgument);

        storage.ptr(nested.second.address)->ops(operands)[0].reg = n;
        for (MicroInstrRef ref = nested.second.firstCopy; ref != tail.callRef;)
        {
            const MicroInstrRef next = storage.findNextInstructionRef(ref);
            storage.erase(ref);
            ref = next;
        }
        auto& relocs = context.builder->codeRelocations();
        std::erase_if(relocs, [&](const MicroRelocation& reloc) { return reloc.instructionRef == tail.callRef; });
        storage.erase(tail.callRef);
        storage.erase(tail.resultRef);

        storage.erase(nested.sumCopy);

        insertNestedGuard(context, tail.opRef, nested.compare, n, nested.continueCondition, label[0].valueU64);
        auto* add                                             = storage.ptr(tail.opRef)->ops(operands);
        add[0].reg                                            = n;
        add[1].reg                                            = accumulator;
        storage.ptr(tail.returnCopyRef)->ops(operands)[1].reg = n;
    }
}

Result MicroAccumulateRecursionPass::run(MicroPassContext& context)
{
    if (!context.builder || !context.instructions || !context.operands || !context.encoder || !context.sanitizerFunction)
        return Result::Continue;
    if (!context.builder->backendBuildCfg().runsCostlyOptimizations())
        return Result::Continue;

    MicroStorage&        storage  = *context.instructions;
    MicroOperandStorage& operands = *context.operands;
    const Symbol*        self     = context.sanitizerFunction;

    SmallVector<MicroInstrRef, 4> selfCalls;
    for (const MicroRelocation& reloc : context.builder->codeRelocations())
    {
        if (reloc.kind == MicroRelocation::Kind::LocalFunctionAddress && reloc.targetSymbol == self)
            selfCalls.push_back(reloc.instructionRef);
    }
    if (selfCalls.empty())
        return Result::Continue;

    const CallConv& conv = CallConv::get(context.callConvKind);
    const MicroReg  sp   = context.encoder->stackPointerReg();
    const MicroReg  ret  = conv.intReturn;

    // The body opens by reserving its frame.
    const MicroInstrRef firstRef = storage.view().begin().current;
    const MicroInstr*   first    = firstRef.isValid() ? storage.ptr(firstRef) : nullptr;
    if (!first || first->op != MicroInstrOpcode::OpBinaryRegImm)
        return Result::Continue;
    const MicroInstrOperand* firstOps = first->ops(operands);
    if (!firstOps || firstOps[3].hasWideImmediateValue())
        return Result::Continue;
    const uint64_t frame = firstOps[3].valueU64;
    if (!isStackAdjust(first, operands, sp, MicroOp::Subtract, frame))
        return Result::Continue;

    // Physical registers: the parameters read at entry, a call result read
    // right after its call, the stack pointer for the frame only.
    SmallVector<MicroReg, 8>      params;
    SmallVector<MicroInstrRef, 8> rets;
    bool                          inEntry  = true;
    MicroInstrRef                 previous = MicroInstrRef::invalid();
    for (auto it = storage.view().begin(), endIt = storage.view().end(); it != endIt; ++it)
    {
        const MicroInstrRef  ref  = it.current;
        const MicroInstr&    inst = *it;
        const MicroInstrDef& info = MicroInstr::info(inst.op);
        if (inst.op == MicroInstrOpcode::Label || info.flags.has(MicroInstrFlagsE::JumpInstruction))
            inEntry = false;

        if (inst.op == MicroInstrOpcode::Ret)
        {
            rets.push_back(ref);
            previous = ref;
            continue;
        }

        const MicroInstrUseDef useDef = inst.collectUseDef(operands, context.encoder);
        if (useDef.isCall)
        {
            previous = ref;
            continue;
        }

        const bool touchesStack = std::ranges::find(useDef.uses, sp) != useDef.uses.end() || std::ranges::find(useDef.defs, sp) != useDef.defs.end();
        if (touchesStack)
        {
            const MicroInstrRef nextRef = storage.findNextInstructionRef(ref);
            const MicroInstr*   next    = nextRef.isValid() ? storage.ptr(nextRef) : nullptr;
            const bool          release = isStackAdjust(&inst, operands, sp, MicroOp::Add, frame) && next && next->op == MicroInstrOpcode::Ret;
            if (ref != firstRef && !release)
                return Result::Continue;
            previous = ref;
            continue;
        }

        for (const MicroReg use : useDef.uses)
        {
            if (!isPhysical(use))
                continue;
            if (inEntry)
            {
                if (std::ranges::find(params, use) == params.end())
                    params.push_back(use);
                continue;
            }

            const MicroInstr* prev       = previous.isValid() ? storage.ptr(previous) : nullptr;
            const bool        callResult = use == ret && inst.op == MicroInstrOpcode::LoadRegReg && prev && MicroInstr::info(prev->op).flags.has(MicroInstrFlagsE::IsCallInstruction);
            if (!callResult)
                return Result::Continue;
        }

        previous = ref;
    }
    if (rets.empty())
        return Result::Continue;

    // Every return is either a plain one or the accumulated self-call.
    SmallVector<RecursiveReturn, 2> recursive;
    SmallVector<PlainReturn, 4>     plain;
    MicroOp                         accumulateOp   = MicroOp::Add;
    MicroOpBits                     accumulateBits = MicroOpBits::Zero;
    for (const MicroInstrRef retRef : rets)
    {
        const MicroInstrRef releaseRef = storage.findPreviousInstructionRef(retRef);
        if (!releaseRef.isValid() || !isStackAdjust(storage.ptr(releaseRef), operands, sp, MicroOp::Add, frame))
            return Result::Continue;
        const MicroInstrRef defRef = storage.findPreviousInstructionRef(releaseRef);
        const MicroInstr*   def    = defRef.isValid() ? storage.ptr(defRef) : nullptr;
        const auto*         defOps = def ? def->ops(operands) : nullptr;
        if (!def || !defOps || defOps[0].reg != ret)
            return Result::Continue;

        if (def->op == MicroInstrOpcode::LoadRegImm)
        {
            if (accumulateBits != MicroOpBits::Zero && defOps[1].opBits != accumulateBits)
                return Result::Continue;
            plain.push_back({defRef, true});
            continue;
        }
        if (def->op != MicroInstrOpcode::LoadRegReg || !defOps[1].reg.isVirtualInt())
            return Result::Continue;

        const MicroReg      source = defOps[1].reg;
        const MicroOpBits   bits   = defOps[2].opBits;
        const MicroInstrRef opRef  = storage.findPreviousInstructionRef(defRef);
        const MicroInstr*   op     = opRef.isValid() ? storage.ptr(opRef) : nullptr;
        const auto*         opOps  = op ? op->ops(operands) : nullptr;
        // Copies between virtual registers may sit between the call result
        // and the operation; they stay, and the jump back goes after them.
        MicroInstrRef resRef = opRef.isValid() ? storage.findPreviousInstructionRef(opRef) : MicroInstrRef::invalid();
        for (uint32_t copies = 0; resRef.isValid() && copies < 4; ++copies)
        {
            const MicroInstr* scan    = storage.ptr(resRef);
            const auto*       scanOps = scan->ops(operands);
            if (scan->op != MicroInstrOpcode::LoadRegReg || !scanOps || !scanOps[0].reg.isVirtualInt() || !scanOps[1].reg.isVirtualInt())
                break;
            resRef = storage.findPreviousInstructionRef(resRef);
        }
        const MicroInstr*   res     = resRef.isValid() ? storage.ptr(resRef) : nullptr;
        const auto*         resOps  = res ? res->ops(operands) : nullptr;
        const MicroInstrRef callRef = resRef.isValid() ? storage.findPreviousInstructionRef(resRef) : MicroInstrRef::invalid();

        uint64_t   identity   = 0;
        const bool selfCalled = callRef.isValid() && std::ranges::find(selfCalls, callRef) != selfCalls.end() &&
                                storage.ptr(callRef)->op == MicroInstrOpcode::CallLocal;
        const bool shaped = op && opOps && res && resOps && selfCalled && op->op == MicroInstrOpcode::OpBinaryRegReg &&
                            res->op == MicroInstrOpcode::LoadRegReg && resOps[1].reg == ret && resOps[0].reg.isVirtualInt() &&
                            opOps[0].reg == source && opOps[2].opBits == bits && identityOf(opOps[3].microOp, bits, identity);
        if (shaped && (bits == MicroOpBits::B32 || bits == MicroOpBits::B64))
        {
            const MicroReg result = resOps[0].reg;
            MicroReg       other  = MicroReg::invalid();
            if (opOps[1].reg == result && source != result)
                other = source;
            else if (source == result && opOps[1].reg != result)
                other = opOps[1].reg;
            for (MicroInstrRef scan = storage.findNextInstructionRef(resRef); other.isValid() && scan != opRef; scan = storage.findNextInstructionRef(scan))
            {
                const auto* scanOps = storage.ptr(scan)->ops(operands);
                if (scanOps[0].reg == result || scanOps[1].reg == result)
                    other = MicroReg::invalid();
            }
            if (other.isVirtualInt())
            {
                if (accumulateBits != MicroOpBits::Zero && (bits != accumulateBits || opOps[3].microOp != accumulateOp))
                    return Result::Continue;
                accumulateBits = bits;
                accumulateOp   = opOps[3].microOp;
                recursive.push_back({callRef, resRef, opRef, defRef, releaseRef, retRef, other});
                continue;
            }
        }

        if (accumulateBits != MicroOpBits::Zero && bits != accumulateBits)
            return Result::Continue;
        plain.push_back({defRef, false});
    }
    if (recursive.empty())
        return Result::Continue;

    // The plain returns must agree with the accumulation width.
    for (const PlainReturn& p : plain)
    {
        const MicroInstrOperand* ops  = storage.ptr(p.defRef)->ops(operands);
        const MicroOpBits        bits = p.immediate ? ops[1].opBits : ops[2].opBits;
        if (bits != accumulateBits)
            return Result::Continue;
    }

    // The jump back must find every parameter where the entry reads it: the
    // self-call's argument setup writes them since the last call or label.
    for (const RecursiveReturn& r : recursive)
    {
        SmallVector<MicroReg, 8> written;
        for (MicroInstrRef scan = storage.findPreviousInstructionRef(r.callRef); scan.isValid(); scan = storage.findPreviousInstructionRef(scan))
        {
            const MicroInstr& inst = *storage.ptr(scan);
            if (inst.op == MicroInstrOpcode::Label || MicroInstr::info(inst.op).flags.has(MicroInstrFlagsE::JumpInstruction))
                break;
            const MicroInstrUseDef useDef = inst.collectUseDef(operands, context.encoder);
            if (useDef.isCall)
                break;
            for (const MicroReg def : useDef.defs)
            {
                if (isPhysical(def))
                    written.push_back(def);
            }
        }
        for (const MicroReg param : params)
        {
            if (std::ranges::find(written, param) == written.end())
                return Result::Continue;
        }
        if (r.accumulated == ret)
            return Result::Continue;
    }

    const MicroInstrRef            bodyRef = storage.findNextInstructionRef(firstRef);
    std::optional<NestedRecursion> nested;
    if (accumulateOp == MicroOp::Add && accumulateBits == MicroOpBits::B64 && params.size() == 1 &&
        recursive.size() == 1 && plain.size() == 1 && !context.builder->backendBuildCfg().debugInfo)
        nested = matchNestedRecursion(context, conv, bodyRef, plain.front(), recursive.front(), selfCalls);

    uint64_t identity = 0;
    identityOf(accumulateOp, accumulateBits, identity);
    uint32_t nextInt   = 0;
    uint32_t nextFloat = 0;
    MicroPassHelpers::computeNextVirtualRegIndices(context, nextInt, nextFloat);
    if (nextInt + 1 + plain.size() > MicroReg::K_MAX_INDEX)
        return Result::Continue;

    const MicroReg accumulator = MicroReg::virtualIntReg(nextInt++);
    if (nested)
    {
        formNestedRecursion(context, *nested, plain.front(), recursive.front(), bodyRef, accumulator, MicroReg::virtualIntReg(nextInt));
        context.passChanged = true;
        context.builder->invalidateControlFlowGraph();
        return Result::Continue;
    }

    const uint64_t loopId = context.builder->createLabel().get();
    {
        MicroInstrOperand init[3] = {};
        init[0].reg               = accumulator;
        init[1].opBits            = accumulateBits;
        init[2].setImmediateValue(ApInt(identity, getNumBits(accumulateBits)));
        storage.insertDerivedBefore(operands, bodyRef, MicroInstrOpcode::LoadRegImm, init);
        MicroInstrOperand label[1] = {};
        label[0].valueU64          = loopId;
        storage.insertDerivedBefore(operands, bodyRef, MicroInstrOpcode::Label, label);
    }

    // A plain return yields its value combined with the accumulator.
    for (const PlainReturn& p : plain)
    {
        const MicroInstrOperand* ops    = storage.ptr(p.defRef)->ops(operands);
        const MicroReg           value  = MicroReg::virtualIntReg(nextInt++);
        MicroInstrOperand        def[3] = {};
        def[0].reg                      = value;
        if (p.immediate)
        {
            def[1].opBits = accumulateBits;
            def[2]        = ops[2];
            storage.insertDerivedBefore(operands, p.defRef, MicroInstrOpcode::LoadRegImm, def);
        }
        else
        {
            def[1].reg    = ops[1].reg;
            def[2].opBits = accumulateBits;
            storage.insertDerivedBefore(operands, p.defRef, MicroInstrOpcode::LoadRegReg, def);
        }
        MicroInstrOperand combine[4] = {};
        combine[0].reg               = value;
        combine[1].reg               = accumulator;
        combine[2].opBits            = accumulateBits;
        combine[3].microOp           = accumulateOp;
        storage.insertDerivedBefore(operands, p.defRef, MicroInstrOpcode::OpBinaryRegReg, combine);
        MicroInstrOperand copy[3] = {};
        copy[0].reg               = ret;
        copy[1].reg               = value;
        copy[2].opBits            = accumulateBits;
        storage.insertDerivedBefore(operands, p.defRef, MicroInstrOpcode::LoadRegReg, copy);
        storage.erase(p.defRef);
    }

    // The accumulated self-call folds its other operand in and starts over.
    auto& relocs = context.builder->codeRelocations();
    for (const RecursiveReturn& r : recursive)
    {
        MicroInstrOperand combine[4] = {};
        combine[0].reg               = accumulator;
        combine[1].reg               = r.accumulated;
        combine[2].opBits            = accumulateBits;
        combine[3].microOp           = accumulateOp;
        storage.insertDerivedBefore(operands, r.opRef, MicroInstrOpcode::OpBinaryRegReg, combine);
        MicroInstrOperand jump[3] = {};
        jump[0].cpuCond           = MicroCond::Unconditional;
        jump[1].opBits            = MicroOpBits::B32;
        jump[2].valueU64          = loopId;
        storage.insertDerivedBefore(operands, r.opRef, MicroInstrOpcode::JumpCond, jump);

        std::erase_if(relocs, [&](const MicroRelocation& reloc) { return reloc.instructionRef == r.callRef; });
        storage.erase(r.callRef);
        storage.erase(r.resultRef);
        storage.erase(r.opRef);
        storage.erase(r.returnCopyRef);
        storage.erase(r.releaseRef);
        storage.erase(r.retRef);
    }

    context.passChanged = true;
    context.builder->invalidateControlFlowGraph();
    return Result::Continue;
}

SWC_END_NAMESPACE();
