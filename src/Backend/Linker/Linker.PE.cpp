#include "pch.h"
#include "Backend/Linker/Linker.PE.h"
#include "Backend/Debug/DebugInfo.h"
#include "Backend/Debug/DebugPath.h"
#include "Backend/Debug/DebugRecordCollector.h"
#include "Backend/Debug/SymbolTable.h"
#include "Backend/Linker/Archive.COFF.h"
#include "Backend/Linker/Format.PE.h"
#include "Backend/Linker/IdenticalContentFold.h"
#include "Backend/Linker/LinkDebugMerge.CodeView.h"
#include "Backend/Linker/Reader.COFF.h"
#include "Backend/Micro/MachineCode.h"
#include "Backend/Native/NativeArtifactBuilder.h"
#include "Backend/Native/NativeBackendBuilder.h"
#include "Backend/Native/NativeImageBuilder.h"
#include "Backend/Native/NativeNames.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/SourceFile.h"
#include "Main/Command/CommandLine.h"
#include "Main/CompilerInstance.h"
#include "Main/FileSystem.h"
#include "Main/Global.h"
#include "Main/Version.h"
#include "Support/Math/Hash.h"
#include "Support/Report/Assert.h"
#include "Support/Thread/JobManager.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    constexpr uint32_t DEFAULT_EXECUTABLE_STACK_RESERVE = 8u * 1024u * 1024u;
    constexpr uint64_t EXECUTABLE_IMAGE_BASE            = 0x140000000ull;
    constexpr uint64_t SHARED_LIBRARY_IMAGE_BASE        = 0x180000000ull;

    Utf8 normalizedLibName(std::string_view moduleName)
    {
        Utf8 lib{moduleName};
        lib.make_lower();
        if (fs::path(std::string(lib)).extension().empty())
            lib += ".lib";

        return lib;
    }

    // Dependency hooks are foreign functions too, so their libraries join those
    // referenced by ordinary code. A function already in seen needs no further lookup.
    void collectForeignLibs(std::set<Utf8>& outLibNames, PointerSet<const SymbolFunction>& seen, const TaskContext& ctx, const MachineCode& code)
    {
        for (const MicroRelocation& relocation : code.codeRelocations)
        {
            if (relocation.kind != MicroRelocation::Kind::ForeignFunctionAddress || !relocation.targetSymbol)
                continue;

            const auto* function = relocation.targetSymbol->safeCast<SymbolFunction>();
            if (!function || !seen.insert(function))
                continue;

            // An explicit link module wins; otherwise the origin module name maps to the
            // link artifact dependency resolution selected ('core.test' in a test compile).
            Utf8 moduleName{function->foreignLinkModuleName()};
            if (moduleName.empty())
            {
                const Utf8 originModule = function->resolveForeignModuleName(ctx);
                moduleName              = Utf8{ctx.compiler().runtimeImportLinkName(originModule.view())};
            }

            if (!moduleName.empty())
                outLibNames.insert(normalizedLibName(moduleName.view()));
        }
    }

    bool isDebugSectionName(const Utf8& name)
    {
        return name.view().starts_with(".debug");
    }

    // A section the linker consumes itself instead of placing it in the image.
    bool isLinkerMetadataSection(const Utf8& name)
    {
        return isDebugSectionName(name) || name.view() == SymbolTable::OBJECT_SECTION;
    }

    // Borrow defined names into a flat table to avoid copying thousands of symbols.
    // Their owners must outlive the table and every relocation lookup.
    class DefinedNames
    {
    public:
        void insert(const std::string_view name) { names_.try_emplace(name, Math::hash(name), true); }
        bool contains(const std::string_view name) const { return names_.contains(name, Math::hash(name)); }

    private:
        StringMap<bool> names_;
    };

    struct FunctionFoldCandidate
    {
        size_t   objectIndex  = 0;
        uint32_t sectionIndex = 0;

        Utf8 symbolName;
    };

    void collectDefined(DefinedNames& outDefined, const LinkImage& image)
    {
        for (const LinkSymbol& symbol : image.symbols)
            outDefined.insert(symbol.name);
    }

    void collectUndefinedAndFunctionCandidate(std::unordered_set<Utf8>& outUndefined, const CoffObject& object, const DefinedNames& defined, FunctionFoldCandidate& outFunctionCandidate)
    {
        outFunctionCandidate          = {};
        uint32_t textSectionIndex     = INVALID_REF;
        bool     ambiguousTextSection = false;
        bool     hasOtherStorage      = false;
        for (uint32_t sectionIndex = 0; sectionIndex < object.sections.size(); ++sectionIndex)
        {
            const CoffInputSection& section = object.sections[sectionIndex];
            if (section.name == ".text" && !section.bytes.empty())
            {
                if (textSectionIndex != INVALID_REF)
                    ambiguousTextSection = true;
                else
                    textSectionIndex = sectionIndex;
            }

            if (isLinkerMetadataSection(section.name))
                continue;
            if (section.name != ".text" && section.name != ".pdata" && section.name != ".xdata" && (!section.bytes.empty() || section.isBss))
                hasOtherStorage = true;

            for (const CoffInputReloc& reloc : section.relocs)
            {
                if (!defined.contains(reloc.symbolName))
                    outUndefined.insert(reloc.symbolName);
            }
        }

        if (ambiguousTextSection || hasOtherStorage || textSectionIndex == INVALID_REF)
            return;

        for (const CoffInputSymbol& symbol : object.definedSymbols)
        {
            if (symbol.sectionIndex != textSectionIndex)
                continue;
            if (symbol.value != 0 || !symbol.name.view().starts_with("__swc_fn_"))
            {
                outFunctionCandidate = {};
                return;
            }
            if (!outFunctionCandidate.symbolName.empty())
            {
                outFunctionCandidate = {};
                return;
            }

            outFunctionCandidate.sectionIndex = textSectionIndex;
            outFunctionCandidate.symbolName   = symbol.name;
        }
    }

    struct ReadOnlyDataFoldCandidate
    {
        size_t   objectIndex  = 0;
        uint32_t sectionIndex = 0;

        Utf8 symbolName;
    };

    struct LinkSymbolAlias
    {
        Utf8 name;
        Utf8 canonicalName;
    };

    bool tryGetFoldableReadOnlyData(uint32_t& outSectionIndex, Utf8& outSymbolName, const CoffObject& object)
    {
        outSectionIndex = INVALID_REF;
        outSymbolName.clear();

        for (uint32_t sectionIndex = 0; sectionIndex < object.sections.size(); ++sectionIndex)
        {
            const CoffInputSection& section     = object.sections[sectionIndex];
            const bool              initialized = section.name == ".rdata" && !section.bytes.empty();
            const bool              zeroFilled  = section.name == ".rbss" && section.isBss && section.bssSize && section.bytes.empty() && section.relocs.empty();
            if (initialized || zeroFilled)
            {
                if (outSectionIndex != INVALID_REF || (section.characteristics & (PE::SCN_MEM_WRITE | PE::SCN_MEM_EXECUTE)))
                    return false;

                outSectionIndex = sectionIndex;
                continue;
            }

            if (!isLinkerMetadataSection(section.name) && (!section.bytes.empty() || section.isBss))
                return false;
        }

        if (outSectionIndex == INVALID_REF)
            return false;

        for (const CoffInputSymbol& symbol : object.definedSymbols)
        {
            if (isLinkerMetadataSection(object.sections[symbol.sectionIndex].name))
                continue;
            if (symbol.sectionIndex != outSectionIndex || symbol.value != 0 || !symbol.name.view().starts_with("__swc_rdata_") || !outSymbolName.empty())
                return false;

            outSymbolName = symbol.name;
        }

        return !outSymbolName.empty();
    }

    void appendLinkSymbolAliases(LinkImage& image, std::unordered_map<std::string_view, size_t>& symbolIndices, const std::vector<LinkSymbolAlias>& aliases)
    {
        for (const LinkSymbolAlias& alias : aliases)
        {
            const auto it = symbolIndices.find(alias.canonicalName.view());
            SWC_ASSERT(it != symbolIndices.end());
            if (it == symbolIndices.end())
                continue;

            const LinkSymbol& canonical   = image.symbols[it->second];
            LinkSymbol        symbol      = {.name = alias.name, .sectionIndex = canonical.sectionIndex, .value = canonical.value};
            const size_t      symbolIndex = image.symbols.size();
            image.symbols.push_back(std::move(symbol));
            symbolIndices.emplace(image.symbols.back().name.view(), symbolIndex);
        }
    }

    void addLinkSymbolAliases(LinkImage& image, const std::vector<LinkSymbolAlias>& aliases)
    {
        // Without aliases there is nothing to add, and no reason to index every symbol name.
        if (aliases.empty())
            return;

        const size_t symbolCount = image.symbols.size();
        image.symbols.reserve(symbolCount + aliases.size());

        // The map borrows symbol names, so reserve the vector before taking views.
        std::unordered_map<std::string_view, size_t> symbolIndices;
        symbolIndices.reserve(symbolCount + aliases.size());
        for (size_t i = 0; i < image.symbols.size(); ++i)
            symbolIndices.emplace(image.symbols[i].name.view(), i);

        appendLinkSymbolAliases(image, symbolIndices, aliases);
    }

    const Utf8* findCanonicalSymbolAlias(const Utf8& target, const std::unordered_map<Utf8, Utf8>& knownAliases)
    {
        const Utf8* canonical = &target;
        for (;;)
        {
            const auto it = knownAliases.find(*canonical);
            if (it == knownAliases.end())
                return canonical == &target ? nullptr : canonical;
            canonical = &it->second;
        }
    }

    std::pair<bool, std::string_view> canonicalRelocationTarget(const Utf8& target, const Utf8& selfSymbol, const std::unordered_map<Utf8, Utf8>& knownAliases)
    {
        if (target == selfSymbol)
            return {true, {}};

        const Utf8* canonical = findCanonicalSymbolAlias(target, knownAliases);
        return {false, canonical ? canonical->view() : target.view()};
    }

    template<typename TargetKey>
    uint32_t readOnlyDataFoldHash(const CoffInputSection& section, const Utf8& selfSymbol, TargetKey targetKey)
    {
        uint32_t hash = Math::hash(section.bytes.span(), section.characteristics);
        hash          = Math::hashCombine(hash, section.bssSize);
        for (const CoffInputReloc& relocation : section.relocs)
        {
            hash              = Math::hashCombine(hash, relocation.offset);
            hash              = Math::hashCombine(hash, static_cast<uint32_t>(relocation.type));
            const auto target = targetKey(relocation, selfSymbol);
            hash              = Math::hashCombine(hash, static_cast<uint64_t>(target.first));
            hash              = Math::hashCombine(hash, Math::hash(target.second));
        }

        return hash;
    }

    template<typename TargetKey>
    bool sameFoldableReadOnlyData(const CoffInputSection& lhs, const Utf8& lhsSymbol, const CoffInputSection& rhs, const Utf8& rhsSymbol, TargetKey targetKey)
    {
        if (lhs.characteristics != rhs.characteristics || lhs.isBss != rhs.isBss || lhs.bssSize != rhs.bssSize || lhs.bytes != rhs.bytes || lhs.relocs.size() != rhs.relocs.size())
            return false;

        for (size_t i = 0; i < lhs.relocs.size(); ++i)
        {
            const CoffInputReloc& lhsRelocation = lhs.relocs[i];
            const CoffInputReloc& rhsRelocation = rhs.relocs[i];
            if (lhsRelocation.offset != rhsRelocation.offset || lhsRelocation.type != rhsRelocation.type)
                return false;
            if (targetKey(lhsRelocation, lhsSymbol) != targetKey(rhsRelocation, rhsSymbol))
                return false;
        }

        return true;
    }

    uint32_t functionFoldHash(const FunctionFoldCandidate& candidate, const std::vector<CoffObject>& objects, const std::unordered_map<Utf8, Utf8>& knownAliases)
    {
        const CoffInputSection& text = objects[candidate.objectIndex].sections[candidate.sectionIndex];
        uint32_t                hash = Math::hash(text.bytes.span(), text.characteristics);
        for (const CoffInputReloc& relocation : text.relocs)
        {
            hash              = Math::hashCombine(hash, relocation.offset);
            hash              = Math::hashCombine(hash, static_cast<uint32_t>(relocation.type));
            const auto target = canonicalRelocationTarget(relocation.symbolName, candidate.symbolName, knownAliases);
            hash              = Math::hashCombine(hash, target.first);
            hash              = Math::hashCombine(hash, Math::hash(target.second));
        }

        return hash;
    }

    bool sameFoldableFunction(const FunctionFoldCandidate& lhs, const FunctionFoldCandidate& rhs, const std::vector<CoffObject>& objects, const std::unordered_map<Utf8, Utf8>& knownAliases)
    {
        const CoffInputSection& lhsText = objects[lhs.objectIndex].sections[lhs.sectionIndex];
        const CoffInputSection& rhsText = objects[rhs.objectIndex].sections[rhs.sectionIndex];
        if (lhsText.characteristics != rhsText.characteristics || lhsText.bytes != rhsText.bytes || lhsText.relocs.size() != rhsText.relocs.size())
            return false;

        for (size_t i = 0; i < lhsText.relocs.size(); ++i)
        {
            const CoffInputReloc& lhsRelocation = lhsText.relocs[i];
            const CoffInputReloc& rhsRelocation = rhsText.relocs[i];
            if (lhsRelocation.offset != rhsRelocation.offset || lhsRelocation.type != rhsRelocation.type)
                return false;
            if (canonicalRelocationTarget(lhsRelocation.symbolName, lhs.symbolName, knownAliases) != canonicalRelocationTarget(rhsRelocation.symbolName, rhs.symbolName, knownAliases))
                return false;
        }

        return true;
    }

    bool isDirectCallRelocation(const CoffInputSection& section, const CoffInputReloc& relocation)
    {
        return section.name == ".text" && relocation.type == PE::REL_AMD64_REL32 && relocation.offset > 0 && relocation.offset <= section.bytes.size() && section.bytes[relocation.offset - 1] == std::byte{0xE8};
    }

    bool isDirectCallRelocation(const LinkSection& section, const LinkReloc& relocation)
    {
        return section.flags.has(LinkSectionFlagsE::Code) && relocation.kind == LinkRelocKind::Rel32 && relocation.offset > 0 && relocation.offset <= section.bytes.size() && section.bytes[relocation.offset - 1] == std::byte{0xE8};
    }

    // Folds archive functions with identical code. A folded object becomes empty, so object
    // indices stay stable, and 'ioAliases' names the survivor of every folded symbol. Names an
    // earlier pass folded are followed to the copy that stands for them.
    void foldIdenticalArchiveFunctions(std::vector<CoffObject>& objects, const std::vector<FunctionFoldCandidate>& candidates, const LinkImage& image, std::unordered_map<Utf8, Utf8>& ioAliases, std::unordered_set<std::string_view>& outFoldedSymbols)
    {
        // Keyed by views of the candidates' own names, which outlive the map.
        std::unordered_map<std::string_view, size_t> candidateBySymbol;
        candidateBySymbol.reserve(candidates.size());
        for (size_t i = 0; i < candidates.size(); ++i)
            if (!ioAliases.contains(candidates[i].symbolName))
                candidateBySymbol.emplace(candidates[i].symbolName, i);
        if (candidateBySymbol.size() < 2)
            return;

        const auto findCandidate = [&](const Utf8& name) {
            const Utf8* canonical = findCanonicalSymbolAlias(name, ioAliases);
            return candidateBySymbol.find(canonical ? canonical->view() : name.view());
        };

        std::vector<bool> addressObserved(candidates.size());
        for (const CoffObject& object : objects)
        {
            for (const CoffInputSection& section : object.sections)
            {
                // Unwind records and the runtime name of a function do not take its address.
                if (section.name == ".pdata" || section.name.view() == SymbolTable::OBJECT_SECTION)
                    continue;

                for (const CoffInputReloc& relocation : section.relocs)
                {
                    const auto it = findCandidate(relocation.symbolName);
                    if (it != candidateBySymbol.end() && !isDirectCallRelocation(section, relocation))
                        addressObserved[it->second] = true;
                }
            }
        }

        for (const LinkSection& section : image.sections)
        {
            for (const LinkReloc& relocation : section.relocs)
            {
                const auto it = findCandidate(relocation.symbolName);
                if (it != candidateBySymbol.end() && !isDirectCallRelocation(section, relocation))
                    addressObserved[it->second] = true;
            }
        }

        for (const LinkExport& exported : image.exports)
            if (const auto it = findCandidate(exported.symbolName); it != candidateBySymbol.end())
                addressObserved[it->second] = true;

        if (const auto it = findCandidate(image.entrySymbol); it != candidateBySymbol.end())
            addressObserved[it->second] = true;

        // Address-observed functions may supply canonical code, but never lose
        // their own addresses. Seed their keys before unobserved functions.
        std::vector<size_t> order;
        order.reserve(candidateBySymbol.size());
        for (const bool observed : {true, false})
            for (size_t index = 0; index < candidates.size(); ++index)
                if (addressObserved[index] == observed && candidateBySymbol.contains(candidates[index].symbolName.view()))
                    order.push_back(index);
        for (size_t index = 0; index < order.size(); ++index)
            candidateBySymbol[candidates[order[index]].symbolName.view()] = index;
        std::vector<std::vector<size_t>> readers(order.size());
        for (size_t index = 0; index < order.size(); ++index)
        {
            const auto& candidate = candidates[order[index]];
            for (const auto& relocation : objects[candidate.objectIndex].sections[candidate.sectionIndex].relocs)
            {
                const auto target = findCandidate(relocation.symbolName);
                if (target != candidateBySymbol.end())
                    readers[target->second].push_back(index);
            }
        }
        const auto hash = [&](const size_t index) {
            return functionFoldHash(candidates[order[index]], objects, ioAliases);
        };
        const auto equal = [&](const size_t index, const size_t other) {
            // An observed address must stay distinct from every other function, except from
            // another artifact's copy of the same declaration: that is one function.
            const bool mayFold = !addressObserved[order[index]] || sameFunctionAcrossArtifacts(candidates[order[index]].symbolName.view(), candidates[order[other]].symbolName.view());
            return mayFold && sameFoldableFunction(candidates[order[index]], candidates[order[other]], objects, ioAliases);
        };
        const auto fold = [&](const size_t index, const size_t canonical) {
            const auto& candidate = candidates[order[index]];
            ioAliases.emplace(candidate.symbolName, candidates[order[canonical]].symbolName);
            outFoldedSymbols.insert(candidate.symbolName.view());
            objects[candidate.objectIndex] = {};
        };
        foldIdenticalContentGraph(readers, hash, equal, fold);
    }

    // A folded function changes the keys of the constants that name it, and a folded constant
    // those of the functions that read it. Each fold hands its new duplicates to the other one,
    // until neither finds any. Every alias then names a survivor.
    void foldIdenticalContent(std::vector<CoffObject>& objects, const std::vector<FunctionFoldCandidate>& functionCandidates, const LinkImage& image, std::unordered_map<Utf8, Utf8>& outAliases, std::unordered_set<std::string_view>& outFoldedFunctions)
    {
        for (size_t folded = SIZE_MAX; folded != outAliases.size();)
        {
            folded = outAliases.size();
            PELinker::foldReadOnlyData(objects, outAliases);
            foldIdenticalArchiveFunctions(objects, functionCandidates, image, outAliases, outFoldedFunctions);
        }

        for (auto& [_, target] : outAliases)
            if (const Utf8* canonical = findCanonicalSymbolAlias(target, outAliases))
                target = *canonical;
    }

    std::vector<ReadOnlyDataFoldCandidate> collectReadOnlyData(const std::vector<CoffObject>& objects)
    {
        std::vector<ReadOnlyDataFoldCandidate> candidates;
        for (size_t index = 0; index < objects.size(); ++index)
        {
            uint32_t sectionIndex;
            Utf8     symbolName;
            if (tryGetFoldableReadOnlyData(sectionIndex, symbolName, objects[index]))
                candidates.push_back({.objectIndex = index, .sectionIndex = sectionIndex, .symbolName = std::move(symbolName)});
        }
        return candidates;
    }

    // An image keeps one descriptor per type: see unifyTypeDescriptors.
    bool unifyArchiveTypeDescriptors(std::vector<CoffObject>& objects, std::unordered_map<Utf8, Utf8>& ioAliases)
    {
        const std::vector<ReadOnlyDataFoldCandidate> candidates = collectReadOnlyData(objects);
        const auto                                   name       = [&](const size_t index) {
            return candidates[index].symbolName.view();
        };
        const auto fold = [&](const size_t index, const size_t survivor) {
            ioAliases.emplace(candidates[index].symbolName, candidates[survivor].symbolName);
            objects[candidates[index].objectIndex] = {};
        };
        return unifyTypeDescriptors(candidates.size(), name, fold);
    }

    // What nothing reaches any more is left out of the image: see reachContent. A unit is a
    // pulled member that holds one function or one constant; the image and every other member
    // are roots, and so are the first 'ownObjectCount' objects, which are the executable's own.
    // 'ioAliases' must name survivors only.
    void discardUnreachableContent(std::vector<CoffObject>& objects, const std::vector<FunctionFoldCandidate>& functionCandidates, const LinkImage& image, const size_t ownObjectCount, std::unordered_map<Utf8, Utf8>& ioAliases, std::unordered_set<std::string_view>& outDroppedFunctions)
    {
        struct Unit
        {
            size_t      objectIndex = 0;
            const Utf8* name        = nullptr;
            bool        function    = false;
        };
        const std::vector<ReadOnlyDataFoldCandidate> constants = collectReadOnlyData(objects);
        std::vector<Unit>                            units;
        units.reserve(constants.size() + functionCandidates.size());
        for (const ReadOnlyDataFoldCandidate& constant : constants)
            units.push_back({.objectIndex = constant.objectIndex, .name = &constant.symbolName});
        for (const FunctionFoldCandidate& function : functionCandidates)
            if (!objects[function.objectIndex].sections.empty())
                units.push_back({.objectIndex = function.objectIndex, .name = &function.symbolName, .function = true});
        if (units.empty())
            return;

        std::unordered_map<std::string_view, size_t> unitByName;
        std::vector<bool>                            isUnit(objects.size());
        unitByName.reserve(units.size());
        for (size_t index = 0; index < units.size(); ++index)
        {
            unitByName.emplace(units[index].name->view(), index);
            isUnit[units[index].objectIndex] = true;
        }

        const auto visitName = [&](const Utf8& name, const auto& visit) {
            const auto alias = ioAliases.find(name);
            const auto unit  = unitByName.find(alias == ioAliases.end() ? name.view() : alias->second.view());
            if (unit != unitByName.end())
                visit(unit->second);
        };
        const auto visitObject = [&](const CoffObject& object, const auto& visit) {
            for (const CoffInputSection& section : object.sections)
                for (const CoffInputReloc& relocation : section.relocs)
                    visitName(relocation.symbolName, visit);
        };

        std::vector<size_t> roots;
        const auto          addRoot = [&](const size_t unit) {
            roots.push_back(unit);
        };
        for (size_t index = 0; index < units.size(); ++index)
            if (units[index].objectIndex < ownObjectCount)
                roots.push_back(index);
        for (size_t index = 0; index < objects.size(); ++index)
            if (!isUnit[index])
                visitObject(objects[index], addRoot);
        for (const LinkSection& section : image.sections)
            for (const LinkReloc& relocation : section.relocs)
                visitName(relocation.symbolName, addRoot);
        for (const LinkExport& exported : image.exports)
            visitName(exported.symbolName, addRoot);
        visitName(image.entrySymbol, addRoot);

        const std::vector<bool>              reached = reachContent(units.size(), roots, [&](const size_t unit, const auto& visit) { visitObject(objects[units[unit].objectIndex], visit); });
        std::unordered_set<std::string_view> dropped;
        for (size_t index = 0; index < units.size(); ++index)
        {
            if (reached[index])
                continue;
            dropped.insert(units[index].name->view());
            if (units[index].function)
                outDroppedFunctions.insert(units[index].name->view());
        }
        if (dropped.empty())
            return;

        // An alias of a dropped unit names nothing any more, and nothing refers to it either.
        std::erase_if(ioAliases, [&](const auto& alias) { return dropped.contains(alias.second.view()); });
        for (size_t index = 0; index < units.size(); ++index)
            if (!reached[index])
                objects[units[index].objectIndex] = {};
    }

    // Everything the link does to the content of the executable's own objects and of the pulled
    // archive members before they merge into the image: fold what is identical, keep one
    // descriptor per type, then leave out the members the image no longer reaches. Each alias
    // names the survivor of a symbol that was folded away.
    void reduceArchiveContent(std::vector<CoffObject>& objects, const std::vector<FunctionFoldCandidate>& functionCandidates, const LinkImage& image, const size_t ownObjectCount, std::unordered_map<Utf8, Utf8>& outAliases, std::unordered_set<std::string_view>& outDroppedFunctions)
    {
        foldIdenticalContent(objects, functionCandidates, image, outAliases, outDroppedFunctions);
        if (unifyArchiveTypeDescriptors(objects, outAliases))
            foldIdenticalContent(objects, functionCandidates, image, outAliases, outDroppedFunctions);
        discardUnreachableContent(objects, functionCandidates, image, ownObjectCount, outAliases, outDroppedFunctions);
    }

    // Folded names resolve to the surviving function. Drop their debug records so
    // debuggers and stack traces cannot pick conflicting descriptions of that address.
    void dropFoldedFunctions(LinkDebugInfo& debugInfo, std::vector<SymbolTable::Entry>& symbols, const std::unordered_set<std::string_view>& foldedSymbols)
    {
        if (foldedSymbols.empty())
            return;

        std::erase_if(debugInfo.functions, [&foldedSymbols](const LinkDebugFunction& function) { return foldedSymbols.contains(function.symbolName.view()); });
        std::erase_if(symbols, [&foldedSymbols](const SymbolTable::Entry& entry) { return foldedSymbols.contains(entry.symbolName.view()); });
    }

    // A pulled member names its functions for the runtime; they join the image's own table.
    void appendMemberSymbols(std::vector<SymbolTable::Entry>& ioSymbols, CoffObject& object)
    {
        for (CoffInputSection& section : object.sections)
        {
            if (section.name.view() != SymbolTable::OBJECT_SECTION)
                continue;

            // The merge drops this section, so transfer its relocation names into the symbol reader.
            std::vector<SymbolTable::Relocation> relocations;
            relocations.reserve(section.relocs.size());
            for (CoffInputReloc& reloc : section.relocs)
                relocations.push_back({.offset = reloc.offset, .symbolName = std::move(reloc.symbolName)});

            SymbolTable::read(ioSymbols, section.bytes.span(), relocations);
        }
    }

    void collectUndefined(std::unordered_set<Utf8>& outUndefined, const LinkImage& image, const DefinedNames& defined)
    {
        for (const LinkSection& section : image.sections)
        {
            if (isDebugSectionName(section.name))
                continue;

            for (const LinkReloc& reloc : section.relocs)
            {
                if (!defined.contains(reloc.symbolName))
                    outUndefined.insert(reloc.symbolName);
            }
        }
    }

    struct ArchiveLoadItem
    {
        fs::path path;
        Archive  archive;
        bool     loaded = false;
    };

    void collectArchiveLoadItems(std::vector<ArchiveLoadItem>& outItems, const std::set<Utf8>& libNames, const std::vector<fs::path>& dirs)
    {
        std::unordered_set<Utf8> loadedPaths;
        for (const Utf8& libName : libNames)
        {
            for (const fs::path& dir : dirs)
            {
                std::error_code ec;
                const fs::path  candidate = (dir / libName.c_str()).lexically_normal();
                if (!fs::exists(candidate, ec) || ec)
                    continue;

                const auto key = Utf8(candidate);
                if (!loadedPaths.insert(key).second)
                    break;

                outItems.push_back({.path = candidate});
                break;
            }
        }
    }

    Result loadArchiveItem(ArchiveLoadItem& item)
    {
        Archive    archive;
        Diagnostic diag; // a non-archive candidate is silently skipped
        if (archive.loadFile(diag, item.path))
        {
            archive.setSourcePath(item.path);
            item.archive = std::move(archive);
            item.loaded  = true;
        }

        return Result::Continue;
    }

    Result loadArchivesFromSearch(std::vector<Archive>& outArchives, const std::set<Utf8>& libNames, const std::vector<fs::path>& dirs)
    {
        std::vector<ArchiveLoadItem> items;
        collectArchiveLoadItems(items, libNames, dirs);
        for (ArchiveLoadItem& item : items)
        {
            SWC_RESULT(loadArchiveItem(item));
            if (item.loaded)
                outArchives.push_back(std::move(item.archive));
        }

        return Result::Continue;
    }

    void   collectPeLibrarySearch(NativeBackendBuilder& builder, std::set<Utf8>& outLibNames, std::vector<fs::path>& outDirs);
    void   collectLinkSymbols(NativeBackendBuilder& builder, std::vector<SymbolTable::Entry>& outSymbols, LinkImage* image = nullptr);
    Result collectLinkWin32ApplicationConfig(NativeBackendBuilder& builder, LinkWin32ApplicationConfig& outConfig);
    bool   shouldCollectLinkDebugInfo(const NativeBackendBuilder& builder);
    void   collectLinkDebugInfo(NativeBackendBuilder& builder, LinkJob& outJob);

    class LinkPrepareJobBase : public Job
    {
    public:
        explicit LinkPrepareJobBase(const TaskContext& ctx) :
            Job(ctx, JobKind::NativeLinkPrepare)
        {
        }

        Result result() const noexcept { return result_.load(std::memory_order_acquire); }

    protected:
        void setResult(const Result result) noexcept { result_.store(result, std::memory_order_release); }

    private:
        std::atomic<Result> result_ = Result::Continue;
    };

    class ArchiveLoadJob final : public LinkPrepareJobBase
    {
    public:
        ArchiveLoadJob(const TaskContext& ctx, ArchiveLoadItem& item) :
            LinkPrepareJobBase(ctx),
            item_(&item)
        {
        }

        JobResult exec() override
        {
            ctx().state().setNone();
            SWC_ASSERT(item_ != nullptr);
            setResult(loadArchiveItem(*item_));
            return JobResult::Done;
        }

    private:
        ArchiveLoadItem* item_ = nullptr;
    };

    class SymbolTableJob final : public LinkPrepareJobBase
    {
    public:
        SymbolTableJob(const TaskContext& ctx, NativeBackendBuilder& builder, std::vector<SymbolTable::Entry>& outSymbols, LinkImage& image) :
            LinkPrepareJobBase(ctx),
            builder_(&builder),
            outSymbols_(&outSymbols),
            image_(&image)
        {
        }

        JobResult exec() override
        {
            ctx().state().setNone();
            SWC_ASSERT(builder_ != nullptr);
            SWC_ASSERT(outSymbols_ != nullptr);
            SWC_ASSERT(image_ != nullptr);
            collectLinkSymbols(*builder_, *outSymbols_, image_);
            return JobResult::Done;
        }

    private:
        NativeBackendBuilder*            builder_    = nullptr;
        std::vector<SymbolTable::Entry>* outSymbols_ = nullptr;
        LinkImage*                       image_      = nullptr;
    };

    void collectPeLibrarySearch(NativeBackendBuilder& builder, std::set<Utf8>& outLibNames, std::vector<fs::path>& outDirs)
    {
        // Library names: every foreign-function and dependency-hook module.
        for (const Utf8& library : builder.compiler().foreignLibs())
            outLibNames.insert(normalizedLibName(library.view()));

        PointerSet<const SymbolFunction> foreignFunctions;
        for (const NativeFunctionInfo& info : builder.functionInfos)
            if (info.machineCode)
                collectForeignLibs(outLibNames, foreignFunctions, builder.ctx(), *info.machineCode);
        if (builder.startup)
            collectForeignLibs(outLibNames, foreignFunctions, builder.ctx(), builder.startup->code);

        // Search directories: the SDK/MSVC library directories, then dependency link dirs and the folders
        // that hold imported-API artifacts.
        Os::WindowsToolchainPaths toolchain;
        Os::discoverWindowsToolchainPaths(toolchain);
        for (const fs::path& dir : {toolchain.vcLibPath, toolchain.sdkUmLibPath, toolchain.sdkUcrtLibPath})
            if (!dir.empty())
                outDirs.push_back(dir);

        // Include every archive published by imported modules: a static dependency's
        // own dependencies become undefined symbols of this link, even when our code
        // never names them. Members of these additional archives are still pulled
        // only to satisfy requested symbols.
        for (const fs::path& dir : builder.compiler().importedDependencyLinkDirs())
        {
            outDirs.push_back(dir);

            std::error_code ec;
            for (fs::directory_iterator it(dir, fs::directory_options::skip_permission_denied, ec), end; it != end; it.increment(ec))
            {
                if (ec)
                    break;

                ec.clear();
                if (!it->is_regular_file(ec) || ec)
                    continue;
                if (it->path().extension() != ".lib")
                    continue;

                outLibNames.insert(Utf8(it->path().filename()));
            }
        }

        for (const SourceFile* file : builder.compiler().files())
        {
            if (!file || !file->hasFlag(FileFlagsE::ImportedApi) || !file->path().has_parent_path())
                continue;

            const fs::path parent = file->path().parent_path().lexically_normal();
            if (std::ranges::find(outDirs, parent) == outDirs.end())
                outDirs.push_back(parent);
        }
    }
}

PELinker::PELinker(NativeBackendBuilder& builder) :
    Linker(builder)
{
}

Result PELinker::buildNativeImage(LinkImage& image, std::vector<CoffObject>& outOwnObjects) const
{
    const auto& descriptions = builder_->objectDescriptions;
    if (descriptions.empty() || !descriptions.front().splitRDataReferences)
        return NativeImageBuilder::build(image, *builder_);

    // An executable that links static dependencies was partitioned like they are: object 0 holds
    // the startup code and the writable data, every other one a single function or read-only
    // allocation. Only object 0 is lowered into the image here. The others stay objects, so they
    // take part in the reduction with the archive members the link pulls.
    SWC_RESULT(NativeImageBuilder::buildObject(image, *builder_, descriptions.front()));

    const auto              count = static_cast<uint32_t>(descriptions.size() - 1);
    std::vector<Result>     results(count, Result::Continue);
    std::vector<Diagnostic> diagnostics(count);
    std::vector<uint8_t>    unreadable(count);
    outOwnObjects.resize(count);

    JobManager& jobMgr = builder_->ctx().global().jobMgr();
    jobMgr.parallelForIndexed(builder_->ctx(), count, JobKind::NativeLinkPrepare, jobMgr.newClientId(), [&](TaskContext&, const uint32_t index) {
        results[index] = builder_->buildObject(index + 1);
        if (results[index] != Result::Continue)
            return;

        NativeObjDescription& description = builder_->objectDescriptions[index + 1];
        unreadable[index]                 = !readCoffObject(outOwnObjects[index], diagnostics[index], description.objBytes);
        description.objBytes              = {};
    });

    for (uint32_t index = 0; index < count; ++index)
    {
        SWC_RESULT(results[index]);
        if (unreadable[index])
            return builder_->reportError(diagnostics[index]);
    }

    return Result::Continue;
}

void PELinker::collectLibrarySearch(std::set<Utf8>& outLibNames, std::vector<fs::path>& outDirs) const
{
    SWC_ASSERT(builder_ != nullptr);
    collectPeLibrarySearch(*builder_, outLibNames, outDirs);
}

Result PELinker::loadArchives(std::vector<Archive>& outArchives) const
{
    std::set<Utf8>        libNames;
    std::vector<fs::path> dirs;
    collectLibrarySearch(libNames, dirs);
    SWC_RESULT(loadArchivesFromSearch(outArchives, libNames, dirs));
    return appendIncrementalFunctionArchive(outArchives);
}

Result PELinker::appendIncrementalFunctionArchive(std::vector<Archive>& outArchives) const
{
    SWC_ASSERT(builder_ != nullptr);

    std::vector<LinkArchiveMember> members;
    for (const NativeFunctionInfo& info : builder_->functionInfos)
    {
        if (!info.cacheHit || !info.symbol)
            continue;

        const NativeFunctionCacheRecord* record = builder_->functionCacheRecord(*info.symbol);
        SWC_ASSERT(record && record->hit && !record->objectBytes.empty());
        if (!record || !record->hit || record->objectBytes.empty())
            continue;

        members.push_back({.name = std::format("function_{:06}.obj", members.size()), .bytes = record->objectBytes});
    }

    if (members.empty())
        return Result::Continue;

    ByteArray  archiveBytes;
    Diagnostic diag;
    if (!buildCoffStaticArchive(archiveBytes, diag, members))
        return builder_->reportError(diag);

    Archive archive;
    if (!archive.load(diag, std::move(archiveBytes)))
        return builder_->reportError(diag);

    archive.setSourcePath(builder_->functionCacheArchivePath());
    outArchives.push_back(std::move(archive));

    return Result::Continue;
}

void PELinker::foldReadOnlyData(std::vector<CoffObject>& objects, std::unordered_map<Utf8, Utf8>& outAliases)
{
    const std::vector<ReadOnlyDataFoldCandidate> candidates = collectReadOnlyData(objects);
    if (candidates.size() < 2)
        return;

    // A constant's key changes when one of its relocation targets folds. Revisit only
    // those readers, rather than rescanning every allocation for each metadata depth.
    std::unordered_map<std::string_view, size_t> candidateByName;
    candidateByName.reserve(candidates.size());
    for (size_t index = 0; index < candidates.size(); ++index)
        candidateByName.emplace(candidates[index].symbolName.view(), index);
    std::vector<std::vector<size_t>> readers(candidates.size());
    for (size_t index = 0; index < candidates.size(); ++index)
    {
        const auto& candidate = candidates[index];
        for (const auto& relocation : objects[candidate.objectIndex].sections[candidate.sectionIndex].relocs)
        {
            const auto target = candidateByName.find(relocation.symbolName.view());
            if (target != candidateByName.end())
                readers[target->second].push_back(index);
        }
    }
    const auto targetKey = [&](const CoffInputReloc& relocation, const Utf8& owner) {
        return canonicalRelocationTarget(relocation.symbolName, owner, outAliases);
    };
    const auto hash = [&](const size_t index, const auto& key) {
        const auto& candidate = candidates[index];
        return readOnlyDataFoldHash(objects[candidate.objectIndex].sections[candidate.sectionIndex], candidate.symbolName, key);
    };
    const auto equal = [&](const size_t index, const size_t other, const auto& key) {
        const auto& candidate = candidates[index];
        const auto& canonical = candidates[other];
        return sameFoldableReadOnlyData(objects[candidate.objectIndex].sections[candidate.sectionIndex], candidate.symbolName, objects[canonical.objectIndex].sections[canonical.sectionIndex], canonical.symbolName, key);
    };
    const auto fold = [&](const size_t index, const size_t canonical) {
        outAliases.emplace(candidates[index].symbolName, candidates[canonical].symbolName);
        objects[candidates[index].objectIndex] = {};
    };
    foldIdenticalContentGraph(readers, [&](const size_t index) { return hash(index, targetKey); }, [&](const size_t index, const size_t other) { return equal(index, other, targetKey); }, fold);

    const auto metadataName = [&](const size_t index) -> std::string_view {
        const auto& candidate = candidates[index];
        const auto  name      = candidate.symbolName.view();
        return name.starts_with(K_TYPE_METADATA_SYMBOL_PREFIX) && !outAliases.contains(candidate.symbolName) ? name : std::string_view{};
    };
    const auto metadataKey = [&](const auto& classify, const CoffInputReloc& relocation, const Utf8& owner) {
        return classify(targetKey(relocation, owner), typeIdentityLayout(owner.view(), relocation.offset));
    };
    const auto metadataHash = [&](const size_t index, const auto& classify) {
        return hash(index, [&](const CoffInputReloc& relocation, const Utf8& owner) { return metadataKey(classify, relocation, owner); });
    };
    const auto metadataEqual = [&](const size_t index, const size_t other, const auto& classify) {
        return equal(index, other, [&](const CoffInputReloc& relocation, const Utf8& owner) { return metadataKey(classify, relocation, owner); });
    };
    foldCyclicContentGraph(candidates.size(), metadataName, metadataHash, metadataEqual, fold);

    // Alias insertion order no longer matters when every name points straight at a survivor.
    for (auto& [_, target] : outAliases)
    {
        const Utf8* canonical = findCanonicalSymbolAlias(target, outAliases);
        if (canonical)
            target = *canonical;
    }
}

#if SWC_HAS_UNITTEST
Result PELinker::buildOwnContentForTest(NativeBackendBuilder& builder, LinkImage& image, std::vector<CoffObject>& outOwnObjects)
{
    return PELinker(builder).buildNativeImage(image, outOwnObjects);
}

void PELinker::foldIdenticalContentForTest(std::vector<CoffObject>& objects, std::unordered_map<Utf8, Utf8>& outAliases, const LinkImage& image)
{
    DefinedNames                       defined;
    std::unordered_set<Utf8>           undefined;
    std::vector<FunctionFoldCandidate> candidates;
    for (size_t index = 0; index < objects.size(); ++index)
    {
        FunctionFoldCandidate candidate;
        collectUndefinedAndFunctionCandidate(undefined, objects[index], defined, candidate);
        if (candidate.symbolName.empty())
            continue;
        candidate.objectIndex = index;
        candidates.push_back(std::move(candidate));
    }
    std::unordered_set<std::string_view> folded;
    foldIdenticalContent(objects, candidates, image, outAliases, folded);
}

void PELinker::reduceArchiveContentForTest(std::vector<CoffObject>& objects, std::unordered_map<Utf8, Utf8>& outAliases, const LinkImage& image, const size_t ownObjectCount)
{
    DefinedNames                       defined;
    std::unordered_set<Utf8>           undefined;
    std::vector<FunctionFoldCandidate> candidates;
    for (size_t index = 0; index < objects.size(); ++index)
    {
        FunctionFoldCandidate candidate;
        collectUndefinedAndFunctionCandidate(undefined, objects[index], defined, candidate);
        if (candidate.symbolName.empty())
            continue;
        candidate.objectIndex = index;
        candidates.push_back(std::move(candidate));
    }
    std::unordered_set<std::string_view> dropped;
    reduceArchiveContent(objects, candidates, image, ownObjectCount, outAliases, dropped);
}
#endif

Result PELinker::resolveSymbols(LinkImage& image, LinkDebugInfo& debugInfo, std::vector<SymbolTable::Entry>& ioSymbols, std::vector<Archive>& archives, std::vector<CoffObject>&& ownObjects) const
{
    // A member's debug records follow its code into the image. An archive built without debug
    // information has none to give, and the program keeps no debug information for that code.
    std::optional<LinkDebugMerger> debugMerger;
    if (debugInfo.enabled)
        debugMerger.emplace(debugInfo);

    // The image's own symbols stay put until the pulled objects merge into it, after the last
    // lookup. A pulled object can be dropped as a duplicate, so the names it defines are kept here.
    DefinedNames     defined;
    std::deque<Utf8> pulledDefinedNames;
    collectDefined(defined, image);

    // The executable's own objects come first: they are part of the program whatever reaches
    // them, and their symbols are already in the runtime symbol table.
    const size_t ownObjectCount = ownObjects.size();
    for (const CoffObject& object : ownObjects)
        for (const CoffInputSymbol& sym : object.definedSymbols)
            defined.insert(pulledDefinedNames.emplace_back(sym.name));

    std::unordered_set<Utf8> undefined;
    collectUndefined(undefined, image, defined);

    std::unordered_set<Utf8>           imported;
    std::vector<CoffObject>            pulledObjects = std::move(ownObjects);
    std::vector<FunctionFoldCandidate> functionCandidates;
    for (size_t index = 0; index < ownObjectCount; ++index)
    {
        FunctionFoldCandidate functionCandidate;
        collectUndefinedAndFunctionCandidate(undefined, pulledObjects[index], defined, functionCandidate);
        if (functionCandidate.symbolName.empty())
            continue;

        functionCandidate.objectIndex = index;
        functionCandidates.push_back(std::move(functionCandidate));
    }

    std::vector worklist(undefined.begin(), undefined.end());

    while (!worklist.empty())
    {
        const Utf8 symbol = std::move(worklist.back());
        worklist.pop_back();
        if (defined.contains(symbol) || imported.contains(symbol))
            continue;

        for (Archive& archive : archives)
        {
            const uint32_t memberOffset = archive.memberOffsetForSymbol(symbol);
            if (memberOffset == 0)
                continue;

            Diagnostic                       diag; // local decode failures fall through to the next archive
            ArchiveImport                    archiveImport;
            const std::span<const std::byte> memberBytes = archive.memberData(diag, memberOffset);
            if (memberBytes.empty())
                continue;

            if (tryReadCoffImport(archiveImport, memberBytes))
            {
                LinkImport import;
                import.dll        = std::move(archiveImport.dll);
                import.importName = std::move(archiveImport.importName);
                import.symbolName = symbol;
                import.ordinal    = archiveImport.ordinal;
                import.byOrdinal  = archiveImport.byOrdinal;
                import.isData     = archiveImport.isData;
                image.imports.push_back(std::move(import));
                imported.insert(symbol);
                break;
            }

            CoffObject pulled;
            if (!readCoffObject(pulled, diag, memberBytes))
                continue;

            for (const CoffInputSymbol& sym : pulled.definedSymbols)
                defined.insert(pulledDefinedNames.emplace_back(sym.name));

            std::unordered_set<Utf8> newUndefined;
            FunctionFoldCandidate    functionCandidate;
            collectUndefinedAndFunctionCandidate(newUndefined, pulled, defined, functionCandidate);
            for (const Utf8& u : newUndefined)
                if (!imported.contains(u))
                    worklist.push_back(u);

            // An object another toolchain wrote can carry CodeView the merger does not read. Its code
            // still links, and only its debug information stays behind.
            if (debugMerger)
                debugMerger->appendObject(pulled, Utf8(archive.sourcePath()));
            appendMemberSymbols(ioSymbols, pulled);

            if (!functionCandidate.symbolName.empty())
            {
                functionCandidate.objectIndex = pulledObjects.size();
                functionCandidates.push_back(std::move(functionCandidate));
            }
            pulledObjects.push_back(std::move(pulled));
            break;
        }
    }

    std::unordered_map<Utf8, Utf8>       aliasMap;
    std::unordered_set<std::string_view> foldedFunctionSymbols;
    reduceArchiveContent(pulledObjects, functionCandidates, image, ownObjectCount, aliasMap, foldedFunctionSymbols);

    std::vector<LinkSymbolAlias> aliases;
    aliases.reserve(aliasMap.size());
    for (const auto& [name, target] : aliasMap)
        aliases.push_back({.name = name, .canonicalName = target});
    std::ranges::sort(aliases, {}, &LinkSymbolAlias::name);

    Diagnostic diag;
    dropFoldedFunctions(debugInfo, ioSymbols, foldedFunctionSymbols);
    if (!mergeCoffObjectsIntoImage(image, diag, std::move(pulledObjects)))
        return builder_->reportError(diag);

    addLinkSymbolAliases(image, aliases);

    return Result::Continue;
}

namespace
{
    // Emits the self-contained `.swagdbg` table (function name and source location per function, keyed
    // by image-relative address) so the runtime can symbolize stack traces without a PDB or dbghelp.
    // The start addresses are Rva32 relocations the PE writer resolves.
    void appendSymbolTable(LinkImage& image, const std::span<SymbolTable::Entry> symbols)
    {
        LinkSection section;
        SymbolTable::buildImage(section.bytes, symbols);
        if (section.bytes.empty())
            return;

        section.name  = Utf8(SymbolTable::IMAGE_SECTION);
        section.align = 4;

#if SWC_DEBUG_MODE
        const uint32_t sectionIndex = static_cast<uint32_t>(image.sections.size());
#endif
        section.relocs.reserve(symbols.size());
        for (size_t i = 0; i < symbols.size(); ++i)
        {
            section.relocs.push_back({.offset = SymbolTable::HEADER_SIZE + static_cast<uint32_t>(i) * SymbolTable::ENTRY_SIZE + SymbolTable::ENTRY_START_RVA, .kind = LinkRelocKind::Rva32, .symbolName = std::move(symbols[i].symbolName)});
#if SWC_DEBUG_MODE
            section.relocs.back().sectionIndex = sectionIndex;
#endif
        }

        image.sections.push_back(std::move(section));
    }

    void collectLinkSymbols(NativeBackendBuilder& builder, std::vector<SymbolTable::Entry>& outSymbols, LinkImage* image)
    {
        const bool collectExports = builder.compiler().buildCfg().backendKind == Runtime::BuildCfgBackendKind::SharedLibrary;
        outSymbols.reserve(outSymbols.size() + builder.functionInfos.size());
        for (const NativeFunctionInfo& info : builder.functionInfos)
        {
            if (image && collectExports && info.exported)
            {
                LinkExport exported;
                exported.name       = info.symbolName;
                exported.symbolName = info.symbolName;
                image->exports.push_back(std::move(exported));

                if (!info.exportName.empty() && info.exportName != info.symbolName)
                {
                    LinkExport alias;
                    alias.name       = info.exportName;
                    alias.symbolName = info.symbolName;
                    image->exports.push_back(std::move(alias));
                }
            }

            SymbolTable::Entry entry;
            if (SymbolTable::makeEntry(entry, builder.ctx(), info))
                outSymbols.push_back(std::move(entry));
        }
    }
}

namespace
{
    Result collectLinkWin32ApplicationConfig(NativeBackendBuilder& builder, LinkWin32ApplicationConfig& outConfig)
    {
        outConfig                         = {};
        const Runtime::BuildCfg& buildCfg = builder.compiler().buildCfg();

        if (buildCfg.backendSubKind == Runtime::BuildCfgBackendSubKind::Default)
            outConfig.subsystem = LinkWin32Subsystem::Windows;
        else
            outConfig.subsystem = LinkWin32Subsystem::Console;

        if (buildCfg.backendKind != Runtime::BuildCfgBackendKind::Executable)
            return Result::Continue;

        outConfig.appName        = Utf8(buildCfg.resAppName);
        outConfig.appDescription = Utf8(buildCfg.resAppDescription);
        outConfig.appCompany     = Utf8(buildCfg.resAppCompany);
        outConfig.appCopyright   = Utf8(buildCfg.resAppCopyright);
        outConfig.version        = buildCfg.moduleVersion;
        outConfig.revision       = buildCfg.moduleRevision;
        outConfig.buildNum       = buildCfg.moduleBuildNum;

        const auto iconFileName = Utf8(buildCfg.resAppIcoFileName);
        if (iconFileName.empty())
            return Result::Continue;

        fs::path iconPath(iconFileName.c_str());
        if (iconPath.is_relative())
        {
            const CommandLine& cmdLine = builder.ctx().cmdLine();
            if (!cmdLine.modulePath.empty())
                iconPath = cmdLine.modulePath / iconPath;
            else if (!cmdLine.moduleFilePath.empty())
                iconPath = cmdLine.moduleFilePath.parent_path() / iconPath;
        }

        iconPath = FileSystem::absolutePathNoThrow(iconPath).lexically_normal();

        FileSystem::IoErrorInfo ioError;
        if (FileSystem::readBinaryFile(iconPath, outConfig.iconBytes, ioError) != Result::Continue)
        {
            Diagnostic diag = Diagnostic::get(DiagnosticId::cmd_err_link_resource_read_failed);
            FileSystem::setDiagnosticPathAndBecause(diag, iconPath, FileSystem::describeIoFailure(ioError));
            return builder.reportError(diag);
        }

        outConfig.iconPath = Utf8(iconPath);
        return Result::Continue;
    }
}

Result PELinker::collectWin32ApplicationConfig(LinkWin32ApplicationConfig& outConfig) const
{
    SWC_ASSERT(builder_ != nullptr);
    return collectLinkWin32ApplicationConfig(*builder_, outConfig);
}

Result PELinker::buildImage(LinkImage& image, LinkDebugInfo& debugInfo) const
{
    SWC_ASSERT(builder_ != nullptr);

    std::vector<CoffObject> ownObjects;
    SWC_RESULT(buildNativeImage(image, ownObjects));

    std::vector<SymbolTable::Entry> symbols;
    collectLinkSymbols(*builder_, symbols, &image);

    std::vector<Archive> archives;
    SWC_RESULT(loadArchives(archives));
    SWC_RESULT(resolveSymbols(image, debugInfo, symbols, archives, std::move(ownObjects)));
    if (!builder_->compiler().cmdLine().noRuntimeSymbols)
        appendSymbolTable(image, symbols);

    LinkWin32ApplicationConfig win32Config;
    SWC_RESULT(collectWin32ApplicationConfig(win32Config));
    finishImage(image, std::move(win32Config));
    return Result::Continue;
}

void PELinker::finishImage(LinkImage& image, LinkWin32ApplicationConfig&& win32Config) const
{
    SWC_ASSERT(builder_ != nullptr);

    image.moduleName = Utf8(builder_->artifactPath.filename());

    const bool isDll = builder_->compiler().buildCfg().backendKind == Runtime::BuildCfgBackendKind::SharedLibrary;
    if (isDll)
    {
        image.kind      = LinkImageKind::SharedLibrary;
        image.imageBase = SHARED_LIBRARY_IMAGE_BASE;
    }
    else
    {
        image.kind      = LinkImageKind::Executable;
        image.imageBase = EXECUTABLE_IMAGE_BASE;
        if (builder_->startup)
            image.entrySymbol = builder_->startup->symbolName;
    }

    image.stackReserve = DEFAULT_EXECUTABLE_STACK_RESERVE;
    image.win32        = std::move(win32Config);
}

Result PELinker::prepareImageLink(LinkJob& outJob, const LinkJob::Output output) const
{
    outJob.output = output;
    if (canPrepareLinkInParallel())
        return prepareImageLinkParallel(outJob);

    // The module's own debug records come first: the archive members the link pulls in are
    // merged into them.
    collectDebugInfo(outJob);
    return buildImage(outJob.image, outJob.debugInfo);
}

Result PELinker::prepareImageLinkParallel(LinkJob& outJob) const
{
    SWC_ASSERT(builder_ != nullptr);

    JobManager&       jobMgr   = builder_->ctx().global().jobMgr();
    const JobClientId clientId = jobMgr.newClientId();

    std::set<Utf8>        libNames;
    std::vector<fs::path> dirs;
    collectLibrarySearch(libNames, dirs);

    std::vector<ArchiveLoadItem> archiveItems;
    collectArchiveLoadItems(archiveItems, libNames, dirs);

    std::vector<std::unique_ptr<LinkPrepareJobBase>> jobs;
    jobs.reserve(archiveItems.size() + 1);

    auto enqueueJob = [&](std::unique_ptr<LinkPrepareJobBase> job) {
        LinkPrepareJobBase& ref = *job;
        jobs.push_back(std::move(job));
        jobMgr.enqueue(ref, JobPriority::Normal, clientId);
    };

    for (ArchiveLoadItem& item : archiveItems)
        enqueueJob(std::make_unique<ArchiveLoadJob>(builder_->ctx(), item));

    std::vector<CoffObject>         ownObjects;
    const Result                    imageResult = buildNativeImage(outJob.image, ownObjects);
    std::vector<SymbolTable::Entry> symbols;
    LinkWin32ApplicationConfig      win32Config;
    Result                          configResult = Result::Continue;
    if (imageResult == Result::Continue)
    {
        enqueueJob(std::make_unique<SymbolTableJob>(builder_->ctx(), *builder_, symbols, outJob.image));
        configResult = collectWin32ApplicationConfig(win32Config);
    }

    // The jobs borrow archiveItems and symbols. Drain them before either a foreground failure or a
    // worker failure can unwind their storage.
    jobMgr.waitAll(clientId);
    SWC_RESULT(imageResult);
    SWC_RESULT(configResult);
    for (const std::unique_ptr<LinkPrepareJobBase>& job : jobs)
        SWC_RESULT(job->result());

    std::vector<Archive> archives;
    archives.reserve(archiveItems.size());
    for (ArchiveLoadItem& item : archiveItems)
        if (item.loaded)
            archives.push_back(std::move(item.archive));

    SWC_RESULT(appendIncrementalFunctionArchive(archives));

    collectDebugInfo(outJob);
    SWC_RESULT(resolveSymbols(outJob.image, outJob.debugInfo, symbols, archives, std::move(ownObjects)));
    if (!builder_->compiler().cmdLine().noRuntimeSymbols)
        appendSymbolTable(outJob.image, symbols);
    finishImage(outJob.image, std::move(win32Config));
    return Result::Continue;
}

namespace
{
    bool shouldCollectLinkDebugInfo(const NativeBackendBuilder& builder)
    {
        return builder.compiler().buildCfg().backend.debugInfo && !builder.pdbPath.empty();
    }

    // Lowers the backend's per-function debug state (names, source line tables, types, locals and global
    // data) into the self-contained LinkDebugInfo the image writer turns into a PDB.
    void collectLinkDebugInfo(NativeBackendBuilder& builder, LinkJob& outJob)
    {
        if (!shouldCollectLinkDebugInfo(builder))
            return;

        LinkDebugInfo& dbg = outJob.debugInfo;
        dbg.enabled        = true;
        outJob.pdbPath     = builder.pdbPath;

        // Gather the backend debug records (shared with the COFF object writer), then lower their types.
        std::vector<const NativeFunctionInfo*> functionPtrs;
        functionPtrs.reserve(builder.functionInfos.size());
        for (const NativeFunctionInfo& info : builder.functionInfos)
            functionPtrs.push_back(&info);

        CollectedDebugRecords collected;
        collectDebugRecords(builder, functionPtrs, builder.startup.get(), true, collected);

        // Match PDB compilands to the COFF object split. Visual Studio expects
        // each function to belong to a module named after its owning object file.
        dbg.objectNames.reserve(builder.objectDescriptions.size());
        for (const NativeObjDescription& obj : builder.objectDescriptions)
        {
            // Use native (backslash) separators as expected by Windows PDB consumers.
            auto objName = Utf8(obj.objPath);
            std::ranges::replace(objName, '/', '\\');
            dbg.objectNames.push_back(std::move(objName));
        }

        std::unordered_map<std::string_view, uint32_t> objIndexBySymbol;
        objIndexBySymbol.reserve(builder.functionInfos.size() + 1);
        for (const NativeFunctionInfo& info : builder.functionInfos)
            objIndexBySymbol.insert_or_assign(info.symbolName.view(), info.jobIndex);
        if (builder.startup)
            objIndexBySymbol.insert_or_assign(builder.startup->symbolName.view(), 0u);

        const DebugInfoObjectRequest request = {
            .ctx        = &builder.ctx(),
            .targetOs   = builder.ctx().cmdLine().targetOs,
            .objectPath = builder.artifactPath,
            .functions  = collected.functions,
            .globals    = collected.globals,
            .constants  = collected.constants,
        };

        DebugInfoPdbResult pdbTypes;
        DebugInfo::buildPdbInfo(request, pdbTypes);
        dbg.tpiRecords     = std::move(pdbTypes.tpiRecords);
        dbg.ipiRecords     = std::move(pdbTypes.ipiRecords);
        dbg.tpiIndexEnd    = pdbTypes.tpiIndexEnd;
        dbg.ipiIndexEnd    = pdbTypes.ipiIndexEnd;
        dbg.buildInfoIndex = pdbTypes.buildInfoIndex;

        std::unordered_map<Utf8, uint32_t> fileIndices;
        const auto                         fileIndexFor = [&](const Utf8& path, const SourceFile* sourceFile) {
            const auto [it, inserted] = fileIndices.try_emplace(path, 0u);
            if (!inserted)
                return it->second;

            const auto    index = static_cast<uint32_t>(dbg.files.size());
            LinkDebugFile entry;
            entry.path = path;
            if (sourceFile)
            {
                const std::array<uint8_t, 32> hash = builder.compiler().sourceFileChecksum(*sourceFile);
                entry.checksum.assign(hash.begin(), hash.end());
                entry.checksumKind = 3; // CV_SourceChksum_SHA256
            }

            dbg.files.push_back(std::move(entry));
            it->second = index;
            return index;
        };

        dbg.functions.reserve(collected.functions.size());
        for (size_t i = 0; i < collected.functions.size(); ++i)
        {
            const DebugInfoFunctionRecord& record = collected.functions[i];
            if (!record.machineCode)
                continue;

            LinkDebugFunction fn;
            fn.symbolName  = record.symbolName;
            fn.displayName = record.debugName.empty() ? record.symbolName : record.debugName;
            fn.codeSize    = static_cast<uint32_t>(record.machineCode->bytes.size());
            if (const auto objIt = objIndexBySymbol.find(record.symbolName.view()); objIt != objIndexBySymbol.end())
                fn.objIndex = objIt->second;
            fn.frameSize = record.frameSize;
            if (record.sourceFile)
            {
                const Utf8 path     = DebugPath::normalizedString(record.sourceFile->path());
                fn.primaryFileIndex = fileIndexFor(path, record.sourceFile);
            }

            if (i < pdbTypes.functions.size())
            {
                const DebugInfoPdbFunction& fnTypes = pdbTypes.functions[i];
                fn.procTypeIndex                    = fnTypes.procTypeIndex;
                fn.frameProcFlags                   = fnTypes.frameFlags;
                fn.frameToCodeReg                   = fnTypes.frameReg;
                for (const DebugInfoPdbLocal& local : fnTypes.locals)
                    fn.locals.push_back({.name = local.name, .typeIndex = local.typeIndex, .frameOffset = local.frameOffset, .cvRegister = local.cvRegister, .isParam = local.isParam});
            }

            // Build the line blocks as contiguous source-file runs, dropping consecutive duplicate lines.
            // CodeView consumers expect offsets inside a block to be ordered; macro-expanded code can switch
            // source files and later return to the original file, so grouping all lines by file breaks DIA/VS.
            size_t   currentBlock = std::numeric_limits<size_t>::max();
            uint32_t currentFile  = std::numeric_limits<uint32_t>::max();
            for (const auto& range : record.machineCode->debugSourceRanges)
            {
                if (!range.debugSourceInfo.isStepVisible())
                    continue;

                MachineCode::ResolvedDebugSourceRange resolved;
                if (!MachineCode::tryResolveDebugSourceRange(builder.ctx(), resolved, range) || !resolved.source.codeRange.line)
                    continue;
                if (!resolved.source.sourceFile)
                    continue;

                const Utf8     path = DebugPath::normalizedString(resolved.source.sourceFile->path());
                const uint32_t file = fileIndexFor(path, resolved.source.sourceFile);

                if (currentBlock == std::numeric_limits<size_t>::max() || currentFile != file)
                {
                    currentBlock = fn.lineBlocks.size();
                    fn.lineBlocks.emplace_back();
                    fn.lineBlocks.back().fileIndex = file;
                    currentFile                    = file;
                }

                LinkDebugLineBlock& block = fn.lineBlocks[currentBlock];
                const uint32_t      line  = std::min<uint32_t>(resolved.source.codeRange.line, 0x00FFFFFFu);
                if (!block.lines.empty() && block.lines.back() == line)
                    continue;

                block.codeOffsets.push_back(resolved.debugRange->codeStartOffset);
                block.lines.push_back(line);
            }

            // The prologue is not step-visible, so line records start after entry.
            // Extend the first source line to offset 0, as MSVC does, to preserve
            // source mappings for entry breakpoints and samples in the prologue.
            size_t prologueBlock = std::numeric_limits<size_t>::max();
            if (fn.primaryFileIndex != std::numeric_limits<uint32_t>::max())
            {
                for (size_t blockIndex = 0; blockIndex < fn.lineBlocks.size(); ++blockIndex)
                {
                    if (fn.lineBlocks[blockIndex].fileIndex != fn.primaryFileIndex)
                        continue;

                    prologueBlock = blockIndex;
                    break;
                }
            }

            if (prologueBlock == std::numeric_limits<size_t>::max() && !fn.lineBlocks.empty())
                prologueBlock = 0;
            if (prologueBlock != std::numeric_limits<size_t>::max() && !fn.lineBlocks[prologueBlock].codeOffsets.empty())
                fn.lineBlocks[prologueBlock].codeOffsets.front() = 0;

            dbg.functions.push_back(std::move(fn));
        }

        dbg.globals.reserve(collected.globals.size());
        for (size_t i = 0; i < collected.globals.size(); ++i)
        {
            const DebugInfoDataRecord& data = collected.globals[i];
            LinkDebugGlobal            g;
            g.sectionName   = data.sectionName;
            g.sectionOffset = data.symbolOffset;
            g.displayName   = data.name.empty() ? data.symbolName : data.name;
            g.typeIndex     = i < pdbTypes.globalTypes.size() ? pdbTypes.globalTypes[i] : 0;
            g.isPublic      = data.isGlobal;
            dbg.globals.push_back(std::move(g));
        }

        for (const DebugInfoPdbUdt& udt : pdbTypes.udts)
            dbg.udts.push_back({.name = udt.name, .typeIndex = udt.typeIndex});
    }
}

void PELinker::collectDebugInfo(LinkJob& outJob) const
{
    SWC_ASSERT(builder_ != nullptr);
    collectLinkDebugInfo(*builder_, outJob);
}

bool PELinker::canPrepareLinkInParallel() const
{
    SWC_ASSERT(builder_ != nullptr);
    return builder_->ctx().global().jobMgr().numWorkers() != 0;
}

bool PELinker::shouldCollectDebugInfo() const
{
    SWC_ASSERT(builder_ != nullptr);
    return shouldCollectLinkDebugInfo(*builder_);
}

Result PELinker::collectArchiveMembers(std::vector<LinkArchiveMember>& outMembers) const
{
    SWC_ASSERT(builder_ != nullptr);

    const auto count = static_cast<uint32_t>(builder_->objectDescriptions.size());
    outMembers.resize(count);

    const auto fillMember = [&](TaskContext&, uint32_t i) {
        NativeObjDescription& description = builder_->objectDescriptions[i];
        outMembers[i]                     = {.name = Utf8(description.objPath.filename()), .bytes = std::move(description.objBytes)};
    };

    if (!canPrepareLinkInParallel())
    {
        for (uint32_t i = 0; i < count; ++i)
            fillMember(builder_->ctx(), i);
        return Result::Continue;
    }

    // Each archive member takes ownership of its object's bytes. Workers claim distinct indices.
    JobManager& jobMgr = builder_->ctx().global().jobMgr();
    jobMgr.parallelForIndexed(builder_->ctx(), count, JobKind::NativeLinkPrepare, jobMgr.newClientId(), fillMember);
    return Result::Continue;
}

Result PELinker::prepareStaticLibraryLink(LinkJob& outJob) const
{
    outJob.output = LinkJob::Output::StaticLibrary;
    return collectArchiveMembers(outJob.archiveMembers);
}

// Publish a shared library's code as one-function archive members as well.
// The DLL image is already copied into outJob, so repartitioning can safely
// overwrite the original text offsets.
Result PELinker::prepareStaticLibrarySideArchive(LinkJob& outJob) const
{
    SWC_ASSERT(builder_ != nullptr);

    const NativeArtifactBuilder artifactBuilder(*builder_);
    NativeArtifactPaths         paths;
    artifactBuilder.queryPaths(paths);
    if (paths.staticLibraryPath.empty())
        return Result::Continue;

    SWC_RESULT(artifactBuilder.partitionArchiveObjects());
    SWC_RESULT(builder_->buildObjectBytes());
    SWC_RESULT(collectArchiveMembers(outJob.staticLibraryMembers));

    outJob.staticLibraryPath = paths.staticLibraryPath;
    return Result::Continue;
}

Result PELinker::prepareIncrementalFunctionCache(LinkJob& outJob) const
{
    SWC_ASSERT(builder_ != nullptr);
    if (!builder_->functionCacheEnabled())
        return Result::Continue;

    const NativeArtifactBuilder artifactBuilder(*builder_);
    SWC_RESULT(artifactBuilder.partitionIncrementalFunctionObjects());
    SWC_RESULT(builder_->buildObjectBytes());

    std::unordered_map<const SymbolFunction*, const ByteArray*> generatedObjects;
    generatedObjects.reserve(builder_->objectDescriptions.size());
    for (const NativeObjDescription& description : builder_->objectDescriptions)
    {
        SWC_ASSERT(description.functions.size() == 1);
        if (description.functions.size() == 1 && description.functions.front()->symbol)
            generatedObjects.emplace(description.functions.front()->symbol, &description.objBytes);
    }

    std::vector<LinkArchiveMember> members;
    Utf8                           index = std::format("version={}\ncompiler={}.{}.{}\n", NativeBackendBuilder::K_FUNCTION_CACHE_VERSION, SWC_VERSION, SWC_REVISION, SWC_BUILD_NUM);
    for (const NativeFunctionInfo& info : builder_->functionInfos)
    {
        if (!info.symbol)
            continue;

        const NativeFunctionCacheRecord* record = builder_->functionCacheRecord(*info.symbol);
        if (!record)
            continue;

        const ByteArray* objectBytes = nullptr;
        if (record->hit)
            objectBytes = &record->objectBytes;
        else
        {
            const auto generated = generatedObjects.find(info.symbol);
            if (generated != generatedObjects.end())
                objectBytes = generated->second;
        }

        if (!objectBytes || objectBytes->empty())
            continue;

        members.push_back({.name = std::format("function_{:06}.obj", members.size()), .bytes = *objectBytes});
        index += std::format("{}\t{}\t{:016x}\t{}\n", record->key.view(), record->fingerprint.view(), info.symbol->callClobbers(), info.symbolName.view());
    }

    ByteArray  archiveBytes;
    Diagnostic diag;
    if (!buildCoffStaticArchive(archiveBytes, diag, members))
        return builder_->reportError(diag);

    ByteArray indexBytes;
    indexBytes.append(index.view());
    outJob.incrementalCacheFiles.push_back({.path = builder_->functionCacheArchivePath(), .bytes = std::move(archiveBytes)});
    outJob.incrementalCacheFiles.push_back({.path = builder_->functionCacheIndexPath(), .bytes = std::move(indexBytes)});
    return Result::Continue;
}

Result PELinker::prepareIncrementalObjects(LinkJob& outJob) const
{
    SWC_ASSERT(builder_ != nullptr);
    const CompilerInstance& compiler = builder_->compiler();
    if (compiler.cmdLine().command == CommandKind::Test ||
        compiler.buildCfg().backend.debugInfo ||
        compiler.importedNativeExecuted())
        return Result::Continue;

    // Function reuse is useful for every incremental executable. The coarser whole-module object
    // below exists specifically to relink unchanged consumers after a static dependency changes.
    if (!compiler.hasImportedStaticLinkInputs())
        return prepareIncrementalFunctionCache(outJob);

    const NativeArtifactBuilder artifactBuilder(*builder_);
    SWC_RESULT(artifactBuilder.partitionIncrementalObject());
    SWC_RESULT(builder_->buildObjectBytes());

    outJob.incrementalObjects.reserve(builder_->objectDescriptions.size());
    for (NativeObjDescription& description : builder_->objectDescriptions)
    {
        LinkJob::IncrementalObject object;
        object.path  = FileSystem::normalizePath(description.objPath);
        object.bytes = std::move(description.objBytes);
        outJob.incrementalObjects.push_back(std::move(object));
    }

    uint32_t cachedObjectIndex = 0;
    for (const NativeFunctionInfo& info : builder_->functionInfos)
    {
        if (!info.cacheHit || !info.symbol)
            continue;

        const NativeFunctionCacheRecord* record = builder_->functionCacheRecord(*info.symbol);
        SWC_ASSERT(record && record->hit);
        if (!record || !record->hit)
            continue;

        LinkJob::IncrementalObject object;
        object.path  = builder_->functionCacheArchivePath().parent_path() / std::format("incremental_function_{:06}.obj", cachedObjectIndex++);
        object.bytes = record->objectBytes;
        outJob.incrementalObjects.push_back(std::move(object));
    }

    std::set<Utf8>        libraryNames;
    std::vector<fs::path> libraryDirs;
    collectLibrarySearch(libraryNames, libraryDirs);
    outJob.incrementalLibraries.assign(libraryNames.begin(), libraryNames.end());
    return prepareIncrementalFunctionCache(outJob);
}

Result PELinker::tryPrepareIncrementalLink(bool& outPrepared, LinkJob& outJob, const std::span<const fs::path> objectPaths, const std::span<const Utf8> libraryNames)
{
    outPrepared = false;
    SWC_ASSERT(builder_ != nullptr);
    if (objectPaths.empty() ||
        builder_->compiler().buildCfg().backendKind != Runtime::BuildCfgBackendKind::Executable ||
        builder_->compiler().buildCfg().backend.debugInfo)
        return Result::Continue;

    std::vector<CoffObject>         objects;
    std::vector<SymbolTable::Entry> symbols;
    objects.reserve(objectPaths.size());
    for (const fs::path& objectPath : objectPaths)
    {
        FileSystem::IoErrorInfo ioError;
        ByteArray               bytes;
        if (FileSystem::readBinaryFile(objectPath, bytes, ioError) != Result::Continue)
            return Result::Continue;

        CoffObject object;
        Diagnostic diag;
        if (!readCoffObject(object, diag, bytes))
            return Result::Continue;

        appendMemberSymbols(symbols, object);
        objects.push_back(std::move(object));
    }

    Diagnostic mergeDiag;
    if (!mergeCoffObjectsIntoImage(outJob.image, mergeDiag, std::move(objects)))
        return Result::Continue;

    std::set<Utf8>        searchNames(libraryNames.begin(), libraryNames.end());
    std::vector<fs::path> searchDirs;
    collectPeLibrarySearch(*builder_, searchNames, searchDirs);

    std::vector<Archive> archives;
    SWC_RESULT(loadArchivesFromSearch(archives, searchNames, searchDirs));
    SWC_RESULT(resolveSymbols(outJob.image, outJob.debugInfo, symbols, archives, {}));
    if (!builder_->compiler().cmdLine().noRuntimeSymbols)
        appendSymbolTable(outJob.image, symbols);

    LinkWin32ApplicationConfig win32Config;
    SWC_RESULT(collectWin32ApplicationConfig(win32Config));
    finishImage(outJob.image, std::move(win32Config));
    outJob.image.entrySymbol = "mainCRTStartup";

    outJob.output     = LinkJob::Output::Executable;
    outJob.outputPath = builder_->artifactPath;
    outJob.buildDir   = builder_->buildDir;
    outJob.targetOs   = builder_->ctx().cmdLine().targetOs;
    outPrepared       = true;
    return Result::Continue;
}

Result PELinker::prepareLink(LinkJob& outJob)
{
    SWC_ASSERT(builder_ != nullptr);
    outJob.outputPath = builder_->artifactPath;
    outJob.buildDir   = builder_->buildDir;
    outJob.targetOs   = builder_->ctx().cmdLine().targetOs;

    switch (builder_->compiler().buildCfg().backendKind)
    {
        case Runtime::BuildCfgBackendKind::Executable:
            SWC_RESULT(prepareImageLink(outJob, LinkJob::Output::Executable));
            return prepareIncrementalObjects(outJob);
        case Runtime::BuildCfgBackendKind::SharedLibrary:
            SWC_RESULT(prepareImageLink(outJob, LinkJob::Output::SharedLibrary));
            return prepareStaticLibrarySideArchive(outJob);
        case Runtime::BuildCfgBackendKind::StaticLibrary:
            return prepareStaticLibraryLink(outJob);
        case Runtime::BuildCfgBackendKind::Export:
        case Runtime::BuildCfgBackendKind::None:
            SWC_UNREACHABLE();
    }

    SWC_UNREACHABLE();
}

SWC_END_NAMESPACE();
