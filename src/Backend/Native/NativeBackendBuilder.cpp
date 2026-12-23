#include "pch.h"
#include "Backend/Native/NativeBackendBuilder.h"
#include "Backend/BinaryPatch.h"
#include "Backend/Linker/Archive.h"
#include "Backend/Linker/Format.COFF.h"
#include "Backend/Linker/Linker.h"
#include "Backend/Linker/Reader.COFF.h"
#include "Backend/Micro/MachineCodeCache.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Native/NativeArtifactBuilder.h"
#include "Backend/Native/NativeFunctionCache.ELF.h"
#include "Backend/Native/NativeNames.h"
#include "Backend/Native/NativeObjFileWriter.h"
#include "Backend/Native/SymbolSort.h"
#include "Backend/RuntimeBackendConfig.h"
#include "Backend/RuntimeName.h"
#include "Compiler/CodeGen/Core/CodeGen.h"
#include "Compiler/CodeGen/Core/CodeGenJob.h"
#include "Compiler/ModuleApi/ModuleApi.Internal.h"
#include "Compiler/Parser/Ast/Ast.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Compiler/Sema/Constant/ConstantStorageLayout.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Sema/Core/SemaJob.h"
#include "Compiler/Sema/Core/SemaScope.h"
#include "Compiler/Sema/Helpers/SemaRuntime.h"
#include "Compiler/Sema/Helpers/SemaSpecOp.h"
#include "Compiler/Sema/Symbol/Symbol.Variable.h"
#include "Compiler/Sema/Symbol/SymbolOwnerFunction.h"
#include "Compiler/Sema/Symbol/Symbols.h"
#include "Compiler/SourceFile.h"
#include "Main/Command/CommandLine.h"
#include "Main/CompilerCache.h"
#include "Main/CompilerInstance.h"
#include "Main/FileSystem.h"
#include "Main/Global.h"
#include "Main/Stats.h"
#include "Main/Version.h"
#include "Support/Core/PointerSet.h"
#include "Support/Core/Utf8Helper.h"
#include "Support/Math/Hash.h"
#include "Support/Math/Sha256.h"
#include "Support/Os/Os.h"
#include "Support/Report/Assert.h"
#include "Support/Report/Logger.h"
#include "Support/Report/ScopedTimedLog.h"
#include "Support/Thread/JobManager.h"

SWC_BEGIN_NAMESPACE();

Utf8 nativeArtifactScopeName(const CompilerInstance& compiler)
{
    const Runtime::String& artifactName = compiler.buildCfg().name;
    if (artifactName.ptr && artifactName.length)
        return Utf8{artifactName};
    if (!compiler.cmdLine().name.empty())
        return compiler.cmdLine().name;
    if (!compiler.cmdLine().modulePath.empty())
        return Utf8(compiler.cmdLine().modulePath.filename().string());
    if (!compiler.cmdLine().moduleFilePath.empty())
        return Utf8(compiler.cmdLine().moduleFilePath.parent_path().filename().string());
    return "module";
}

Utf8 nativeScopedSectionBaseSymbol(const CompilerInstance& compiler, const std::string_view baseName)
{
    return nativeScopedSectionBaseSymbol(Math::hash(nativeArtifactScopeName(compiler).view()), baseName);
}

Utf8 nativeScopedSectionBaseSymbol(const uint32_t scopeHash, const std::string_view baseName)
{
    return std::format("{}_{:08x}", baseName, scopeHash);
}

// The emitted offset, unlike the shard and source offset, does not depend on compilation scheduling.
Utf8 nativeScopedRDataAllocationSymbol(const uint32_t scopeHash, const uint32_t emittedOffset, const DataSegmentAllocationKind kind, const DataSegmentAllocationIdentity identity)
{
    if (identity.key && kind == DataSegmentAllocationKind::TypeMetadata)
        return std::format("{}{:08x}_{:08x}_{:016x}_{:08x}", K_TYPE_METADATA_SYMBOL_PREFIX, scopeHash, emittedOffset, identity.key, identity.rank);
    if (kind >= DataSegmentAllocationKind::TypeDescriptorIdentity)
        return std::format("{}{:02x}_{:08x}_{:08x}", K_TYPE_IDENTITY_SYMBOL_PREFIX, std::to_underlying(kind), scopeHash, emittedOffset);
    return std::format("{}{:08x}_{:08x}", kind == DataSegmentAllocationKind::TypeMetadata ? K_TYPE_METADATA_SYMBOL_PREFIX : "__swc_rdata_", scopeHash, emittedOffset);
}

Utf8 nativeScopedRDataAllocationSymbol(const CompilerInstance& compiler, const uint32_t emittedOffset)
{
    return nativeScopedRDataAllocationSymbol(Math::hash(nativeArtifactScopeName(compiler).view()), emittedOffset, DataSegmentAllocationKind::Constant, {});
}

Utf8 unresolvedFunctionSymbolName(const TaskContext& ctx, const SymbolFunction& function)
{
    Utf8 key = function.getFullScopedName(ctx);
    key += "|";
    key += std::to_string(function.tokRef().get());
    return std::format("__swc_ext_fn_{:08x}", Math::hash(key.view()));
}

namespace
{
    constexpr uint32_t K_FUNCTION_CACHE_MIN_INSTRUCTIONS = 64;

    void appendGenericInstanceArgs(Utf8& key, const TaskContext& ctx, const std::span<const GenericInstanceKey> args)
    {
        for (const GenericInstanceKey& arg : args)
        {
            Utf8 valueKey;
            if (arg.typeRef.isValid())
                valueKey = ctx.typeMgr().get(arg.typeRef).toFullName(ctx);
            else if (arg.cstRef.isValid())
            {
                const ConstantValue& value = ctx.cstMgr().get(arg.cstRef);
                if (value.typeRef().isValid())
                    valueKey += ctx.typeMgr().get(value.typeRef()).toFullName(ctx);
                valueKey += "=";
                if (value.kind() == ConstantKind::TypeValue)
                    valueKey += ctx.typeMgr().get(value.getTypeValue()).toFullName(ctx);
                else
                    valueKey += value.toString(ctx);
            }
            key += std::format("|arg:{}:", valueKey.size());
            key += valueKey;
        }
    }

    const SymbolFunction* nativeLexicalParent(const SymbolFunction& function)
    {
        if (const SymbolFunction* parent = function.parentLexicalFunction())
            return parent;

        // A local generic declaration may live only in a SemaScope. Its saved scopes
        // recover the enclosing instance independently of which call instantiated it.
        for (const SemaLexicalScope& scope : function.genericRootOrSelf()->genericLexicalScopes())
        {
            if (const SymbolFunction* parent = SymbolOwnerFunction::nearest(scope.symMap))
                return parent;
        }
        return nullptr;
    }

    // A symbol nested in a generic function is cloned with each instance of it, and its own
    // name, type and arguments are the same in every one of them.
    void appendEnclosingGenericInstances(Utf8& key, const TaskContext& ctx, const SymbolFunction* parent)
    {
        SmallVector<GenericInstanceKey> args;
        for (; parent; parent = nativeLexicalParent(*parent))
        {
            args.clear();
            if (!parent->tryGetGenericInstanceArgs(ctx, args))
                continue;
            key += "|in:";
            key += parent->getFullScopedName(ctx);
            appendGenericInstanceArgs(key, ctx, args);
        }
    }

    Utf8 locationTieKey(const TaskContext& ctx, const SymbolFunction& symbol)
    {
        // The public API name and function type do not include the generic arguments of an
        // owning struct or constant generic function arguments. Both distinguish instances
        // sharing one declaration and signature; use their content, not scheduling-dependent refs.
        Utf8 key = symbol.computePublicApiSymbolName(ctx);
        key += "|";
        if (symbol.typeRef().isValid())
            key += ctx.typeMgr().get(symbol.typeRef()).toFullName(ctx);
        if (const SymbolStruct* owner = symbol.ownerStruct())
        {
            key += "|owner:";
            key += owner->getFullScopedName(ctx);
            SmallVector<GenericInstanceKey> args;
            if (owner->tryGetGenericInstanceArgs(args))
                appendGenericInstanceArgs(key, ctx, args);
        }
        SmallVector<GenericInstanceKey> args;
        if (symbol.tryGetGenericInstanceArgs(ctx, args))
        {
            key += "|function:";
            appendGenericInstanceArgs(key, ctx, args);
        }

        appendEnclosingGenericInstances(key, ctx, nativeLexicalParent(symbol));
        return key;
    }

    Utf8 locationTieKey(const TaskContext& ctx, const SymbolVariable& symbol)
    {
        Utf8 key = symbol.getFullScopedName(ctx);
        key += "|";
        if (symbol.typeRef().isValid())
            key += ctx.typeMgr().get(symbol.typeRef()).toFullName(ctx);
        appendEnclosingGenericInstances(key, ctx, SymbolOwnerFunction::nearest(symbol.ownerSymMap()));
        return key;
    }

    bool isClosureAdapter(const TaskContext& ctx, const SymbolFunction& symbol)
    {
        return symbol.idRef() == ctx.idMgr().predefined(IdentifierManager::PredefinedName::ClosureAdapter);
    }

    // A closure adapter borrows the declaration of whichever symbol first interned its closure
    // type, which depends on compilation scheduling. Its signature is its identity.
    Utf8 closureAdapterName(const TaskContext& ctx, const SymbolFunction& adapter)
    {
        Utf8 name = "__closure_adapter ";
        name += ctx.typeMgr().get(adapter.typeRef()).toFullName(ctx);
        return name;
    }

    size_t orderClosureAdapters(const TaskContext& ctx, std::vector<SymbolFunction*>& functions)
    {
        const auto adapters = std::ranges::stable_partition(functions, [&](const SymbolFunction* function) { return !isClosureAdapter(ctx, *function); });
        if (adapters.empty())
            return functions.size();

        std::vector<SymbolSort::Entry<SymbolFunction>> entries;
        entries.reserve(adapters.size());
        for (SymbolFunction* adapter : adapters)
            entries.push_back({.symbol = adapter, .key = closureAdapterName(ctx, *adapter)});
        std::ranges::stable_sort(entries, {}, &SymbolSort::Entry<SymbolFunction>::key);
        std::ranges::transform(entries, adapters.begin(), &SymbolSort::Entry<SymbolFunction>::symbol);
        return static_cast<size_t>(adapters.begin() - functions.begin());
    }

    // Generic instances, and other symbols generated from one declaration, share a source
    // location. The stable location sort leaves them in discovery order, which depends on
    // compilation scheduling, so order each such run by the symbols' own identity instead.
    // Two generated sections of equal text are distinct files with one location key.
    template<typename T>
    void orderLocationTies(const TaskContext& ctx, std::vector<T*>& values, std::vector<SymbolSort::Entry<T>>& ties, SymbolSort::LocationKeyCache& keys)
    {
        const CompilerInstance& compiler = ctx.compiler();
        size_t                  first    = 0;
        while (first < values.size())
        {
            const SourceFile* file   = compiler.srcView(values[first]->srcViewRef()).file();
            const Utf8&       prefix = keys.prefix(*values[first]);
            const uint32_t    token  = values[first]->tokRef().get();
            size_t            last   = first + 1;
            while (last < values.size() && values[last]->tokRef().get() == token &&
                   (compiler.srcView(values[last]->srcViewRef()).file() == file || keys.prefix(*values[last]) == prefix))
                ++last;

            if (last - first > 1)
            {
                ties.clear();
                for (size_t i = first; i < last; ++i)
                    ties.push_back({.symbol = values[i], .key = locationTieKey(ctx, *values[i])});
                std::ranges::stable_sort(ties, {}, &SymbolSort::Entry<T>::key);
                for (size_t i = first; i < last; ++i)
                    values[i] = ties[i - first].symbol;
            }

            first = last;
        }
    }

    Utf8 functionCacheKey(const NativeBackendBuilder& builder, const SymbolFunction& function)
    {
        // A declaration can move when an unrelated function above it changes. Keep the cache key
        // tied to semantic identity rather than to its token offset; the current COFF symbol name
        // is checked separately before a hit is accepted.
        Utf8 identity = function.getFullScopedName(builder.ctx());
        identity += "|";
        identity += std::to_string(builder.ctx().typeMgr().get(function.typeRef()).runtimeHash(builder.ctx()));
        return Utf8Helper::toLowerHex(sha256(std::span{reinterpret_cast<const std::byte*>(identity.data()), identity.size()}));
    }

    Utf8 functionCacheFingerprint(NativeBackendBuilder& builder, const SymbolFunction& function)
    {
        const MicroBuilder* microBuilder = function.microInstrBuilder();
        if (!microBuilder || microBuilder->instructions().count() < K_FUNCTION_CACHE_MIN_INSTRUCTIONS || !microBuilder->codeRelocations().empty())
            return {};

        if (builder.ctx().cmdLine().targetOs == Runtime::TargetOs::Linux)
        {
            // Reuse the shared IR identity, including optimizer facts and ABI inputs. Object
            // bytes also retain source locations, unlike the machine cache's rebound ranges.
            std::vector<DebugSourceInfo> sources;
            const Utf8                   key = MachineCodeCache::inputKey(builder.ctx(), sources, function, *microBuilder, compilerCacheIdentity().view());
            if (key.empty())
                return {};
            ByteArray identity;
            identity.append(key.view());
            for (const DebugSourceInfo& source : sources)
            {
                if (!source.isValid())
                    continue;
                ResolvedDebugSourceInfo resolved;
                if (!tryResolveDebugSourceInfo(builder.ctx(), resolved, source) || !resolved.sourceFile)
                    return {};
                const Utf8& path = resolved.sourceFile->genericPathString();
                identity.appendLe64(path.size());
                identity.append(path.view());
                identity.appendLe32(resolved.codeRange.line);
                identity.appendLe32(resolved.codeRange.column);
            }
            return Utf8Helper::toLowerHex(sha256(identity.span()));
        }

        ByteArray identity;
        microBuilder->backendBuildCfg().appendCacheIdentity(identity);
        microBuilder->appendWarningPolicyCacheIdentity(identity);
        identity.pushBack(static_cast<std::byte>(function.callConvKind()));
        identity.appendLe32(function.attributes().effectiveSanityMask(builder.compiler().buildCfg().sanityGuards));
        identity.appendLe32(function.debugStackBaseReg().packed);
        identity.appendLe32(builder.ctx().typeMgr().get(function.typeRef()).runtimeHash(builder.ctx()));
        identity.appendLe32(function.returnTypeRef().isValid() ? builder.ctx().typeMgr().get(function.returnTypeRef()).runtimeHash(builder.ctx()) : 0);

        for (const MicroInstr& instruction : microBuilder->instructions().view())
        {
            if (instruction.op == MicroInstrOpcode::LoadRegPtrImm)
                return {};

            identity.pushBack(static_cast<std::byte>(instruction.op));
            identity.pushBack(static_cast<std::byte>(instruction.numOperands));
            const MicroInstrOperand* operands = instruction.ops(microBuilder->operands());
            for (uint32_t i = 0; i < instruction.numOperands; ++i)
            {
                identity.appendLe64(operands[i].valueU64);
                identity.appendLe32(operands[i].valueInt.bitWidth());
                if (operands[i].valueInt.bitWidth() > 64)
                {
                    const Utf8 wideValue = operands[i].valueInt.toString();
                    identity.appendLe32(static_cast<uint32_t>(wideValue.size()));
                    identity.append(wideValue.view());
                }
            }
        }

        const auto forbiddenRegs = microBuilder->sortedVirtualRegForbiddenPhysRegPairs();
        identity.appendLe32(static_cast<uint32_t>(forbiddenRegs.size()));
        for (const auto& [virtualReg, physicalReg] : forbiddenRegs)
        {
            identity.appendLe32(virtualReg);
            identity.appendLe32(physicalReg);
        }

        std::vector<uint32_t> preservedRegs;
        preservedRegs.reserve(microBuilder->preservedVirtualCopyRegs().size());
        for (const MicroReg reg : microBuilder->preservedVirtualCopyRegs())
            preservedRegs.push_back(reg.packed);
        std::ranges::sort(preservedRegs);
        identity.appendLe32(static_cast<uint32_t>(preservedRegs.size()));
        for (const uint32_t reg : preservedRegs)
            identity.appendLe32(reg);

        std::vector<uint32_t> immutableBases;
        immutableBases.reserve(microBuilder->immutableStorageBases().size());
        // A forwardable base counts twice, so the two kinds of mark differ in the identity.
        for (const MicroReg reg : microBuilder->immutableStorageBases())
            immutableBases.push_back(reg.packed);
        for (const MicroReg reg : microBuilder->forwardableStorageBases())
            immutableBases.push_back(reg.packed);
        std::ranges::sort(immutableBases);
        identity.appendLe32(static_cast<uint32_t>(immutableBases.size()));
        for (const uint32_t reg : immutableBases)
            identity.appendLe32(reg);

        return Utf8Helper::toLowerHex(sha256(identity.span()));
    }

    Utf8 lowerPathExtension(const fs::path& path)
    {
        Utf8 result = path.extension().string();
        result.make_lower();
        return result;
    }

    bool isPublishDependencyExtension(const Utf8& extension, const Runtime::TargetOs targetOs)
    {
        if (targetOs == Runtime::TargetOs::Linux)
            return extension == ".so";
        return extension == ".dll" || extension == ".pdb";
    }

    bool publishDependencyFilesHaveSameContent(const fs::path& lhsPath, const fs::path& rhsPath)
    {
        FileSystem::IoErrorInfo ioError;
        ByteArray               lhsData;
        if (FileSystem::readBinaryFile(lhsPath, lhsData, ioError) != Result::Continue)
            return false;

        ByteArray rhsData;
        if (FileSystem::readBinaryFile(rhsPath, rhsData, ioError) != Result::Continue)
            return false;

        return lhsData == rhsData;
    }

    bool isCompilerFunction(const SymbolFunction& symbol)
    {
        return symbol.decl() && symbol.decl()->id() == AstNodeId::CompilerFunc;
    }

    bool shouldCopyPublishDependencyFile(const fs::path& srcPath, const fs::path& dstPath)
    {
        std::error_code ec;
        const bool      dstExists = fs::exists(dstPath, ec);
        if (ec || !dstExists)
            return true;

        ec.clear();
        if (!fs::is_regular_file(dstPath, ec) || ec)
            return true;

        ec.clear();
        const uintmax_t srcSize = fs::file_size(srcPath, ec);
        if (ec)
            return true;

        ec.clear();
        const uintmax_t dstSize = fs::file_size(dstPath, ec);
        if (ec || srcSize != dstSize)
            return true;

        ec.clear();
        const auto srcTime = fs::last_write_time(srcPath, ec);
        if (ec)
            return true;

        ec.clear();
        const auto dstTime = fs::last_write_time(dstPath, ec);
        if (ec)
            return true;

        if (srcTime != dstTime)
            return true;

        return !publishDependencyFilesHaveSameContent(srcPath, dstPath);
    }

    Utf8 buildLocalFunctionSymbolName(const NativeBackendBuilder& builder, const NativeFunctionInfo& info, const uint32_t ordinal)
    {
        const uint32_t scopeHash = builder.scopedSymbolNames().scopeHash;
        return std::format("__swc_fn_{:08x}_{:06}_{:08x}", scopeHash, ordinal, Math::hash(info.sortKey));
    }

    SymbolFunction* createRuntimeDependencyHookSymbol(NativeBackendBuilder& builder, const NativeRuntimeDependency& dependency)
    {
        constexpr SymbolFlags syntheticFlags = SymbolFlagsE::Declared | SymbolFlagsE::Typed | SymbolFlagsE::SemaCompleted;

        const IdentifierRef idRef = builder.ctx().idMgr().addIdentifier(dependency.hookSymbolName.view());
        auto*               hook  = Symbol::make<SymbolFunction>(builder.ctx(), nullptr, TokenRef::invalid(), idRef, syntheticFlags);
        hook->setReturnTypeRef(builder.ctx().typeMgr().typeVoid());
        hook->setCallConvKind(CallConvKind::Swag);
        AttributeList attributes;
        attributes.setForeign(dependency.linkModuleName.view(), dependency.hookSymbolName.view(), dependency.linkModuleName.view(), CallConvKind::Swag);
        hook->setAttributes(builder.ctx(), attributes);
        return hook;
    }

    void buildRuntimeDependencyOrders(NativeBackendBuilder& builder)
    {
        builder.runtimeDependencyInitOrder.clear();
        builder.runtimeDependencyDropOrder.clear();
        if (builder.runtimeDependencies.empty())
            return;

        std::unordered_map<Utf8, uint32_t> dependencyIndices;
        dependencyIndices.reserve(builder.runtimeDependencies.size());
        for (uint32_t i = 0; i < builder.runtimeDependencies.size(); ++i)
            dependencyIndices.emplace(builder.runtimeDependencies[i].moduleName, i);

        std::vector<std::vector<uint32_t>> outgoing(builder.runtimeDependencies.size());
        std::vector<uint32_t>              indegree(builder.runtimeDependencies.size(), 0);
        for (uint32_t i = 0; i < builder.runtimeDependencies.size(); ++i)
        {
            for (const Utf8& importedModule : builder.runtimeDependencies[i].transitiveImports)
            {
                const auto it = dependencyIndices.find(importedModule);
                if (it == dependencyIndices.end() || it->second == i)
                    continue;

                // Modules are visited in order, so a repeated edge is the last one appended.
                auto& dependents = outgoing[it->second];
                if (!dependents.empty() && dependents.back() == i)
                    continue;
                dependents.push_back(i);
                indegree[i] += 1;
            }
        }

        builder.runtimeDependencyInitOrder.reserve(builder.runtimeDependencies.size());
        std::vector<uint32_t> ready;
        ready.reserve(builder.runtimeDependencies.size());
        for (uint32_t i = 0; i < indegree.size(); ++i)
        {
            if (indegree[i] == 0)
                ready.push_back(i);
        }

        // Preserve the lowest-index choice when completing a dependency unlocks an earlier module.
        std::ranges::make_heap(ready, std::greater{});
        while (!ready.empty())
        {
            std::ranges::pop_heap(ready, std::greater{});
            const uint32_t index = ready.back();
            ready.pop_back();
            builder.runtimeDependencyInitOrder.push_back(index);
            for (const uint32_t dependentIndex : outgoing[index])
            {
                SWC_ASSERT(indegree[dependentIndex] != 0);
                indegree[dependentIndex] -= 1;
                if (indegree[dependentIndex] == 0)
                {
                    ready.push_back(dependentIndex);
                    std::ranges::push_heap(ready, std::greater{});
                }
            }
        }

        // Cycles and modules blocked by them retain the historical input-order fallback.
        for (uint32_t i = 0; i < indegree.size(); ++i)
        {
            if (indegree[i] != 0)
                builder.runtimeDependencyInitOrder.push_back(i);
        }

        builder.runtimeDependencyDropOrder = builder.runtimeDependencyInitOrder;
        std::ranges::reverse(builder.runtimeDependencyDropOrder);
    }

    template<typename T>
    const SourceFile* sourceFileForSymbol(const NativeBackendBuilder& builder, const T& symbol)
    {
        return builder.compiler().srcView(symbol.srcViewRef()).file();
    }

    bool isNativeArtifactFunction(const NativeBackendBuilder& builder, const SymbolFunction& symbol)
    {
        if (symbol.attributes().hasMacroOrMixin())
            return false;
        if (symbol.hasUnmaterializedGenericBody())
            return false;
        return SemaRuntime::isRuntimeArtifactFunction(builder.compiler(), symbol);
    }

    bool shouldPrepareFile(const SourceFile* file)
    {
        if (!file)
            return true;

        return file->ast().srcView().runsNativeArtifact();
    }

    template<typename T>
    bool shouldPrepareSymbol(const NativeBackendBuilder& builder, const T& symbol)
    {
        return shouldPrepareFile(sourceFileForSymbol(builder, symbol));
    }

    template<>
    bool shouldPrepareSymbol<SymbolFunction>(const NativeBackendBuilder& builder, const SymbolFunction& symbol)
    {
        return !symbol.isIgnored() &&
               !symbol.isForeign() &&
               !symbol.isEmpty() &&
               !symbol.isAttribute() &&
               shouldPrepareFile(sourceFileForSymbol(builder, symbol)) &&
               isNativeArtifactFunction(builder, symbol);
    }

    template<typename T>
    void filterPreparedSymbols(std::vector<T*>& values, const NativeBackendBuilder& builder)
    {
        size_t writeIndex = 0;
        for (size_t readIndex = 0; readIndex < values.size(); ++readIndex)
        {
            T* symbol = values[readIndex];
            if (symbol == nullptr || !shouldPrepareSymbol(builder, *symbol))
                continue;

            values[writeIndex++] = symbol;
        }

        values.resize(writeIndex);
    }

    bool isIncludableDependency(const NativeBackendBuilder& builder, const SymbolFunction& fn)
    {
        if (fn.isIgnored())
            return false;
        if (fn.isForeign() || fn.isEmpty() || fn.isAttribute())
            return false;
        if (fn.attributes().hasMacroOrMixin())
            return false;
        return shouldPrepareSymbol(builder, fn) && (fn.isSemaCompleted() || fn.hasExtraFlag(SymbolFunctionFlagsE::LazyBody));
    }

    // The functions a list already holds, as a membership set. A list may hold empty slots; a
    // membership query never asks about one.
    PointerSet<SymbolFunction> memberSetOf(const std::vector<SymbolFunction*>& functions)
    {
        PointerSet<SymbolFunction> members;
        members.reserve(functions.size());
        for (SymbolFunction* function : functions)
        {
            if (function)
                members.insert(function);
        }
        return members;
    }

    bool appendCodeGenDependencies(const NativeBackendBuilder& builder, std::vector<SymbolFunction*>& functions, PointerSet<SymbolFunction>& seenFunctions, size_t& nextFunctionIndex, SmallVector<SymbolFunction*>& deps, std::vector<SymbolFunction*>* pendingFunctions = nullptr)
    {
        bool changed = false;
        for (; nextFunctionIndex < functions.size(); ++nextFunctionIndex)
        {
            const SymbolFunction* function = functions[nextFunctionIndex];
            SWC_ASSERT(function != nullptr);

            // Reuse storage across functions so large dependency lists do not
            // allocate and release a buffer once per function.
            deps.clear();
            function->appendCallDependencies(deps);
            for (SymbolFunction* dep : deps)
            {
                if (!dep || !isIncludableDependency(builder, *dep))
                    continue;
                if (!seenFunctions.insert(dep))
                    continue;

                functions.push_back(dep);
                if (pendingFunctions)
                    pendingFunctions->push_back(dep);
                changed = true;
            }
        }

        return changed;
    }

    struct RejectedConstantFunctions
    {
        std::vector<SymbolFunction*> functions;
        PointerSet<SymbolFunction>   seen;

        void insert(SymbolFunction* function)
        {
            if (seen.insert(function))
                functions.push_back(function);
        }
    };

    bool appendConstantFunctionDependenciesRec(const NativeBackendBuilder& builder, std::vector<SymbolFunction*>& functions, PointerSet<SymbolFunction>& seenFunctions, StampedKeySet& visitedAllocations, const uint32_t shardIndex, const uint32_t sourceOffset, RejectedConstantFunctions* rejected = nullptr, std::vector<SymbolFunction*>* pendingFunctions = nullptr)
    {
        const DataSegment&    segment = builder.compiler().cstMgr().shardDataSegment(shardIndex);
        DataSegmentAllocation allocation;
        if (!segment.findAllocation(allocation, sourceOffset))
            return false;

        // The high bit keeps the first allocation of the first shard from packing to zero, which
        // the set reads as a free slot.
        const uint64_t allocationKey = 1ULL << 63 | static_cast<uint64_t>(shardIndex) << 32 | allocation.offset;
        if (!visitedAllocations.insert(allocationKey))
            return false;

        bool                                  changed = false;
        SmallVector<DataSegmentRelocation, 4> relocations;
        segment.copyRelocations(relocations, allocation.offset, allocation.size);
        for (const DataSegmentRelocation& relocation : relocations)
        {
            if (relocation.kind == DataSegmentRelocationKind::FunctionSymbol)
            {
                auto target = const_cast<SymbolFunction*>(relocation.targetSymbol);
                if (!target)
                    continue;
                if (!isIncludableDependency(builder, *target))
                {
                    if (rejected)
                        rejected->insert(target);
                    continue;
                }
                if (!seenFunctions.insert(target))
                    continue;

                functions.push_back(target);
                if (pendingFunctions)
                    pendingFunctions->push_back(target);
                changed = true;
                continue;
            }

            const uint32_t targetShardIndex = relocation.targetShardIndex == INVALID_REF ? shardIndex : relocation.targetShardIndex;
            changed                         = appendConstantFunctionDependenciesRec(builder, functions, seenFunctions, visitedAllocations, targetShardIndex, relocation.targetOffset, rejected, pendingFunctions) || changed;
        }

        return changed;
    }

    bool appendGlobalConstantFunctionDependencies(const NativeBackendBuilder& builder, std::vector<SymbolFunction*>& functions, PointerSet<SymbolFunction>& seenFunctions, StampedKeySet& visitedAllocations, bool& globalInitScanned, RejectedConstantFunctions* rejected = nullptr, std::vector<SymbolFunction*>* pendingFunctions = nullptr)
    {
        if (globalInitScanned)
            return false;
        globalInitScanned = true;

        bool changed = false;
        // Global initializers reach read-only data without a code relocation. Its function
        // pointers, including dynamic type lifecycle hooks, need the same dependency closure.
        for (const DataSegmentRef& target : builder.compiler().globalInitSegment().copyDataSegmentRelocationTargets())
            changed = appendConstantFunctionDependenciesRec(builder, functions, seenFunctions, visitedAllocations, target.shardIndex, target.offset, rejected, pendingFunctions) || changed;
        return changed;
    }

    void collectEmittedFunctionDependencies(const NativeBackendBuilder& builder, std::vector<SymbolFunction*>& functions, PointerSet<SymbolFunction>& seenFunctions)
    {
        StampedKeySet visitedAllocations;
        bool          globalInitScanned = false;
        appendGlobalConstantFunctionDependencies(builder, functions, seenFunctions, visitedAllocations, globalInitScanned);

        // Lowering can erase a call without erasing its semantic dependency. Only emitted
        // references retain native functions and their reflection graphs. The work list grows
        // through both code and constants, so each reached function is visited once.
        for (size_t nextFunctionIndex = 0; nextFunctionIndex < functions.size(); ++nextFunctionIndex)
        {
            const SymbolFunction* function = functions[nextFunctionIndex];
            if (!function)
                continue;

            const MachineCode& code = function->loweredCode();
            if (code.bytes.empty())
            {
                // The ELF cache verifies that every relocation target is in the cached object.
                // Use that closed reference set in place of dependencies left by inlined calls.
                const NativeFunctionCacheRecord* record = builder.functionCacheRecord(*function);
                if (record && record->hit && builder.ctx().cmdLine().targetOs == Runtime::TargetOs::Linux)
                    continue;

                // Other incremental objects have no in-memory relocation stream. Preserve their
                // dependencies until their archive members resolve at link time.
                SmallVector<SymbolFunction*> dependencies;
                function->appendCallDependencies(dependencies);
                for (SymbolFunction* target : dependencies)
                    if (target && isIncludableDependency(builder, *target) && seenFunctions.insert(target))
                        functions.push_back(target);
            }
            for (const MicroRelocation& relocation : code.codeRelocations)
            {
                if (relocation.kind == MicroRelocation::Kind::LocalFunctionAddress)
                {
                    auto* target = relocation.targetSymbol ? relocation.targetSymbol->safeCast<SymbolFunction>() : nullptr;
                    if (target && isIncludableDependency(builder, *target) && seenFunctions.insert(target))
                        functions.push_back(target);
                    continue;
                }
                if (relocation.kind != MicroRelocation::Kind::ConstantAddress)
                    continue;

                DataSegmentRef sourceRef;
                if (!builder.tryResolveConstantSourceRef(sourceRef, relocation))
                    continue;

                appendConstantFunctionDependenciesRec(builder, functions, seenFunctions, visitedAllocations, sourceRef.shardIndex, sourceRef.offset);
            }
        }
    }

    // What the code-generation rounds have already learned from constant data. The data graph does
    // not change once an allocation exists, and a function's relocations only appear when its code
    // does, so each round walks only what is new. A target that was not includable yet (a lazy body
    // or generic instance still being analysed) is checked again every round.
    struct ConstantDependencyScan
    {
        StampedKeySet                visitedAllocations;
        bool                         globalInitScanned = false;
        std::vector<SymbolFunction*> pendingFunctions;
        SmallVector<SymbolFunction*> callDependencies;
        RejectedConstantFunctions    rejected;
    };

    bool appendConstantFunctionDependencies(const NativeBackendBuilder& builder, std::vector<SymbolFunction*>& functions, PointerSet<SymbolFunction>& seenFunctions, ConstantDependencyScan& scan)
    {
        bool   changed       = appendGlobalConstantFunctionDependencies(builder, functions, seenFunctions, scan.visitedAllocations, scan.globalInitScanned, &scan.rejected, &scan.pendingFunctions);
        size_t rejectedCount = 0;
        for (SymbolFunction* target : scan.rejected.functions)
        {
            if (seenFunctions.contains(target))
                continue;
            if (!isIncludableDependency(builder, *target))
            {
                scan.rejected.functions[rejectedCount++] = target;
                continue;
            }

            seenFunctions.insert(target);
            functions.push_back(target);
            scan.pendingFunctions.push_back(target);
            changed = true;
        }
        scan.rejected.functions.resize(rejectedCount);

        const auto scanFunction = [&](const SymbolFunction* function) {
            const MachineCode& code = function->loweredCode();
            for (const MicroRelocation& relocation : code.codeRelocations)
            {
                if (relocation.kind != MicroRelocation::Kind::ConstantAddress)
                    continue;

                DataSegmentRef sourceRef;
                if (!builder.tryResolveConstantSourceRef(sourceRef, relocation))
                    continue;

                changed = appendConstantFunctionDependenciesRec(builder, functions, seenFunctions, scan.visitedAllocations, sourceRef.shardIndex, sourceRef.offset, &scan.rejected, &scan.pendingFunctions) || changed;
            }
        };

        size_t pendingRead  = 0;
        size_t pendingWrite = 0;
        while (pendingRead < scan.pendingFunctions.size())
        {
            SymbolFunction* function = scan.pendingFunctions[pendingRead++];
            scanFunction(function);
            if (!function->isCodeGenPreSolved() && !function->isCodeGenCompleted())
                scan.pendingFunctions[pendingWrite++] = function;
        }
        scan.pendingFunctions.resize(pendingWrite);

        return changed;
    }

    bool appendGlobalFunctionInitDependencies(const NativeBackendBuilder& builder, std::vector<SymbolFunction*>& functions, PointerSet<SymbolFunction>& seenFunctions, const std::span<SymbolVariable* const> globals)
    {
        bool changed = false;
        for (const SymbolVariable* global : globals)
        {
            if (!global)
                continue;

            SymbolFunction* target = global->globalFunctionInit();
            if (!target || !isIncludableDependency(builder, *target))
                continue;
            if (!seenFunctions.insert(target))
                continue;

            functions.push_back(target);
            changed = true;
        }

        return changed;
    }

    void appendExecutableRoot(std::vector<SymbolFunction*>& functions, SymbolFunction* function)
    {
        if (function)
            functions.push_back(function);
    }

    void appendExecutableRoots(std::vector<SymbolFunction*>& functions, const std::span<SymbolFunction* const> roots)
    {
        for (SymbolFunction* function : roots)
            appendExecutableRoot(functions, function);
    }

    // An executable has a closed set of entry points. Start from those roots and let the existing
    // call/constant dependency walk retain everything they can reach instead of treating every
    // semantically completed function as an entry point. Besides removing ordinary unused code,
    // this is particularly important for large implicit operators that a type must declare for
    // language correctness but that the program never calls.
    std::vector<SymbolFunction*> collectExecutableFunctionRoots(NativeBackendBuilder& builder)
    {
        std::vector<SymbolFunction*> functions;
        appendExecutableRoots(functions, builder.testFunctions);
        appendExecutableRoots(functions, builder.initFunctions);
        appendExecutableRoots(functions, builder.preMainFunctions);
        appendExecutableRoots(functions, builder.dropFunctions);
        appendExecutableRoots(functions, builder.mainFunctions);

        CompilerInstance& compiler          = builder.compiler();
        const auto        appendRuntimeRoot = [&](const IdentifierManager::RuntimeFunctionKind kind) {
            const IdentifierRef idRef = builder.ctx().idMgr().runtimeFunction(kind);
            appendExecutableRoot(functions, idRef.isValid() ? compiler.runtimeFunctionSymbol(idRef) : nullptr);
        };

        appendRuntimeRoot(IdentifierManager::RuntimeFunctionKind::SetupRuntime);
        appendRuntimeRoot(IdentifierManager::RuntimeFunctionKind::CloseRuntime);
        if (compiler.cmdLine().targetOs == Runtime::TargetOs::Linux && compiler.buildCfg().backendKind == Runtime::BuildCfgBackendKind::Executable)
            appendRuntimeRoot(IdentifierManager::RuntimeFunctionKind::SetupUnixArguments);
        if (!builder.testFunctions.empty())
        {
            appendRuntimeRoot(IdentifierManager::RuntimeFunctionKind::RunTest);
            appendRuntimeRoot(IdentifierManager::RuntimeFunctionKind::TestsDone);
        }

        // A statically initialized function value is reached from writable data rather than from
        // an instruction or a read-only constant. Keep each such target as an independent root.
        for (const SymbolFunction* target : compiler.globalInitSegment().copyFunctionRelocationTargets())
            appendExecutableRoot(functions, const_cast<SymbolFunction*>(target));

        appendExecutableRoots(functions, compiler.nativeGlobalFunctionInitTargetsSnapshot());
        filterPreparedSymbols(functions, builder);
        return functions;
    }

    bool isExportedOpaqueLifecycleFunction(NativeBackendBuilder& builder, const SymbolFunction& symbol)
    {
        const SymbolStruct* owner = symbol.ownerStruct();
        if (!owner || !owner->isPublic() || !ModuleApi::isModuleApiOpaqueType(*owner))
            return false;
        if (owner->effectiveOpInit(builder.ctx()) != &symbol &&
            owner->effectiveOpDrop(builder.ctx()) != &symbol &&
            owner->effectiveOpPostCopy(builder.ctx()) != &symbol &&
            owner->effectiveOpPostMove(builder.ctx()) != &symbol)
            return false;

        const SourceFile* sourceFile = builder.compiler().sourceViewFile(*owner);
        const SourceFile* astFile    = builder.compiler().ownerSourceFile(owner->srcViewRef());
        if (!astFile)
            astFile = sourceFile;
        if (!sourceFile || !astFile || (!ModuleApi::isCurrentModuleSourceFile(*sourceFile) && !ModuleApi::isCurrentModuleSourceFile(*astFile)))
            return false;

        AstNodeRef declRef;
        if (!ModuleApi::tryFindReachableNodeRef(astFile->ast(), owner->decl(), declRef))
        {
            if (astFile->ast().hasSourceView() && owner->srcViewRef() != astFile->ast().srcView().ref())
                declRef = astFile->ast().tryFindNodeRef(owner->decl());
        }
        if (declRef.isInvalid() || !ModuleApi::isExportedPublicDeclScope(*astFile, declRef, *owner))
            return false;

        std::vector<IdentifierRef> namespacePath;
        return ModuleApi::findExportDeclRoot(*astFile, declRef).isValid() && ModuleApi::extractPublicNamespacePath(builder.ctx(), *astFile, declRef, *owner, namespacePath);
    }

    // An importer regenerates a struct's member-wise equality from the published struct, so the
    // module's own copy is never called from outside.
    bool isGeneratedEqualityOperator(NativeBackendBuilder& builder, const SymbolFunction& symbol)
    {
        return symbol.srcViewRef().isValid() && builder.compiler().srcView(symbol.srcViewRef()).isGeneratedEqualitySource();
    }

    // A local function can inherit public access without becoming a module declaration. Its
    // symbol-map owner is not always the enclosing function, so check the source declaration
    // before assigning a linker-visible API name.
    bool isExportedFunctionDecl(NativeBackendBuilder& builder, const SymbolFunction& symbol)
    {
        const SourceFile* sourceFile = builder.compiler().sourceViewFile(symbol);
        const SourceFile* astFile    = builder.compiler().ownerSourceFile(symbol.srcViewRef());
        if (!astFile)
            astFile = sourceFile;
        if (!astFile)
            return true;

        const AstNodeRef declRef = ModuleApi::findSymbolDeclRef(astFile->ast(), symbol);
        if (declRef.isInvalid())
            return true;
        return ModuleApi::isExportedPublicDeclScope(*astFile, declRef, symbol);
    }

    // What a library publishes under its API name, and what an importer can therefore call.
    bool isExportedLibraryFunction(NativeBackendBuilder& builder, const SymbolFunction& symbol, const bool supportsExportedFunctions)
    {
        if (!supportsExportedFunctions)
            return false;
        if (isExportedOpaqueLifecycleFunction(builder, symbol) || builder.compiler().isExportedSupportingLifecycle(symbol))
            return true;
        return symbol.isPublic() && !isCompilerFunction(symbol) && symbol.supportsPublicApiForeignExport() &&
               !isGeneratedEqualityOperator(builder, symbol) && isExportedFunctionDecl(builder, symbol);
    }

    // A function whose microcode the user asked to see is lowered even when nothing reaches it:
    // the listing is the request, and an unreached function would print nothing at all.
    bool requestsMicroListing(NativeBackendBuilder& builder, const SymbolFunction& symbol)
    {
        if (!symbol.attributes().printMicroPassOptions.empty())
            return true;
        const auto& requests = builder.ctx().cmdLine().printMicro;
        if (requests.empty())
            return false;
        std::vector<Utf8> stages;
        CodeGen::appendCommandLinePrintMicroStages(stages, requests, symbol.getFullScopedName(builder.ctx()).view());
        return !stages.empty();
    }

    struct NativeFunctionInfoOptions
    {
        bool                          supportsExportedFunctions = false;
        bool                          includeDebugNames         = false;
        SymbolSort::LocationKeyCache* sortKeys                  = nullptr;
    };

    NativeFunctionInfo makeFunctionInfo(NativeBackendBuilder& builder, SymbolFunction& symbol, const uint32_t ordinal, const NativeFunctionInfoOptions& options)
    {
        NativeFunctionInfo info;
        info.symbol               = &symbol;
        info.machineCode          = &symbol.loweredCode();
        const bool closureAdapter = isClosureAdapter(builder.ctx(), symbol);
        if (closureAdapter)
            info.sortKey = closureAdapterName(builder.ctx(), symbol);
        else
            info.sortKey = options.sortKeys ? options.sortKeys->key(symbol) : SymbolSort::locationKey(builder.compiler(), symbol);
        info.compilerFn               = isCompilerFunction(symbol);
        const bool exportPublicSymbol = isExportedLibraryFunction(builder, symbol, options.supportsExportedFunctions);
        if (exportPublicSymbol)
            info.symbolName = symbol.computePublicApiSymbolName(builder.ctx());
        else
            info.symbolName = buildLocalFunctionSymbolName(builder, info, ordinal);
        // Stack traces read an adapter's name from the debug name in every configuration.
        if (closureAdapter)
            info.debugName = info.sortKey;
        else if (options.includeDebugNames)
            info.debugName = symbol.getFullScopedName(builder.ctx());
        info.exported = exportPublicSymbol;
        return info;
    }

    Result rebuildFunctionInfos(NativeBackendBuilder& builder, const std::vector<SymbolFunction*>& functions, SymbolSort::LocationKeyCache& sortKeys)
    {
        builder.functionInfos.clear();
        builder.functionBySymbol.clear();
        builder.functionInfos.reserve(functions.size());
        builder.functionBySymbol.reserve(functions.size());
        const NativeFunctionInfoOptions infoOptions{
            .supportsExportedFunctions = Runtime::backendKindIsLibrary(builder.compiler().buildCfg().backendKind),
            .includeDebugNames         = builder.compiler().buildCfg().backend.debugInfo,
            .sortKeys                  = &sortKeys,
        };

        for (SymbolFunction* symbol : functions)
        {
            SWC_ASSERT(symbol != nullptr);
            NativeFunctionInfo info = makeFunctionInfo(builder, *symbol, static_cast<uint32_t>(builder.functionInfos.size()), infoOptions);
            SWC_RESULT(builder.finalizeFunctionCacheHit(info.cacheHit, *symbol, info.symbolName));
            if (info.cacheHit)
                info.machineCode = nullptr;
            builder.functionInfos.push_back(std::move(info));
            // The complete capacity was reserved above, so these addresses stay
            // stable while the remaining function records are constructed.
            // The prepared function list is unique, so set avoids emplace's redundant lookup.
            builder.functionBySymbol.set(symbol, &builder.functionInfos.back());
        }
        return Result::Continue;
    }

    bool discardIgnoredCallers(NativeBackendBuilder& builder, const std::vector<SymbolFunction*>& functions)
    {
        SmallVector<SymbolFunction*> ignored;
        for (SymbolFunction* function : functions)
            if (function->isIgnored())
                ignored.push_back(function);
        if (ignored.empty())
            return false;

        // CodeGenPreSolved breaks recursive call cycles before emission finishes. A caller
        // can therefore complete before a callee reports an expected sanity error. Propagate
        // that failure only after the jobs have drained, including through completed callers.
        std::unordered_map<SymbolFunction*, SmallVector<SymbolFunction*>> callers;
        for (SymbolFunction* function : functions)
        {
            SmallVector<SymbolFunction*> dependencies;
            function->appendCallDependencies(dependencies);
            for (SymbolFunction* dependency : dependencies)
                callers[dependency].push_back(function);
        }

        for (size_t index = 0; index < ignored.size(); ++index)
        {
            const auto found = callers.find(ignored[index]);
            if (found == callers.end())
                continue;
            for (SymbolFunction* caller : found->second)
            {
                if (caller->isIgnored())
                    continue;
                caller->setIgnored(builder.ctx());
                ignored.push_back(caller);
            }
        }
        return true;
    }

    // A reached function whose body analysis was deferred needs it before code generation. Its
    // analysis can name further functions, so the caller walks the call graph again after it.
    Result materializeLazyBodies(NativeBackendBuilder& builder, const std::span<SymbolFunction* const> functions, bool& outMaterialized)
    {
        // The native dependency closure is unique by construction (`seenCodeGenFunctions`).
        outMaterialized = Sema::scheduleLazyBodiesUnique(builder.ctx(), std::span<const SymbolFunction* const>(functions.data(), functions.size()));
        if (!outMaterialized)
            return Result::Continue;

        Sema::waitDone(builder.ctx(), builder.compiler().jobClientId());
        return Stats::hasError() ? Result::Error : Result::Continue;
    }

    Result scheduleCodeGen(NativeBackendBuilder& builder, SourceFile* firstFile, const std::span<SymbolFunction* const> functions, std::vector<uint32_t>& order, std::vector<uint64_t>& estimates)
    {
        if (functions.empty())
            return Result::Continue;

        if (!firstFile)
            return builder.reportError(DiagnosticId::cmd_err_native_codegen_source_missing);

        const NativeFunctionInfoOptions infoOptions{
            .supportsExportedFunctions = Runtime::backendKindIsLibrary(builder.compiler().buildCfg().backendKind),
            .includeDebugNames         = builder.compiler().buildCfg().backend.debugInfo,
        };

        // Start the largest functions first. Jobs leave the queue in the order they enter it, and a
        // large function started late is the tail every other worker waits on at the end of the
        // round. The order changes when each function is generated, never what is generated.
        order.clear();
        estimates.clear();
        size_t   orderCount    = 0;
        uint64_t firstEstimate = 0;
        bool     estimatesVary = false;
        for (uint32_t index = 0; index < functions.size(); ++index)
        {
            SymbolFunction* symbol = functions[index];
            SWC_ASSERT(symbol != nullptr);
            if (symbol->isCodeGenCompleted() || !symbol->loweredCode().bytes.empty())
                continue;

            if (order.empty())
            {
                order.resize(functions.size());
                estimates.resize(functions.size());
            }

            const auto* decl     = symbol->declAs<AstFunctionDecl>();
            const auto  own      = decl && decl->autoInlineCost != UINT32_MAX ? decl->autoInlineCost : 0;
            const auto  estimate = uint64_t{own} + symbol->inlinedCost();
            if (!orderCount)
                firstEstimate = estimate;
            else
                estimatesVary |= estimate != firstEstimate;
            order[orderCount++] = index;
            estimates[index]    = estimate;
        }
        order.resize(orderCount);
        if (estimatesVary)
            std::ranges::stable_sort(order, [&](uint32_t lhs, uint32_t rhs) { return estimates[lhs] > estimates[rhs]; });

        if (!order.empty())
        {
            Sema        baseSema(builder.ctx(), firstFile->nodePayloadContext(), false);
            JobManager& jobMgr = builder.ctx().global().jobMgr();
            for (const uint32_t index : order)
            {
                SymbolFunction* symbol = functions[index];
                SWC_ASSERT(symbol != nullptr);
                // Eligibility was checked while building order. A competing wave claims the
                // scheduled bit before enqueueing, so this atomic claim handles that race.
                if (!symbol->tryMarkCodeGenJobScheduled())
                    continue;

                const AstNodeRef root = symbol->declNodeRef();
                if (root.isInvalid())
                {
                    const auto info = makeFunctionInfo(builder, *symbol, static_cast<uint32_t>(index), infoOptions);
                    return builder.reportError(DiagnosticId::cmd_err_native_codegen_decl_missing, Diagnostic::ARG_SYM, info.symbolName);
                }

                auto* job = builder.compiler().makeJob<CodeGenJob>(builder.ctx(), baseSema, *symbol, root);
                jobMgr.enqueue(*job, JobPriority::Normal, builder.compiler().jobClientId());
            }
        }

        Sema::waitDone(builder.ctx(), builder.compiler().jobClientId());
        if (Stats::hasError())
            return Result::Error;

        for (size_t index = 0; index < functions.size(); ++index)
        {
            SymbolFunction*                  symbol      = functions[index];
            const NativeFunctionCacheRecord* cacheRecord = builder.functionCacheRecord(*symbol);
            if (symbol->loweredCode().bytes.empty() && (!cacheRecord || !cacheRecord->hit))
            {
                // A function that reported an error during codegen (e.g. the static null
                // dereference analysis) legitimately produces no machine code. Don't
                // re-report it as missing — the primary error already failed the build
                // (or was matched by a test's expected-error marker).
                const SourceFile* file = builder.compiler().ownerSourceFile(symbol->srcViewRef());
                if (file && file->hasError())
                    continue;

                const auto info = makeFunctionInfo(builder, *symbol, static_cast<uint32_t>(index), infoOptions);
                if (!info.debugName.empty())
                    return builder.reportError(DiagnosticId::cmd_err_native_codegen_machine_code_missing, Diagnostic::ARG_SYM, info.debugName);
                return builder.reportError(
                    DiagnosticId::cmd_err_native_codegen_machine_code_missing,
                    Diagnostic::ARG_SYM,
                    symbol->getFullScopedName(builder.ctx()));
            }
        }

        return Result::Continue;
    }

    // Writes the in-place addend of a data relocation. COFF REL32 measures from the end of the
    // displacement while RIP refers to the end of the instruction: a folded memory comparison or a
    // memory-immediate operation can have up to four bytes after the displacement, so they come off
    // the addend instead of changing the relocation type. The JIT uses relativeEndOffset directly.
    void patchDataRelocationAddend(NativeSectionRelocation& record, ByteArray& bytes, uint32_t patchOffset, const MicroRelocation& relocation)
    {
        if (relocation.form == MicroRelocation::Form::Relative32)
        {
            SWC_ASSERT(relocation.relativeEndOffset >= relocation.codeOffset + sizeof(uint32_t));
            const uint32_t trailingBytes = relocation.relativeEndOffset - relocation.codeOffset - sizeof(uint32_t);
            SWC_ASSERT(trailingBytes <= 4);
            record.addend -= trailingBytes;
            record.kind = NativeRelocationKind::Rel32;
            BinaryPatch::write<uint32_t>(bytes, patchOffset, static_cast<uint32_t>(record.addend));
            return;
        }

        BinaryPatch::write<uint64_t>(bytes, patchOffset, record.addend);
    }
}

NativeBackendBuilder::NativeBackendBuilder(CompilerInstance& compiler, const bool runArtifact) :
    ctx_(compiler),
    compiler_(&compiler),
    runArtifact_(runArtifact)
{
}

// Defined here (not defaulted in the header) so the unique_ptr<Linker> member can be destroyed
// with the complete Linker type, which is only visible in this translation unit.
NativeBackendBuilder::~NativeBackendBuilder()
{
    if (compiler_ && compiler_->activeNativeBuilder() == this)
        compiler_->setActiveNativeBuilder(nullptr);
}

bool NativeBackendBuilder::usesStaticWindowsRuntime() const
{
    if (compiler_->cmdLine().targetOs != Runtime::TargetOs::Windows ||
        compiler_->buildCfg().backendKind != Runtime::BuildCfgBackendKind::Executable)
        return false;

    const CompilerTag* tag = compiler_->findCompilerTag("Swag.StaticWindowsRuntime");
    if (!tag)
        return false;

    const ConstantValue& value = compiler_->cstMgr().get(tag->cstRef);
    if (value.isString())
        return value.getString() == compiler_->artifactName().view();
    return value.isBool() && value.getBool();
}

void NativeBackendBuilder::prepareFunctionCache(const bool preparesArtifact)
{
    functionCacheEnabled_ = false;
    existingFunctionCacheArchive_.reset();
    existingElfFunctionCache_.reset();
    existingFunctionCacheEntries_.clear();
    functionCacheRecords_.clear();
    functionCacheArchivePath_.clear();
    functionCacheIndexPath_.clear();

    const CommandLine& commandLine = compiler_->cmdLine();
    if (!preparesArtifact || commandLine.rebuild || commandLine.command == CommandKind::Test ||
        compiler_->buildCfg().backendKind != Runtime::BuildCfgBackendKind::Executable ||
        compiler_->buildCfg().backend.debugInfo || compiler_->importedNativeExecuted())
        return;

    NativeArtifactPaths paths;
    NativeArtifactBuilder(*this).queryPaths(paths);
    if (commandLine.targetOs == Runtime::TargetOs::Linux)
    {
        if (compilerCacheIdentity().empty())
            return;
        functionCacheArchivePath_ = paths.buildDir / std::format("{}.incremental.elfcache", paths.name.view());
        functionCacheEnabled_     = true;
        existingElfFunctionCache_ = std::make_unique<NativeElfFunctionCache>(compilerCacheIdentity());
        ByteArray               bytes;
        FileSystem::IoErrorInfo error;
        if (FileSystem::readBinaryFile(functionCacheArchivePath_, bytes, error) == Result::Continue)
            existingElfFunctionCache_->load(std::move(bytes));
        return;
    }
    functionCacheArchivePath_ = paths.buildDir / std::format("{}.incremental.lib", paths.name.view());
    functionCacheIndexPath_   = paths.buildDir / std::format("{}.incremental.idx", paths.name.view());
    functionCacheEnabled_     = true;

    FileSystem::IoErrorInfo ioError;
    std::string             indexContent;
    if (FileSystem::readTextFile(functionCacheIndexPath_, indexContent, ioError) != Result::Continue)
        return;

    const std::string expectedHeader = std::format(
        "version={}\ncompiler={}.{}.{}\n",
        K_FUNCTION_CACHE_VERSION,
        SWC_VERSION,
        SWC_REVISION,
        SWC_BUILD_NUM);
    if (!indexContent.starts_with(expectedHeader))
        return;

    // A line holds the key, the fingerprint and the clobbers at fixed widths, then the symbol name.
    constexpr size_t K_FINGERPRINT_START = 65;
    constexpr size_t K_CLOBBERS_START    = K_FINGERPRINT_START + 65;
    constexpr size_t K_NAME_START        = K_CLOBBERS_START + 17;

    std::unordered_map<Utf8, NativeFunctionCacheEntry> entries;
    size_t                                             cursor = expectedHeader.size();
    while (cursor < indexContent.size())
    {
        size_t end = indexContent.find('\n', cursor);
        if (end == std::string::npos)
            end = indexContent.size();
        std::string_view line(indexContent.data() + cursor, end - cursor);
        if (!line.empty() && line.back() == '\r')
            line.remove_suffix(1);
        if (!line.empty())
        {
            if (line.size() <= K_NAME_START || line[K_FINGERPRINT_START - 1] != '\t' || line[K_CLOBBERS_START - 1] != '\t' || line[K_NAME_START - 1] != '\t')
                return;

            NativeFunctionCacheEntry entry;
            const char*              clobbersEnd = line.data() + K_NAME_START - 1;
            const auto               parsed      = std::from_chars(line.data() + K_CLOBBERS_START, clobbersEnd, entry.callClobbers, 16);
            if (parsed.ec != std::errc{} || parsed.ptr != clobbersEnd)
                return;

            entry.fingerprint = Utf8(line.substr(K_FINGERPRINT_START, K_CLOBBERS_START - K_FINGERPRINT_START - 1));
            entry.symbolName  = Utf8(line.substr(K_NAME_START));
            entries.emplace(Utf8(line.substr(0, K_FINGERPRINT_START - 1)), std::move(entry));
        }
        cursor = end + 1;
    }

    ByteArray archiveBytes;
    if (FileSystem::readBinaryFile(functionCacheArchivePath_, archiveBytes, ioError) != Result::Continue)
        return;

    auto       archive = std::make_unique<Archive>();
    Diagnostic archiveDiag;
    if (!archive->load(archiveDiag, std::move(archiveBytes)))
        return;
    archive->setSourcePath(functionCacheArchivePath_);

    existingFunctionCacheEntries_ = std::move(entries);
    existingFunctionCacheArchive_ = std::move(archive);
}

bool NativeBackendBuilder::tryReuseFunction(SymbolFunction& function)
{
    // Profiling needs to execute the passes even when an object is reusable.
    if (ctx().cmdLine().optimizerStats || !ctx().cmdLine().optimizerRemarks.empty())
        return false;
    if (!functionCacheEnabled_)
        return false;

    // The shared runtime/API archive validates semantic and relocation inputs.
    // Keep these functions on that path rather than the older output-local COFF cache.
    if (function.decl())
    {
        const SourceFile* file = compiler().ownerSourceFile(function.srcViewRef());
        if (file && (file->isRuntime() || file->isImportedApi()))
            return false;
    }

    // A requested microcode listing comes from running the passes a cached object skips.
    if (const MicroBuilder* builder = function.microInstrBuilder(); builder && builder->hasPrintPassOptions())
        return false;

    const Utf8 fingerprint = functionCacheFingerprint(*this, function);
    if (fingerprint.empty())
        return false;

    NativeFunctionCacheRecord record;
    record.key         = functionCacheKey(*this, function);
    record.fingerprint = fingerprint;

    if (existingElfFunctionCache_)
    {
        const NativeElfCachedFunction* cached = existingElfFunctionCache_->find(record.key.view());
        if (cached && cached->fingerprint == fingerprint.view())
        {
            record.symbolName = Utf8(cached->symbolName);
            record.objectBytes.append(cached->objectBytes);
            record.hit = true;
            function.setCallClobbers(cached->callClobbers);
        }
        const bool             hit = record.hit;
        const std::scoped_lock lock(functionCacheMutex_);
        functionCacheRecords_.insert_or_assign(&function, std::move(record));
        return hit;
    }

    const auto cached = existingFunctionCacheEntries_.find(record.key);
    if (cached != existingFunctionCacheEntries_.end() && cached->second.fingerprint == fingerprint && existingFunctionCacheArchive_)
    {
        const Utf8&    symbolName   = cached->second.symbolName;
        const uint32_t memberOffset = existingFunctionCacheArchive_->memberOffsetForSymbol(symbolName);
        if (memberOffset)
        {
            Diagnostic                       diag;
            const std::span<const std::byte> memberBytes = existingFunctionCacheArchive_->memberData(diag, memberOffset);
            // Earlier caches can include external relocations created during optimization.
            if (!memberBytes.empty() && isSelfContainedCoffObject(memberBytes, symbolName.view()))
            {
                record.symbolName = symbolName;
                record.objectBytes.append(memberBytes);
                record.hit = true;
            }
        }
    }

    // The object holds the code a fresh emission would produce, so its callers trust the
    // clobbers that emission recorded.
    const bool hit = record.hit;
    if (hit)
        function.setCallClobbers(cached->second.callClobbers);

    const std::scoped_lock lock(functionCacheMutex_);
    functionCacheRecords_.insert_or_assign(&function, std::move(record));
    return hit;
}

Result NativeBackendBuilder::finalizeFunctionCacheHit(bool& outHit, SymbolFunction& function, const Utf8& symbolName)
{
    outHit = false;
    if (!functionCacheEnabled_)
        return Result::Continue;

    NativeFunctionCacheRecord* record = nullptr;
    {
        const std::scoped_lock lock(functionCacheMutex_);
        const auto             it = functionCacheRecords_.find(&function);
        if (it == functionCacheRecords_.end() || !it->second.hit)
            return Result::Continue;
        record = &it->second;
    }

    if (record->symbolName != symbolName)
    {
        record->hit = false;
        record->objectBytes.clear();
        return function.emit(ctx_);
    }

    function.releaseMicroInstrBuilder();
    outHit = true;
    return Result::Continue;
}

const NativeFunctionCacheRecord* NativeBackendBuilder::functionCacheRecord(const SymbolFunction& function) const
{
    const auto it = functionCacheRecords_.find(&function);
    return it == functionCacheRecords_.end() ? nullptr : &it->second;
}

TaskContext& NativeBackendBuilder::ctx()
{
    return ctx_;
}

const TaskContext& NativeBackendBuilder::ctx() const
{
    return ctx_;
}

CompilerInstance& NativeBackendBuilder::compiler()
{
    SWC_ASSERT(compiler_ != nullptr);
    return *compiler_;
}

const CompilerInstance& NativeBackendBuilder::compiler() const
{
    SWC_ASSERT(compiler_ != nullptr);
    return *compiler_;
}

bool NativeBackendBuilder::tryResolveConstantSourceRef(DataSegmentRef& outSourceRef, const MicroRelocation& relocation) const noexcept
{
    outSourceRef = {};
    SWC_ASSERT(relocation.kind == MicroRelocation::Kind::ConstantAddress);
    if (relocation.hasConstantSource())
    {
        if (relocation.constantShard >= ConstantStorageLayout::SHARD_COUNT)
            return false;

        outSourceRef = {
            .shardIndex = relocation.constantShard,
            .offset     = relocation.constantOffset,
        };
        return true;
    }

    return compiler().cstMgr().resolveConstantDataSegmentRef(outSourceRef, relocation.constantRef, reinterpret_cast<const void*>(relocation.targetAddress));
}

Result NativeBackendBuilder::resolveConstantSourceRef(DataSegmentRef& outSourceRef, const Utf8& ownerName, const MicroRelocation& relocation)
{
    if (tryResolveConstantSourceRef(outSourceRef, relocation))
        return Result::Continue;

    return reportError(DiagnosticId::cmd_err_native_constant_storage_unsupported, Diagnostic::ARG_SYM, ownerName);
}

const NativeFunctionInfo* NativeBackendBuilder::tryFindFunctionInfo(const SymbolFunction& targetFunction) const noexcept
{
    if (const NativeFunctionInfo* info = functionBySymbol.find(&targetFunction))
        return info;

    if (!targetFunction.srcViewRef().isValid())
        return nullptr;

    const Utf8 sortKey         = SymbolSort::locationKey(compiler(), targetFunction);
    const auto sourceSortedEnd = functionInfos.begin() + std::min(sourceSortedFunctionInfoCount, functionInfos.size());
    const auto found           = std::lower_bound(functionInfos.begin(), sourceSortedEnd, sortKey, [](const NativeFunctionInfo& info, const Utf8& key) {
        return info.sortKey < key;
    });
    if (found != sourceSortedEnd && found->sortKey == sortKey)
        return &*found;

    for (auto it = sourceSortedEnd; it != functionInfos.end(); ++it)
    {
        if (it->sortKey == sortKey)
            return &*it;
    }

    return nullptr;
}

Result NativeBackendBuilder::resolveFunctionSymbolName(Utf8& outName, const SymbolFunction* targetFunction, const bool allowUnresolvedSymbols)
{
    outName.clear();
    if (!targetFunction)
        return reportError(DiagnosticId::cmd_err_native_invalid_local_function_relocation, Diagnostic::ARG_SYM, Utf8("<null>"));

    if (targetFunction->isForeign())
    {
        outName = targetFunction->resolveForeignFunctionName(ctx());
        return Result::Continue;
    }

    if (const NativeFunctionInfo* info = tryFindFunctionInfo(*targetFunction))
    {
        outName = info->symbolName;
        return Result::Continue;
    }

    if (allowUnresolvedSymbols)
    {
        outName = unresolvedFunctionSymbolName(ctx(), *targetFunction);
        return Result::Continue;
    }

    return reportError(DiagnosticId::cmd_err_native_invalid_local_function_relocation, Diagnostic::ARG_SYM, targetFunction->getFullScopedName(ctx()));
}

const NativeBackendBuilder::ScopedSymbolNames& NativeBackendBuilder::scopedSymbolNames() const
{
    std::call_once(scopedSymbolNamesOnce_, [this] {
        scopedSymbolNames_.scopeHash = Math::hash(nativeArtifactScopeName(compiler()).view());
        scopedSymbolNames_.rdataBase = nativeScopedSectionBaseSymbol(scopedSymbolNames_.scopeHash, K_R_DATA_BASE_SYMBOL);
        scopedSymbolNames_.dataBase  = nativeScopedSectionBaseSymbol(scopedSymbolNames_.scopeHash, K_DATA_BASE_SYMBOL);
        scopedSymbolNames_.bssBase   = nativeScopedSectionBaseSymbol(scopedSymbolNames_.scopeHash, K_BSS_BASE_SYMBOL);
    });

    return scopedSymbolNames_;
}

Result NativeBackendBuilder::remapRDataReference(NativeSectionData& section, NativeSectionRelocation& relocation, const ScopedSymbolNames& names)
{
    if (relocation.symbolName != names.rdataBase)
        return Result::Continue;
    const auto* allocation = relocation.addend <= UINT32_MAX ? tryFindRDataEmittedAllocation(static_cast<uint32_t>(relocation.addend)) : nullptr;
    if (!allocation)
        return reportError(DiagnosticId::cmd_err_native_constant_payload_unsupported, Diagnostic::ARG_SYM, section.name);
    relocation.symbolName = rdataAllocationSymbol(*allocation);
    relocation.addend -= allocation->emittedOffset;
    return Result::Continue;
}

Result NativeBackendBuilder::remapRDataReferences(NativeSectionData& section)
{
    const auto& names = scopedSymbolNames();
    for (NativeSectionRelocation& relocation : section.relocations)
        SWC_RESULT(remapRDataReference(section, relocation, names));
    return Result::Continue;
}

Result NativeBackendBuilder::buildRDataAllocationSection(NativeSectionData& section, const NativeRDataAllocationMapEntry& allocation)
{
    SWC_ASSERT(std::has_single_bit(allocation.align));
    SWC_ASSERT(allocation.emittedOffset + allocation.size <= mergedRData.bytes.size());

    // The collector emits allocations in offset order and sorts each allocation's relocations.
    // Visit only this allocation's range instead of scanning the entire module for every object.
    const auto&                      relocations = mergedRData.relocations;
    const auto                       first       = std::ranges::lower_bound(relocations, allocation.emittedOffset, {}, &NativeSectionRelocation::offset);
    const std::span<const std::byte> allocationBytes{mergedRData.bytes.data() + allocation.emittedOffset, allocation.size};
    const bool                       hasRelocations = first != relocations.end() && first->offset - allocation.emittedOffset < allocation.size;

    if (!hasRelocations && allocation.zeroFilled)
    {
        // Keep all-zero allocations as uninitialized data without copying bytes
        // into a section that would immediately discard them again.
        section.name            = ".rbss";
        section.characteristics = PE::SCN_CNT_UNINITIALIZED_DATA | PE::SCN_MEM_READ;
        section.requireAlignment(allocation.align);
        section.bss     = true;
        section.bssSize = allocation.size;
        return Result::Continue;
    }

    section.name            = ".rdata";
    section.characteristics = PE::SCN_CNT_INITIALIZED_DATA | PE::SCN_MEM_READ;
    section.requireAlignment(allocation.align);
    section.bytes.append(allocationBytes);

    const auto& names = scopedSymbolNames();
    for (auto it = first; it != relocations.end(); ++it)
    {
        const NativeSectionRelocation& sourceRelocation = *it;
        if (sourceRelocation.offset - allocation.emittedOffset >= allocation.size)
            break;

        NativeSectionRelocation relocation = sourceRelocation;
        relocation.offset -= allocation.emittedOffset;
        SWC_RESULT(remapRDataReference(section, relocation, names));
        section.relocations.push_back(std::move(relocation));
    }

    return Result::Continue;
}

Result NativeBackendBuilder::appendCodeRelocation(const NativeCodeRelocationTarget& target, const Utf8& ownerName, const MicroRelocation& relocation)
{
    SWC_ASSERT(target.bytes != nullptr);
    SWC_ASSERT(target.relocations != nullptr);
    if (!target.bytes || !target.relocations)
        return reportError(DiagnosticId::cmd_err_native_invalid_local_function_relocation, Diagnostic::ARG_SYM, ownerName);

    const uint32_t patchOffset = target.functionOffset + relocation.codeOffset;
    const size_t   patchSize   = relocation.form == MicroRelocation::Form::Absolute64 ? sizeof(uint64_t) : sizeof(uint32_t);
    SWC_ASSERT(patchOffset + patchSize <= target.bytes->size());

    NativeSectionRelocation record;
    record.offset = patchOffset;

    switch (relocation.kind)
    {
        case MicroRelocation::Kind::LocalFunctionAddress:
        case MicroRelocation::Kind::ForeignFunctionAddress:
        {
            const auto* targetFunction = relocation.targetSymbol ? relocation.targetSymbol->safeCast<SymbolFunction>() : nullptr;
            SWC_ASSERT(targetFunction != nullptr);
            SWC_RESULT(resolveFunctionSymbolName(record.symbolName, targetFunction, target.allowUnresolvedSymbols));
            record.addend = 0;
            if (relocation.form != MicroRelocation::Form::Absolute64)
            {
                SWC_ASSERT(relocation.relativeEndOffset == relocation.codeOffset + sizeof(uint32_t));
                record.kind = relocation.form == MicroRelocation::Form::IndirectRelative32 ? NativeRelocationKind::GotRel32 : NativeRelocationKind::Rel32;
                BinaryPatch::write<uint32_t>(*target.bytes, patchOffset, 0);
            }
            else
            {
                BinaryPatch::write<uint64_t>(*target.bytes, patchOffset, 0);
            }
            break;
        }

        case MicroRelocation::Kind::ConstantAddress:
        {
            DataSegmentRef sourceRef;
            SWC_RESULT(resolveConstantSourceRef(sourceRef, ownerName, relocation));
            const auto* allocation = tryFindRDataSourceAllocation(sourceRef.shardIndex, sourceRef.offset);
            if (!allocation)
                return reportError(DiagnosticId::cmd_err_native_constant_payload_unsupported, Diagnostic::ARG_SYM, ownerName);

            if (target.splitRDataReferences)
            {
                record.symbolName = rdataAllocationSymbol(*allocation);
                record.addend     = sourceRef.offset - allocation->sourceOffset;
            }
            else
            {
                record.symbolName = scopedSymbolNames().rdataBase;
                record.addend     = allocation->emittedOffset + (sourceRef.offset - allocation->sourceOffset);
            }

            patchDataRelocationAddend(record, *target.bytes, patchOffset, relocation);
            break;
        }

        case MicroRelocation::Kind::GlobalInitAddress:
        case MicroRelocation::Kind::GlobalZeroAddress:
        {
            const bool isInit = relocation.kind == MicroRelocation::Kind::GlobalInitAddress;
            record.symbolName = isInit ? scopedSymbolNames().dataBase : scopedSymbolNames().bssBase;
            record.addend     = globalLayout.map(isInit ? DataSegmentKind::GlobalInit : DataSegmentKind::GlobalZero, static_cast<uint32_t>(relocation.targetAddress));

            patchDataRelocationAddend(record, *target.bytes, patchOffset, relocation);
            break;
        }

        case MicroRelocation::Kind::CompilerAddress:
            SWC_UNREACHABLE();
    }

    target.relocations->push_back(std::move(record));
    return Result::Continue;
}

const NativeRDataAllocationMapEntry* NativeBackendBuilder::tryFindRDataSourceAllocation(const uint32_t shardIndex, const uint32_t sourceOffset) const noexcept
{
    if (shardIndex >= ConstantStorageLayout::SHARD_COUNT)
        return nullptr;

    const auto& entries = rdataAllocationMap[shardIndex];
    if (entries.empty())
        return nullptr;

    const auto it = std::ranges::upper_bound(entries, sourceOffset, {}, &NativeRDataAllocationMapEntry::sourceOffset);
    if (it == entries.begin())
        return nullptr;

    const auto& entry = *std::prev(it);
    if (sourceOffset < entry.sourceOffset || sourceOffset - entry.sourceOffset >= entry.size)
        return nullptr;

    return &entry;
}

const NativeRDataAllocationMapEntry* NativeBackendBuilder::tryFindRDataEmittedAllocation(const uint32_t emittedOffset) const noexcept
{
    const auto it = std::ranges::upper_bound(rdataAllocations, emittedOffset, {}, &NativeRDataAllocationMapEntry::emittedOffset);
    if (it == rdataAllocations.begin())
        return nullptr;

    const auto& entry = *std::prev(it);
    if (emittedOffset < entry.emittedOffset || emittedOffset - entry.emittedOffset >= entry.size)
        return nullptr;

    return &entry;
}

Utf8 NativeBackendBuilder::rdataAllocationSymbol(const NativeRDataAllocationMapEntry& allocation) const
{
    if (!allocation.symbolName.empty())
        return allocation.symbolName;
    return nativeScopedRDataAllocationSymbol(scopedSymbolNames().scopeHash, allocation.emittedOffset, allocation.kind, allocation.identity);
}

bool NativeBackendBuilder::tryMapRDataSourceOffset(uint32_t& outOffset, const uint32_t shardIndex, const uint32_t sourceOffset) const noexcept
{
    outOffset         = 0;
    const auto* entry = tryFindRDataSourceAllocation(shardIndex, sourceOffset);
    if (!entry)
        return false;

    outOffset = entry->emittedOffset + (sourceOffset - entry->sourceOffset);
    return true;
}

// Resolves the artifact paths, names the artifact, and builds everything the link consumes. The
// Build stage opens in 'outStage' so the caller decides whether the link belongs to it.
Result NativeBackendBuilder::buildArtifactObjects(std::optional<ScopedTimedLog>& outStage)
{
    const NativeArtifactBuilder artifactBuilder(*this);
    NativeArtifactPaths         paths;
    artifactBuilder.queryPaths(paths);
    compiler_->setLastArtifactLabel(paths.artifactLabel());
    if (ScopedTimedLog::isOutputEnabled(ctx_, ScopedTimedLog::Stage::Build))
        outStage.emplace(ctx_, ScopedTimedLog::Stage::Build);

    SWC_RESULT(prepare());
    if (outStage)
    {
        Utf8 buildStat = ScopedTimedLog::formatStatCount(compiler_->nativeCodeSegment().size(), "function");
        if (!compiler_->lastArtifactLabel().empty())
            buildStat = ScopedTimedLog::joinStatItems({buildStat, Utf8{compiler_->lastArtifactLabel()}});
        outStage->setStat(std::move(buildStat));
    }
    {
        SWC_SCHED_PHASE(ctx_.global().jobMgr(), "native artifact");
        SWC_RESULT(artifactBuilder.build());
    }

    SWC_SCHED_PHASE(ctx_.global().jobMgr(), "native objects");
    return buildObjects();
}

// Takes over the build directory, artifact and PDB paths the artifact builder resolves.
void NativeBackendBuilder::adoptArtifactPaths()
{
    const NativeArtifactBuilder artifactBuilder(*this);
    NativeArtifactPaths         paths;
    artifactBuilder.queryPaths(paths);
    buildDir     = paths.buildDir;
    artifactPath = paths.artifactPath;
    pdbPath      = paths.pdbPath;
    compiler_->setLastArtifactLabel(paths.artifactLabel());
}

Result NativeBackendBuilder::run()
{
    SWC_ASSERT(compiler_ != nullptr);
    SWC_RESULT(validateTarget());

    {
        std::optional<ScopedTimedLog> stage;
        SWC_RESULT(buildArtifactObjects(stage));

        const auto linker = Linker::create(*this);
        SWC_ASSERT(linker != nullptr);
        {
            SWC_SCHED_PHASE(ctx_.global().jobMgr(), "native link");
            SWC_RESULT(linker->link());
        }
        artifactLinked_ = true;
    }

    return runAfterLink();
}

// Builds everything up to but not including the link, leaving a prepared LinkJob in deferredToolRun_.
// Mirrors run() but stops short of executing the linker so the workspace pipeline can overlap the
// link with the next module's compilation. The link is excluded from the Build stage on purpose: in
// the deferred path it runs later, off this thread.
Result NativeBackendBuilder::prepareForLink()
{
    SWC_ASSERT(compiler_ != nullptr);
    SWC_RESULT(validateTarget());

    {
        std::optional<ScopedTimedLog> stage;
        SWC_RESULT(buildArtifactObjects(stage));
    }

    deferredLinker_ = Linker::create(*this);
    SWC_ASSERT(deferredLinker_ != nullptr);
    deferredToolRun_ = {};
    SWC_SCHED_PHASE(ctx_.global().jobMgr(), "link prepare");
    return deferredLinker_->prepareLink(deferredToolRun_);
}

Result NativeBackendBuilder::tryPrepareIncrementalLink(bool& outPrepared, const std::span<const fs::path> objectPaths, const std::span<const Utf8> libraryNames)
{
    outPrepared = false;
    SWC_ASSERT(compiler_ != nullptr);
    SWC_RESULT(validateTarget());

    adoptArtifactPaths();

    deferredLinker_ = Linker::create(*this);
    SWC_ASSERT(deferredLinker_ != nullptr);
    deferredToolRun_ = {};
    return deferredLinker_->tryPrepareIncrementalLink(outPrepared, deferredToolRun_, objectPaths, libraryNames);
}

// Foreground continuation of the deferred link: interpret the result of the background process,
// report diagnostics/output in order, then run the artifact if this is an executable run.
Result NativeBackendBuilder::finishDeferredLink()
{
    SWC_ASSERT(deferredLinker_ != nullptr);
    SWC_RESULT(deferredLinker_->finishLink(deferredToolRun_));
    artifactLinked_ = true;
    return runAfterLink();
}

Result NativeBackendBuilder::runAfterLink()
{
    if (runArtifact_ && compiler_->buildCfg().backendKind == Runtime::BuildCfgBackendKind::Executable)
        SWC_RESULT(runGeneratedArtifact());

    return Result::Continue;
}

Result NativeBackendBuilder::runExistingArtifact(ArtifactRunReport* report)
{
    if (report)
        *report = {};
    SWC_ASSERT(compiler_ != nullptr);
    if (compiler_->buildCfg().backendKind != Runtime::BuildCfgBackendKind::Executable)
        return Result::Continue;

    SWC_RESULT(validateTarget());

    adoptArtifactPaths();
    return runGeneratedArtifact(report);
}

Result NativeBackendBuilder::prepare()
{
    return prepareBackend(nullptr);
}

Result NativeBackendBuilder::prepareForJit(std::vector<SymbolFunction*>& outFunctions)
{
    return prepareBackend(&outFunctions);
}

Result NativeBackendBuilder::prepareBackend(std::vector<SymbolFunction*>* outJitFunctions)
{
    SWC_SCHED_PHASE(ctx_.global().jobMgr(), "backend prepare");
    SWC_ASSERT(compiler_ != nullptr);
    compiler_->markNativeBackendStarted();
    compiler_->setActiveNativeBuilder(nullptr);
    runtimeDependencies.clear();
    runtimeDependencyInitOrder.clear();
    runtimeDependencyDropOrder.clear();
    functionInfos.clear();
    functionBySymbol.clear();
    sourceSortedFunctionInfoCount = 0;
    generatedMachineCodes.clear();
    const bool preparesArtifact = outJitFunctions == nullptr;
    prepareFunctionCache(preparesArtifact);
    if (functionCacheEnabled_)
        compiler_->setActiveNativeBuilder(this);
    testFunctions    = compiler_->nativeTestFunctions();
    initFunctions    = compiler_->nativeInitFunctions();
    preMainFunctions = compiler_->nativePreMainFunctions();
    dropFunctions    = compiler_->nativeDropFunctions();
    mainFunctions    = compiler_->nativeMainFunctions();
    regularGlobals   = compiler_->nativeGlobalVariables();
    filterPreparedSymbols(testFunctions, *this);
    filterPreparedSymbols(initFunctions, *this);
    filterPreparedSymbols(preMainFunctions, *this);
    filterPreparedSymbols(dropFunctions, *this);
    filterPreparedSymbols(mainFunctions, *this);
    filterPreparedSymbols(regularGlobals, *this);

    // An executable holds only what its roots reach, and a library only what it exports and what
    // that reaches, so both start from those roots: a function nothing calls, such as an equality
    // operator a struct is given whether or not anything compares it, is never lowered.
    const bool                   executable = compiler_->buildCfg().backendKind == Runtime::BuildCfgBackendKind::Executable;
    const bool                   library    = Runtime::backendKindIsLibrary(compiler().buildCfg().backendKind);
    std::vector<SymbolFunction*> functions;
    if (executable || library)
    {
        for (SymbolFunction* function : compiler_->nativeCodeSegment())
        {
            if (function && ((library && isExportedLibraryFunction(*this, *function, library)) || requestsMicroListing(*this, *function)))
                functions.push_back(function);
        }
    }
    else
        functions = compiler_->nativeCodeSegment();
    filterPreparedSymbols(functions, *this);
    PointerSet<SymbolFunction>   seenCodeGenFunctions = memberSetOf(functions);
    SymbolSort::LocationKeyCache sortKeys(*compiler_);
    SymbolSort::sortAndUniqueByLocation(testFunctions, *compiler_, sortKeys);
    SymbolSort::sortAndUniqueByLocation(initFunctions, *compiler_, sortKeys);
    SymbolSort::sortAndUniqueByLocation(preMainFunctions, *compiler_, sortKeys);
    SymbolSort::sortAndUniqueByLocation(dropFunctions, *compiler_, sortKeys);
    SymbolSort::sortAndUniqueByLocation(mainFunctions, *compiler_, sortKeys);
    SymbolSort::sortAndUniqueByLocation(regularGlobals, *compiler_, sortKeys);
    {
        std::vector<SymbolSort::Entry<SymbolFunction>> functionLocationTies;
        for (std::vector<SymbolFunction*>* roots : {&testFunctions, &initFunctions, &preMainFunctions, &dropFunctions, &mainFunctions})
            orderLocationTies(ctx_, *roots, functionLocationTies, sortKeys);
    }
    // Release hooks in the reverse source order of initialization hooks.
    std::ranges::reverse(dropFunctions);
    {
        std::vector<SymbolSort::Entry<SymbolVariable>> variableLocationTies;
        orderLocationTies(ctx_, regularGlobals, variableLocationTies, sortKeys);
    }
    appendGlobalFunctionInitDependencies(*this, functions, seenCodeGenFunctions, regularGlobals);
    std::vector<SymbolFunction*> executableRoots;
    // Export-only modules can still run JIT tests. Their runtime entry points are lazy and
    // must be prepared even though there will be no executable or library to link.
    const bool jitTests = compiler_->cmdLine().command == CommandKind::Test && compiler_->cmdLine().testJit && !testFunctions.empty();
    if (executable || library || jitTests)
    {
        executableRoots = collectExecutableFunctionRoots(*this);
        for (SymbolFunction* function : executableRoots)
        {
            if (seenCodeGenFunctions.insert(function))
                functions.push_back(function);
        }
    }

    const auto& importedRuntimeDeps = compiler_->nativeRuntimeImports();
    runtimeDependencies.reserve(importedRuntimeDeps.size());
    for (const auto& importedRuntimeDep : importedRuntimeDeps)
    {
        NativeRuntimeDependency dependency;
        dependency.moduleName        = importedRuntimeDep.moduleName;
        dependency.linkModuleName    = importedRuntimeDep.linkModuleName;
        dependency.hookSymbolName    = runtimeHookSymbolName(dependency.linkModuleName.view());
        dependency.transitiveImports = importedRuntimeDep.transitiveImports;
        runtimeDependencies.push_back(std::move(dependency));
    }

    for (auto& runtimeDependency : runtimeDependencies)
        runtimeDependency.hookSymbol = createRuntimeDependencyHookSymbol(*this, runtimeDependency);
    buildRuntimeDependencyOrders(*this);

    std::optional<ScopedTimedLog> microStage;
    if (ScopedTimedLog::isOutputEnabled(ctx_, ScopedTimedLog::Stage::Micro) && ctx_.global().logger().claimStageOnce("micro"))
    {
        microStage.emplace(ctx_, ScopedTimedLog::Stage::Micro);
    }

    SWC_SCHED_PHASE(ctx_.global().jobMgr(), "codegen");
    ConstantDependencyScan constantScan;
    constantScan.pendingFunctions = functions;
    std::vector<uint32_t> codeGenOrder;
    std::vector<uint64_t> codeGenEstimates;
    // Codegen can append call edges. The global graph version lets an unchanged round skip a full rescan.
    size_t      callsWalked             = 0;
    uint64_t    callGraphVersionWalked  = 0;
    bool        functionsNeedSort       = true;
    bool        functionsHaveBeenSorted = false;
    SourceFile* codeGenSource           = nullptr;
    bool        codeGenSourceChecked    = false;
    while (true)
    {
        const uint64_t callGraphVersionBeforeScan = SymbolFunction::callGraphVersion();
        if (callGraphVersionBeforeScan != callGraphVersionWalked)
            callsWalked = 0;
        callGraphVersionWalked = callGraphVersionBeforeScan;
        functionsNeedSort |= appendCodeGenDependencies(*this, functions, seenCodeGenFunctions, callsWalked,
                                                       constantScan.callDependencies, &constantScan.pendingFunctions);
        if (functionsNeedSort)
        {
            if (functionsHaveBeenSorted)
                SymbolSort::sortByLocation(functions, *compiler_, sortKeys);
            else
            {
                SymbolSort::sortAndUniqueByLocation(functions, *compiler_, sortKeys);
                functionsHaveBeenSorted = true;
            }
            functionsNeedSort = false;
        }
        if (!functions.empty() && !codeGenSourceChecked)
        {
            codeGenSourceChecked = true;
            for (SourceFile* file : compiler_->files())
            {
                if (file && file->moduleNamespace())
                {
                    codeGenSource = file;
                    break;
                }
            }
        }
        bool materialized = false;
        SWC_RESULT(materializeLazyBodies(*this, functions, materialized));
        if (materialized)
        {
            // The analyzed bodies published their calls and constants: walk them before lowering.
            functionsNeedSort = true;
            continue;
        }

        SWC_RESULT(scheduleCodeGen(*this, codeGenSource, functions, codeGenOrder, codeGenEstimates));

        const uint64_t callGraphVersionBeforePostCodeGenScan = SymbolFunction::callGraphVersion();
        size_t         nextCallDependencyIndex               = 0;
        const bool     addedCallDeps                         = callGraphVersionBeforePostCodeGenScan != callGraphVersionWalked &&
                                   appendCodeGenDependencies(*this, functions, seenCodeGenFunctions, nextCallDependencyIndex,
                                                             constantScan.callDependencies, &constantScan.pendingFunctions);
        callGraphVersionWalked       = callGraphVersionBeforePostCodeGenScan;
        callsWalked                  = functions.size();
        const bool addedConstantDeps = appendConstantFunctionDependencies(*this, functions, seenCodeGenFunctions, constantScan);
        functionsNeedSort            = addedCallDeps || addedConstantDeps;
        if (!addedCallDeps && !addedConstantDeps)
        {
            // These buffers are reused between waves, then released before the function-info
            // records and object metadata raise the preparation's retained working set.
            std::vector<uint32_t>().swap(codeGenOrder);
            std::vector<uint64_t>().swap(codeGenEstimates);
            constantScan.callDependencies = SmallVector<SymbolFunction*>{};

            // Lowering is over, so no later job reads the scratch each worker sized for its largest
            // function. A test run lowers through the JIT and keeps its workers.
            if (preparesArtifact)
                ctx_.global().jobMgr().retireWorkers();

            bool ignoredCallersDiscarded = false;
            if (discardIgnoredCallers(*this, functions))
            {
                ignoredCallersDiscarded = true;
                filterPreparedSymbols(functions, *this);
                filterPreparedSymbols(testFunctions, *this);
                filterPreparedSymbols(initFunctions, *this);
                filterPreparedSymbols(preMainFunctions, *this);
                filterPreparedSymbols(dropFunctions, *this);
                filterPreparedSymbols(mainFunctions, *this);
            }

            // The lowering loop above grows its set from what each lowered function names, and
            // drops nothing. The final executable function table keeps only what its roots reach
            // once every dependency is known.
            if (compiler_->buildCfg().backendKind == Runtime::BuildCfgBackendKind::Executable)
            {
                if (ignoredCallersDiscarded)
                    executableRoots = collectExecutableFunctionRoots(*this);
                auto                       executableFunctions = std::move(executableRoots);
                PointerSet<SymbolFunction> seenFunctions;
                seenFunctions.reserve(executableFunctions.size());
                size_t uniqueRootCount = 0;
                for (auto* function : executableFunctions)
                {
                    if (seenFunctions.insert(function))
                        executableFunctions[uniqueRootCount++] = function;
                }
                executableFunctions.resize(uniqueRootCount);
                collectEmittedFunctionDependencies(*this, executableFunctions, seenFunctions);
                SymbolSort::sortByLocation(executableFunctions, *compiler_, sortKeys);
                functions = std::move(executableFunctions);
            }

            // Code generation only needs symbols. Build artifact names and lookup tables
            // once the dependency set and executable reachability have stopped changing.
            SWC_SCHED_PHASE(ctx_.global().jobMgr(), "function infos");
            std::vector<SymbolSort::Entry<SymbolFunction>> functionLocationTies;
            orderLocationTies(ctx_, functions, functionLocationTies, sortKeys);
            sourceSortedFunctionInfoCount = orderClosureAdapters(ctx_, functions);
            if (preparesArtifact)
                SWC_RESULT(rebuildFunctionInfos(*this, functions, sortKeys));
            if (microStage)
            {
                std::vector<Utf8> stats;
                stats.push_back(ScopedTimedLog::formatStatCount(functions.size(), "function"));
                // Two sources, reported apart so a reader can tell them apart: machine code the
                // shared machine-code archive supplied, and functions this output's
                // previous build already produced from the same input.
                const size_t reused    = std::ranges::count_if(functions, [](const SymbolFunction* function) {
                    return function->hasFlag(SymbolFlagsE::MachineCodeReused);
                });
                const size_t unchanged = std::ranges::count_if(functionInfos, &NativeFunctionInfo::cacheHit);
                if (reused)
                    stats.push_back(ScopedTimedLog::formatStatCount(reused, "reused function"));
                if (unchanged)
                    stats.push_back(ScopedTimedLog::formatStatCount(unchanged, "unchanged function"));
                microStage->setStat(ScopedTimedLog::joinStatItems(stats));
            }
            if (outJitFunctions)
                *outJitFunctions = std::move(functions);
            return Result::Continue;
        }
    }
}

Result NativeBackendBuilder::buildObject(const uint32_t objIndex)
{
    SWC_ASSERT(objIndex < objectDescriptions.size());
    const auto objectWriter = NativeObjFileWriter::create(*this);
    SWC_ASSERT(objectWriter != nullptr);
    NativeObjDescription& description = objectDescriptions[objIndex];
    return objectWriter->buildObjectFile(description.objBytes, description);
}

Result NativeBackendBuilder::publishExistingArtifact()
{
    SWC_ASSERT(compiler_ != nullptr);
    if (!compiler_->buildCfg().publishDependencies || compiler_->buildCfg().backendKind != Runtime::BuildCfgBackendKind::Executable)
        return Result::Continue;

    SWC_RESULT(validateTarget());

    adoptArtifactPaths();

    if (!fs::exists(artifactPath))
        return reportError(DiagnosticId::cmd_err_native_artifact_missing, Diagnostic::ARG_PATH, Utf8(artifactPath));

    return publishExecutableDependencies();
}

Result NativeBackendBuilder::publishExecutableDependencies()
{
    if (compiler_->buildCfg().backendKind != Runtime::BuildCfgBackendKind::Executable)
        return Result::Continue;

    const bool     publishDependencies = compiler_->buildCfg().publishDependencies;
    const fs::path artifactDir         = artifactPath.parent_path();
    if (artifactDir.empty())
        return Result::Continue;

    std::error_code ec;
    const auto      removePublishedFile = [this, &ec](const fs::path& path) -> Result {
        ec.clear();
        const bool exists = fs::exists(path, ec);
        if (ec)
            return reportError(DiagnosticId::cmd_err_native_publish_dependency_failed, Diagnostic::ARG_PATH, Utf8(path), Diagnostic::ARG_BECAUSE, FileSystem::normalizeSystemMessage(ec));
        if (!exists)
            return Result::Continue;

        ec.clear();
        fs::remove(path, ec);
        if (ec)
            return reportError(DiagnosticId::cmd_err_native_publish_dependency_failed, Diagnostic::ARG_PATH, Utf8(path), Diagnostic::ARG_BECAUSE, FileSystem::appendFileUsers(FileSystem::normalizeSystemMessage(ec), path));
        return Result::Continue;
    };

    // Every shared directory is read, including the ones this executable does not link against
    // because it took their module's code in instead: such a directory is the only place that still
    // names the shared library, and naming it is what lets a copy an earlier build published beside the
    // executable be taken back out.
    std::vector<fs::path>        sourceDirs = compiler_->importedDependencyLinkDirs();
    std::unordered_set<fs::path> linkedAgainst(sourceDirs.begin(), sourceDirs.end());
    for (const fs::path& sharedDir : compiler_->importedDependencySharedDirs())
    {
        if (!linkedAgainst.contains(sharedDir))
            sourceDirs.push_back(sharedDir);
    }

    const bool publishDebugInfo = compiler_->buildCfg().backend.debugInfo;
    for (const fs::path& sourceDir : sourceDirs)
    {
        if (sourceDir.empty())
            continue;

        const fs::path normalizedSourceDir = FileSystem::normalizePath(sourceDir);
        if (FileSystem::pathEquals(normalizedSourceDir, FileSystem::normalizePath(artifactDir)))
            continue;

        // Only a module this executable actually imports is published beside it. One whose code was
        // linked in has nothing to ship, so its files are removed instead of copied.
        const bool publishFromThisDir = publishDependencies && linkedAgainst.contains(normalizedSourceDir);

        for (fs::directory_iterator it(normalizedSourceDir, fs::directory_options::skip_permission_denied, ec), end; it != end; it.increment(ec))
        {
            if (ec)
                return reportError(DiagnosticId::cmd_err_native_publish_dependency_failed, Diagnostic::ARG_PATH, Utf8(normalizedSourceDir), Diagnostic::ARG_BECAUSE, FileSystem::normalizeSystemMessage(ec));

            ec.clear();
            if (!it->is_regular_file(ec) || ec)
                continue;
            const Utf8 extension = lowerPathExtension(it->path());
            if (!isPublishDependencyExtension(extension, ctx_.cmdLine().targetOs))
                continue;

            const fs::path dstPath = (artifactDir / it->path().filename()).lexically_normal();
            if (FileSystem::pathEquals(FileSystem::normalizePath(it->path()), FileSystem::normalizePath(dstPath)))
                continue;

            // A dependency PDB may no longer exist in the source directory after switching off
            // debug information. Derive it from the DLL so an older published copy is still removed.
            if (extension == ".dll" && (!publishFromThisDir || !publishDebugInfo))
            {
                fs::path stalePdbPath = dstPath;
                stalePdbPath.replace_extension(".pdb");
                SWC_RESULT(removePublishedFile(stalePdbPath));
            }

            if (!publishFromThisDir || (extension == ".pdb" && !publishDebugInfo))
            {
                // Retire files published by an earlier build when publication is disabled,
                // including ELF libraries found through the executable's $ORIGIN runpath.
                SWC_RESULT(removePublishedFile(dstPath));

                continue;
            }

            if (!shouldCopyPublishDependencyFile(it->path(), dstPath))
                continue;

            fs::copy_file(it->path(), dstPath, fs::copy_options::overwrite_existing, ec);
            if (ec)
                return reportError(DiagnosticId::cmd_err_native_publish_dependency_failed, Diagnostic::ARG_PATH, Utf8(dstPath), Diagnostic::ARG_BECAUSE, FileSystem::appendFileUsers(FileSystem::normalizeSystemMessage(ec), dstPath));

            ec.clear();
            const auto srcTime = fs::last_write_time(it->path(), ec);
            if (!ec)
            {
                ec.clear();
                fs::last_write_time(dstPath, srcTime, ec);
                if (ec)
                    return reportError(DiagnosticId::cmd_err_native_publish_dependency_failed, Diagnostic::ARG_PATH, Utf8(dstPath), Diagnostic::ARG_BECAUSE, FileSystem::normalizeSystemMessage(ec));
            }
        }
    }

    return Result::Continue;
}

Result NativeBackendBuilder::reportError(DiagnosticId id)
{
    return reportError(Diagnostic::get(id));
}

Result NativeBackendBuilder::reportError(const Diagnostic& diag)
{
    diag.report(ctx_);
    return Result::Error;
}

Result NativeBackendBuilder::validateTarget()
{
    const CommandLine& commandLine = ctx_.cmdLine();
    if (commandLine.targetOs != Runtime::TargetOs::Windows && commandLine.targetOs != Runtime::TargetOs::Linux)
    {
        return reportError(DiagnosticId::cmd_err_native_target_os_not_supported);
    }

    if (commandLine.targetArch != Runtime::TargetArch::X86_64)
    {
        return reportError(DiagnosticId::cmd_err_native_target_arch_not_supported);
    }

    SWC_ASSERT(compiler_ != nullptr);
    const Runtime::BuildCfg& buildCfg = compiler_->buildCfg();
    if (!Runtime::backendKindProducesNativeArtifact(buildCfg.backendKind))
    {
        return reportError(DiagnosticId::cmd_err_native_backend_kind_required);
    }

    if (buildCfg.backendKind == Runtime::BuildCfgBackendKind::Executable &&
        buildCfg.backendSubKind != Runtime::BuildCfgBackendSubKind::Default &&
        buildCfg.backendSubKind != Runtime::BuildCfgBackendSubKind::Console)
    {
        return reportError(DiagnosticId::cmd_err_native_executable_subsystem_not_supported);
    }

    return Result::Continue;
}

Result NativeBackendBuilder::buildObjects()
{
    objBuildFailed.store(false, std::memory_order_release);

    const NativeArtifactBuilder artifactBuilder(*this);
    SWC_RESULT(artifactBuilder.prepareOutputFolders());

    // The integrated PE linker builds executable/DLL images directly from functionInfos, so it only
    // needs COFF object bytes when producing a static library archive.
    if (compiler_->buildCfg().backendKind != Runtime::BuildCfgBackendKind::StaticLibrary)
        return Result::Continue;

    return buildObjectBytes();
}

Result NativeBackendBuilder::buildObjectBytes()
{
    objBuildFailed.store(false, std::memory_order_release);

    // A module has one object per partition, tens of thousands of small ones: workers claim
    // indices instead of the driver enqueuing a job, and taking the scheduler lock, per object.
    JobManager& jobMgr = ctx_.global().jobMgr();
    jobMgr.parallelForIndexed(ctx_, static_cast<uint32_t>(objectDescriptions.size()), JobKind::NativeObj, compiler_->jobClientId(), [&](TaskContext&, uint32_t i) {
        if (buildObject(i) != Result::Continue)
            objBuildFailed.store(true, std::memory_order_release);
    });

    return objBuildFailed.load(std::memory_order_acquire) ? Result::Error : Result::Continue;
}

Result NativeBackendBuilder::runGeneratedArtifact(ArtifactRunReport* report)
{
    std::optional<ScopedTimedLog> stage;
    if (ScopedTimedLog::isOutputEnabled(ctx_, ScopedTimedLog::Stage::Run))
        stage.emplace(ctx_, ScopedTimedLog::Stage::Run);

    uint32_t              exitCode = 0;
    std::string           artifactOutput;
    std::vector<fs::path> runtimePathDirs;
    const fs::path        artifactDir = artifactPath.parent_path();
    for (const fs::path& importedLinkDir : compiler_->importedDependencyLinkDirs())
    {
        if (!importedLinkDir.empty())
            runtimePathDirs.push_back(importedLinkDir);
    }

    // The shared directories go on the path even when this executable linked its dependencies in
    // and needs none of them itself: a library it loads at run time was built against the DLLs, and
    // the loader resolves that library's own imports from the process path.
    for (const fs::path& importedSharedDir : compiler_->importedDependencySharedDirs())
    {
        if (!importedSharedDir.empty() && std::ranges::find(runtimePathDirs, importedSharedDir) == runtimePathDirs.end())
            runtimePathDirs.push_back(importedSharedDir);
    }

    // A smoke run is supposed to stop by itself once its frame budget is spent, and a test
    // executable once its tests are done. Give both a deadline: a program that stops making
    // progress must fail the run rather than hang it, which is the failure mode a smoke run
    // exists to catch in the first place.
    const bool     bounded   = compiler_->cmdLine().command == CommandKind::Smoke || compiler_->cmdLine().command == CommandKind::Test;
    const uint32_t timeoutMs = bounded ? compiler_->cmdLine().runTimeoutSeconds * 1000 : 0;

    const Os::ProcessRunOptions options{
        .capturedOutput            = &artifactOutput,
        .forwardLineCallback       = [](const void* context, const std::string_view line) { Logger::printAndFlush(*static_cast<const TaskContext*>(context), line); },
        .forwardLineUserData       = &ctx_,
        .additionalPathDirectories = runtimePathDirs,
        .suppressForwardLinePrefix = "[swag.test] executed=",
        .timeoutMs                 = timeoutMs,
    };

    const std::vector<Utf8> runArgs = effectiveGeneratedArtifactRunArgs(compiler_->cmdLine());
    const auto              result  = Os::runProcess(exitCode, artifactPath, runArgs, artifactDir.empty() ? buildDir : artifactDir, &options);
    if (report)
    {
        report->completed = result == Os::ProcessRunResult::Ok;
        report->exitCode  = exitCode;
        report->output    = artifactOutput;
    }
    switch (result)
    {
        case Os::ProcessRunResult::Ok:
            break;
        case Os::ProcessRunResult::StartFailed:
            return reportError(DiagnosticId::cmd_err_native_artifact_start_failed, Diagnostic::ARG_PATH, Utf8(artifactPath), Diagnostic::ARG_BECAUSE, Os::systemError());
        case Os::ProcessRunResult::WaitFailed:
            return reportError(DiagnosticId::cmd_err_native_artifact_wait_failed, Diagnostic::ARG_PATH, Utf8(artifactPath));
        case Os::ProcessRunResult::TimedOut:
            return reportError(DiagnosticId::cmd_err_native_artifact_timed_out, Diagnostic::ARG_PATH, Utf8(artifactPath), Diagnostic::ARG_VALUE, compiler_->cmdLine().runTimeoutSeconds);
        case Os::ProcessRunResult::ExitCodeFailed:
            return reportError(DiagnosticId::cmd_err_native_artifact_exit_code_failed, Diagnostic::ARG_PATH, Utf8(artifactPath), Diagnostic::ARG_BECAUSE, Os::systemError());
    }

    parseNativeTestSummary(artifactOutput);

    // Failing tests were already reported one by one by the runtime's panic output;
    // the executable exits with an error code on purpose, so report the tally
    // instead of the raw exit code.
    if (hasNativeTestSummary && nativeTestsFailed)
        return reportError(DiagnosticId::cmd_err_native_tests_failed, Diagnostic::ARG_COUNT, nativeTestsFailed);

    if (exitCode != 0)
        return reportError(DiagnosticId::cmd_err_native_artifact_failed, Diagnostic::ARG_PATH, FileSystem::formatFileName(artifactPath), Diagnostic::ARG_VALUE, Os::formatProcessExitCode(exitCode));

    // A clean exit is not a pass. The tally is the only evidence the tests ran, and its absence
    // means '__testsDone' never printed one, so the executable ran none of them -- exactly the
    // outcome a green test run must not hide.
    const size_t selectedTestCount = selectedNativeTestCount();
    if (compiler_->cmdLine().command == CommandKind::Test && !testFunctions.empty() && nativeTestsExecuted != selectedTestCount)
        return reportError(DiagnosticId::cmd_err_native_test_count_mismatch, Diagnostic::ARG_VALUE, nativeTestsExecuted, Diagnostic::ARG_COUNT, static_cast<uint32_t>(selectedTestCount));

    return Result::Continue;
}

size_t NativeBackendBuilder::selectedNativeTestCount() const
{
    return std::ranges::count_if(testFunctions, [this](const SymbolFunction* symbol) {
        return symbol && compiler_->matchesTestFilter(*symbol);
    });
}

// Extract the executed/failed tally printed by the runtime's __testsDone on its
// "[swag.test] executed=<executed> failed=<failed>" marker line.
void NativeBackendBuilder::parseNativeTestSummary(const std::string& output)
{
    constexpr std::string_view PREFIX = "[swag.test] executed=";
    const size_t               pos    = output.rfind(PREFIX);
    if (pos == std::string::npos)
        return;

    const std::string_view summary(output.data() + pos + PREFIX.size(), output.size() - pos - PREFIX.size());
    const size_t           failedPos = summary.find(" failed=");
    if (failedPos == std::string_view::npos)
        return;

    uint32_t               executed       = 0;
    uint32_t               failed         = 0;
    const std::string_view executedText   = summary.substr(0, failedPos);
    const std::string_view failedTail     = summary.substr(failedPos + 8);
    const std::string_view failedText     = failedTail.substr(0, failedTail.find_first_of("\r\n"));
    const auto             executedResult = std::from_chars(executedText.data(), executedText.data() + executedText.size(), executed);
    const auto             failedResult   = std::from_chars(failedText.data(), failedText.data() + failedText.size(), failed);
    if (executedResult.ec != std::errc{} || executedResult.ptr != executedText.data() + executedText.size() ||
        failedResult.ec != std::errc{} || failedResult.ptr != failedText.data() + failedText.size())
        return;

    hasNativeTestSummary = true;
    nativeTestsExecuted  = executed;
    nativeTestsFailed    = failed;
}

SWC_END_NAMESPACE();
