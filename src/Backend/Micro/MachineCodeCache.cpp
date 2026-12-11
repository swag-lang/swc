#include "pch.h"
#include "Backend/Micro/MachineCodeCache.h"
#include "Backend/ABI/ABITypeNormalize.h"
#include "Backend/Micro/MachineCode.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/RuntimeName.h"
#include "Compiler/Lexer/SourceView.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/Sema/Symbol/Symbol.Struct.h"
#include "Compiler/Sema/Symbol/Symbol.Variable.h"
#include "Compiler/SourceFile.h"
#include "Main/Command/CommandLine.h"
#include "Main/CompilerCache.h"
#include "Main/CompilerCacheStore.h"
#include "Main/CompilerInstance.h"
#include "Main/FileSystem.h"
#include "Main/WorkspaceLayout.h"
#include "Support/Core/PointerSet.h"
#include "Support/Core/SmallVector.h"
#include "Support/Core/Utf8Helper.h"
#include "Support/Math/Sha256.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    constexpr uint64_t K_MAGIC                  = 0x3945444f434d5753; // SWMCODE9
    constexpr uint32_t K_CHECKSUM_OFFSET        = 60;
    constexpr uint32_t K_HEADER_SIZE            = K_CHECKSUM_OFFSET + 32;
    constexpr uint32_t K_RELOCATION_SIZE        = 28;
    constexpr uint32_t K_SOURCE_SIZE            = 12;
    constexpr uint32_t K_MAX_IMAGE_SIZE         = 64 * 1024 * 1024;
    constexpr uint32_t K_GENERATED_CONSTANT     = 1u << 31;
    constexpr uint32_t K_CONSTANT_HEADER_SIZE   = 12;
    constexpr uint64_t K_POINTER_SENTINEL_LIMIT = 4096;

    void appendString(ByteArray& out, const std::string_view text)
    {
        out.appendLe32(static_cast<uint32_t>(text.size()));
        out.append(text);
    }

    void appendGlobalEffects(ByteArray& out, std::span<const SymbolVariable* const> globals)
    {
        std::vector<const SymbolVariable*> ordered(globals.begin(), globals.end());
        std::ranges::sort(ordered, [](const SymbolVariable* left, const SymbolVariable* right) {
            return std::tuple{left->globalStorageKind(), left->offset()} < std::tuple{right->globalStorageKind(), right->offset()};
        });
        out.appendLe32(static_cast<uint32_t>(ordered.size()));
        for (const SymbolVariable* global : ordered)
        {
            out.appendLe32(static_cast<uint32_t>(global->globalStorageKind()));
            out.appendLe32(global->offset());
        }
    }

    void appendGlobalKeys(ByteArray& out, std::span<const std::string> keys)
    {
        std::vector<std::string> ordered(keys.begin(), keys.end());
        std::ranges::sort(ordered);
        ordered.erase(std::unique(ordered.begin(), ordered.end()), ordered.end());
        out.appendLe32(static_cast<uint32_t>(ordered.size()));
        for (const std::string& key : ordered)
            appendString(out, key);
    }

    template<typename T>
    void writeIdentityField(std::byte*& cursor, T value)
    {
        if constexpr (sizeof(T) > 1 && std::endian::native != std::endian::little)
            value = std::byteswap(value);
        std::memcpy(cursor, &value, sizeof(T));
        cursor += sizeof(T);
    }

    bool appendInstructionIdentity(ByteArray& out, const MicroInstr& instruction, const MicroOperandStorage& storage, const bool hasRelocation)
    {
        constexpr size_t headerSize  = 5 * sizeof(uint8_t) + sizeof(uint16_t);
        constexpr size_t operandSize = sizeof(uint64_t) + sizeof(uint32_t);
        constexpr size_t maxOperands = std::numeric_limits<decltype(instruction.numOperands)>::max();

        // Keep fixed fields together until a wide immediate needs its separate text.
        std::array<std::byte, headerSize + maxOperands * operandSize> encoded;
        auto*                                                         cursor = encoded.data();
        const auto&                                                   source = instruction.debugSourceInfo;
        writeIdentityField(cursor, static_cast<uint8_t>(instruction.op));
        writeIdentityField(cursor, instruction.numOperands);
        writeIdentityField(cursor, static_cast<uint8_t>(instruction.compilerSafetyCall));
        writeIdentityField(cursor, static_cast<uint8_t>(instruction.frameWriteGuard));
        writeIdentityField(cursor, static_cast<uint16_t>(source.hasSanityMaskOverride ? source.sanityMaskOverride : 0));
        writeIdentityField(cursor, static_cast<uint8_t>(source.hasSanityMaskOverride));

        const auto* operands = instruction.ops(storage);
        for (uint32_t index = 0; index < instruction.numOperands; ++index)
        {
            // Relocatable pointer loads carry their process address in operand 2.
            if (instruction.op == MicroInstrOpcode::LoadRegPtrReloc && index == 2)
            {
                if (!hasRelocation)
                    return false;
                continue;
            }
            const MicroInstrOperand& operand = operands[index];
            const uint32_t           width   = operand.valueInt.bitWidth();
            writeIdentityField(cursor, operand.valueU64);
            writeIdentityField(cursor, width);
            if (width > 64)
            {
                out.append(std::span(encoded.data(), cursor));
                appendString(out, operand.valueInt.toString().view());
                cursor = encoded.data();
            }
        }
        out.append(std::span(encoded.data(), cursor));
        return true;
    }

    uint64_t sourceKey(const SourceCodeRef& source)
    {
        return (static_cast<uint64_t>(source.srcViewRef.get()) << 32) | source.tokRef.get();
    }

    void appendTypeQualifiers(ByteArray& out, TaskContext& ctx, const TypeRef typeRef, const ABITypeNormalize::Usage usage, CallConvKind callConvKind)
    {
        out.appendLe32(typeRef.isValid());
        if (typeRef.isInvalid())
            return;
        out.appendLe32(ctx.typeMgr().get(typeRef).flags().get());
        out.appendLe32(ctx.typeMgr().unwrapAliasEnumTypeOrSelf(ctx, typeRef).flags().get());
        const auto shape = ABITypeNormalize::normalize(ctx, CallConv::get(callConvKind), ctx.typeMgr().get(typeRef), usage);
        out.pushBack(static_cast<std::byte>(shape.isVoid));
        out.pushBack(static_cast<std::byte>(shape.isFloat));
        out.pushBack(static_cast<std::byte>(shape.isSigned));
        out.pushBack(static_cast<std::byte>(shape.isIndirect));
        out.pushBack(static_cast<std::byte>(shape.needsIndirectCopy));
        out.pushBack(static_cast<std::byte>(shape.numBits));
        out.pushBack(static_cast<std::byte>(shape.systemVClasses));
        out.appendLe32(shape.indirectSize);
        out.appendLe32(shape.indirectAlign);
    }

    // The static sanitizer follows storage fields when proving a loaded pointer
    // non-null. Named runtime type hashes intentionally omit those layouts.
    bool appendStorageType(ByteArray& out, TaskContext& ctx, const TypeRef typeRef, const uint32_t depth = 0)
    {
        if (typeRef.isInvalid() || depth >= 128)
            return false;
        const TypeInfo& type = ctx.typeMgr().unwrapAliasEnumTypeOrSelf(ctx, typeRef);
        out.appendLe32(static_cast<uint32_t>(type.kind()));
        out.appendLe32(type.flags().get());
        out.appendLe64(type.sizeOf(ctx));
        out.appendLe32(type.alignOf(ctx));
        if (type.isStruct())
        {
            const SymbolStruct& structure = type.payloadSymStruct();
            out.appendLe32(structure.isUnion());
            out.appendLe32(static_cast<uint32_t>(structure.fields().size()));
            for (const SymbolVariable* field : structure.fields())
            {
                out.appendLe32(field->offset());
                out.appendLe32(field->hasExtraFlag(SymbolVariableFlagsE::LateInit));
                if (!appendStorageType(out, ctx, field->typeRef(), depth + 1))
                    return false;
            }
        }
        else if (type.isArray())
        {
            out.appendLe32(static_cast<uint32_t>(type.payloadArrayDims().size()));
            for (const uint64_t dimension : type.payloadArrayDims())
                out.appendLe64(dimension);
            return appendStorageType(out, ctx, type.payloadArrayElemTypeRef(), depth + 1);
        }
        return true;
    }

    bool appendFunction(ByteArray& out, TaskContext& ctx, const SymbolFunction& function)
    {
        // Expression evaluators created for '#run' have a result type but no
        // ordinary callable signature. They are not module interface functions.
        if (function.typeRef().isInvalid() || !function.isSemaCompleted() || (function.isGenericRoot() && !function.isGenericInstance()))
            return false;
        appendString(out, function.getFullScopedName(ctx).view());
        out.appendLe32(ctx.typeMgr().get(function.typeRef()).runtimeHash(ctx));
        out.appendLe32(static_cast<uint32_t>(function.callConvKind()));
        out.appendLe32(function.attributes().hasRtFlag(RtAttributeFlagsE::ReadOnly));
        out.appendLe32(function.neverReturnsSuccess());
        // The sanitizer consumes release summaries even when the call's IR and
        // signature are unchanged after a callee body edit.
        out.appendLe64(function.freesParamsMask());
        out.appendLe64(function.freesIndirectParamsMask());
        appendGlobalEffects(out, function.freedGlobals());
        appendGlobalEffects(out, function.writtenGlobals());
        appendGlobalKeys(out, function.returnGlobalKeys());
        appendGlobalKeys(out, function.importedReturnGlobalKeys());
        appendGlobalKeys(out, function.importedFreeGlobalKeys());
        appendGlobalKeys(out, function.importedWriteGlobalKeys());
        appendGlobalKeys(out, function.resetGlobalKeys());
        appendGlobalKeys(out, function.importedResetGlobalKeys());
        // Runtime type identity deliberately ignores nullability. The static
        // sanitizer consumes it, so the emitted-code identity keeps it here.
        appendTypeQualifiers(out, ctx, function.returnTypeRef(), ABITypeNormalize::Usage::Return, function.callConvKind());
        out.appendLe32(static_cast<uint32_t>(function.parameters().size()));
        for (const SymbolVariable* parameter : function.parameters())
            appendTypeQualifiers(out, ctx, parameter->typeRef(), ABITypeNormalize::Usage::Argument, function.callConvKind());
        if (function.isForeign())
        {
            appendString(out, function.resolveForeignModuleName(ctx).view());
            appendString(out, function.resolveForeignFunctionName(ctx).view());
        }
        return true;
    }

    bool constantSource(TaskContext& ctx, DataSegmentRef& out, const MicroRelocation& target)
    {
        if (target.hasConstantSource())
        {
            out = {.shardIndex = target.constantShard, .offset = target.constantOffset};
            return out.shardIndex < ConstantStorageLayout::SHARD_COUNT;
        }
        return ctx.cstMgr().resolveConstantDataSegmentRef(out, target.constantRef, reinterpret_cast<const void*>(target.targetAddress));
    }

    bool isGlobalRelocation(const MicroRelocation& relocation)
    {
        return relocation.kind == MicroRelocation::Kind::GlobalZeroAddress || relocation.kind == MicroRelocation::Kind::GlobalInitAddress;
    }

    // The global storage allocation a relocation targets. Workers allocate globals in the
    // order they reach their variables, so where an allocation sits is never an identity;
    // the native layout places each one on its own as well.
    bool globalAllocation(TaskContext& ctx, DataSegmentAllocation& out, const MicroRelocation& relocation)
    {
        const DataSegment& segment = relocation.kind == MicroRelocation::Kind::GlobalInitAddress ? ctx.compiler().globalInitSegment() : ctx.compiler().globalZeroSegment();
        return relocation.targetAddress <= std::numeric_limits<uint32_t>::max() && segment.findAllocation(out, static_cast<uint32_t>(relocation.targetAddress));
    }

    // Number directly referenced allocations and constant refs in instruction order.
    // Equal bytes can belong to distinct allocations. Value numbering depends on
    // those identities, so the key preserves equality without persisting addresses.
    struct InputIdentity
    {
        TaskContext*                                        ctx = nullptr;
        FlatKeyMap<uint32_t, uint64_t>                      allocations;
        FlatKeyMap<uint32_t>                                constantRefs;
        std::unordered_map<const SymbolFunction*, uint32_t> functions;
        FlatKeyMap<uint32_t, uint64_t>                      sources;
        std::unordered_map<uint64_t, uint32_t>              globals;
        // Valid source refs cannot pack to the all-ones sentinel.
        uint64_t lastSourceBinding = std::numeric_limits<uint64_t>::max();
        uint32_t lastSourceIndex   = 0;

        void appendSource(ByteArray& out, const DebugSourceInfo& source)
        {
            out.appendLe32(source.debugNoStep);
            out.appendLe32(source.isValid());
            if (!source.isValid())
                return;
            // Cached ranges are rebound by input index. Preserve source-sharing
            // topology, including the declaration fallback, rather than paths
            // or token offsets that change when an API is republished.
            // Lowering often emits several instructions at one source point.
            // Its ordinal stays fixed once inserted, including across invalid refs.
            const uint64_t binding = sourceKey(source.sourceCodeRef);
            if (binding != lastSourceBinding)
            {
                // One-based ordinals leave zero available for a new slot.
                const auto nextOrdinal = static_cast<uint32_t>(sources.size()) + 1;
                auto&      ordinal     = sources.getOrInsert(binding);
                if (!ordinal)
                    ordinal = nextOrdinal;
                lastSourceBinding = binding;
                lastSourceIndex   = ordinal - 1;
            }
            out.appendLe32(lastSourceIndex);
        }

        // A global is the allocation it lies in, numbered in traversal order, and the offset
        // inside it. Optimizer facts about globals compare targets for equality or byte
        // ranges for overlap, and two allocations never overlap wherever they are placed.
        bool appendGlobal(ByteArray& out, const MicroRelocation& target)
        {
            DataSegmentAllocation allocation;
            if (!globalAllocation(*ctx, allocation, target))
                return false;
            const uint64_t key           = (static_cast<uint64_t>(target.kind) << 32) | allocation.offset;
            const auto [entry, inserted] = globals.emplace(key, static_cast<uint32_t>(globals.size()));
            out.appendLe32(entry->second);
            out.appendLe32(static_cast<uint32_t>(target.targetAddress - allocation.offset));
            out.appendLe32(inserted);
            if (inserted)
            {
                out.appendLe32(allocation.size);
                out.appendLe32(allocation.align);
            }
            return true;
        }

        bool appendFunctionTarget(ByteArray& out, const SymbolFunction& function)
        {
            const auto [entry, inserted] = functions.emplace(&function, static_cast<uint32_t>(functions.size()));
            out.appendLe32(entry->second);
            out.appendLe32(inserted);
            return !inserted || appendFunction(out, *ctx, function);
        }

        bool appendConstant(ByteArray& out, const DataSegmentRef source, const MicroRelocation& target)
        {
            if (out.size() >= K_MAX_IMAGE_SIZE)
                return false;
            const DataSegment&    segment = ctx->cstMgr().shardDataSegment(source.shardIndex);
            DataSegmentAllocation allocation;
            if (!segment.findAllocation(allocation, source.offset))
                return false;
            const std::byte* payload  = segment.ptr<std::byte>(allocation.offset);
            const uint32_t   interior = source.offset - allocation.offset;
            if (!payload || reinterpret_cast<uint64_t>(payload + interior) != target.targetAddress)
                return false;

            uint32_t refOrdinal = 0;
            if (target.constantRef.isValid())
            {
                const auto next = static_cast<uint32_t>(constantRefs.size()) + 1;
                auto&      ref  = constantRefs.getOrInsert(target.constantRef.get());
                if (!ref)
                    ref = next;
                refOrdinal = ref;
            }

            // Emit chooses a relative load only for an explicit segment source.
            out.appendLe32(target.hasConstantSource());
            out.appendLe32(refOrdinal);

            const uint64_t key      = (static_cast<uint64_t>(source.shardIndex) << 32) | allocation.offset;
            const auto     next     = static_cast<uint32_t>(allocations.size()) + 1;
            auto&          ordinal  = allocations.getOrInsert(key);
            const bool     inserted = ordinal == 0;
            if (inserted)
                ordinal = next;

            out.appendLe32(ordinal);
            out.appendLe32(interior);
            out.appendLe32(inserted);
            if (!inserted)
                return true;

            if (out.size() >= K_MAX_IMAGE_SIZE || allocation.size > K_MAX_IMAGE_SIZE - out.size())
                return false;

            // Constant folding reads only the originating allocation and excludes
            // pointer slots. Native layout and JIT patching still follow the
            // current graph when they bind the code's input relocations.
            SmallVector<DataSegmentRelocation, 4> relocations;
            segment.copyRelocations(relocations, allocation.offset, allocation.size);
            out.appendLe32(allocation.align);
            out.appendLe32(allocation.size);
            const size_t payloadOffset = out.size();
            out.append(std::span{payload, allocation.size});
            for (const auto& relocation : relocations)
            {
                const uint32_t offset = relocation.offset - allocation.offset;
                if (offset > allocation.size || allocation.size - offset < sizeof(uint64_t))
                    return false;
                out.writeLe64(payloadOffset + offset, 0);
            }
            out.appendLe32(static_cast<uint32_t>(relocations.size()));
            for (const auto& relocation : relocations)
            {
                out.appendLe32(relocation.offset - allocation.offset);
                out.appendLe32(static_cast<uint32_t>(relocation.kind));
            }
            return true;
        }
    };

    // Backend passes introduce scalar literals and vector masks after the input
    // fingerprint was taken. Keep plain allocations in the image, preserving
    // allocation identity and interior pointers without retaining process addresses.
    struct OutputConstants
    {
        TaskContext*                           ctx = nullptr;
        ByteArray                              bytes;
        std::unordered_map<uint64_t, uint32_t> indices;

        bool add(uint32_t& outTarget, int64_t& outDelta, const MicroRelocation& relocation)
        {
            if (relocation.kind != MicroRelocation::Kind::ConstantAddress || relocation.constantRef.isValid() || !relocation.hasConstantSource())
                return false;
            DataSegmentRef source;
            if (!constantSource(*ctx, source, relocation))
                return false;
            const DataSegment&    segment = ctx->cstMgr().shardDataSegment(source.shardIndex);
            DataSegmentAllocation allocation;
            if (!segment.findAllocation(allocation, source.offset))
                return false;
            const uint64_t key           = (static_cast<uint64_t>(source.shardIndex) << 32) | allocation.offset;
            const auto [entry, inserted] = indices.emplace(key, static_cast<uint32_t>(indices.size()));
            outTarget                    = K_GENERATED_CONSTANT | entry->second;
            outDelta                     = source.offset - allocation.offset;
            if (!inserted)
                return true;
            if (!allocation.size || !std::has_single_bit(allocation.align) || allocation.align > 4096 || segment.hasRelocations(allocation.offset, allocation.size))
                return false;
            if (bytes.size() > K_MAX_IMAGE_SIZE - K_CONSTANT_HEADER_SIZE || allocation.size > K_MAX_IMAGE_SIZE - K_CONSTANT_HEADER_SIZE - bytes.size())
                return false;
            bytes.appendLe32(allocation.align);
            bytes.appendLe32(allocation.size);
            bytes.appendLe32(segment.isInternedString(allocation));
            bytes.append(std::span{segment.ptr<std::byte>(allocation.offset), allocation.size});
            return true;
        }
    };

    struct StoredConstant
    {
        uint32_t         alignment = 1;
        bool             interned  = false;
        std::string_view payload;
        DataSegmentRef   source;
        std::string_view materialized;
    };

    void appendRegisterSets(ByteArray& out, const MicroBuilder& builder)
    {
        const auto forbidden = builder.sortedVirtualRegForbiddenPhysRegPairs();
        out.appendLe32(static_cast<uint32_t>(forbidden.size()));
        for (const auto& [reg, value] : forbidden)
        {
            out.appendLe32(reg);
            out.appendLe32(value);
        }
        for (const auto* set : {&builder.preservedVirtualCopyRegs(), &builder.immutableStorageBases(), &builder.forwardableStorageBases()})
        {
            std::vector<uint32_t> values;
            for (const MicroReg reg : *set)
                values.push_back(reg.packed);
            std::ranges::sort(values);
            out.appendLe32(static_cast<uint32_t>(values.size()));
            for (const uint32_t value : values)
                out.appendLe32(value);
        }
    }

    bool appendTarget(ByteArray& out, InputIdentity& constants, const MicroRelocation& target, const SymbolFunction& function)
    {
        out.appendLe32(static_cast<uint32_t>(target.kind));
        out.appendLe32(static_cast<uint32_t>(target.form));
        out.appendLe32(target.constantCopySize);
        out.appendLe32(target.privateGlobal);
        switch (target.kind)
        {
            case MicroRelocation::Kind::LocalFunctionAddress:
            case MicroRelocation::Kind::ForeignFunctionAddress:
                if (!target.targetSymbol || !target.targetSymbol->isFunction())
                    return false;
                if (!constants.appendFunctionTarget(out, target.targetSymbol->cast<SymbolFunction>()))
                    return false;
                out.appendLe32(target.targetSymbol == &function);
                return true;
            case MicroRelocation::Kind::ConstantAddress:
            {
                DataSegmentRef source;
                return constantSource(*constants.ctx, source, target) && constants.appendConstant(out, source, target);
            }
            case MicroRelocation::Kind::GlobalZeroAddress:
            case MicroRelocation::Kind::GlobalInitAddress:
                return constants.appendGlobal(out, target);
            case MicroRelocation::Kind::CompilerAddress:
                return false;
        }
        return false;
    }

    // Emission may fold an address into a memory operand. Its displacement is still
    // relative to an allocation already materialized by the current lowering.
    bool targetDelta(TaskContext& ctx, int64_t& outDelta, const MicroRelocation& input, const MicroRelocation& output)
    {
        outDelta = 0;
        if (input.kind != output.kind)
            return false;
        if (input.hasSameTarget(output))
            return true;
        if (input.kind == MicroRelocation::Kind::LocalFunctionAddress || input.kind == MicroRelocation::Kind::ForeignFunctionAddress)
            return input.targetSymbol == output.targetSymbol;
        if (isGlobalRelocation(input))
        {
            // Only the input's own allocation: the distance to another global holds for
            // this build's placement alone.
            DataSegmentAllocation allocation;
            if (!globalAllocation(ctx, allocation, input) || output.targetAddress < allocation.offset || output.targetAddress - allocation.offset >= allocation.size)
                return false;
            outDelta = static_cast<int64_t>(output.targetAddress) - static_cast<int64_t>(input.targetAddress);
            return true;
        }
        if (input.kind != MicroRelocation::Kind::ConstantAddress)
            return false;
        DataSegmentRef left, right;
        if (!constantSource(ctx, left, input) || !constantSource(ctx, right, output) || left.shardIndex != right.shardIndex)
            return false;
        const DataSegment&    segment = ctx.cstMgr().shardDataSegment(left.shardIndex);
        DataSegmentAllocation allocation;
        if (!segment.findAllocation(allocation, left.offset) || right.offset < allocation.offset || right.offset - allocation.offset >= allocation.size)
            return false;
        outDelta = static_cast<int64_t>(right.offset) - left.offset;
        return true;
    }
}

MachineCodeCache::MachineCodeCache(TaskContext& ctx, const SymbolFunction& function, const MicroBuilder& builder)
{
    const CommandLine& command = ctx.cmdLine();
    if (!function.decl() || command.optimizerStats || !command.optimizerRemarks.empty() || command.guardReport || command.guardSites || command.command == CommandKind::Syntax || builder.hasPrintPassOptions() || builder.backendBuildCfg().debugInfo || ctx.compiler().buildCfg().backend.debugInfo)
        return;
#if SWC_DEV_MODE
    if (command.devFull || command.validateMicro)
        return;
#endif
    const SourceFile* file = ctx.compiler().ownerSourceFile(function.srcViewRef());
    if (!file || file->hasFlag(FileFlagsE::CustomSrc) || compilerCacheIdentity().empty())
        return;

    key_ = inputKey(ctx, sources_, function, builder, compilerCacheIdentity().view());
    if (key_.empty())
        return;
    ctx_     = &ctx;
    targets_ = builder.codeRelocations();
}

Utf8 MachineCodeCache::inputKey(TaskContext& ctx, std::vector<DebugSourceInfo>& outSources, const SymbolFunction& function, const MicroBuilder& builder, const std::string_view compilerIdentity)
{
    outSources.clear();
    const CommandLine& command = ctx.cmdLine();
    ByteArray          identity;
    appendString(identity, compilerIdentity);
    identity.appendLe64(K_MAGIC);
    identity.appendLe32(static_cast<uint32_t>(hostTargetOs()));
    builder.backendBuildCfg().appendCacheIdentity(identity);
    builder.appendWarningPolicyCacheIdentity(identity);
    identity.appendLe32(ctx.compiler().buildCfg().backend.enableExceptions);
    identity.appendLe32(static_cast<uint32_t>(command.targetOs));
    identity.appendLe32(static_cast<uint32_t>(command.targetArch));
    identity.appendLe32(!command.scriptMode && Runtime::backendKindProducesNativeArtifact(ctx.compiler().buildCfg().backendKind));
    identity.appendLe32(builder.usesIntReturnRegOnRet());
    identity.appendLe32(builder.usesFloatReturnRegOnRet());
    identity.appendLe64(builder.extraReturnRegsOnRet());
    identity.appendLe32(builder.floatReturnLaneMask());
    identity.appendLe32(function.debugStackBaseReg().packed);
    identity.appendLe32(function.debugStackFrameSize());
    identity.appendLe32(function.attributes().effectiveSanityMask(ctx.compiler().buildCfg().sanityGuards));
    if (!appendFunction(identity, ctx, function))
        return {};
    MicroPassContext frameContext;
    frameContext.taskContext       = &ctx;
    frameContext.sanitizerFunction = &function;
    const auto objects             = MicroPassHelpers::frameObjects(frameContext);
    identity.appendLe32(static_cast<uint32_t>(objects.size()));
    for (const auto& object : objects)
    {
        identity.appendLe64(object.offset);
        identity.appendLe64(object.size);
        identity.appendLe32(object.alignment);
    }
    for (const SymbolVariable* parameter : function.parameters())
    {
        identity.appendLe32(parameter->debugStackSlotOffset());
        identity.appendLe32(parameter->debugStackSlotSize());
    }
    for (const auto* variables : {&function.localVariables(), &function.parameters()})
    {
        for (const SymbolVariable* variable : *variables)
        {
            if (!variable || (!variable->hasExtraFlag(SymbolVariableFlagsE::CodeGenLocalStack) && !variable->debugStackSlotSize()))
                continue;
            identity.appendLe32(variable->offset());
            identity.appendLe32(variable->hasExtraFlag(SymbolVariableFlagsE::LateInit));
            if (!appendStorageType(identity, ctx, variable->typeRef()))
                return {};
        }
        identity.appendLe32(INVALID_REF);
    }
    appendRegisterSets(identity, builder);

    InputIdentity        constants{.ctx = &ctx};
    const auto&          relocations = builder.codeRelocations();
    FlatKeyMap<uint32_t> targetByInstruction;
    if (!relocations.empty())
        targetByInstruction.reserve(relocations.size());
    for (uint32_t index = 0; index < relocations.size(); ++index)
    {
        auto& ordinal = targetByInstruction.getOrInsert(relocations[index].instructionRef.get());
        if (ordinal)
            return {};
        ordinal = index + 1;
    }
    identity.appendLe32(static_cast<uint32_t>(relocations.size()));
    const auto instructionCount = builder.instructions().count();
    identity.appendLe32(instructionCount);
    outSources.reserve(static_cast<size_t>(instructionCount) + (function.decl() != nullptr));
    for (auto it = builder.instructions().view().begin(); it != builder.instructions().view().end(); ++it)
    {
        const MicroInstr& instruction = *it;
        // Empty containers use aligned, non-null sentinels in the first page.
        // Their immediate bits are stable and are included in the identity below.
        if (instruction.op == MicroInstrOpcode::LoadRegPtrImm &&
            instruction.ops(builder.operands())[2].valueU64 >= K_POINTER_SENTINEL_LIMIT)
            return {};
        const uint32_t* target = targetByInstruction.find(it.current.get());
        identity.appendLe32(target ? *target - 1 : INVALID_REF);
        if (target && !appendTarget(identity, constants, relocations[*target - 1], function))
            return {};
        if (!appendInstructionIdentity(identity, instruction, builder.operands(), target != nullptr))
            return {};
        const auto& source = instruction.debugSourceInfo;
        outSources.push_back(source);
        constants.appendSource(identity, source);
    }
    identity.appendLe32(function.decl() != nullptr);
    if (function.decl())
    {
        outSources.push_back({.sourceCodeRef = function.codeRef()});
        constants.appendSource(identity, outSources.back());
    }
    return Utf8Helper::toLowerHex(sha256(identity.span()));
}

bool MachineCodeCache::read(MachineCode& out) const
{
    if (key_.empty() || ctx_->cmdLine().rebuild)
        return false;
    const auto record = CompilerCacheStore::get(false).read(key_);
    if (!record || record.bytes.size() < K_HEADER_SIZE || record.bytes.readLe64(0) != K_MAGIC)
        return false;
    const ByteView& bytes    = record.bytes;
    const uint32_t  codeSize = bytes.readLe32(8), unwindSize = bytes.readLe32(12);
    const uint32_t  hostUnwindSize = bytes.readLe32(48);
    const uint32_t  tlsAccesses    = bytes.readLe32(52);
    const uint32_t  relocations = bytes.readLe32(24), sources = bytes.readLe32(28);
    const uint32_t  constants = bytes.readLe32(40), constantBytes = bytes.readLe32(44);
    const uint64_t  constantsStart = K_HEADER_SIZE + static_cast<uint64_t>(codeSize) + unwindSize + hostUnwindSize + static_cast<uint64_t>(relocations) * K_RELOCATION_SIZE + static_cast<uint64_t>(sources) * K_SOURCE_SIZE + static_cast<uint64_t>(tlsAccesses) * 12;
    if (constantsStart + constantBytes != bytes.size() || !codeSize || constants > constantBytes / (K_CONSTANT_HEADER_SIZE + 1))
        return false;
    std::array<uint8_t, 32> checksum;
    std::memcpy(checksum.data(), bytes.data() + K_CHECKSUM_OFFSET, checksum.size());
    // The checksum field is logically zero; the shared record stays immutable.
    const std::array<std::byte, 32> zero{};
    const auto                      keyBytes = std::as_bytes(std::span{key_.data(), key_.size()});
    if (sha256Parts({bytes.span().first(K_CHECKSUM_OFFSET), zero, bytes.span().subspan(K_HEADER_SIZE), keyBytes}) != checksum)
        return false;

    std::vector<StoredConstant> generated;
    generated.reserve(constants);
    size_t constantCursor = static_cast<size_t>(constantsStart);
    for (uint32_t index = 0; index < constants; ++index)
    {
        if (bytes.size() - constantCursor < K_CONSTANT_HEADER_SIZE)
            return false;
        const uint32_t alignment = bytes.readLe32(constantCursor), size = bytes.readLe32(constantCursor + 4);
        const uint32_t interned = bytes.readLe32(constantCursor + 8);
        constantCursor += K_CONSTANT_HEADER_SIZE;
        if (!std::has_single_bit(alignment) || alignment > 4096 || !size || size > bytes.size() - constantCursor)
            return false;
        if (interned > 1 || (interned && (alignment != 1 || bytes.data()[constantCursor + size - 1] != std::byte{})))
            return false;
        generated.push_back({.alignment = alignment, .interned = interned != 0, .payload = {reinterpret_cast<const char*>(bytes.data() + constantCursor), size}});
        constantCursor += size;
    }
    if (constantCursor != bytes.size())
        return false;

    MachineCode code;
    code.debugStackBasePhysReg = MicroReg::fromPacked(bytes.readLe32(16));
    code.codeAlignment         = bytes.readLe32(20);
    code.callClobbers          = bytes.readLe64(32);
    code.unwindBeginOffset     = bytes.readLe32(56);
    if (code.unwindBeginOffset && (!unwindSize || code.unwindBeginOffset >= codeSize || ctx_->cmdLine().targetOs != Runtime::TargetOs::Windows))
        return false;
    if (!std::has_single_bit(code.codeAlignment) || code.codeAlignment > 4096)
        return false;
    size_t cursor = K_HEADER_SIZE;
    code.bytes.append(bytes.span().subspan(cursor, codeSize));
    cursor += codeSize;
    code.unwindInfo.append(bytes.span().subspan(cursor, unwindSize));
    cursor += unwindSize;
    code.hostUnwindInfo.append(bytes.span().subspan(cursor, hostUnwindSize));
    cursor += hostUnwindSize;
    for (uint32_t index = 0; index < relocations; ++index, cursor += K_RELOCATION_SIZE)
    {
        const uint32_t target          = bytes.readLe32(cursor);
        const uint32_t form            = bytes.readLe32(cursor + 4);
        const bool     generatedTarget = (target & K_GENERATED_CONSTANT) != 0;
        const uint32_t targetIndex     = target & ~K_GENERATED_CONSTANT;
        if (form > static_cast<uint32_t>(MicroRelocation::Form::IndirectRelative32) || (generatedTarget ? targetIndex >= generated.size() : targetIndex >= targets_.size()))
            return false;
        MicroRelocation relocation   = generatedTarget ? MicroRelocation{} : targets_[targetIndex];
        relocation.form              = static_cast<MicroRelocation::Form>(form);
        relocation.codeOffset        = bytes.readLe32(cursor + 8);
        relocation.relativeEndOffset = bytes.readLe32(cursor + 12);
        relocation.constantCopySize  = bytes.readLe32(cursor + 16);
        const auto     delta         = static_cast<int64_t>(bytes.readLe64(cursor + 20));
        const uint32_t width         = relocation.form == MicroRelocation::Form::Absolute64 ? 8 : 4;
        if (relocation.codeOffset > codeSize || codeSize - relocation.codeOffset < width || relocation.relativeEndOffset > codeSize)
            return false;
        if (generatedTarget)
        {
            StoredConstant& constant = generated[targetIndex];
            if (delta < 0 || static_cast<uint64_t>(delta) >= constant.payload.size() || relocation.constantCopySize > constant.payload.size() - delta || (relocation.constantCopySize && relocation.form != MicroRelocation::Form::Relative32))
                return false;
            if (!constant.source.isValid())
            {
                // Scalar literals share interned storage across functions before caching.
                // Preserve that identity when mixing restored and freshly generated code.
                if (constant.interned)
                    constant.materialized = ctx_->cstMgr().addPayloadBuffer(constant.payload.substr(0, constant.payload.size() - 1), &constant.source);
                else
                    constant.materialized = ctx_->cstMgr().addPayloadBuffer(constant.payload, &constant.source, constant.alignment);
            }
            relocation.kind           = MicroRelocation::Kind::ConstantAddress;
            relocation.targetAddress  = reinterpret_cast<uint64_t>(constant.materialized.data()) + delta;
            relocation.constantShard  = constant.source.shardIndex;
            relocation.constantOffset = constant.source.offset + static_cast<uint32_t>(delta);
        }
        else if (delta)
        {
            if (isGlobalRelocation(relocation))
            {
                DataSegmentAllocation allocation;
                const auto            offset = static_cast<int64_t>(relocation.targetAddress) + delta;
                if (!globalAllocation(*ctx_, allocation, relocation) || offset < allocation.offset || offset - allocation.offset >= allocation.size)
                    return false;
                relocation.targetAddress = static_cast<uint64_t>(offset);
            }
            else
            {
                if (relocation.kind != MicroRelocation::Kind::ConstantAddress)
                    return false;
                DataSegmentRef source;
                if (!constantSource(*ctx_, source, relocation))
                    return false;
                const auto            offset  = static_cast<int64_t>(source.offset) + delta;
                const DataSegment&    segment = ctx_->cstMgr().shardDataSegment(source.shardIndex);
                DataSegmentAllocation allocation;
                if (!segment.findAllocation(allocation, source.offset) || offset < allocation.offset || offset - allocation.offset >= allocation.size)
                    return false;
                relocation.targetAddress  = reinterpret_cast<uint64_t>(segment.ptr<std::byte>(static_cast<uint32_t>(offset)));
                relocation.constantShard  = source.shardIndex;
                relocation.constantOffset = static_cast<uint32_t>(offset);
            }
        }
        if (relocation.form == MicroRelocation::Form::IndirectRelative32 &&
            (relocation.constantCopySize || (relocation.kind != MicroRelocation::Kind::LocalFunctionAddress && relocation.kind != MicroRelocation::Kind::ForeignFunctionAddress)))
            return false;
        relocation.instructionRef = MicroInstrRef::invalid();
        code.codeRelocations.push_back(relocation);
    }
    for (uint32_t index = 0; index < sources; ++index, cursor += K_SOURCE_SIZE)
    {
        const uint32_t start = bytes.readLe32(cursor), end = bytes.readLe32(cursor + 4), sourceFlags = bytes.readLe32(cursor + 8);
        const uint32_t source = sourceFlags & 0x7fffffff;
        if (source >= sources_.size() || start >= end || end > codeSize)
            return false;
        auto debugSourceInfo        = sources_[source];
        debugSourceInfo.debugNoStep = (sourceFlags >> 31) != 0;
        code.debugSourceRanges.push_back({.codeStartOffset = start, .codeEndOffset = end, .debugSourceInfo = debugSourceInfo});
    }
    for (uint32_t index = 0; index < tlsAccesses; ++index, cursor += 12)
    {
        const X64TlsAccess access{bytes.readLe32(cursor), bytes.readLe32(cursor + 4), bytes.readLe32(cursor + 8)};
        if (!access.valid(code.bytes.span()))
            return false;
        code.tlsAccesses.push_back(access);
    }
    out = std::move(code);
    return true;
}

void MachineCodeCache::write(const MachineCode& code) const
{
    if (key_.empty() || code.bytes.empty())
        return;
    ByteArray       records;
    ByteArray       image = code.bytes;
    OutputConstants constants{.ctx = ctx_};
    for (const auto& relocation : code.codeRelocations)
    {
        int64_t  delta  = 0;
        uint32_t target = 0;
        for (; target < targets_.size(); ++target)
        {
            if (targetDelta(*ctx_, delta, targets_[target], relocation))
                break;
        }
        if (target == targets_.size() && !constants.add(target, delta, relocation))
            return;
        records.appendLe32(target);
        records.appendLe32(static_cast<uint32_t>(relocation.form));
        records.appendLe32(relocation.codeOffset);
        records.appendLe32(relocation.relativeEndOffset);
        records.appendLe32(relocation.constantCopySize);
        records.appendLe64(static_cast<uint64_t>(delta));
        if (relocation.form != MicroRelocation::Form::Absolute64)
            image.writeLe32(relocation.codeOffset, 0);
        else
            image.writeLe64(relocation.codeOffset, 0);
    }
    FlatKeyMap<uint32_t, uint64_t> sourceIndices;
    if (!code.debugSourceRanges.empty())
    {
        sourceIndices.reserve(std::min(sources_.size(), code.debugSourceRanges.size()));
        for (uint32_t index = 0; index < sources_.size(); ++index)
        {
            auto& ordinal = sourceIndices.getOrInsert(sourceKey(sources_[index].sourceCodeRef));
            if (!ordinal)
                ordinal = index + 1;
        }
    }
    for (const auto& range : code.debugSourceRanges)
    {
        const uint32_t* source = sourceIndices.find(sourceKey(range.debugSourceInfo.sourceCodeRef));
        if (!source)
            return;
        records.appendLe32(range.codeStartOffset);
        records.appendLe32(range.codeEndOffset);
        records.appendLe32((*source - 1) | (static_cast<uint32_t>(range.debugSourceInfo.debugNoStep) << 31));
    }
    ByteArray bytes;
    bytes.appendLe64(K_MAGIC);
    bytes.appendLe32(static_cast<uint32_t>(image.size()));
    bytes.appendLe32(static_cast<uint32_t>(code.unwindInfo.size()));
    bytes.appendLe32(code.debugStackBasePhysReg.packed);
    bytes.appendLe32(code.codeAlignment);
    bytes.appendLe32(static_cast<uint32_t>(code.codeRelocations.size()));
    bytes.appendLe32(static_cast<uint32_t>(code.debugSourceRanges.size()));
    bytes.appendLe64(code.callClobbers);
    bytes.appendLe32(static_cast<uint32_t>(constants.indices.size()));
    bytes.appendLe32(static_cast<uint32_t>(constants.bytes.size()));
    bytes.appendLe32(static_cast<uint32_t>(code.hostUnwindInfo.size()));
    bytes.appendLe32(static_cast<uint32_t>(code.tlsAccesses.size()));
    bytes.appendLe32(code.unwindBeginOffset);
    bytes.resize(K_HEADER_SIZE, std::byte{0});
    bytes.append(image);
    bytes.append(code.unwindInfo);
    bytes.append(code.hostUnwindInfo);
    bytes.append(records);
    for (const X64TlsAccess& access : code.tlsAccesses)
    {
        if (!access.valid(code.bytes.span()))
            return;
        bytes.appendLe32(access.codeOffset);
        bytes.appendLe32(access.destination);
        bytes.appendLe32(access.slot);
    }
    bytes.append(constants.bytes);
    if (bytes.size() > K_MAX_IMAGE_SIZE)
        return;
    const auto checksum = sha256Parts({bytes.span(), std::as_bytes(std::span{key_.data(), key_.size()})});
    std::memcpy(bytes.data() + K_CHECKSUM_OFFSET, checksum.data(), checksum.size());
    CompilerCacheStore::get(ctx_->cmdLine().rebuild && !ctx_->cmdLine().rebuildModule).write(key_, std::move(bytes));
}

SWC_END_NAMESPACE();
