#include "pch.h"
#include "Backend/Sanitizer/Checks/Check.UseAfterFree.h"
#include "Backend/ABI/CallConv.h"
#include "Backend/Micro/MicroInstr.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Sanitizer/Sanitizer.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/Sema/Symbol/Symbol.Struct.h"
#include "Compiler/Sema/Type/TypeInfo.h"
#include "Compiler/Sema/Type/TypeManager.h"
#include "Main/TaskContext.h"
#include "Support/Report/Diagnostic.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    // A pointer return is the only one that can carry a released address out of the
    // frame; an integer return holding one is the caller's explicit business, exactly as
    // the frame-address rule reads it.
    bool returnsPointer(Sanitizer& sanitizer, const SymbolFunction& fn)
    {
        const TypeRef returnTypeRef = fn.returnTypeRef();
        if (!returnTypeRef.isValid())
            return false;

        const TypeInfo& returnType = sanitizer.ctx().typeMgr().unwrapAliasEnumTypeOrSelf(sanitizer.ctx(), returnTypeRef);
        return returnType.isAnyPointer() || returnType.isReference();
    }
}

void UseAfterFreeCheck::run(Sanitizer& sanitizer, const SanitizerState& state, const MicroInstr& inst, const MicroInstrDef& def, const MicroInstrOperand* ops)
{
    // Handing a released address back to the caller is the same fault as handing back a
    // frame address, on the other kind of storage: the value is dead the moment it
    // crosses the return, and nothing the caller does with it can be right.
    if (inst.op == MicroInstrOpcode::Ret)
    {
        const SymbolFunction* fn = sanitizer.passContext().sanitizerFunction;
        if (!fn || !returnsPointer(sanitizer, *fn))
            return;

        const CallConv&         callConv   = CallConv::get(sanitizer.passContext().callConvKind);
        const SanitizerRegInfo* returnInfo = Sanitizer::regInfo(state, callConv.intReturn);
        if (!returnInfo)
            return;

        if (returnInfo->releasedPointer)
        {
            sanitizer.report(inst, DiagnosticId::sanity_err_return_released, returnInfo->releasedOrigin, DiagnosticId::sanity_note_pointer_released_here);
            return;
        }

        const auto released = returnInfo->hasPointerOriginSlot ? state.freedPtrSlots.find(returnInfo->pointerOriginSlot) : state.freedPtrSlots.end();
        if (released != state.freedPtrSlots.end())
            sanitizer.report(inst, DiagnosticId::sanity_err_return_released, released->second, DiagnosticId::sanity_note_pointer_released_here);
        return;
    }

    if (!ops)
        return;

    if (inst.op == MicroInstrOpcode::SanityRelease)
    {
        int64_t slot = 0;
        if (!sanitizer.resolveStackSlot(state, ops[0].reg, ops[1].valueU64, slot))
            return;
        const SanitizerValue* value = state.stack.find(slot);
        if (value && value->isZero())
            return;
        const auto freed = state.freedPtrSlots.find(slot);
        if (freed != state.freedPtrSlots.end())
        {
            sanitizer.report(inst, DiagnosticId::sanity_err_double_free, freed->second, DiagnosticId::sanity_note_pointer_released_here);
            return;
        }
        const auto  reg  = state.aliasPtrRegs.find(slot);
        const auto* info = reg != state.aliasPtrRegs.end() ? Sanitizer::regInfo(state, reg->second) : nullptr;
        if (info && info->releasedPointer)
        {
            sanitizer.report(inst, DiagnosticId::sanity_err_double_free, info->releasedOrigin, DiagnosticId::sanity_note_pointer_released_here);
            return;
        }
        const auto location = state.aliasPtrLocations.find(slot);
        if (location != state.aliasPtrLocations.end())
        {
            if (const auto* origin = state.findFreedPtrLocation(location->second))
                sanitizer.report(inst, DiagnosticId::sanity_err_double_free, *origin, DiagnosticId::sanity_note_pointer_released_here);
        }
        return;
    }

    // Handing an already-freed pointer to a freeing callee again: double free. The
    // state is the PRE-call one, so the argument registers still carry their slots.
    if (def.flags.has(MicroInstrFlagsE::IsCallInstruction))
    {
        const Symbol* target = sanitizer.currentCallTarget();
        const auto*   fn     = target ? target->safeCast<SymbolFunction>() : nullptr;
        if (!fn)
            return;

        const uint64_t freesMask = fn->freesParamsMask();
        for (uint64_t remaining = freesMask; remaining; remaining &= remaining - 1)
        {
            const size_t i = std::countr_zero(remaining);

            MicroReg argReg;
            if (!sanitizer.callParameterRegister(argReg, *fn, ops[0].callConv, i))
                continue;
            const SanitizerRegInfo* argInfo = Sanitizer::regInfo(state, argReg);
            if (!argInfo)
                continue;

            // A global's address never came from the allocator: releasing it has it write
            // its own bookkeeping over storage it never handed out. The value analysis
            // proves the provenance, so no summary is needed to say it. ABI argument
            // registers are physical, so the virtual stack-base override cannot apply.
            if (argInfo->value.kind == SanitizerValueKind::GlobalAddr)
            {
                sanitizer.report(inst, DiagnosticId::sanity_err_free_global);
                return;
            }

            if (argInfo->releasedPointer)
            {
                sanitizer.report(inst, DiagnosticId::sanity_err_double_free, argInfo->releasedOrigin, DiagnosticId::sanity_note_pointer_released_here);
                return;
            }

            const auto freed = argInfo->hasOriginSlot ? state.freedPtrSlots.find(argInfo->originSlot) : state.freedPtrSlots.end();
            if (freed != state.freedPtrSlots.end())
            {
                sanitizer.report(inst, DiagnosticId::sanity_err_double_free, freed->second, DiagnosticId::sanity_note_pointer_released_here);
                return;
            }

            const SourceCodeRef* freedLocation = argInfo->hasOriginLocation ? state.findFreedPtrLocation(argInfo->originLocation) : nullptr;
            if (freedLocation)
            {
                sanitizer.report(inst, DiagnosticId::sanity_err_double_free, *freedLocation, DiagnosticId::sanity_note_pointer_released_here);
                return;
            }
        }

        // A field release has the same obligation as a direct frees-parameter effect:
        // if this receiver still holds a value proven dead by an earlier field release,
        // the call would free the same block again. Resets clear the receiver field only;
        // they do not make copied struct fields live again.
        const auto checkFieldEffects = [&](std::span<const SymbolFunction::ReturnFieldBorrow> effects) {
            for (const SymbolFunction::ReturnFieldBorrow& effect : effects)
            {
                if (effect.paramIndex >= fn->parameters().size())
                    continue;

                MicroReg argReg;
                if (!sanitizer.callParameterRegister(argReg, *fn, ops[0].callConv, effect.paramIndex))
                    continue;
                const SanitizerRegInfo* argInfo = Sanitizer::regInfo(state, argReg);
                if (!argInfo)
                    continue;

                const TypeInfo& paramType = sanitizer.ctx().typeMgr().unwrapAliasEnumTypeOrSelf(sanitizer.ctx(), fn->parameters()[effect.paramIndex]->typeRef());
                if (!paramType.isPointerOrReference())
                    continue;
                const TypeInfo& payloadType = sanitizer.ctx().typeMgr().unwrapAliasEnumTypeOrSelf(sanitizer.ctx(), paramType.payloadTypeRef());
                if (!payloadType.isStruct())
                    continue;
                const SymbolStruct& payloadStruct = payloadType.payloadSymStruct();

                const SymbolVariable* field = nullptr;
                for (const SymbolVariable* candidate : payloadStruct.fields())
                    if (candidate && candidate->name(sanitizer.ctx()) == effect.fieldName)
                    {
                        field = candidate;
                        break;
                    }
                if (!field)
                    continue;

                // A type with its own drop can release a field under a condition the summary does
                // not carry, so its fields are left alone unless the declaration says the field
                // owns its pointee: 'Swag.Owns' makes a release of it final.
                if ((payloadStruct.opDrop() || payloadStruct.hasDynamicStorage()) && !field->attributes().hasRtFlag(RtAttributeFlagsE::Owns))
                    continue;

                // The drop of an owner runs on every path, after whatever the program did
                // to it, and is written to release only what is still held. What it finds
                // released is its own business, not a second release by the caller.
                if (payloadStruct.opDrop() == fn)
                    continue;

                SanitizerLocation fieldLocation;
                bool              haveLocation = false;
                if (argInfo->value.isStackAddr())
                {
                    fieldLocation.fromSlot = true;
                    fieldLocation.slot     = argInfo->value.stackOffset;
                    fieldLocation.offset   = field->offset();
                    haveLocation           = true;
                }
                else if (argInfo->hasOriginSlot)
                {
                    fieldLocation.fromSlot = true;
                    fieldLocation.slot     = argInfo->originSlot;
                    fieldLocation.offset   = field->offset();
                    haveLocation           = true;
                }
                else if (argInfo->hasAddressLocation)
                {
                    fieldLocation = argInfo->addressLocation;
                    fieldLocation.offset += field->offset();
                    haveLocation = true;
                }
                if (!haveLocation)
                    continue;

                const SourceCodeRef* released = nullptr;
                if (fieldLocation.fromSlot)
                {
                    const auto freed = state.freedPtrSlots.find(fieldLocation.slot + fieldLocation.offset);
                    if (freed != state.freedPtrSlots.end())
                        released = &freed->second;

                    if (!released)
                        if (const auto alias = state.aliasPtrLocations.find(fieldLocation.slot + fieldLocation.offset); alias != state.aliasPtrLocations.end())
                            released = state.findFreedPtrLocation(alias->second);
                }
                else
                    released = state.findFreedPtrLocation(fieldLocation);

                if (released)
                {
                    sanitizer.report(inst, DiagnosticId::sanity_err_double_free, *released, DiagnosticId::sanity_note_pointer_released_here);
                    return true;
                }
            }
            return false;
        };

        if (checkFieldEffects(fn->freedParamFields()) || checkFieldEffects(fn->importedFreedParamFields()))
            return;

        return;
    }

    // Dereferencing a pointer reloaded from a freed slot, whatever shape the access takes.
    // Reading a FIELD of a freed object, or an ELEMENT of a freed buffer, is what a real
    // use-after-free almost always looks like, and the indexed forms carry no base+offset
    // flag: asking the table alone would answer only for a plain dereference.
    uint8_t baseOperandIndex = 0;
    if (!MicroPassHelpers::dereferenceBaseOperandIndex(baseOperandIndex, inst.op, def))
        return;

    const SanitizerRegInfo* baseInfo = Sanitizer::regInfo(state, ops[baseOperandIndex].reg);
    if (!baseInfo)
        return;

    if (baseInfo->releasedPointer)
    {
        sanitizer.report(inst, DiagnosticId::sanity_err_use_after_free, baseInfo->releasedOrigin, DiagnosticId::sanity_note_pointer_released_here);
        return;
    }

    const auto freed = baseInfo->hasPointerOriginSlot ? state.freedPtrSlots.find(baseInfo->pointerOriginSlot) : state.freedPtrSlots.end();
    if (freed != state.freedPtrSlots.end())
    {
        sanitizer.report(inst, DiagnosticId::sanity_err_use_after_free, freed->second, DiagnosticId::sanity_note_pointer_released_here);
        return;
    }

    const auto maybeFreed = baseInfo->hasPointerOriginSlot ? state.maybeFreedPtrSlots.find(baseInfo->pointerOriginSlot) : state.maybeFreedPtrSlots.end();
    if (maybeFreed != state.maybeFreedPtrSlots.end())
    {
        sanitizer.report(inst, DiagnosticId::sanity_warn_possible_use_after_free);
        return;
    }

    // The pointer came out of an object rather than out of the frame: same proof, other
    // kind of storage.
    const SourceCodeRef* freedLocation = baseInfo->hasOriginLocation ? state.findFreedPtrLocation(baseInfo->originLocation) : nullptr;
    if (freedLocation)
        sanitizer.report(inst, DiagnosticId::sanity_err_use_after_free, *freedLocation, DiagnosticId::sanity_note_pointer_released_here);
}

SWC_END_NAMESPACE();
