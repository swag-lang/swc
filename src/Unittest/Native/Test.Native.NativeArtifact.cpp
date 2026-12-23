#include "pch.h"
#include "Backend/Linker/Format.COFF.h"
#include "Support/Report/Assert.h"

#if SWC_HAS_UNITTEST

#include "Backend/Debug/DebugRecordCollector.h"
#include "Backend/Debug/SymbolTable.h"
#include "Backend/JIT/JITExecManager.h"
#include "Backend/Linker/LinkDebugMerge.CodeView.h"
#include "Backend/Linker/Linker.PE.h"
#include "Backend/Linker/ObjectWriter.ELF.h"
#include "Backend/Linker/Reader.COFF.h"
#include "Backend/Micro/MachineCode.h"
#include "Backend/Native/NativeArtifactBuilder.h"
#include "Backend/Native/NativeBackendBuilder.h"
#include "Backend/Native/NativeImageBuilder.h"
#include "Backend/Native/NativeNames.h"
#include "Backend/Native/NativeObjFileWriter.h"
#include "Backend/Native/NativeRDataCollector.h"
#include "Backend/RuntimeName.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Compiler/Sema/Constant/ConstantValue.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/Sema/Symbol/Symbol.Module.h"
#include "Compiler/Sema/Symbol/Symbol.Variable.h"
#include "Compiler/SourceFile.h"
#include "Main/Command/Command.h"
#include "Main/Command/CommandLine.h"
#include "Main/Command/CommandLineParser.h"
#include "Main/CompilerInstance.h"
#include "Main/FileSystem.h"
#include "Main/Stats.h"
#include "Support/Core/ByteArray.h"
#include "Support/Os/Os.h"
#include "Unittest/Unittest.h"
#include "Unittest/UnittestHelpers.h"
#include "Unittest/UnittestSource.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    Result failNativeArtifactTest(const char* testName, const char* message)
    {
        std::println(stderr, "{}: {}", testName, message);
        return Result::Error;
    }

    struct NativeArtifactTestFixture
    {
        CommandLine                            cmdLine;
        std::unique_ptr<CompilerInstance>      compiler;
        std::unique_ptr<TaskContext>           compilerCtx;
        std::unique_ptr<NativeBackendBuilder>  nativeBuilder;
        std::unique_ptr<NativeArtifactBuilder> artifactBuilder;

        explicit NativeArtifactTestFixture(const Global& global, CommandLine cmdLine) :
            cmdLine(std::move(cmdLine))
        {
            CommandLineParser::refreshBuildCfg(this->cmdLine);
            compiler    = std::make_unique<CompilerInstance>(global, this->cmdLine);
            compilerCtx = std::make_unique<TaskContext>(*compiler);
            SWC_ASSERT(compiler->setupSema(*compilerCtx) == Result::Continue);
            nativeBuilder   = std::make_unique<NativeBackendBuilder>(*compiler, false);
            artifactBuilder = std::make_unique<NativeArtifactBuilder>(*nativeBuilder);
        }
    };

    fs::path inputRootForTest(const CommandLine& cmdLine)
    {
        if (!cmdLine.directories.empty())
            return cmdLine.directories.begin()->lexically_normal();
        if (!cmdLine.files.empty())
            return cmdLine.files.begin()->parent_path().lexically_normal();
        if (!cmdLine.modulePath.empty())
            return cmdLine.modulePath.parent_path().lexically_normal();
        return {};
    }

    fs::path nativeArtifactTestInputRoot()
    {
        return Unittest::makeTestSourcePath("NativeArtifact", "NativePaths").parent_path().lexically_normal();
    }

    CommandLine makeNativeArtifactCmdLine()
    {
        CommandLine cmdLine;
        // These object and debug fixtures inspect COFF sections and CodeView records.
        cmdLine.targetOs         = Runtime::TargetOs::Windows;
        cmdLine.command          = CommandKind::Build;
        cmdLine.name             = "native_paths";
        cmdLine.sourceDrivenTest = false;
        cmdLine.testNative       = true;
        cmdLine.testJit          = true;
        cmdLine.lexOnly          = false;
        cmdLine.syntaxOnly       = false;
        cmdLine.semaOnly         = false;
        cmdLine.output           = true;
        cmdLine.verboseUnittest  = false;
        cmdLine.directories.clear();
        cmdLine.files.clear();
        cmdLine.modulePath.clear();
        cmdLine.outDir.clear();
        cmdLine.workDir.clear();
        cmdLine.outDirStorage.clear();
        cmdLine.workDirStorage.clear();
        cmdLine.backendKind = Runtime::BuildCfgBackendKind::Executable;
        cmdLine.directories.insert(nativeArtifactTestInputRoot());

        CommandLineParser::refreshBuildCfg(cmdLine);
        return cmdLine;
    }

    CommandLine makeStandaloneNativeArtifactCmdLine(std::string_view testName, const Runtime::BuildCfgBackendKind artifactKind)
    {
        CommandLine cmdLine = makeNativeArtifactCmdLine();
        cmdLine.backendKind = artifactKind;

        const fs::path tempRoot = Os::getTemporaryPath();
        SWC_ASSERT(!tempRoot.empty());

        const fs::path outputRoot = tempRoot / "swc_unittest" / std::format("native_artifact_p{}", Os::currentProcessId());
        cmdLine.outDir            = outputRoot / testName;
        cmdLine.workDir           = outputRoot / std::format("{}_work", testName);
        cmdLine.outDirStorage     = Utf8(cmdLine.outDir.lexically_normal().string());
        cmdLine.workDirStorage    = Utf8(cmdLine.workDir.lexically_normal().string());
        CommandLineParser::refreshBuildCfg(cmdLine);
        return cmdLine;
    }

    ByteArray readBinaryFile(const fs::path& path)
    {
        std::ifstream file(path, std::ios::binary | std::ios::ate);
        if (!file.is_open())
            return {};

        const std::streamsize fileSize = file.tellg();
        if (fileSize < 0)
            return {};

        ByteArray bytes(static_cast<size_t>(fileSize));
        file.seekg(0);
        file.read(reinterpret_cast<char*>(bytes.data()), fileSize);
        if (!file.good())
            return {};

        return bytes;
    }

    template<typename T>
    bool readBinaryRecord(T& outRecord, const ByteArray& bytes, size_t offset)
    {
        if (offset > bytes.size() || sizeof(T) > bytes.size() - offset)
            return false;

        std::memcpy(&outRecord, bytes.data() + offset, sizeof(T));
        return true;
    }

    // Answers the kind of the type record at a type index, or 0 when the stream holds no such record.
    uint16_t tpiRecordKind(const ByteArray& records, const uint32_t typeIndex)
    {
        uint32_t index = 0x1000;
        for (size_t pos = 0; pos + 4 <= records.size(); pos += sizeof(uint16_t) + records.readLe16(pos), ++index)
        {
            if (index == typeIndex)
                return records.readLe16(pos + sizeof(uint16_t));
        }

        return 0;
    }

    size_t tpiRecordCount(const ByteArray& records, const std::span<const std::byte> record)
    {
        size_t count = 0;
        for (size_t pos = 0; pos + 4 <= records.size(); pos += sizeof(uint16_t) + records.readLe16(pos))
        {
            const size_t size = sizeof(uint16_t) + records.readLe16(pos);
            if (std::ranges::equal(records.span().subspan(pos, size), record))
                ++count;
        }

        return count;
    }

    SymbolFunction* makeTestFunction(TaskContext& ctx, std::string_view name)
    {
        auto* function = Symbol::make<SymbolFunction>(ctx, nullptr, TokenRef::invalid(), ctx.idMgr().addIdentifier(name), SymbolFlagsE::Zero);
        function->setReturnTypeRef(ctx.typeMgr().typeVoid());
        function->setTyped(ctx);
        function->setSemaCompleted(ctx);
        return function;
    }

    SymbolVariable* makeTestGlobal(TaskContext& ctx, std::string_view name, const TypeRef typeRef)
    {
        auto* global = Symbol::make<SymbolVariable>(ctx, nullptr, TokenRef::invalid(), ctx.idMgr().addIdentifier(name), SymbolFlagsE::Zero);
        global->setTypeRef(typeRef);
        global->setTyped(ctx);
        global->setSemaCompleted(ctx);
        return global;
    }

    ConstantRef addStringConstant(const TaskContext& ctx, CompilerInstance& compiler, DataSegment& segment, std::string_view value, Runtime::String*& outStorage)
    {
        const auto [stringView, stringOffset]                  = segment.addString(value);
        const auto [runtimeStringOffset, runtimeStringStorage] = segment.reserve<Runtime::String>();
        runtimeStringStorage->ptr                              = stringView.data();
        runtimeStringStorage->length                           = stringView.size();
        segment.addRelocation(runtimeStringOffset + offsetof(Runtime::String, ptr), stringOffset);
        outStorage = runtimeStringStorage;

        const std::span bytes{reinterpret_cast<const std::byte*>(runtimeStringStorage), sizeof(Runtime::String)};
        auto            makeStructBorrowed = ConstantValue::makeStructBorrowed(ctx, compiler.typeMgr().typeString(), bytes);
        makeStructBorrowed.setDataSegmentRef({.shardIndex = 0, .offset = runtimeStringOffset});
        return compiler.cstMgr().addConstant(ctx, makeStructBorrowed);
    }

    void addNativeFunctionInfo(NativeBackendBuilder& nativeBuilder, TaskContext& ctx, MachineCode& code, std::string_view debugName)
    {
        const Utf8 name{debugName};
        const Utf8 symbolName = std::format("__test_{}", debugName);
        nativeBuilder.functionInfos.push_back({
            .symbol      = makeTestFunction(ctx, debugName),
            .machineCode = &code,
            .symbolName  = symbolName,
            .debugName   = name,
        });
    }

    void rebuildFunctionInfoLookup(NativeBackendBuilder& nativeBuilder)
    {
        nativeBuilder.functionBySymbol.clear();
        for (const auto& info : nativeBuilder.functionInfos)
            nativeBuilder.functionBySymbol.emplace(info.symbol, &info);
    }

    MachineCode makeConstantAddressCode(const ConstantRef constantRef, const void* storage)
    {
        MachineCode code;
        code.bytes.resize(sizeof(uint64_t));
        code.codeRelocations.push_back({
            .kind          = MicroRelocation::Kind::ConstantAddress,
            .codeOffset    = 0,
            .targetAddress = reinterpret_cast<uint64_t>(storage),
            .constantRef   = constantRef,
        });
        return code;
    }

    template<typename T>
    bool containsPointer(std::span<T* const> values, const T* value)
    {
        return std::ranges::find(values, value) != values.end();
    }

    template<typename T>
    bool hasUniquePointers(std::span<T* const> values)
    {
        std::unordered_set<const T*> seen;
        for (const T* value : values)
        {
            if (!value)
                return false;
            if (!seen.emplace(value).second)
                return false;
        }

        return true;
    }

    SymbolFunction* findFunctionByName(const TaskContext& ctx, std::span<SymbolFunction* const> functions, std::string_view name)
    {
        for (SymbolFunction* function : functions)
        {
            if (function && function->name(ctx) == name)
                return function;
        }

        return nullptr;
    }

    SymbolVariable* findGlobalByName(const TaskContext& ctx, std::span<SymbolVariable* const> globals, std::string_view name)
    {
        for (SymbolVariable* global : globals)
        {
            if (global && global->name(ctx) == name)
                return global;
        }

        return nullptr;
    }
}

SWC_TEST_BEGIN(NativeArtifact_RuntimeDependencyOrderPreservesPriorityAndCycleFallback)
{
    const NativeArtifactTestFixture fixture(ctx.global(), makeNativeArtifactCmdLine());
    auto&                           imports = const_cast<std::vector<CompilerInstance::NativeRuntimeImport>&>(fixture.compiler->nativeRuntimeImports());
    imports                                 = {
        {.moduleName = "a", .linkModuleName = "a", .transitiveImports = {"c", "c", "a", "absent"}},
        {.moduleName = "b", .linkModuleName = "b"},
        {.moduleName = "c", .linkModuleName = "c"},
        {.moduleName = "d", .linkModuleName = "d", .transitiveImports = {"a", "b"}},
        {.moduleName = "e", .linkModuleName = "e"},
    };
    SWC_RESULT(fixture.nativeBuilder->prepare());
    const std::vector<uint32_t> expectedInit = {1, 2, 0, 3, 4};
    const std::vector<uint32_t> expectedDrop = {4, 3, 0, 2, 1};
    if (fixture.nativeBuilder->runtimeDependencyInitOrder != expectedInit || fixture.nativeBuilder->runtimeDependencyDropOrder != expectedDrop)
        return Result::Error;

    imports = {
        {.moduleName = "a", .linkModuleName = "a", .transitiveImports = {"b"}},
        {.moduleName = "b", .linkModuleName = "b", .transitiveImports = {"a"}},
        {.moduleName = "c", .linkModuleName = "c", .transitiveImports = {"a"}},
        {.moduleName = "d", .linkModuleName = "d"},
        {.moduleName = "e", .linkModuleName = "e", .transitiveImports = {"d"}},
        {.moduleName = "f", .linkModuleName = "f"},
    };
    SWC_RESULT(fixture.nativeBuilder->prepare());
    const std::vector<uint32_t> expectedCycleInit = {3, 4, 5, 0, 1, 2};
    const std::vector<uint32_t> expectedCycleDrop = {2, 1, 0, 5, 4, 3};
    if (fixture.nativeBuilder->runtimeDependencyInitOrder != expectedCycleInit || fixture.nativeBuilder->runtimeDependencyDropOrder != expectedCycleDrop)
        return Result::Error;

    imports.clear();
    SWC_RESULT(fixture.nativeBuilder->prepare());
    if (!fixture.nativeBuilder->runtimeDependencyInitOrder.empty() || !fixture.nativeBuilder->runtimeDependencyDropOrder.empty())
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(NativeArtifact_DefaultsToLocalOutputTree)
{
    const CommandLine cmdLine   = makeNativeArtifactCmdLine();
    const fs::path    inputRoot = inputRootForTest(cmdLine);
    if (inputRoot.empty())
        return Result::Error;

    CompilerInstance            compiler(ctx.global(), cmdLine);
    NativeBackendBuilder        nativeBuilder(compiler, false);
    const NativeArtifactBuilder artifactBuilder(nativeBuilder);

    NativeArtifactPaths firstPaths;
    artifactBuilder.queryPaths(firstPaths, 3);

    NativeArtifactPaths secondPaths;
    artifactBuilder.queryPaths(secondPaths, 1);

    const fs::path expectedOutputRoot = inputRoot / ".output";
    if (!FileSystem::pathEquals(firstPaths.workDir.parent_path(), expectedOutputRoot))
        return Result::Error;
    if (!FileSystem::pathEquals(firstPaths.outDir, firstPaths.workDir))
        return Result::Error;
    if (!FileSystem::pathEquals(firstPaths.buildDir, firstPaths.workDir))
        return Result::Error;
    if (!FileSystem::pathEquals(firstPaths.artifactPath.parent_path(), firstPaths.workDir))
        return Result::Error;
    if (!FileSystem::pathEquals(firstPaths.pdbPath.parent_path(), firstPaths.workDir))
        return Result::Error;
    if (firstPaths.pdbPath.filename() != fs::path("native_paths.pdb"))
        return Result::Error;
    if (!FileSystem::pathEquals(firstPaths.workDir, secondPaths.workDir))
        return Result::Error;
    if (!FileSystem::pathEquals(firstPaths.buildDir, secondPaths.buildDir))
        return Result::Error;
    if (firstPaths.objectPaths.size() != 3)
        return Result::Error;
    if (secondPaths.objectPaths.size() != 1)
        return Result::Error;

    for (const fs::path& objectPath : firstPaths.objectPaths)
    {
        if (!FileSystem::pathEquals(objectPath.parent_path(), firstPaths.buildDir))
            return Result::Error;
    }

    if (!FileSystem::pathEquals(secondPaths.objectPaths.front().parent_path(), secondPaths.buildDir))
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(NativeArtifact_ImportedApiKeepsLocalOutputTree)
{
    CommandLine                 cmdLine   = makeNativeArtifactCmdLine();
    const fs::path              inputRoot = inputRootForTest(cmdLine);
    CompilerInstance            compiler(ctx.global(), cmdLine);
    NativeBackendBuilder        nativeBuilder(compiler, false);
    const NativeArtifactBuilder artifactBuilder(nativeBuilder);

    if (inputRoot.empty())
        return Result::Error;

    cmdLine.importApiDirs.insert(inputRoot.parent_path().parent_path() / ".output");
    CompilerInstance            compilerWithImport(ctx.global(), cmdLine);
    NativeBackendBuilder        nativeBuilderWithImport(compilerWithImport, false);
    const NativeArtifactBuilder artifactBuilderWithImport(nativeBuilderWithImport);

    NativeArtifactPaths pathsWithoutImport;
    artifactBuilder.queryPaths(pathsWithoutImport, 1);

    NativeArtifactPaths pathsWithImport;
    artifactBuilderWithImport.queryPaths(pathsWithImport, 1);

    const fs::path expectedOutputRoot = inputRoot / ".output";
    if (!FileSystem::pathEquals(pathsWithImport.workDir.parent_path(), expectedOutputRoot))
        return Result::Error;
    if (!FileSystem::pathEquals(pathsWithoutImport.workDir.parent_path(), pathsWithImport.workDir.parent_path()))
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(NativeArtifact_ModuleNamespaceDefaultsFromModulePath)
{
    CommandLine cmdLine;
    cmdLine.command     = CommandKind::Build;
    cmdLine.buildCfg    = "devmode";
    cmdLine.backendKind = Runtime::BuildCfgBackendKind::SharedLibrary;
    cmdLine.modulePath  = fs::path("bin/std/modules/win32");
    CommandLineParser::refreshBuildCfg(cmdLine);

    if (Utf8(cmdLine.defaultBuildCfg.moduleNamespace) != "Win32")
        return Result::Error;

    CompilerInstance            compiler(ctx.global(), cmdLine);
    NativeBackendBuilder        nativeBuilder(compiler, false);
    const NativeArtifactBuilder artifactBuilder(nativeBuilder);
    NativeArtifactPaths         paths;
    artifactBuilder.queryPaths(paths, 0);
    if (paths.name != "win32")
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(NativeArtifact_ModuleNamespaceOverrideWins)
{
    CommandLine cmdLine;
    cmdLine.command         = CommandKind::Build;
    cmdLine.buildCfg        = "devmode";
    cmdLine.backendKind     = Runtime::BuildCfgBackendKind::SharedLibrary;
    cmdLine.modulePath      = fs::path("bin/std/modules/win32");
    cmdLine.moduleNamespace = "WindowsSdk";
    CommandLineParser::refreshBuildCfg(cmdLine);

    if (Utf8(cmdLine.defaultBuildCfg.moduleNamespace) != "WindowsSdk")
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(NativeArtifact_ExplicitArtifactKindOverridesBuildCfgMutation)
{
    CommandLine cmdLine;
    cmdLine.command              = CommandKind::Build;
    cmdLine.buildCfg             = "devmode";
    cmdLine.backendKind          = Runtime::BuildCfgBackendKind::SharedLibrary;
    cmdLine.artifactKindExplicit = true;
    CommandLineParser::refreshBuildCfg(cmdLine);

    if (effectiveBackendKind(cmdLine, Runtime::BuildCfgBackendKind::StaticLibrary) != Runtime::BuildCfgBackendKind::SharedLibrary)
        return Result::Error;
    if (effectiveBackendKind(cmdLine, Runtime::BuildCfgBackendKind::Executable) != Runtime::BuildCfgBackendKind::SharedLibrary)
        return Result::Error;

    cmdLine.artifactKindExplicit = false;
    if (effectiveBackendKind(cmdLine, Runtime::BuildCfgBackendKind::StaticLibrary) != Runtime::BuildCfgBackendKind::StaticLibrary)
        return Result::Error;
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(NativeArtifact_RDataKeepsOnlyReferencedConstants)
{
    const CommandLine commandLine = makeStandaloneNativeArtifactCmdLine("rdata_keeps_only_referenced_constants", Runtime::BuildCfgBackendKind::SharedLibrary);

    const NativeArtifactTestFixture fixture(ctx.global(), commandLine);

    constexpr auto referencedMarker   = "__native_rdata_referenced_marker__";
    constexpr auto unreferencedMarker = "__native_rdata_unreferenced_marker__";

    DataSegment&      segment                   = fixture.compiler->cstMgr().shardDataSegment(0);
    Runtime::String*  referencedRuntimeString   = nullptr;
    Runtime::String*  unreferencedRuntimeString = nullptr;
    const ConstantRef referencedStringRef       = addStringConstant(*fixture.compilerCtx, *fixture.compiler, segment, referencedMarker, referencedRuntimeString);
    SWC_UNUSED(addStringConstant(*fixture.compilerCtx, *fixture.compiler, segment, unreferencedMarker, unreferencedRuntimeString));

    MachineCode code = makeConstantAddressCode(referencedStringRef, referencedRuntimeString);
    addNativeFunctionInfo(*fixture.nativeBuilder, *fixture.compilerCtx, code, "rdata_referenced");

    SWC_RESULT(fixture.artifactBuilder->build());

    if (!fixture.nativeBuilder->mergedRData.bytes.contains(referencedMarker))
        return Result::Error;
    if (fixture.nativeBuilder->mergedRData.bytes.contains(unreferencedMarker))
        return Result::Error;
    if (fixture.nativeBuilder->mergedRData.relocations.size() != 1)
        return Result::Error;
}
SWC_TEST_END()

// Read-only data is laid out in the order the code reaches it, not in the order the constants
// were created: creation order follows compilation job scheduling, so laying the section out by
// it made two builds of the same program differ.
SWC_FILESYSTEM_TEST_BEGIN(NativeArtifact_RDataFollowsReferenceOrder)
{
    const CommandLine commandLine = makeStandaloneNativeArtifactCmdLine("rdata_follows_reference_order", Runtime::BuildCfgBackendKind::SharedLibrary);

    const NativeArtifactTestFixture fixture(ctx.global(), commandLine);

    constexpr std::string_view createdFirst  = "__native_rdata_created_first__";
    constexpr std::string_view createdSecond = "__native_rdata_created_second__";

    DataSegment&      segment       = fixture.compiler->cstMgr().shardDataSegment(0);
    Runtime::String*  firstStorage  = nullptr;
    Runtime::String*  secondStorage = nullptr;
    const ConstantRef firstRef      = addStringConstant(*fixture.compilerCtx, *fixture.compiler, segment, createdFirst, firstStorage);
    const ConstantRef secondRef     = addStringConstant(*fixture.compilerCtx, *fixture.compiler, segment, createdSecond, secondStorage);

    MachineCode readsSecond = makeConstantAddressCode(secondRef, secondStorage);
    MachineCode readsFirst  = makeConstantAddressCode(firstRef, firstStorage);
    addNativeFunctionInfo(*fixture.nativeBuilder, *fixture.compilerCtx, readsSecond, "rdata_reads_second");
    addNativeFunctionInfo(*fixture.nativeBuilder, *fixture.compilerCtx, readsFirst, "rdata_reads_first");

    SWC_RESULT(fixture.artifactBuilder->build());

    const std::span<const std::byte> bytes      = fixture.nativeBuilder->mergedRData.bytes.span();
    const auto                       positionOf = [&](std::string_view text) {
        const auto* first = reinterpret_cast<const std::byte*>(text.data());
        return std::ranges::search(bytes, std::span<const std::byte>{first, text.size()}).begin() - bytes.begin();
    };

    const auto secondPosition = positionOf(createdSecond);
    const auto firstPosition  = positionOf(createdFirst);
    if (secondPosition >= std::ssize(bytes) || firstPosition >= std::ssize(bytes))
        return Result::Error;
    if (secondPosition > firstPosition)
        return Result::Error;
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(NativeArtifact_LargeSparseStructDefaultsStayComposable)
{
    static constexpr std::string_view SOURCE     = R"(struct SparseLeaf
{
    zeros:  [4096] u64
    marker: u64 = 0x123456789ABCDEF0
}

struct SparsePayload
{
    leaves: [8] SparseLeaf
}

struct FirstOwner
{
    payload: SparsePayload
    marker:  u64 = 11
}

struct SecondOwner
{
    prefix:  [1024] u64
    payload: SparsePayload
    marker:  u64 = 17
}

#main
{
    var first: FirstOwner
    var second: SecondOwner
    Swag.assert(first.payload.leaves[0].marker == 0x123456789ABCDEF0)
    Swag.assert(first.payload.leaves[7].marker == 0x123456789ABCDEF0)
    Swag.assert(first.marker == 11)
    Swag.assert(second.payload.leaves[0].marker == 0x123456789ABCDEF0)
    Swag.assert(second.payload.leaves[7].marker == 0x123456789ABCDEF0)
    Swag.assert(second.marker == 17)
}
)";
    const fs::path                    sourcePath = Unittest::makeTestSourcePath("NativeArtifact", "LargeSparseStructDefaultsStayComposable");

    CommandLine cmdLine = makeStandaloneNativeArtifactCmdLine("large_sparse_struct_defaults_stay_composable", Runtime::BuildCfgBackendKind::Executable);
    cmdLine.name        = "large_sparse_struct_defaults";
    cmdLine.directories.clear();
    cmdLine.files.insert(sourcePath);
    // The bound measures how the defaults compose, and the runtime shares the same rdata. Keep
    // the allocator capabilities, which DevMode enables by default, out of the artifact: one more
    // materialized leaf (32 KiB) must still exceed the remaining headroom.
    cmdLine.tags.emplace_back("Swag.AllocatorSafety=false");
    cmdLine.tags.emplace_back("Swag.AllocatorDiagnostics=false");
    CommandLineParser::refreshBuildCfg(cmdLine);

    const uint64_t   errorsBefore = Stats::getNumErrors();
    CompilerInstance compiler(ctx.global(), cmdLine);
    Unittest::registerTestSource(compiler, sourcePath, SOURCE);
    Command::sema(compiler);
    if (Stats::getNumErrors() != errorsBefore)
        return failNativeArtifactTest("NativeArtifact_LargeSparseStructDefaultsStayComposable", "errors after sema");

    NativeBackendBuilder nativeBuilder(compiler, false);
    if (nativeBuilder.prepare() != Result::Continue)
        return failNativeArtifactTest("NativeArtifact_LargeSparseStructDefaultsStayComposable", "native builder cannot prepare the artifact");
    if (Stats::getNumErrors() != errorsBefore)
        return failNativeArtifactTest("NativeArtifact_LargeSparseStructDefaultsStayComposable", "errors after nativeBuilder.prepare");

    const NativeArtifactBuilder artifactBuilder(nativeBuilder);
    SWC_RESULT(artifactBuilder.build());

    constexpr uint64_t MAX_RDATA_SIZE = 128 * 1024;
    if (nativeBuilder.mergedRData.bytes.size() > MAX_RDATA_SIZE)
    {
        const std::string message = std::format("large sparse struct defaults use {} bytes of rdata", nativeBuilder.mergedRData.bytes.size());
        return failNativeArtifactTest("NativeArtifact_LargeSparseStructDefaultsStayComposable", message.c_str());
    }
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(NativeArtifact_RDataAllowsInteriorConstantAddresses)
{
    const CommandLine commandLine = makeStandaloneNativeArtifactCmdLine("rdata_allows_interior_constant_addresses", Runtime::BuildCfgBackendKind::SharedLibrary);

    const NativeArtifactTestFixture fixture(ctx.global(), commandLine);

    constexpr auto referencedMarker = "__native_rdata_interior_constant_marker__";

    DataSegment&      segment                 = fixture.compiler->cstMgr().shardDataSegment(0);
    Runtime::String*  referencedRuntimeString = nullptr;
    const ConstantRef referencedStringRef     = addStringConstant(*fixture.compilerCtx, *fixture.compiler, segment, referencedMarker, referencedRuntimeString);

    const auto* interiorAddress = reinterpret_cast<const std::byte*>(referencedRuntimeString) + offsetof(Runtime::String, length);
    MachineCode code            = makeConstantAddressCode(referencedStringRef, interiorAddress);
    addNativeFunctionInfo(*fixture.nativeBuilder, *fixture.compilerCtx, code, "rdata_interior_constant");

    SWC_RESULT(fixture.artifactBuilder->build());

    if (!fixture.nativeBuilder->mergedRData.bytes.contains(referencedMarker))
        return Result::Error;
    if (fixture.nativeBuilder->mergedRData.relocations.size() != 1)
        return Result::Error;
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(NativeArtifact_RDataRelativeReferencesAccountForTrailingImmediate)
{
    const CommandLine               commandLine = makeStandaloneNativeArtifactCmdLine("rdata_relative_trailing_immediate", Runtime::BuildCfgBackendKind::SharedLibrary);
    const NativeArtifactTestFixture fixture(ctx.global(), commandLine);
    DataSegment&                    segment  = fixture.compiler->cstMgr().shardDataSegment(0);
    Runtime::String*                storage  = nullptr;
    const ConstantRef               constant = addStringConstant(*fixture.compilerCtx, *fixture.compiler, segment, "relative constant", storage);
    const auto*                     interior = reinterpret_cast<const std::byte*>(storage) + offsetof(Runtime::String, length);
    MachineCode                     code     = makeConstantAddressCode(constant, interior);
    addNativeFunctionInfo(*fixture.nativeBuilder, *fixture.compilerCtx, code, "relative_constant");
    SWC_RESULT(fixture.artifactBuilder->build());

    for (const bool split : {false, true})
    {
        uint64_t baseAddend = 0;
        for (const uint32_t trailing : {0u, 1u, 2u, 4u})
        {
            ByteArray                            bytes(24);
            std::vector<NativeSectionRelocation> records;
            const NativeCodeRelocationTarget     target{.bytes = &bytes, .relocations = &records, .functionOffset = 8, .splitRDataReferences = split};
            MicroRelocation                      relocation = code.codeRelocations.front();
            relocation.form                                 = MicroRelocation::Form::Relative32;
            relocation.codeOffset                           = 2;
            relocation.relativeEndOffset                    = 6 + trailing;
            SWC_RESULT(fixture.nativeBuilder->appendCodeRelocation(target, "relative_constant", relocation));
            if (records.size() != 1 || records.front().offset != 10 || records.front().kind != NativeRelocationKind::Rel32)
                return Result::Error;
            if (!trailing)
                baseAddend = records.front().addend;
            uint32_t patched = 0;
            std::memcpy(&patched, bytes.data() + 10, sizeof(patched));
            if (records.front().addend != baseAddend - trailing || patched != static_cast<uint32_t>(baseAddend - trailing))
                return Result::Error;
        }
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(NativeArtifact_RDataKeepsGrowingCyclicDependencies)
{
    const NativeArtifactTestFixture fixture(ctx.global(), makeNativeArtifactCmdLine());

    constexpr uint32_t childCount        = 128;
    constexpr uint32_t pointerSize       = sizeof(uint64_t);
    DataSegment&       rootSegment       = fixture.compiler->cstMgr().shardDataSegment(0);
    const auto [rootOffset, rootStorage] = rootSegment.reserveSpan<uint64_t>(childCount);

    ConstantValue value = ConstantValue::makeValuePointer(*fixture.compilerCtx, fixture.compiler->typeMgr().typeU8(), reinterpret_cast<uint64_t>(rootStorage), TypeInfoFlagsE::Const);
    value.setDataSegmentRef({.shardIndex = 0, .offset = rootOffset});
    const ConstantRef rootRef = fixture.compiler->cstMgr().addConstant(*fixture.compilerCtx, value);
    MachineCode       code    = makeConstantAddressCode(rootRef, rootStorage);
    addNativeFunctionInfo(*fixture.nativeBuilder, *fixture.compilerCtx, code, "rdata_owner_of_growing_cyclic_dependencies");

    NativeRDataCollector collector(*fixture.nativeBuilder);
    SWC_RESULT(collector.collectFunctionRoots());

    // Startup can append allocations and relocations after function roots were collected.
    // A wide cyclic graph also grows the collector's maps while their entries are pending.
    std::array<DataSegmentRef, childCount> children;
    for (uint32_t i = 0; i < childCount; ++i)
    {
        const uint32_t shardIndex    = i % 2;
        DataSegment&   segment       = fixture.compiler->cstMgr().shardDataSegment(shardIndex);
        const auto [offset, storage] = segment.reserveSpan<uint64_t>(2);
        children[i]                  = {.shardIndex = shardIndex, .offset = offset};
        storage[0]                   = reinterpret_cast<uint64_t>(rootStorage + 1);
        storage[1]                   = i;
        segment.addRelocation(offset, DataSegmentRef{.shardIndex = 0, .offset = rootOffset + pointerSize});
        rootStorage[i] = reinterpret_cast<uint64_t>(storage + 1);
        rootSegment.addRelocation(rootOffset + i * pointerSize, DataSegmentRef{.shardIndex = shardIndex, .offset = offset + pointerSize});
    }

    SWC_RESULT(collector.emitCollectedRoots());

    if (fixture.nativeBuilder->rdataAllocations.size() != childCount + 1 || fixture.nativeBuilder->mergedRData.relocations.size() != childCount * 2)
        return Result::Error;

    uint32_t emittedRootOffset = 0;
    if (!fixture.nativeBuilder->tryMapRDataSourceOffset(emittedRootOffset, 0, rootOffset))
        return Result::Error;

    const auto& relocations = fixture.nativeBuilder->mergedRData.relocations;
    if (!std::ranges::is_sorted(relocations, {}, &NativeSectionRelocation::offset))
        return Result::Error;
    for (uint32_t i = 0; i < childCount; ++i)
    {
        uint32_t emittedChildOffset = 0;
        if (!fixture.nativeBuilder->tryMapRDataSourceOffset(emittedChildOffset, children[i].shardIndex, children[i].offset))
            return Result::Error;
        const auto rootRelocation  = std::ranges::find(relocations, emittedRootOffset + i * pointerSize, &NativeSectionRelocation::offset);
        const auto childRelocation = std::ranges::find(relocations, emittedChildOffset, &NativeSectionRelocation::offset);
        if (rootRelocation == relocations.end() || rootRelocation->addend != emittedChildOffset + pointerSize)
            return Result::Error;
        if (childRelocation == relocations.end() || childRelocation->addend != emittedRootOffset + pointerSize)
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(NativeArtifact_UnwindRecordsDoNotRequireCodeViewMetadata)
{
    std::array<CoffObject, 2> objects;
    for (const bool debugInfo : {false, true})
    {
        CommandLine cmdLine = makeNativeArtifactCmdLine();
        cmdLine.debugInfo   = debugInfo;
        const NativeArtifactTestFixture fixture(ctx.global(), cmdLine);

        MachineCode code;
        code.bytes.pushBack(std::byte{0xC3});
        code.unwindInfo = {std::byte{1}, std::byte{0}, std::byte{0}, std::byte{0}};
        NativeStartupInfo startup;
        startup.code = code;

        auto* function  = makeTestFunction(*fixture.compilerCtx, "visible_function");
        auto* parameter = makeTestGlobal(*fixture.compilerCtx, "visible_parameter", fixture.compiler->typeMgr().typeU64());
        parameter->setDebugStackSlotSize(8);
        parameter->setDebugStackSlotOffset(8);
        function->parameters().push_back(parameter);
        function->setDebugStackFrameSize(32);
        auto* global = makeTestGlobal(*fixture.compilerCtx, "visible_global", fixture.compiler->typeMgr().typeU64());
        // The collector sees real global metadata even when this particular object contains only code.
        const auto [globalOffset, globalStorage] = fixture.compiler->globalInitSegment().reserve<uint64_t>();
        *globalStorage                           = 0;
        global->setGlobalStorage(DataSegmentKind::GlobalInit, globalOffset);
        fixture.nativeBuilder->regularGlobals.push_back(global);
        fixture.nativeBuilder->globalLayout.build(*fixture.nativeBuilder);
        NativeFunctionInfo                             info{.symbol = function, .machineCode = &code, .symbolName = "__visible_function", .debugName = "visible_function"};
        const std::array<const NativeFunctionInfo*, 2> functions = {nullptr, &info};

        CollectedDebugRecords records;
        collectDebugRecords(*fixture.nativeBuilder, functions, &startup, true, records);
        if (records.functions.size() != 2 || records.functions[0].symbolName != startup.symbolName || records.functions[0].machineCode != &startup.code ||
            records.functions[1].symbolName != info.symbolName || records.functions[1].machineCode != &code)
            return Result::Error;
        if (debugInfo)
        {
            if (records.functionStorage.size() != 1 || records.globals.empty() || records.functions[1].debugName != info.debugName ||
                records.functions[1].parameters.size() != 1 || records.functions[1].parameters[0].name != "visible_parameter" || records.functions[1].frameSize != 32)
                return Result::Error;
        }
        else
        {
            if (!records.functionStorage.empty() || !records.globals.empty() || !records.constants.empty())
                return Result::Error;
            for (const DebugInfoFunctionRecord& record : records.functions)
                if (!record.debugName.empty() || record.returnTypeRef.isValid() || record.sourceFile || record.frameSize || !record.parameters.empty() || !record.locals.empty() || !record.constants.empty())
                    return Result::Error;
        }

        NativeObjDescription description;
        description.index   = 7;
        description.objPath = "optional-debug.obj";
        description.startup = &startup;
        description.functions.push_back(&info);
        const auto writer = NativeObjFileWriter::create(*fixture.nativeBuilder);
        ByteArray  bytes;
        SWC_RESULT(writer->buildObjectFile(bytes, description));
        Diagnostic  diag;
        CoffObject& object = objects[debugInfo ? 1 : 0];
        if (!readCoffObject(object, diag, bytes))
            return Result::Error;
        const bool hasSymbols = std::ranges::find(object.sections, Utf8(".debug$S"), &CoffInputSection::name) != object.sections.end();
        const bool hasTypes   = std::ranges::find(object.sections, Utf8(".debug$T"), &CoffInputSection::name) != object.sections.end();
        if (hasSymbols != debugInfo || hasTypes != debugInfo)
            return Result::Error;
    }

    for (const Utf8& sectionName : {Utf8(".pdata"), Utf8(".xdata")})
    {
        const auto lean = std::ranges::find(objects[0].sections, sectionName, &CoffInputSection::name);
        const auto full = std::ranges::find(objects[1].sections, sectionName, &CoffInputSection::name);
        if (lean == objects[0].sections.end() || full == objects[1].sections.end() || lean->bytes != full->bytes || lean->characteristics != full->characteristics || lean->relocs.size() != full->relocs.size())
            return Result::Error;
        if (sectionName == ".pdata" && (lean->bytes.size() != 24 || lean->relocs.size() != 6 || lean->bytes.readLe32(4) != 1 || lean->bytes.readLe32(16) != 1))
            return Result::Error;
        if (sectionName == ".xdata" && (lean->bytes.size() != 8 || !lean->relocs.empty() || lean->bytes.readLe32(0) != 1 || lean->bytes.readLe32(4) != 1))
            return Result::Error;
        for (size_t i = 0; i < lean->relocs.size(); ++i)
            if (lean->relocs[i].offset != full->relocs[i].offset || lean->relocs[i].type != full->relocs[i].type || lean->relocs[i].symbolName != full->relocs[i].symbolName)
                return Result::Error;
    }
}
SWC_TEST_END()

// A program takes its dependencies' code from their archives, and each member brings the debug records
// its own compilation wrote. The link carries them over: the member's types join the image's stream with
// one copy of each, and its functions, locals and globals follow. A member whose type records cannot be
// read leaves nothing behind.
SWC_TEST_BEGIN(NativeArtifact_LinkMergesArchiveMemberDebugInfo)
{
    static constexpr auto     K_TEST_NAME    = "NativeArtifact_LinkMergesArchiveMemberDebugInfo";
    static constexpr auto     K_COMPILAND    = "C:\\lib\\member.lib";
    static constexpr uint16_t K_LF_POINTER   = 0x1002;
    static constexpr uint16_t K_LF_PROCEDURE = 0x1008;
    static constexpr uint16_t K_LF_CLASS     = 0x1504;
    static constexpr uint16_t K_LF_STRUCTURE = 0x1505;
    static constexpr uint32_t K_T_CHAR       = 0x0070;
    static constexpr uint32_t K_PTR_NEAR64   = 0x000C;
    static constexpr uint32_t K_FIRST_TYPE   = 0x1000;

    CommandLine cmdLine = makeNativeArtifactCmdLine();
    cmdLine.debugInfo   = true;
    const NativeArtifactTestFixture fixture(ctx.global(), cmdLine);
    const TypeRef                   stringType = fixture.compiler->typeMgr().typeString();

    MachineCode code;
    code.bytes.pushBack(std::byte{0xC3});

    auto* function  = makeTestFunction(*fixture.compilerCtx, "member_function");
    auto* parameter = makeTestGlobal(*fixture.compilerCtx, "member_parameter", stringType);
    parameter->setDebugStackSlotSize(16);
    parameter->setDebugStackSlotOffset(8);
    function->parameters().push_back(parameter);
    function->setDebugStackFrameSize(32);
    function->setDebugStackBaseReg(MicroReg::intReg(4));
    // Storage that nothing reaches leaves the section, so the global moves to its front.
    auto*        global      = makeTestGlobal(*fixture.compilerCtx, "member_global", stringType);
    DataSegment& initSegment = fixture.compiler->globalInitSegment();
    initSegment.reserveBlock(16, 8, true);
    global->setGlobalStorage(DataSegmentKind::GlobalInit, initSegment.reserveBlock(16, 8, true));
    fixture.nativeBuilder->regularGlobals.push_back(global);
    fixture.nativeBuilder->globalLayout.build(*fixture.nativeBuilder);

    // Object 0 of an archive: it owns the writable data, and the read-only data lives elsewhere.
    NativeFunctionInfo   info{.symbol = function, .machineCode = &code, .symbolName = "__member_function", .debugName = "member_function"};
    NativeObjDescription description;
    description.objPath     = "member.obj";
    description.includeData = true;
    description.functions.push_back(&info);

    const auto writer = NativeObjFileWriter::create(*fixture.nativeBuilder);
    ByteArray  bytes;
    SWC_RESULT(writer->buildObjectFile(bytes, description));
    Diagnostic diag;
    CoffObject member;
    if (!readCoffObject(member, diag, bytes))
        return failNativeArtifactTest(K_TEST_NAME, "the member object does not read back");

    // The image already holds the pointer the member's string type is made of.
    LinkDebugInfo debugInfo;
    debugInfo.enabled = true;
    debugInfo.tpiRecords.appendLe16(10);
    debugInfo.tpiRecords.appendLe16(K_LF_POINTER);
    debugInfo.tpiRecords.appendLe32(K_T_CHAR);
    debugInfo.tpiRecords.appendLe32(K_PTR_NEAR64);
    debugInfo.tpiIndexEnd        = K_FIRST_TYPE + 1;
    const ByteArray imagePointer = debugInfo.tpiRecords;

    LinkDebugMerger merger(debugInfo);

    CoffObject foreign  = member;
    const auto typeData = std::ranges::find(foreign.sections, Utf8(".debug$T"), &CoffInputSection::name);
    if (typeData == foreign.sections.end())
        return failNativeArtifactTest(K_TEST_NAME, "the member carries no type records");
    typeData->bytes.appendLe16(2);
    typeData->bytes.appendLe16(K_LF_CLASS);
    if (merger.appendObject(foreign, "C:\\lib\\foreign.lib") || debugInfo.tpiIndexEnd != K_FIRST_TYPE + 1 || !debugInfo.functions.empty() || !debugInfo.objectNames.empty())
        return failNativeArtifactTest(K_TEST_NAME, "a member with an unreadable type record left debug information behind");

    if (!merger.appendObject(member, K_COMPILAND))
        return failNativeArtifactTest(K_TEST_NAME, "the member's debug records did not merge");
    if (debugInfo.objectNames.size() != 1 || debugInfo.objectNames.front() != K_COMPILAND)
        return failNativeArtifactTest(K_TEST_NAME, "the member did not join the compiland of its archive");
    if (debugInfo.functions.size() != 1)
        return failNativeArtifactTest(K_TEST_NAME, "the member's function did not merge");

    const LinkDebugFunction& merged = debugInfo.functions.front();
    if (merged.symbolName != info.symbolName || merged.displayName != info.debugName || merged.objIndex != 0 || merged.frameSize != 32)
        return failNativeArtifactTest(K_TEST_NAME, "the merged function lost its name, compiland, or frame");
    if (tpiRecordKind(debugInfo.tpiRecords, merged.procTypeIndex) != K_LF_PROCEDURE)
        return failNativeArtifactTest(K_TEST_NAME, "the merged function does not name its procedure type");

    const auto local = std::ranges::find(merged.locals, Utf8("member_parameter"), &LinkDebugLocal::name);
    if (local == merged.locals.end() || local->typeIndex < K_FIRST_TYPE || local->frameOffset != 8 || local->cvRegister == 0)
        return failNativeArtifactTest(K_TEST_NAME, "the merged function lost its parameter");

    if (tpiRecordCount(debugInfo.tpiRecords, imagePointer.span()) != 1)
        return failNativeArtifactTest(K_TEST_NAME, "a member type record equal to an image record was copied");

    const Utf8 dataBase = nativeScopedSectionBaseSymbol(*fixture.compiler, K_DATA_BASE_SYMBOL);
    if (debugInfo.globals.size() != 1)
        return failNativeArtifactTest(K_TEST_NAME, "the member's global did not merge");
    const LinkDebugGlobal& mergedGlobal = debugInfo.globals.front();
    if (mergedGlobal.displayName != "member_global" || mergedGlobal.symbolName != dataBase || mergedGlobal.sectionOffset != 0)
        return failNativeArtifactTest(K_TEST_NAME, "the merged global is not addressed from its module's data");
    if (tpiRecordKind(debugInfo.tpiRecords, mergedGlobal.typeIndex) != K_LF_STRUCTURE)
        return failNativeArtifactTest(K_TEST_NAME, "the merged global lost its type");

    // Another member repeating the same types adds its function and nothing else.
    const uint32_t typeCount = debugInfo.tpiIndexEnd;
    const size_t   udtCount  = debugInfo.udts.size();
    if (!merger.appendObject(member, K_COMPILAND))
        return failNativeArtifactTest(K_TEST_NAME, "a repeated member did not merge");
    if (debugInfo.tpiIndexEnd != typeCount || debugInfo.udts.size() != udtCount || debugInfo.functions.size() != 2 || debugInfo.objectNames.size() != 1)
        return failNativeArtifactTest(K_TEST_NAME, "a repeated member duplicated its types or its compiland");
}
SWC_TEST_END()

// An executable that links static dependencies keeps each of its functions and read-only allocations
// as an object of its own until the link has reduced them with the members of its dependencies.
SWC_TEST_BEGIN(NativeArtifact_PeExecutableKeepsItsContentAsObjectsUntilTheLink)
{
    static constexpr auto           K_TEST_NAME = "NativeArtifact_PeExecutableKeepsItsContentAsObjectsUntilTheLink";
    const NativeArtifactTestFixture fixture(ctx.global(), makeNativeArtifactCmdLine());
    NativeBackendBuilder&           builder = *fixture.nativeBuilder;
    builder.mergedRData.name                = ".rdata";
    builder.mergedRData.bytes.append("padpayload");
    builder.mergedRData.bytes.pushBack(std::byte{0});
    builder.rdataAllocations.push_back({.sourceOffset = 0, .size = 11, .align = 1, .emittedOffset = 0});
    builder.mergedData.name            = ".data";
    builder.mergedData.characteristics = PE::SCN_CNT_INITIALIZED_DATA | PE::SCN_MEM_READ | PE::SCN_MEM_WRITE | PE::SCN_ALIGN_8BYTES;
    builder.mergedData.bytes.appendLe64(0);
    builder.mergedData.relocations.push_back({.offset = 0, .symbolName = builder.scopedSymbolNames().rdataBase, .addend = 3});

    MachineCode code;
    code.bytes.pushBack(std::byte{0xC3});
    NativeFunctionInfo info{.symbol = makeTestFunction(*fixture.compilerCtx, "own_function"), .machineCode = &code, .symbolName = "__swc_fn_00000001_000001_aaaaaaaa", .debugName = "own_function"};

    builder.objectDescriptions.resize(3);
    for (uint32_t index = 0; index < 3; ++index)
    {
        builder.objectDescriptions[index].index                = index;
        builder.objectDescriptions[index].objPath              = std::format("own_{}.obj", index);
        builder.objectDescriptions[index].splitRDataReferences = true;
    }
    builder.objectDescriptions[0].includeData = true;
    builder.objectDescriptions[1].functions.push_back(&info);
    builder.objectDescriptions[2].rdataAllocationIndex = 0;
    builder.objectDescriptions[2].rdataAllocationCount = 1;

    LinkImage               image;
    std::vector<CoffObject> own;
    SWC_RESULT(PELinker::buildOwnContentForTest(builder, image, own));

    const Utf8 constant = builder.rdataAllocationSymbol(builder.rdataAllocations.front());
    const auto defines  = [](const CoffObject& object, const std::string_view section, const Utf8& name) {
        return object.definedSymbols.size() == 1 && object.definedSymbols.front().name == name && object.definedSymbols.front().value == 0 &&
               object.sections[object.definedSymbols.front().sectionIndex].name.view() == section;
    };
    if (own.size() != 2 || !defines(own[0], ".text", info.symbolName) || !defines(own[1], ".rdata", constant))
        return failNativeArtifactTest(K_TEST_NAME, "the function and the constant are not objects of their own");
    if (std::ranges::contains(image.symbols, info.symbolName, &LinkSymbol::name) || std::ranges::contains(image.symbols, constant, &LinkSymbol::name))
        return failNativeArtifactTest(K_TEST_NAME, "the image already holds what the objects define");

    bool namesConstant = false;
    for (const LinkSection& section : image.sections)
        namesConstant |= std::ranges::contains(section.relocs, constant, &LinkReloc::symbolName);
    if (!namesConstant)
        return failNativeArtifactTest(K_TEST_NAME, "the writable data does not name the constant it points into");

    Diagnostic diag;
    if (!mergeCoffObjectsIntoImage(image, diag, std::move(own)))
        return failNativeArtifactTest(K_TEST_NAME, "the objects do not merge into the image");
    if (!std::ranges::contains(image.symbols, info.symbolName, &LinkSymbol::name) || !std::ranges::contains(image.symbols, constant, &LinkSymbol::name))
        return failNativeArtifactTest(K_TEST_NAME, "the merged image lost a function or a constant");
}
SWC_TEST_END()

// Every archive member names its functions for the runtime, whatever the configuration. A program that
// links the member folds those names into its own table, so its stack traces keep the library's frames.
SWC_TEST_BEGIN(NativeArtifact_ArchiveMemberNamesItsFunctions)
{
    static constexpr auto K_TEST_NAME = "NativeArtifact_ArchiveMemberNamesItsFunctions";

    const NativeArtifactTestFixture fixture(ctx.global(), makeNativeArtifactCmdLine());

    MachineCode code;
    code.bytes.pushBack(std::byte{0x90});
    code.bytes.pushBack(std::byte{0xC3});

    NativeFunctionInfo   info{.symbol = makeTestFunction(*fixture.compilerCtx, "named_function"), .machineCode = &code, .symbolName = "__named_function", .debugName = "Named.function"};
    NativeObjDescription description;
    description.objPath = "named.obj";
    description.functions.push_back(&info);

    const auto writer = NativeObjFileWriter::create(*fixture.nativeBuilder);
    ByteArray  bytes;
    SWC_RESULT(writer->buildObjectFile(bytes, description));
    Diagnostic diag;
    CoffObject object;
    if (!readCoffObject(object, diag, bytes))
        return failNativeArtifactTest(K_TEST_NAME, "the object does not read back");

    const auto fragment = std::ranges::find(object.sections, Utf8(SymbolTable::OBJECT_SECTION), &CoffInputSection::name);
    if (fragment == object.sections.end())
        return failNativeArtifactTest(K_TEST_NAME, "the object carries no symbol fragment");
    if (!(fragment->characteristics & PE::SCN_LNK_REMOVE))
        return failNativeArtifactTest(K_TEST_NAME, "the symbol fragment would reach an image another linker writes");

    std::vector<SymbolTable::Relocation> relocations;
    for (const CoffInputReloc& reloc : fragment->relocs)
        relocations.push_back({.offset = reloc.offset, .symbolName = reloc.symbolName});

    std::vector<SymbolTable::Entry> symbols;
    if (!SymbolTable::read(symbols, fragment->bytes.span(), relocations) || symbols.size() != 1)
        return failNativeArtifactTest(K_TEST_NAME, "the symbol fragment does not read back");
    const SymbolTable::Entry& symbol = symbols.front();
    if (symbol.symbolName != info.symbolName || symbol.name != info.debugName || symbol.size != code.bytes.size())
        return failNativeArtifactTest(K_TEST_NAME, "the symbol fragment lost the function's name or size");
}
SWC_TEST_END()

SWC_TEST_BEGIN(NativeArtifact_CoffSectionRelocationsPreserveAddendsAndSource)
{
    const NativeArtifactTestFixture fixture(ctx.global(), makeNativeArtifactCmdLine());
    auto&                           source = fixture.nativeBuilder->mergedData;
    source.name                            = ".data";
    source.characteristics                 = PE::SCN_CNT_INITIALIZED_DATA | PE::SCN_MEM_READ | PE::SCN_MEM_WRITE;
    source.bytes.resize(40, std::byte{0xAA});
    source.relocations = {
        {.offset = 0, .symbolName = "long_external_address64", .addend = 0x123456789ABCDEF0, .kind = NativeRelocationKind::Abs64},
        {.offset = 8, .symbolName = "short", .addend = 0xFEDCBA9876543210, .kind = NativeRelocationKind::Rva32},
        {.offset = 16, .symbolName = "long_external_section_relative", .addend = 0x8877665544332211, .kind = NativeRelocationKind::SectionOffset32},
        {.offset = 24, .symbolName = "short", .addend = 0xFFFFFFFFFFFFFFFC, .kind = NativeRelocationKind::Rel32},
        {.offset = 32, .symbolName = "long_external_section", .addend = 0x123456789ABCDEF0, .kind = NativeRelocationKind::SectionIndex16},
    };
    const NativeSectionData           original      = source;
    constexpr std::array<uint16_t, 5> expectedTypes = {PE::REL_AMD64_ADDR64, PE::REL_AMD64_ADDR32NB, PE::REL_AMD64_SECREL, PE::REL_AMD64_REL32, PE::REL_AMD64_SECTION};

    NativeObjDescription description;
    description.includeData = true;
    const auto writer       = NativeObjFileWriter::create(*fixture.nativeBuilder);
    ByteArray  previousBytes;
    for (size_t iteration = 0; iteration < 2; ++iteration)
    {
        ByteArray bytes;
        SWC_RESULT(writer->buildObjectFile(bytes, description));
        Diagnostic diag;
        CoffObject object;
        if (!readCoffObject(object, diag, bytes))
            return Result::Error;
        const auto data = std::ranges::find(object.sections, Utf8(".data"), &CoffInputSection::name);
        if (data == object.sections.end() || data->bytes.size() != 40 || data->relocs.size() != original.relocations.size())
            return Result::Error;
        if (data->bytes.readLe64(0) != 0x123456789ABCDEF0 || data->bytes.readLe32(8) != 0x76543210 ||
            data->bytes.readLe32(16) != 0x44332211 || data->bytes.readLe32(24) != 0xFFFFFFFC || data->bytes.readLe16(32) != 0xDEF0)
            return Result::Error;
        if (source.bytes != original.bytes || source.relocations.size() != original.relocations.size())
            return Result::Error;
        for (size_t index = 0; index < original.relocations.size(); ++index)
        {
            const auto& expected = original.relocations[index];
            const auto& emitted  = data->relocs[index];
            const auto& retained = source.relocations[index];
            if (emitted.offset != expected.offset || emitted.type != expectedTypes[index] || emitted.symbolName != expected.symbolName ||
                retained.offset != expected.offset || retained.kind != expected.kind || retained.symbolName != expected.symbolName || retained.addend != expected.addend)
                return Result::Error;
        }
        if (iteration && bytes != previousBytes)
            return Result::Error;
        previousBytes = std::move(bytes);
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(NativeArtifact_CoffStringTablePreservesNamesAndSharedOffsets)
{
    const NativeArtifactTestFixture fixture(ctx.global(), makeNativeArtifactCmdLine());
    std::vector<Utf8>               names = {"tiny", "eight888", "nine99999", Utf8(15, 'a'), Utf8(16, 'b')};
    for (size_t index = 0; index < 40; ++index)
        names.push_back(std::format("long_symbol_name_with_shared_prefix_{}", index));

    uint32_t expectedStringBytes = sizeof(uint32_t);
    for (const Utf8& name : names)
        if (name.size() > 8)
            expectedStringBytes += static_cast<uint32_t>(name.size()) + 1;
    names.push_back(names[2]);
    names.push_back(names[5]);

    MachineCode code;
    code.bytes.pushBack(std::byte{0xC3});
    for (const Utf8& name : names)
        fixture.nativeBuilder->functionInfos.push_back({.machineCode = &code, .symbolName = name, .debugName = name});

    NativeObjDescription description;
    for (auto& info : fixture.nativeBuilder->functionInfos)
        description.functions.push_back(&info);
    const auto objectWriter = NativeObjFileWriter::create(*fixture.nativeBuilder);
    ByteArray  bytes;
    SWC_RESULT(objectWriter->buildObjectFile(bytes, description));

    Diagnostic diag;
    CoffObject object;
    if (!readCoffObject(object, diag, bytes) || object.definedSymbols.size() != names.size())
        return Result::Error;
    for (size_t index = 0; index < names.size(); ++index)
        if (object.definedSymbols[index].name != names[index])
            return Result::Error;

    PE::FileHeader header{};
    if (!readBinaryRecord(header, bytes, 0) || header.NumberOfSymbols != names.size())
        return Result::Error;
    const size_t stringTableOffset = header.PointerToSymbolTable + names.size() * sizeof(PE::Symbol);
    uint32_t     stringBytes       = 0;
    if (!readBinaryRecord(stringBytes, bytes, stringTableOffset) || stringBytes != expectedStringBytes)
        return Result::Error;
    if (stringTableOffset + stringBytes != bytes.size())
        return Result::Error;

    // Both short-string storage and heap-backed names share one COFF entry when repeated.
    for (size_t duplicateIndex = 0; duplicateIndex < 2; ++duplicateIndex)
    {
        const size_t originalIndex = duplicateIndex == 0 ? 2 : 5;
        PE::Symbol   original{};
        PE::Symbol   duplicate{};
        if (!readBinaryRecord(original, bytes, header.PointerToSymbolTable + originalIndex * sizeof(PE::Symbol)) ||
            !readBinaryRecord(duplicate, bytes, header.PointerToSymbolTable + (names.size() - 2 + duplicateIndex) * sizeof(PE::Symbol)))
            return Result::Error;
        if (original.N.Name.Short != 0 || original.N.Name.Long != duplicate.N.Name.Long)
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(NativeArtifact_CoffWriterUsesExtendedRelocations)
{
    static constexpr uint32_t RELOCATION_COUNT = 0xFFFF;

    const CommandLine               commandLine = makeStandaloneNativeArtifactCmdLine("coff_writer_uses_extended_relocations", Runtime::BuildCfgBackendKind::SharedLibrary);
    const NativeArtifactTestFixture fixture(ctx.global(), commandLine);

    const auto [globalOffset, globalStorage] = fixture.compiler->globalInitSegment().reserve<uint64_t>();
    *globalStorage                           = 0;

    MachineCode code;
    code.bytes.resize(sizeof(uint64_t), std::byte{0});
    code.codeRelocations.reserve(RELOCATION_COUNT);
    for (uint32_t relocationIndex = 0; relocationIndex < RELOCATION_COUNT; relocationIndex++)
    {
        code.codeRelocations.push_back({
            .kind          = MicroRelocation::Kind::GlobalInitAddress,
            .codeOffset    = 0,
            .targetAddress = globalOffset,
        });
    }
    addNativeFunctionInfo(*fixture.nativeBuilder, *fixture.compilerCtx, code, "coff_extended_relocations");
    fixture.nativeBuilder->globalLayout.build(*fixture.nativeBuilder);

    NativeObjDescription description;
    description.objPath = fixture.cmdLine.workDir / "coff_extended_relocations.obj";
    description.functions.push_back(&fixture.nativeBuilder->functionInfos.back());
    fs::create_directories(description.objPath.parent_path());

    const auto objectWriter = NativeObjFileWriter::create(*fixture.nativeBuilder);
    SWC_RESULT(objectWriter->writeObjectFile(description));

    const ByteArray objectBytes = readBinaryFile(description.objPath);
    if (objectBytes.empty())
        return failNativeArtifactTest("NativeArtifact_CoffWriterUsesExtendedRelocations", "object file was not written");

    PE::FileHeader fileHeader{};
    if (!readBinaryRecord(fileHeader, objectBytes, 0))
        return failNativeArtifactTest("NativeArtifact_CoffWriterUsesExtendedRelocations", "missing file header");
    if (fileHeader.NumberOfSections == 0)
        return failNativeArtifactTest("NativeArtifact_CoffWriterUsesExtendedRelocations", "missing section header");

    PE::SectionHeader textHeader{};
    if (!readBinaryRecord(textHeader, objectBytes, sizeof(PE::FileHeader)))
        return failNativeArtifactTest("NativeArtifact_CoffWriterUsesExtendedRelocations", "missing text section header");
    if (std::memcmp(textHeader.Name, ".text", 5) != 0)
        return failNativeArtifactTest("NativeArtifact_CoffWriterUsesExtendedRelocations", "first section is not .text");
    if (textHeader.NumberOfRelocations != 0xFFFF)
        return failNativeArtifactTest("NativeArtifact_CoffWriterUsesExtendedRelocations", "section relocation count was not saturated");
    if ((textHeader.Characteristics & PE::SCN_LNK_NRELOC_OVFL) == 0)
        return failNativeArtifactTest("NativeArtifact_CoffWriterUsesExtendedRelocations", "extended relocation flag is missing");

    PE::Relocation overflowRecord{};
    if (!readBinaryRecord(overflowRecord, objectBytes, textHeader.PointerToRelocations))
        return failNativeArtifactTest("NativeArtifact_CoffWriterUsesExtendedRelocations", "missing overflow relocation record");
    if (overflowRecord.RelocCount != RELOCATION_COUNT + 1)
        return failNativeArtifactTest("NativeArtifact_CoffWriterUsesExtendedRelocations", "overflow relocation count does not match the encoded table");
    if (overflowRecord.SymbolTableIndex != 0 || overflowRecord.Type != 0)
        return failNativeArtifactTest("NativeArtifact_CoffWriterUsesExtendedRelocations", "overflow relocation record is not empty");

    PE::Relocation firstRelocation{};
    if (!readBinaryRecord(firstRelocation, objectBytes, textHeader.PointerToRelocations + sizeof(PE::Relocation)))
        return failNativeArtifactTest("NativeArtifact_CoffWriterUsesExtendedRelocations", "missing first real relocation");
    if (firstRelocation.VirtualAddress != 0 || firstRelocation.Type != PE::REL_AMD64_ADDR64)
        return failNativeArtifactTest("NativeArtifact_CoffWriterUsesExtendedRelocations", "first relocation payload does not match the encoded relocation");
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(NativeArtifact_RDataKeepsReferencedDependencies)
{
    const CommandLine commandLine = makeStandaloneNativeArtifactCmdLine("rdata_keeps_referenced_dependencies", Runtime::BuildCfgBackendKind::SharedLibrary);

    const NativeArtifactTestFixture fixture(ctx.global(), commandLine);

    constexpr auto dependencyMarker = "__native_rdata_dependency_marker__";

    DataSegment& segment                     = fixture.compiler->cstMgr().shardDataSegment(0);
    const auto [stringView, stringOffset]    = segment.addString(dependencyMarker);
    const auto [nestedOffset, nestedStorage] = segment.reserveSpan<uint64_t>(2);
    nestedStorage[0]                         = reinterpret_cast<uint64_t>(stringView.data());
    segment.addRelocation(nestedOffset, stringOffset);

    const auto [rootOffset, rootStorage] = segment.reserve<uint64_t>();
    *rootStorage                         = reinterpret_cast<uint64_t>(nestedStorage + 1);
    segment.addRelocation(rootOffset, nestedOffset + sizeof(uint64_t));

    ConstantValue value = ConstantValue::makeValuePointer(*fixture.compilerCtx, fixture.compiler->typeMgr().typeU8(), reinterpret_cast<uint64_t>(rootStorage), TypeInfoFlagsE::Const);
    value.setDataSegmentRef({.shardIndex = 0, .offset = rootOffset});
    const ConstantRef rootRef = fixture.compiler->cstMgr().addConstant(*fixture.compilerCtx, value);

    MachineCode code = makeConstantAddressCode(rootRef, rootStorage);
    addNativeFunctionInfo(*fixture.nativeBuilder, *fixture.compilerCtx, code, "rdata_dependency");

    constexpr uint32_t zeroAllocationSize = 512;
    const auto [zeroOffset, zeroStorage]  = segment.reserveBytes(zeroAllocationSize, 16, true);
    ConstantValue zeroValue               = ConstantValue::makeValuePointer(*fixture.compilerCtx, fixture.compiler->typeMgr().typeU8(), reinterpret_cast<uint64_t>(zeroStorage), TypeInfoFlagsE::Const);
    zeroValue.setDataSegmentRef({.shardIndex = 0, .offset = zeroOffset});
    const ConstantRef zeroRef  = fixture.compiler->cstMgr().addConstant(*fixture.compilerCtx, zeroValue);
    MachineCode       zeroCode = makeConstantAddressCode(zeroRef, zeroStorage);
    addNativeFunctionInfo(*fixture.nativeBuilder, *fixture.compilerCtx, zeroCode, "rdata_zero");

    SWC_RESULT(fixture.artifactBuilder->build());

    if (!fixture.nativeBuilder->mergedRData.bytes.contains(dependencyMarker))
        return Result::Error;
    if (fixture.nativeBuilder->mergedRData.relocations.size() != 2)
        return Result::Error;

    uint32_t emittedRootOffset   = 0;
    uint32_t emittedNestedOffset = 0;
    uint32_t emittedStringOffset = 0;
    if (!fixture.nativeBuilder->tryMapRDataSourceOffset(emittedRootOffset, 0, rootOffset))
        return Result::Error;
    if (!fixture.nativeBuilder->tryMapRDataSourceOffset(emittedNestedOffset, 0, nestedOffset))
        return Result::Error;
    if (!fixture.nativeBuilder->tryMapRDataSourceOffset(emittedStringOffset, 0, stringOffset))
        return Result::Error;
    if (emittedRootOffset == emittedNestedOffset || emittedNestedOffset == emittedStringOffset)
        return Result::Error;

    // A writable global can point into a read-only allocation too. Its relocation
    // has to follow the archive split just like a code or read-only-data reference.
    auto&          globalData          = fixture.nativeBuilder->mergedData;
    const uint32_t globalPointerOffset = static_cast<uint32_t>(globalData.bytes.size());
    globalData.bytes.appendLe64(0);
    globalData.relocations.push_back({.offset = globalPointerOffset, .symbolName = fixture.nativeBuilder->scopedSymbolNames().rdataBase, .addend = emittedNestedOffset + sizeof(uint64_t)});

    SWC_RESULT(fixture.artifactBuilder->partitionArchiveObjects());
    SWC_RESULT(fixture.nativeBuilder->buildObjectBytes());

    const auto findAllocationDescription = [&](const uint32_t sourceOffset) -> const NativeObjDescription* {
        for (const NativeObjDescription& description : fixture.nativeBuilder->objectDescriptions)
        {
            if (!description.rdataAllocationCount)
                continue;
            const auto& allocation = fixture.nativeBuilder->rdataAllocations[description.rdataAllocationIndex];
            if (allocation.shardIndex == 0 && allocation.sourceOffset == sourceOffset)
                return &description;
        }
        return nullptr;
    };

    const NativeObjDescription* functionDescription = nullptr;
    for (const NativeObjDescription& description : fixture.nativeBuilder->objectDescriptions)
    {
        if (std::ranges::any_of(description.functions, [](const NativeFunctionInfo* info) { return info && info->debugName == "rdata_dependency"; }))
        {
            functionDescription = &description;
            break;
        }
    }

    const NativeObjDescription* rootDescription   = findAllocationDescription(rootOffset);
    const NativeObjDescription* nestedDescription = findAllocationDescription(nestedOffset);
    const NativeObjDescription* zeroDescription   = findAllocationDescription(zeroOffset);
    if (!functionDescription || !rootDescription || !nestedDescription || !zeroDescription)
        return failNativeArtifactTest("NativeArtifact_RDataKeepsReferencedDependencies", "archive allocation object is missing");

    const Utf8 rootSymbol   = nativeScopedRDataAllocationSymbol(*fixture.compiler, emittedRootOffset);
    const Utf8 nestedSymbol = nativeScopedRDataAllocationSymbol(*fixture.compiler, emittedNestedOffset);

    Diagnostic diag;
    CoffObject writableObject;
    if (!readCoffObject(writableObject, diag, fixture.nativeBuilder->objectDescriptions.front().objBytes))
        return Result::Error;
    const auto writableData = std::ranges::find(writableObject.sections, Utf8(".data"), &CoffInputSection::name);
    if (writableData == writableObject.sections.end() || writableData->bytes.readLe64(globalPointerOffset) != sizeof(uint64_t) ||
        !std::ranges::any_of(writableData->relocs, [&](const CoffInputReloc& relocation) { return relocation.offset == globalPointerOffset && relocation.symbolName == nestedSymbol; }))
        return failNativeArtifactTest("NativeArtifact_RDataKeepsReferencedDependencies", "global pointer does not reference its archive allocation");

    CoffObject functionObject;
    CoffObject rootObject;
    CoffObject nestedObject;
    CoffObject zeroObject;
    if (!readCoffObject(functionObject, diag, functionDescription->objBytes) || !readCoffObject(rootObject, diag, rootDescription->objBytes) || !readCoffObject(nestedObject, diag, nestedDescription->objBytes) || !readCoffObject(zeroObject, diag, zeroDescription->objBytes))
        return failNativeArtifactTest("NativeArtifact_RDataKeepsReferencedDependencies", "archive allocation object is invalid");

    const auto functionText = std::ranges::find(functionObject.sections, Utf8(".text"), &CoffInputSection::name);
    if (functionText == functionObject.sections.end() || !std::ranges::any_of(functionText->relocs, [&](const CoffInputReloc& relocation) { return relocation.symbolName == rootSymbol; }))
        return failNativeArtifactTest("NativeArtifact_RDataKeepsReferencedDependencies", "function does not reference its allocation symbol");

    const auto rootRData = std::ranges::find(rootObject.sections, Utf8(".rdata"), &CoffInputSection::name);
    if (rootRData == rootObject.sections.end() || rootRData->relocs.size() != 1 || rootRData->relocs.front().symbolName != nestedSymbol || rootRData->bytes.readLe64(0) != sizeof(uint64_t))
        return failNativeArtifactTest("NativeArtifact_RDataKeepsReferencedDependencies", "interior allocation dependency was not preserved");

    // Adjacent allocation objects must each retain only their own relocation range.
    const auto nestedRData  = std::ranges::find(nestedObject.sections, Utf8(".rdata"), &CoffInputSection::name);
    const Utf8 stringSymbol = nativeScopedRDataAllocationSymbol(*fixture.compiler, emittedStringOffset);
    if (nestedRData == nestedObject.sections.end() || nestedRData->relocs.size() != 1 || nestedRData->relocs.front().symbolName != stringSymbol || nestedRData->bytes.readLe64(0) != 0)
        return Result::Error;

    const auto zeroRData = std::ranges::find(zeroObject.sections, Utf8(".rbss"), &CoffInputSection::name);
    if (zeroRData == zeroObject.sections.end() || !zeroRData->isBss || zeroRData->bssSize != zeroAllocationSize)
        return failNativeArtifactTest("NativeArtifact_RDataKeepsReferencedDependencies", "zero allocation still occupies archive file data");
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(NativeArtifact_ArchiveBatchesLargeConstantSets)
{
    const CommandLine               commandLine = makeStandaloneNativeArtifactCmdLine("archive_batches_constants", Runtime::BuildCfgBackendKind::SharedLibrary);
    const NativeArtifactTestFixture fixture(ctx.global(), commandLine);
    auto&                           builder = *fixture.nativeBuilder;

    // One more allocation than the archive's 16-bit member directory can address.
    constexpr uint32_t allocationCount = 65536;
    builder.mergedRData.bytes.resize(allocationCount * sizeof(uint64_t));
    for (uint32_t i = 0; i < allocationCount; ++i)
    {
        NativeRDataAllocationMapEntry allocation;
        allocation.sourceOffset  = i * sizeof(uint64_t);
        allocation.emittedOffset = allocation.sourceOffset;
        allocation.size          = sizeof(uint64_t);
        allocation.align         = alignof(uint64_t);
        allocation.zeroFilled    = true;
        builder.rdataAllocationMap[0].push_back(allocation);
        builder.rdataAllocations.push_back(allocation);
    }
    builder.mergedRData.relocations.push_back({.offset = 0, .symbolName = builder.scopedSymbolNames().rdataBase, .addend = sizeof(uint64_t), .kind = NativeRelocationKind::Abs64});

    SWC_RESULT(fixture.artifactBuilder->partitionArchiveObjects());
    if (builder.objectDescriptions.size() > 65535)
        return failNativeArtifactTest("NativeArtifact_ArchiveBatchesLargeConstantSets", "constant objects exceed the archive member limit");

    uint32_t nextAllocation = 0;
    for (const auto& description : builder.objectDescriptions)
    {
        if (!description.rdataAllocationCount)
            continue;
        if (description.rdataAllocationIndex != nextAllocation || description.rdataAllocationCount != 2)
            return failNativeArtifactTest("NativeArtifact_ArchiveBatchesLargeConstantSets", "batch partition loses allocation coverage or granularity");
        nextAllocation += description.rdataAllocationCount;
    }
    if (nextAllocation != allocationCount)
        return Result::Error;

    const auto writer = NativeObjFileWriter::create(builder);
    ByteArray  bytes;
    SWC_RESULT(writer->buildObjectFile(bytes, builder.objectDescriptions[1]));
    Diagnostic diag;
    CoffObject object;
    if (!readCoffObject(object, diag, bytes) || object.sections.size() != 3)
        return failNativeArtifactTest("NativeArtifact_ArchiveBatchesLargeConstantSets", "batched object is invalid");
    const auto& source   = object.sections[1];
    const auto& target   = object.sections[2];
    const auto& mappings = builder.rdataAllocationMap[0];
    if (source.relocs.size() != 1 || source.relocs[0].symbolName != mappings[1].symbolName || source.bytes.readLe64(0) != 0)
        return failNativeArtifactTest("NativeArtifact_ArchiveBatchesLargeConstantSets", "intra-batch relocation changed its target or addend");
    if (!target.isBss || target.bssSize != sizeof(uint64_t) || !target.bytes.empty())
        return failNativeArtifactTest("NativeArtifact_ArchiveBatchesLargeConstantSets", "batched zero allocation lost its uninitialized section");
    for (uint32_t i = 0; i < 2; ++i)
    {
        const auto symbol = std::ranges::find(object.definedSymbols, mappings[i].symbolName, &CoffInputSymbol::name);
        if (symbol == object.definedSymbols.end() || symbol->sectionIndex != i + 1 || symbol->value != 0)
            return failNativeArtifactTest("NativeArtifact_ArchiveBatchesLargeConstantSets", "batched allocation symbol addresses the wrong section");
    }
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(NativeArtifact_RDataEmitsFunctionRelocations)
{
    const CommandLine commandLine = makeStandaloneNativeArtifactCmdLine("rdata_emits_function_relocations", Runtime::BuildCfgBackendKind::SharedLibrary);

    const NativeArtifactTestFixture fixture(ctx.global(), commandLine);

    MachineCode targetCode;
    targetCode.bytes.pushBack(std::byte{0xC3});

    auto* targetFunction = makeTestFunction(*fixture.compilerCtx, "rdata_target");
    fixture.nativeBuilder->functionInfos.push_back({
        .symbol      = targetFunction,
        .machineCode = &targetCode,
        .symbolName  = "__test_rdata_target",
        .debugName   = "rdata_target",
    });

    DataSegment& segment                   = fixture.compiler->cstMgr().shardDataSegment(0);
    const auto [tableOffset, tableStorage] = segment.reserve<uint64_t>();
    *tableStorage                          = 0;
    segment.addFunctionRelocation(tableOffset, targetFunction);

    ConstantValue value = ConstantValue::makeValuePointer(*fixture.compilerCtx, fixture.compiler->typeMgr().typeVoid(), reinterpret_cast<uint64_t>(tableStorage), TypeInfoFlagsE::Const);
    value.setDataSegmentRef({.shardIndex = 0, .offset = tableOffset});
    const ConstantRef rootRef = fixture.compiler->cstMgr().addConstant(*fixture.compilerCtx, value);

    MachineCode ownerCode = makeConstantAddressCode(rootRef, tableStorage);
    addNativeFunctionInfo(*fixture.nativeBuilder, *fixture.compilerCtx, ownerCode, "rdata_owner");

    rebuildFunctionInfoLookup(*fixture.nativeBuilder);

    SWC_RESULT(fixture.artifactBuilder->build());

    if (fixture.nativeBuilder->mergedRData.relocations.size() != 1)
        return Result::Error;

    const NativeSectionRelocation& relocation = fixture.nativeBuilder->mergedRData.relocations.front();
    if (relocation.symbolName != "__test_rdata_target")
        return Result::Error;
    if (relocation.addend != 0)
        return Result::Error;
}
SWC_TEST_END()

// Function offsets and the containing section must preserve the same alignment.
// Exercise both startup-owned and ordinary-function-owned constraints in memory.
SWC_TEST_BEGIN(NativeArtifact_CodeSectionsPreserveRequiredAlignment)
{
    for (const uint32_t alignment : {32u, 64u, 128u})
    {
        for (const bool startupOwnsAlignment : {false, true})
        {
            const NativeArtifactTestFixture fixture(ctx.global(), makeNativeArtifactCmdLine());
            NativeBackendBuilder&           builder = *fixture.nativeBuilder;
            MachineCode                     prefix;
            prefix.bytes.pushBack(std::byte{0xC3});
            MachineCode aligned;
            aligned.bytes.pushBack(std::byte{0xC3});
            aligned.codeAlignment = startupOwnsAlignment ? 16 : alignment;
            addNativeFunctionInfo(builder, *fixture.compilerCtx, prefix, "code_prefix");
            addNativeFunctionInfo(builder, *fixture.compilerCtx, aligned, "aligned_code");
            NativeStartupInfo startup;
            startup.code.bytes.pushBack(std::byte{0xC3});
            startup.code.codeAlignment = alignment;
            NativeObjDescription description;
            description.startup = startupOwnsAlignment ? &startup : nullptr;
            for (auto& info : builder.functionInfos)
                description.functions.push_back(&info);
            LinkImage image;
            SWC_RESULT(NativeImageBuilder::buildObject(image, builder, description));
            const auto text = std::ranges::find(image.sections, Utf8(".text"), &LinkSection::name);
            if (text == image.sections.end() || text->align != alignment ||
                (startupOwnsAlignment ? startup.textOffset : builder.functionInfos.back().textOffset) % alignment)
                return Result::Error;
            ByteArray  bytes;
            const auto writer = NativeObjFileWriter::create(builder);
            SWC_RESULT(writer->buildObjectFile(bytes, description));
            Diagnostic diagnostic;
            CoffObject object;
            if (!readCoffObject(object, diagnostic, bytes))
                return Result::Error;
            const auto section = std::ranges::find(object.sections, Utf8(".text"), &CoffInputSection::name);
            if (section == object.sections.end() || coffSectionAlignmentFromCharacteristics(section->characteristics) != alignment)
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(NativeArtifact_GlobalAndConstantSectionsPreserveRequiredAlignment)
{
    for (const uint32_t alignment : {32u, 64u, 128u})
    {
        const CommandLine               commandLine = makeStandaloneNativeArtifactCmdLine(std::format("storage_alignment_{}", alignment), Runtime::BuildCfgBackendKind::SharedLibrary);
        const NativeArtifactTestFixture fixture(ctx.global(), commandLine);
        NativeBackendBuilder&           builder = *fixture.nativeBuilder;
        for (const auto kind : {DataSegmentKind::GlobalInit, DataSegmentKind::GlobalZero})
        {
            DataSegment&   segment = kind == DataSegmentKind::GlobalInit ? fixture.compiler->globalInitSegment() : fixture.compiler->globalZeroSegment();
            const uint32_t offset  = segment.reserveBlock(8, alignment, true);
            auto*          global  = makeTestGlobal(*fixture.compilerCtx, kind == DataSegmentKind::GlobalInit ? "aligned_init" : "aligned_zero", fixture.compiler->typeMgr().typeU64());
            global->setGlobalStorage(kind, offset);
            builder.regularGlobals.push_back(global);
        }

        DataSegment& constants       = fixture.compiler->cstMgr().shardDataSegment(0);
        const auto [offset, storage] = constants.reserveBytes(8, alignment, true);
        storage[0]                   = std::byte{47};
        ConstantValue value          = ConstantValue::makeValuePointer(*fixture.compilerCtx, fixture.compiler->typeMgr().typeU8(), reinterpret_cast<uint64_t>(storage), TypeInfoFlagsE::Const);
        value.setDataSegmentRef({.shardIndex = 0, .offset = offset});
        const ConstantRef constant = fixture.compiler->cstMgr().addConstant(*fixture.compilerCtx, value);
        MachineCode       code     = makeConstantAddressCode(constant, storage);
        addNativeFunctionInfo(builder, *fixture.compilerCtx, code, "aligned_constant");
        SWC_RESULT(fixture.artifactBuilder->build());

        // Inspect the serialized object: aligned offsets alone cannot align a section's base.
        NativeObjDescription description;
        description.includeData        = true;
        description.includeMergedRData = true;
        ByteArray  bytes;
        const auto writer = NativeObjFileWriter::create(builder);
        SWC_RESULT(writer->buildObjectFile(bytes, description));
        Diagnostic diagnostic;
        CoffObject object;
        if (!readCoffObject(object, diagnostic, bytes))
            return Result::Error;
        for (const Utf8& name : {Utf8(".data"), Utf8(".bss"), Utf8(".rdata")})
        {
            const auto section = std::ranges::find(object.sections, name, &CoffInputSection::name);
            if (section == object.sections.end() || coffSectionAlignmentFromCharacteristics(section->characteristics) != alignment)
                return failNativeArtifactTest("NativeArtifact_GlobalAndConstantSectionsPreserveRequiredAlignment", "object section lost its storage alignment");
        }
    }
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(NativeArtifact_DataEmitsFunctionRelocations)
{
    const CommandLine commandLine = makeStandaloneNativeArtifactCmdLine("data_emits_function_relocations", Runtime::BuildCfgBackendKind::SharedLibrary);

    const NativeArtifactTestFixture fixture(ctx.global(), commandLine);

    MachineCode targetCode;
    targetCode.bytes.pushBack(std::byte{0xC3});

    auto* targetFunction = makeTestFunction(*fixture.compilerCtx, "data_target");
    fixture.nativeBuilder->functionInfos.push_back({
        .symbol      = targetFunction,
        .machineCode = &targetCode,
        .symbolName  = "__test_data_target",
        .debugName   = "data_target",
    });
    rebuildFunctionInfoLookup(*fixture.nativeBuilder);

    DataSegment& initSegment                 = fixture.compiler->globalInitSegment();
    const auto [relocOffset, relocStorage]   = initSegment.reserve<uint64_t>();
    const auto [globalOffset, globalStorage] = initSegment.reserve<uint64_t>();
    *relocStorage                            = 0;
    *globalStorage                           = 0;
    initSegment.addFunctionRelocation(relocOffset, targetFunction);

    auto* relocated = makeTestGlobal(*fixture.compilerCtx, "GFunctionPointer", fixture.compiler->typeMgr().typeU64());
    relocated->setGlobalStorage(DataSegmentKind::GlobalInit, relocOffset);
    fixture.nativeBuilder->regularGlobals.push_back(relocated);

    auto* global = makeTestGlobal(*fixture.compilerCtx, "GFunctionInit", fixture.compiler->typeMgr().typeU64());
    global->setGlobalStorage(DataSegmentKind::GlobalInit, globalOffset);
    global->setGlobalFunctionInit(*fixture.compilerCtx, targetFunction);
    fixture.nativeBuilder->regularGlobals.push_back(global);

    SWC_RESULT(fixture.artifactBuilder->build());
    const NativeGlobalLayout& layout = fixture.nativeBuilder->globalLayout;

    if (fixture.nativeBuilder->mergedData.relocations.size() != 2)
        return Result::Error;

    bool foundSegmentRelocation = false;
    bool foundGlobalInitBinding = false;
    for (const NativeSectionRelocation& relocation : fixture.nativeBuilder->mergedData.relocations)
    {
        if (relocation.symbolName != "__test_data_target")
            return Result::Error;
        if (relocation.addend != 0)
            return Result::Error;

        if (relocation.offset == layout.map(DataSegmentKind::GlobalInit, relocOffset))
        {
            foundSegmentRelocation = true;
            continue;
        }

        if (relocation.offset == layout.map(DataSegmentKind::GlobalInit, globalOffset))
        {
            foundGlobalInitBinding = true;
            continue;
        }

        return Result::Error;
    }

    if (!foundSegmentRelocation || !foundGlobalInitBinding)
        return Result::Error;
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(NativeArtifact_StartupCallsRuntimeSetupAndCloseWrappers)
{
    const CommandLine commandLine = makeStandaloneNativeArtifactCmdLine("startup_calls_runtime_setup_and_close_wrappers", Runtime::BuildCfgBackendKind::Executable);

    const NativeArtifactTestFixture fixture(ctx.global(), commandLine);

    auto* mainFunction         = makeTestFunction(*fixture.compilerCtx, "main");
    auto* setupRuntimeFunction = makeTestFunction(*fixture.compilerCtx, "__setupRuntime");
    auto* closeRuntimeFunction = makeTestFunction(*fixture.compilerCtx, "__closeRuntime");
    fixture.compiler->registerRuntimeFunctionSymbol(fixture.compilerCtx->idMgr().runtimeFunction(IdentifierManager::RuntimeFunctionKind::SetupRuntime), setupRuntimeFunction);
    fixture.compiler->registerRuntimeFunctionSymbol(fixture.compilerCtx->idMgr().runtimeFunction(IdentifierManager::RuntimeFunctionKind::CloseRuntime), closeRuntimeFunction);
    fixture.nativeBuilder->mainFunctions.push_back(mainFunction);

    SWC_RESULT(fixture.artifactBuilder->build());

    if (!fixture.nativeBuilder->startup)
        return Result::Error;

    bool foundSetupRelocation = false;
    bool foundCloseRelocation = false;
    for (const auto& relocation : fixture.nativeBuilder->startup->code.codeRelocations)
    {
        if (relocation.targetSymbol == setupRuntimeFunction)
        {
            if (relocation.kind != MicroRelocation::Kind::LocalFunctionAddress)
                return Result::Error;

            foundSetupRelocation = true;
            continue;
        }

        if (relocation.targetSymbol != closeRuntimeFunction)
            continue;

        if (relocation.kind != MicroRelocation::Kind::LocalFunctionAddress)
            return Result::Error;

        foundCloseRelocation = true;
    }

    if (!foundSetupRelocation || !foundCloseRelocation)
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(NativeArtifact_WindowsErrorChecksShareFailureCleanup)
{
    static constexpr std::string_view SOURCE     = R"(#global private
var input: s32
var trace: s32

#[Swag.NoInline]
func mayFail(value: s32)->s32 fail
{
    if value < 0
    {
        fail Swag.BaseError{"negative input"}
    }
    return value
}

#[Swag.NoInline]
func guarded(value: s32)->s32 fail
{
    defer trace += value
    let first  = try mayFail(value)
    let second = try mayFail(first - 1)
    return first + second
}

#main
{
    discard catch guarded(input)
}
)";
    const fs::path                    sourcePath = Unittest::makeTestSourcePath("NativeArtifact", "WindowsErrorChecksShareFailureCleanup");

    CommandLine cmdLine = makeNativeArtifactCmdLine();
    cmdLine.buildCfg    = "release";
    cmdLine.rebuild     = true;
    cmdLine.directories.clear();
    cmdLine.files.insert(sourcePath);
    CommandLineParser::refreshBuildCfg(cmdLine);

    const uint64_t   errorsBefore = Stats::getNumErrors();
    CompilerInstance compiler(ctx.global(), cmdLine);
    Unittest::registerTestSource(compiler, sourcePath, SOURCE);
    Command::sema(compiler);
    if (Stats::getNumErrors() != errorsBefore)
        return Result::Error;

    NativeBackendBuilder nativeBuilder(compiler, false);
    SWC_RESULT(nativeBuilder.prepare());

    const TaskContext compilerCtx(compiler);
    const auto        guarded = std::ranges::find_if(nativeBuilder.functionInfos, [&](const NativeFunctionInfo& info) {
        return info.symbol && info.symbol->name(compilerCtx) == "guarded";
    });
    if (guarded == nativeBuilder.functionInfos.end() || !guarded->machineCode)
        return Result::Error;

    // Each try has one runtime fallback, and both failure paths run one copy of the cleanup.
    using ExpectedCount = std::pair<std::string_view, int64_t>;
    for (const auto& [name, expected] : {ExpectedCount{"__hasErr", 2}, ExpectedCount{"__pushErr", 1}, ExpectedCount{"__popErr", 1}})
    {
        const auto count = std::ranges::count_if(guarded->machineCode->codeRelocations, [&](const MicroRelocation& relocation) {
            return relocation.targetSymbol && relocation.targetSymbol->name(compilerCtx) == name;
        });
        if (count != expected)
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(NativeArtifact_CompilerRunExprInsideTestKeepsJitRunnable)
{
    static constexpr std::string_view SOURCE     = R"(#global private
var GValue: s32 = 0
#test
{
    const a = 666
    let b = #run a
    GValue = b
    Swag.require(GValue == 666)
}
)";
    const fs::path                    sourcePath = Unittest::makeTestSourcePath("NativeArtifact", "CompilerRunExprInsideTestKeepsJitRunnable");

    CommandLine cmdLine;
    cmdLine.command     = CommandKind::Test;
    cmdLine.targetOs    = hostTargetOs();
    cmdLine.buildCfg    = "devmode";
    cmdLine.backendKind = Runtime::BuildCfgBackendKind::Executable;
    cmdLine.name        = "compiler_run_expr_test";
    cmdLine.files.insert(sourcePath);
    CommandLineParser::refreshBuildCfg(cmdLine);

    const uint64_t   errorsBefore = Stats::getNumErrors();
    CompilerInstance compiler(ctx.global(), cmdLine);
    Unittest::registerTestSource(compiler, sourcePath, SOURCE);
    Command::sema(compiler);
    if (Stats::getNumErrors() != errorsBefore)
        return failNativeArtifactTest("NativeArtifact_CompilerRunExprInsideTestKeepsJitRunnable", "errors after sema");

    if (compiler.nativeTestFunctions().size() != 1)
        return failNativeArtifactTest("NativeArtifact_CompilerRunExprInsideTestKeepsJitRunnable", "native test function count does not match the source");

    NativeBackendBuilder nativeBuilder(compiler, false);
    if (nativeBuilder.prepare() != Result::Continue)
        return failNativeArtifactTest("NativeArtifact_CompilerRunExprInsideTestKeepsJitRunnable", "native builder cannot prepare the artifact");
    if (Stats::getNumErrors() != errorsBefore)
        return failNativeArtifactTest("NativeArtifact_CompilerRunExprInsideTestKeepsJitRunnable", "errors after nativeBuilder.prepare");

    TaskContext           compilerCtx(compiler);
    const SymbolVariable* globalVar = Backend::Unittest::findRegularGlobal(nativeBuilder, compilerCtx, "GValue");

    if (!globalVar || !globalVar->hasGlobalStorage())
        return failNativeArtifactTest("NativeArtifact_CompilerRunExprInsideTestKeepsJitRunnable", "global GValue not found");

    // Like the test command, install what the executable holds, not every completed function.
    const std::vector<SymbolFunction*> nativeFunctions = nativeBuilder.collectPreparedFunctions();
    if (nativeFunctions.empty())
        return failNativeArtifactTest("NativeArtifact_CompilerRunExprInsideTestKeepsJitRunnable", "no prepared native function");

    while (true)
    {
        const Result jitBatchResult = SymbolFunction::jitBatch(compilerCtx, nativeFunctions);
        if (jitBatchResult == Result::Continue)
            break;

        if (jitBatchResult == Result::Error)
            return failNativeArtifactTest("NativeArtifact_CompilerRunExprInsideTestKeepsJitRunnable", "jitBatch returned error");

        Sema::waitDone(compilerCtx, compilerCtx.compiler().jobClientId());
        if (Stats::hasError())
            return failNativeArtifactTest("NativeArtifact_CompilerRunExprInsideTestKeepsJitRunnable", "jitBatch wait reported stats error");
        if (compilerCtx.state().jitEmissionError)
            return failNativeArtifactTest("NativeArtifact_CompilerRunExprInsideTestKeepsJitRunnable", "jitBatch wait reported jit emission error");
    }
    if (Stats::getNumErrors() != errorsBefore)
        return failNativeArtifactTest("NativeArtifact_CompilerRunExprInsideTestKeepsJitRunnable", "errors after jitBatch");

    const SymbolFunction* testFn = compiler.nativeTestFunctions().front();
    if (!testFn)
        return failNativeArtifactTest("NativeArtifact_CompilerRunExprInsideTestKeepsJitRunnable", "missing native test function");
    if (!testFn->jitEntryAddress())
        return failNativeArtifactTest("NativeArtifact_CompilerRunExprInsideTestKeepsJitRunnable", "native test function has no jit entry");

    JITExecManager::Request request;
    request.function     = testFn;
    request.nodeRef      = testFn->declNodeRef();
    request.codeRef      = testFn->decl() ? testFn->decl()->codeRef() : SourceCodeRef::invalid();
    request.runImmediate = true;
    if (compiler.jitExecMgr().submit(compilerCtx, request) != Result::Continue)
        return failNativeArtifactTest("NativeArtifact_CompilerRunExprInsideTestKeepsJitRunnable", "JIT cannot submit the prepared function");
    if (Stats::getNumErrors() != errorsBefore)
        return failNativeArtifactTest("NativeArtifact_CompilerRunExprInsideTestKeepsJitRunnable", "errors after jit submit");

    const auto* globalValue = reinterpret_cast<const int32_t*>(compiler.dataSegmentAddress(globalVar->globalStorageKind(), globalVar->offset()));
    if (!globalValue || *globalValue != 666)
        return failNativeArtifactTest("NativeArtifact_CompilerRunExprInsideTestKeepsJitRunnable", "final GValue does not match the expected result");
}
SWC_TEST_END()

SWC_TEST_BEGIN(NativeArtifact_CompilerInstanceNativeRegistrationKeepsBucketsConsistent)
{
    static constexpr std::string_view SOURCE     = R"(#global private

alias UnaryFn = func(s32)->s32

func addOne(value: s32)->s32
{
    return value + 1
}

var GAddOne: UnaryFn = ref addOne
var GValue = 41
var GZero: s32

#init
{
}

#premain
{
}

#test
{
    Swag.require(GAddOne(GValue + GZero) == 42)
}

#main
{
}

#drop
{
}
)";
    const fs::path                    sourcePath = Unittest::makeTestSourcePath("NativeArtifact", "CompilerInstanceNativeRegistrationKeepsBucketsConsistent");

    CommandLine cmdLine;
    cmdLine.command     = CommandKind::Test;
    cmdLine.buildCfg    = "devmode";
    cmdLine.backendKind = Runtime::BuildCfgBackendKind::Executable;
    cmdLine.name        = "compiler_instance_native_registration";
    cmdLine.files.insert(sourcePath);
    CommandLineParser::refreshBuildCfg(cmdLine);

    const uint64_t   errorsBefore = Stats::getNumErrors();
    CompilerInstance compiler(ctx.global(), cmdLine);
    Unittest::registerTestSource(compiler, sourcePath, SOURCE);
    Command::sema(compiler);
    if (Stats::getNumErrors() != errorsBefore)
        return failNativeArtifactTest("NativeArtifact_CompilerInstanceNativeRegistrationKeepsBucketsConsistent", "errors after sema");

    const TaskContext compilerCtx(compiler);

    const auto initTargets = compiler.nativeGlobalFunctionInitTargetsSnapshot();
    if (compiler.nativeTestFunctions().size() != 1)
        return failNativeArtifactTest("NativeArtifact_CompilerInstanceNativeRegistrationKeepsBucketsConsistent", "native test function count does not match the registrations");
    if (compiler.nativeInitFunctions().size() != 1)
        return failNativeArtifactTest("NativeArtifact_CompilerInstanceNativeRegistrationKeepsBucketsConsistent", "native init function count does not match the registrations");
    if (compiler.nativePreMainFunctions().size() != 1)
        return failNativeArtifactTest("NativeArtifact_CompilerInstanceNativeRegistrationKeepsBucketsConsistent", "native premain function count does not match the registrations");
    if (compiler.nativeMainFunctions().size() != 1)
        return failNativeArtifactTest("NativeArtifact_CompilerInstanceNativeRegistrationKeepsBucketsConsistent", "native main function count does not match the registrations");
    if (compiler.nativeDropFunctions().size() != 1)
        return failNativeArtifactTest("NativeArtifact_CompilerInstanceNativeRegistrationKeepsBucketsConsistent", "native drop function count does not match the registrations");
    if (initTargets.size() != 1)
        return failNativeArtifactTest("NativeArtifact_CompilerInstanceNativeRegistrationKeepsBucketsConsistent", "native global init target count does not match the registrations");

    SymbolFunction* addOneFunction = findFunctionByName(compilerCtx, initTargets, "addOne");
    if (!addOneFunction)
        return failNativeArtifactTest("NativeArtifact_CompilerInstanceNativeRegistrationKeepsBucketsConsistent", "addOne not found in native init targets");

    SymbolVariable* globalFunctionPtr = findGlobalByName(compilerCtx, compiler.nativeGlobalVariables(), "GAddOne");
    if (!globalFunctionPtr)
        return failNativeArtifactTest("NativeArtifact_CompilerInstanceNativeRegistrationKeepsBucketsConsistent", "GAddOne global not found");
    if (globalFunctionPtr->globalFunctionInit() != addOneFunction)
        return failNativeArtifactTest("NativeArtifact_CompilerInstanceNativeRegistrationKeepsBucketsConsistent", "GAddOne global init target does not match its registration");
    if (initTargets.front() != addOneFunction)
        return failNativeArtifactTest("NativeArtifact_CompilerInstanceNativeRegistrationKeepsBucketsConsistent", "native init target does not match its registration");

    const auto functionGlobals = compiler.nativeGlobalFunctionVariablesSnapshot();
    if (functionGlobals.size() != 1 || functionGlobals.front() != globalFunctionPtr)
        return failNativeArtifactTest("NativeArtifact_CompilerInstanceNativeRegistrationKeepsBucketsConsistent", "native function globals do not contain exactly GAddOne");
    if (!findGlobalByName(compilerCtx, compiler.nativeGlobalVariables(), "GValue") ||
        !findGlobalByName(compilerCtx, compiler.nativeGlobalVariables(), "GZero"))
        return failNativeArtifactTest("NativeArtifact_CompilerInstanceNativeRegistrationKeepsBucketsConsistent", "ordinary native globals are missing");

    if (!hasUniquePointers(std::span{compiler.nativeCodeSegment()}))
        return failNativeArtifactTest("NativeArtifact_CompilerInstanceNativeRegistrationKeepsBucketsConsistent", "native code segment contains duplicates");
    if (!containsPointer(std::span{compiler.nativeCodeSegment()}, compiler.nativeTestFunctions().front()))
        return failNativeArtifactTest("NativeArtifact_CompilerInstanceNativeRegistrationKeepsBucketsConsistent", "native code segment missing test function");
    if (!containsPointer(std::span{compiler.nativeCodeSegment()}, compiler.nativeInitFunctions().front()))
        return failNativeArtifactTest("NativeArtifact_CompilerInstanceNativeRegistrationKeepsBucketsConsistent", "native code segment missing init function");
    if (!containsPointer(std::span{compiler.nativeCodeSegment()}, compiler.nativePreMainFunctions().front()))
        return failNativeArtifactTest("NativeArtifact_CompilerInstanceNativeRegistrationKeepsBucketsConsistent", "native code segment missing premain function");
    if (!containsPointer(std::span{compiler.nativeCodeSegment()}, compiler.nativeMainFunctions().front()))
        return failNativeArtifactTest("NativeArtifact_CompilerInstanceNativeRegistrationKeepsBucketsConsistent", "native code segment missing main function");
    if (!containsPointer(std::span{compiler.nativeCodeSegment()}, compiler.nativeDropFunctions().front()))
        return failNativeArtifactTest("NativeArtifact_CompilerInstanceNativeRegistrationKeepsBucketsConsistent", "native code segment missing drop function");

    const size_t          codeCount                  = compiler.nativeCodeSegment().size();
    const size_t          testCount                  = compiler.nativeTestFunctions().size();
    const size_t          initCount                  = compiler.nativeInitFunctions().size();
    const size_t          preMainCount               = compiler.nativePreMainFunctions().size();
    const size_t          mainCount                  = compiler.nativeMainFunctions().size();
    const size_t          dropCount                  = compiler.nativeDropFunctions().size();
    const size_t          globalVariableCount        = compiler.nativeGlobalVariables().size();
    const size_t          initTargetCount            = initTargets.size();
    const auto            preparedJitFunctionsBefore = compiler.jitPreparedFunctionsSnapshot();
    const size_t          preparedJitCount           = preparedJitFunctionsBefore.size();
    const size_t          preparedJitTargetCount     = std::ranges::count(preparedJitFunctionsBefore, addOneFunction);
    const uint64_t        initTargetVersion          = compiler.nativeGlobalFunctionInitTargetsVersion();
    SymbolFunction* const codeFunction               = compiler.nativeCodeSegment().front();
    SymbolFunction* const testFunction               = compiler.nativeTestFunctions().front();
    SymbolFunction* const initFunction               = compiler.nativeInitFunctions().front();
    SymbolFunction* const preMainFunction            = compiler.nativePreMainFunctions().front();
    SymbolFunction* const mainFunction               = compiler.nativeMainFunctions().front();
    SymbolFunction* const dropFunction               = compiler.nativeDropFunctions().front();

    compiler.registerNativeCodeFunction(codeFunction);
    compiler.registerNativeCompilerFunction(TokenId::CompilerFuncTest, testFunction);
    compiler.registerNativeCompilerFunction(TokenId::CompilerFuncInit, initFunction);
    compiler.registerNativeCompilerFunction(TokenId::CompilerFuncPreMain, preMainFunction);
    compiler.registerNativeCompilerFunction(TokenId::CompilerFuncMain, mainFunction);
    compiler.registerNativeCompilerFunction(TokenId::CompilerFuncDrop, dropFunction);
    compiler.registerNativeGlobalVariable(globalFunctionPtr);
    compiler.registerNativeGlobalFunctionInitTarget(addOneFunction);
    compiler.registerPreparedJitFunction(addOneFunction);
    compiler.registerPreparedJitFunction(addOneFunction);

    if (compiler.nativeCodeSegment().size() != codeCount)
        return failNativeArtifactTest("NativeArtifact_CompilerInstanceNativeRegistrationKeepsBucketsConsistent", "native code segment changed after duplicate registration");
    if (compiler.nativeTestFunctions().size() != testCount)
        return failNativeArtifactTest("NativeArtifact_CompilerInstanceNativeRegistrationKeepsBucketsConsistent", "native test functions changed after duplicate registration");
    if (compiler.nativeInitFunctions().size() != initCount)
        return failNativeArtifactTest("NativeArtifact_CompilerInstanceNativeRegistrationKeepsBucketsConsistent", "native init functions changed after duplicate registration");
    if (compiler.nativePreMainFunctions().size() != preMainCount)
        return failNativeArtifactTest("NativeArtifact_CompilerInstanceNativeRegistrationKeepsBucketsConsistent", "native premain functions changed after duplicate registration");
    if (compiler.nativeMainFunctions().size() != mainCount)
        return failNativeArtifactTest("NativeArtifact_CompilerInstanceNativeRegistrationKeepsBucketsConsistent", "native main functions changed after duplicate registration");
    if (compiler.nativeDropFunctions().size() != dropCount)
        return failNativeArtifactTest("NativeArtifact_CompilerInstanceNativeRegistrationKeepsBucketsConsistent", "native drop functions changed after duplicate registration");
    if (compiler.nativeGlobalVariables().size() != globalVariableCount)
        return failNativeArtifactTest("NativeArtifact_CompilerInstanceNativeRegistrationKeepsBucketsConsistent", "native globals changed after duplicate registration");
    if (compiler.nativeGlobalFunctionVariablesSnapshot() != functionGlobals)
        return failNativeArtifactTest("NativeArtifact_CompilerInstanceNativeRegistrationKeepsBucketsConsistent", "native function globals changed after duplicate registration");
    if (compiler.nativeGlobalFunctionInitTargetsSnapshot().size() != initTargetCount)
        return failNativeArtifactTest("NativeArtifact_CompilerInstanceNativeRegistrationKeepsBucketsConsistent", "native init targets changed after duplicate registration");
    if (compiler.nativeGlobalFunctionInitTargetsVersion() != initTargetVersion)
        return failNativeArtifactTest("NativeArtifact_CompilerInstanceNativeRegistrationKeepsBucketsConsistent", "native init target version changed after duplicate registration");

    const auto jitPreparedFunctions = compiler.jitPreparedFunctionsSnapshot();
    if (jitPreparedFunctions.size() != preparedJitCount + (preparedJitTargetCount ? 0u : 1u))
        return failNativeArtifactTest("NativeArtifact_CompilerInstanceNativeRegistrationKeepsBucketsConsistent", "prepared JIT function set grew after duplicate registration");
    if (std::ranges::count(jitPreparedFunctions, addOneFunction) != 1)
        return failNativeArtifactTest("NativeArtifact_CompilerInstanceNativeRegistrationKeepsBucketsConsistent", "prepared jit function target duplicated");

    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(NativeArtifact_ExecutablePrunesUnreachableGeneratedFunctions)
{
    static constexpr std::string_view SOURCE     = R"(#global private

alias ValueFn = func()->u32

struct Holder
{
    text: string = ""
}

#[Swag.NoInline]
func directlyUsed()->u32
{
    Swag.print("direct call")
    return 11
}

#[Swag.NoInline]
func staticallyReferenced()->u32 => 17

var GValueFn: ValueFn = ref staticallyReferenced
var GHolder:  Holder

#main
{
    let value = directlyUsed()
    Swag.print(value)
    Swag.assert(value == 11)
    Swag.assert(GValueFn() == 17)
    Swag.assert(GHolder.text.count == 0)
}
)";
    const fs::path                    sourcePath = Unittest::makeTestSourcePath("NativeArtifact", "ExecutablePrunesUnreachableGeneratedFunctions");

    CommandLine cmdLine = makeStandaloneNativeArtifactCmdLine("executable_prunes_unreachable_generated_functions", Runtime::BuildCfgBackendKind::Executable);
    cmdLine.directories.clear();
    cmdLine.files.insert(sourcePath);
    CommandLineParser::refreshBuildCfg(cmdLine);

    const uint64_t   errorsBefore = Stats::getNumErrors();
    CompilerInstance compiler(ctx.global(), cmdLine);
    Unittest::registerTestSource(compiler, sourcePath, SOURCE);
    Command::sema(compiler);
    if (Stats::getNumErrors() != errorsBefore)
        return failNativeArtifactTest("NativeArtifact_ExecutablePrunesUnreachableGeneratedFunctions", "errors after sema");

    const TaskContext compilerCtx(compiler);
    const auto        isHolderEquality = [&](const SymbolFunction* function) {
        return function && function->getFullScopedName(compilerCtx).view().ends_with("Holder.opEquals");
    };
    if (!std::ranges::any_of(compiler.nativeCodeSegment(), isHolderEquality))
        return failNativeArtifactTest("NativeArtifact_ExecutablePrunesUnreachableGeneratedFunctions", "generated equality is absent before artifact pruning");

    NativeBackendBuilder nativeBuilder(compiler, false);
    if (nativeBuilder.prepare() != Result::Continue)
        return failNativeArtifactTest("NativeArtifact_ExecutablePrunesUnreachableGeneratedFunctions", "native builder cannot prepare the artifact");

    const auto hasPreparedFunction = [&](const std::string_view name) {
        return std::ranges::any_of(nativeBuilder.functionInfos, [&](const NativeFunctionInfo& info) {
            return info.symbol && info.symbol->name(compilerCtx) == name;
        });
    };

    if (!hasPreparedFunction("directlyUsed"))
        return failNativeArtifactTest("NativeArtifact_ExecutablePrunesUnreachableGeneratedFunctions", "direct call target was pruned");
    if (!hasPreparedFunction("staticallyReferenced"))
        return failNativeArtifactTest("NativeArtifact_ExecutablePrunesUnreachableGeneratedFunctions", "static function value target was pruned");
    if (std::ranges::any_of(nativeBuilder.functionInfos, [&](const NativeFunctionInfo& info) { return isHolderEquality(info.symbol); }))
        return failNativeArtifactTest("NativeArtifact_ExecutablePrunesUnreachableGeneratedFunctions", "unreachable generated equality was retained");
}
SWC_TEST_END()

// A library lowers what it exports and what that reaches; an operator a struct is given whether or
// not anything compares it, and a function nothing calls, are left out like in an executable.
SWC_TEST_BEGIN(NativeArtifact_LibraryPrunesUnexportedUnreachableFunctions)
{
    static constexpr std::string_view SOURCE     = R"(#global public

internal struct InternalHolder
{
    text: string = ""
}

struct ExportedHolder
{
    text: string = ""
}

struct GenericHolder!{T}
{
    text: string = ""
    value: T
}

#[Swag.NoInline]
func equalSmall(left, right: *const GenericHolder!{s32})->bool => deref left == deref right

#[Swag.NoInline]
func equalLarge(left, right: *const GenericHolder!{u64})->bool => deref left == deref right

#[Swag.NoInline]
internal func reachedFromExport()->u32 => 11

#[Swag.NoInline]
internal func neverReached()->u32 => 13

#[Swag.NoInline]
func exported()->u32 => reachedFromExport()
)";
    static constexpr const char*      TEST_NAME  = "NativeArtifact_LibraryPrunesUnexportedUnreachableFunctions";
    const fs::path                    sourcePath = Unittest::makeTestSourcePath("NativeArtifact", "LibraryPrunesUnexportedUnreachableFunctions");

    CommandLine cmdLine = makeStandaloneNativeArtifactCmdLine("library_prunes_unexported_unreachable_functions", Runtime::BuildCfgBackendKind::StaticLibrary);
    cmdLine.targetOs    = hostTargetOs();
    cmdLine.directories.clear();
    cmdLine.files.insert(sourcePath);
    CommandLineParser::refreshBuildCfg(cmdLine);

    const uint64_t   errorsBefore = Stats::getNumErrors();
    CompilerInstance compiler(ctx.global(), cmdLine);
    Unittest::registerTestSource(compiler, sourcePath, SOURCE);
    Command::sema(compiler);
    if (Stats::getNumErrors() != errorsBefore)
        return failNativeArtifactTest(TEST_NAME, "errors after sema");

    const TaskContext compilerCtx(compiler);
    const auto        hasCompleted = [&](const std::string_view name) {
        return std::ranges::any_of(compiler.nativeCodeSegment(), [&](const SymbolFunction* function) {
            return function && function->getFullScopedName(compilerCtx).view().ends_with(name);
        });
    };
    if (!hasCompleted("InternalHolder.opEquals") || !hasCompleted("ExportedHolder.opEquals") || !hasCompleted("neverReached"))
        return failNativeArtifactTest(TEST_NAME, "unreachable functions are absent before library pruning");

    NativeBackendBuilder nativeBuilder(compiler, false);
    if (nativeBuilder.prepare() != Result::Continue)
        return failNativeArtifactTest(TEST_NAME, "native builder cannot prepare the library");

    const auto hasPrepared = [&](const std::string_view name) {
        return std::ranges::any_of(nativeBuilder.functionInfos, [&](const NativeFunctionInfo& info) {
            return info.symbol && info.symbol->getFullScopedName(compilerCtx).view().ends_with(name);
        });
    };

    if (!hasPrepared("exported"))
        return failNativeArtifactTest(TEST_NAME, "exported function was pruned");
    if (!hasPrepared("reachedFromExport"))
        return failNativeArtifactTest(TEST_NAME, "function reached from an export was pruned");
    if (hasPrepared("neverReached"))
        return failNativeArtifactTest(TEST_NAME, "unreachable internal function was retained");
    if (hasPrepared("InternalHolder.opEquals"))
        return failNativeArtifactTest(TEST_NAME, "unreachable generated equality was retained");
    // An importer generates its own member-wise equality from the published struct.
    if (hasPrepared("ExportedHolder.opEquals"))
        return failNativeArtifactTest(TEST_NAME, "generated equality of a public struct was exported");
    if (!hasPrepared("equalSmall") || !hasPrepared("equalLarge"))
        return failNativeArtifactTest(TEST_NAME, "generic equality consumers were pruned");
    for (const NativeFunctionInfo& info : nativeBuilder.functionInfos)
    {
        if (info.exported && info.symbol && info.symbol->specOpKind() == SpecOpKind::OpEquals)
            return failNativeArtifactTest(TEST_NAME, "generated equality of a generic instance was exported");
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(NativeArtifact_ExecutableClosesAlternatingDependencies)
{
    static constexpr std::string_view SOURCE     = R"(#global public

#[Swag.NoInline]
func leaf()->s32 => 23

#[Swag.NoInline]
func secondTarget()->s32 => 23

#[Swag.NoInline]
func secondCaller()->s32 => 23

#[Swag.NoInline]
func firstTarget()->s32 => 23

#[Swag.NoInline]
func firstCaller()->s32 => 23

#[Swag.NoInline]
func neverCalled()->s32 => 99

#main {}
)";
    static constexpr const char*      TEST_NAME  = "NativeArtifact_ExecutableClosesAlternatingDependencies";
    const fs::path                    sourcePath = Unittest::makeTestSourcePath("NativeArtifact", "ExecutableClosesAlternatingDependencies");

    CommandLine cmdLine = makeStandaloneNativeArtifactCmdLine("executable_closes_alternating_dependencies", Runtime::BuildCfgBackendKind::Executable);
    cmdLine.directories.clear();
    cmdLine.files.insert(sourcePath);
    CommandLineParser::refreshBuildCfg(cmdLine);

    const uint64_t   errorsBefore = Stats::getNumErrors();
    CompilerInstance compiler(ctx.global(), cmdLine);
    Unittest::registerTestSource(compiler, sourcePath, SOURCE);
    Command::sema(compiler);
    if (Stats::getNumErrors() != errorsBefore)
        return failNativeArtifactTest(TEST_NAME, "errors after sema");

    TaskContext                               compilerCtx(compiler);
    constexpr std::array                      names           = {"firstCaller", "firstTarget", "secondCaller", "secondTarget", "leaf", "neverCalled"};
    std::array<SymbolFunction*, names.size()> functions       = {};
    const SymbolNamespace*                    moduleNamespace = nullptr;
    for (const SourceFile* file : compiler.files())
    {
        if (file && file->path() == sourcePath)
        {
            moduleNamespace = file->moduleNamespace();
            break;
        }
    }
    if (!moduleNamespace)
        return failNativeArtifactTest(TEST_NAME, "source module namespace is missing");

    for (size_t idx = 0; idx < names.size(); ++idx)
    {
        const IdentifierRef idRef  = compilerCtx.idMgr().addIdentifier(names[idx]);
        const Symbol*       symbol = moduleNamespace->findFirstSymbol(idRef, true);
        if (symbol)
            functions[idx] = const_cast<SymbolFunction*>(symbol->safeCast<SymbolFunction>());
        if (!functions[idx])
            return failNativeArtifactTest(TEST_NAME, std::format("source function '{}' is missing before artifact pruning", names[idx]).c_str());
    }

    // Install an already lowered graph so the test exercises artifact reachability directly.
    // These non-const symbols belong to this fixture; no code generation job can mutate them.
    for (SymbolFunction* function : functions)
    {
        auto& code = const_cast<MachineCode&>(function->loweredCode());
        code       = {};
        code.bytes.pushBack(std::byte{0xC3});
    }
    functions[1]->addCallDependency(functions[2]);
    functions[3]->addCallDependency(functions[4]);
    for (const size_t ownerIdx : {1u, 3u})
    {
        auto& code = const_cast<MachineCode&>(functions[ownerIdx]->loweredCode());
        code.bytes = ByteArray{std::byte{0xE8}, std::byte{}, std::byte{}, std::byte{}, std::byte{}, std::byte{0xC3}};
        code.codeRelocations.push_back({.kind = MicroRelocation::Kind::LocalFunctionAddress, .form = MicroRelocation::Form::Relative32, .codeOffset = 1, .relativeEndOffset = 5, .targetSymbol = functions[ownerIdx + 1]});
    }

    DataSegment& constantSegment = compiler.cstMgr().shardDataSegment(0);
    for (const size_t ownerIdx : {0u, 2u})
    {
        const auto [tableOffset, tableStorage] = constantSegment.reserve<std::array<uint64_t, 2>>();
        *tableStorage                          = {};
        constantSegment.addFunctionRelocation(tableOffset, functions[ownerIdx + 1]);
        constantSegment.addFunctionRelocation(tableOffset + sizeof(uint64_t), functions[ownerIdx + 1]);

        ConstantValue value = ConstantValue::makeValuePointer(compilerCtx, compiler.typeMgr().typeVoid(), reinterpret_cast<uint64_t>(tableStorage), TypeInfoFlagsE::Const);
        value.setDataSegmentRef({.shardIndex = 0, .offset = tableOffset});
        const ConstantRef constantRef                                = compiler.cstMgr().addConstant(compilerCtx, value);
        const_cast<MachineCode&>(functions[ownerIdx]->loweredCode()) = makeConstantAddressCode(constantRef, tableStorage);
    }

    // Both writable-data relocations remain independent roots before the final deduplication.
    DataSegment& globalSegment             = compiler.globalInitSegment();
    const auto [rootsOffset, rootsStorage] = globalSegment.reserve<std::array<uint64_t, 2>>();
    *rootsStorage                          = {};
    globalSegment.addFunctionRelocation(rootsOffset, functions[0]);
    globalSegment.addFunctionRelocation(rootsOffset + sizeof(uint64_t), functions[0]);

    const auto globalRelocations = compiler.globalInitSegment().copyRelocations();
    const auto rootCount         = std::ranges::count_if(globalRelocations, [&](const DataSegmentRelocation& relocation) {
        return relocation.kind == DataSegmentRelocationKind::FunctionSymbol && relocation.targetSymbol == functions[0];
    });
    const auto functionTargets   = compiler.globalInitSegment().copyFunctionRelocationTargets();
    if (rootCount != 2)
        return failNativeArtifactTest(TEST_NAME, "global initializers need two function relocations to the shared root");
    if (functionTargets.size() != 2 || functionTargets[0] != functions[0] || functionTargets[1] != functions[0])
        return failNativeArtifactTest(TEST_NAME, "function relocation targets must preserve their relocation order");

    const auto dataTargets     = compiler.globalInitSegment().copyDataSegmentRelocationTargets();
    size_t     dataTargetIndex = 0;
    for (const DataSegmentRelocation& relocation : globalRelocations)
    {
        if (relocation.kind != DataSegmentRelocationKind::DataSegmentOffset || relocation.targetShardIndex == INVALID_REF)
            continue;
        if (dataTargetIndex >= dataTargets.size() || dataTargets[dataTargetIndex].shardIndex != relocation.targetShardIndex || dataTargets[dataTargetIndex].offset != relocation.targetOffset)
            return failNativeArtifactTest(TEST_NAME, "data segment relocation targets must preserve their relocation order");
        ++dataTargetIndex;
    }
    if (dataTargetIndex != dataTargets.size())
        return failNativeArtifactTest(TEST_NAME, "data segment relocation targets must match the source relocations");

    for (SymbolFunction* function : functions)
    {
        function->setSemaCompleted(compilerCtx);
        function->setCodeGenCompleted(compilerCtx);
        compiler.registerNativeCodeFunction(function);
        if (std::ranges::find(compiler.nativeCodeSegment(), function) == compiler.nativeCodeSegment().end())
            return failNativeArtifactTest(TEST_NAME, std::format("source function '{}' is missing from the native code segment", function->name(compilerCtx)).c_str());
    }

    NativeBackendBuilder nativeBuilder(compiler, false);
    if (nativeBuilder.prepare() != Result::Continue)
        return failNativeArtifactTest(TEST_NAME, "native builder cannot prepare the artifact");
    if (functions.back()->loweredCode().bytes.empty())
        return failNativeArtifactTest(TEST_NAME, "unreachable function has no lowered code before artifact pruning");

    for (size_t idx = 0; idx < functions.size(); ++idx)
    {
        const auto count = std::ranges::count_if(nativeBuilder.functionInfos, [&](const NativeFunctionInfo& info) { return info.symbol == functions[idx]; });
        if (count != (idx + 1 == functions.size() ? 0 : 1))
            return failNativeArtifactTest(TEST_NAME, "prepared functions do not preserve reachability and uniqueness");
    }

    // The fixture needs two separate constant passes separated by direct-call discovery.
    // Reject a lowered shortcut that would let the test pass without traversing that graph.
    for (size_t idx = 0; idx < 5; ++idx)
    {
        SmallVector<SymbolFunction*> dependencies;
        functions[idx]->appendCallDependencies(dependencies);
        for (size_t targetIdx = 0; targetIdx < functions.size(); ++targetIdx)
        {
            const bool hasDependency   = std::ranges::find(dependencies, functions[targetIdx]) != dependencies.end();
            const bool needsDependency = (idx == 1 && targetIdx == 2) || (idx == 3 && targetIdx == 4);
            if (hasDependency != needsDependency)
                return failNativeArtifactTest(TEST_NAME, "direct calls do not preserve the alternating dependency chain");
        }
    }

    for (const size_t ownerIdx : {0u, 2u})
    {
        bool hasFunctionTable = false;
        for (const MicroRelocation& relocation : functions[ownerIdx]->loweredCode().codeRelocations)
        {
            if (relocation.kind != MicroRelocation::Kind::ConstantAddress)
                continue;

            DataSegmentRef sourceRef;
            if (!nativeBuilder.tryResolveConstantSourceRef(sourceRef, relocation))
                continue;

            const DataSegment&    segment = compiler.cstMgr().shardDataSegment(sourceRef.shardIndex);
            DataSegmentAllocation allocation;
            if (!segment.findAllocation(allocation, sourceRef.offset))
                continue;

            std::vector<DataSegmentRelocation> tableRelocations;
            segment.copyRelocations(tableRelocations, allocation.offset, allocation.size);
            const bool hasOnlyTargets = std::ranges::all_of(tableRelocations, [&](const DataSegmentRelocation& tableRelocation) {
                return tableRelocation.kind == DataSegmentRelocationKind::FunctionSymbol && tableRelocation.targetSymbol == functions[ownerIdx + 1];
            });
            if (tableRelocations.size() == 2 && hasOnlyTargets)
            {
                hasFunctionTable = true;
                break;
            }
        }
        if (!hasFunctionTable)
            return failNativeArtifactTest(TEST_NAME, "constant table is missing its two function relocations");
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(NativeArtifact_SilentSpecOpProbeDoesNotDropStructCopyTests)
{
    static constexpr std::string_view SOURCE     = R"(struct Buffer
{
    value: u32
}
impl Buffer
{
    mtd opSet(text: string)
    {
        .value = cast(u32, text.count)
    }
}
#test
{
    var value: Buffer
    value = "abc"
    Swag.require(value.value == 3)
}
#test
{
    var src: Buffer
    src = "wxyz"
    var dst: Buffer
    dst = src
    Swag.require(dst.value == 4)
}
)";
    const fs::path                    sourcePath = Unittest::makeTestSourcePath("NativeArtifact", "SilentSpecOpProbeDoesNotDropStructCopyTests");

    CommandLine cmdLine;
    cmdLine.command     = CommandKind::Test;
    cmdLine.buildCfg    = "devmode";
    cmdLine.backendKind = Runtime::BuildCfgBackendKind::Executable;
    cmdLine.name        = "silent_spec_op_probe";
    cmdLine.files.insert(sourcePath);
    CommandLineParser::refreshBuildCfg(cmdLine);

    const uint64_t   errorsBefore = Stats::getNumErrors();
    CompilerInstance compiler(ctx.global(), cmdLine);
    Unittest::registerTestSource(compiler, sourcePath, SOURCE);
    Command::sema(compiler);
    if (Stats::getNumErrors() != errorsBefore)
        return Result::Error;

    if (compiler.nativeTestFunctions().size() != 2)
        return Result::Error;

    NativeBackendBuilder nativeBuilder(compiler, false);
    if (nativeBuilder.prepare() != Result::Continue)
        return Result::Error;
    if (Stats::getNumErrors() != errorsBefore)
        return Result::Error;
    if (nativeBuilder.testFunctions.size() != 2)
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(NativeArtifact_TestFileFilterKeepsReusableArtifactAndSelectsAtRunTime)
{
    static constexpr std::string_view SOURCE     = R"(#test { Swag.require(true) }
)";
    const fs::path                    firstPath  = Unittest::makeTestSourcePath("NativeArtifact", "TestFileFilterFirst");
    const fs::path                    secondPath = Unittest::makeTestSourcePath("NativeArtifact", "TestFileFilterSecond");
    const fs::path                    thirdPath  = Unittest::makeTestSourcePath("NativeArtifact", "TestFileFilterThird");

    CommandLine cmdLine;
    cmdLine.command          = CommandKind::Test;
    cmdLine.buildCfg         = "devmode";
    cmdLine.backendKind      = Runtime::BuildCfgBackendKind::Executable;
    cmdLine.name             = "test_file_filter";
    cmdLine.sourceDrivenTest = true;
    cmdLine.files.insert(firstPath);
    cmdLine.files.insert(secondPath);
    cmdLine.files.insert(thirdPath);
    cmdLine.testFileFilter.insert("TestFileFilterFirst.swg");
    cmdLine.testFileFilter.insert("NativeArtifact.TestFileFilterThird");
    CommandLineParser::refreshBuildCfg(cmdLine);

    const uint64_t   errorsBefore = Stats::getNumErrors();
    CompilerInstance compiler(ctx.global(), cmdLine);
    Unittest::registerTestSource(compiler, firstPath, SOURCE);
    Unittest::registerTestSource(compiler, secondPath, SOURCE);
    Unittest::registerTestSource(compiler, thirdPath, SOURCE);
    Command::sema(compiler);
    if (Stats::getNumErrors() != errorsBefore)
        return failNativeArtifactTest("NativeArtifact_TestFileFilterKeepsReusableArtifactAndSelectsAtRunTime", "errors after sema");
    if (compiler.nativeTestFunctions().size() != 3)
        return failNativeArtifactTest("NativeArtifact_TestFileFilterKeepsReusableArtifactAndSelectsAtRunTime", "the reusable artifact does not keep all tests");
    if (artifactModeSuffix(cmdLine) != ".test")
        return failNativeArtifactTest("NativeArtifact_TestFileFilterKeepsReusableArtifactAndSelectsAtRunTime", "the file filter changes the artifact name");

    bool   foundFirst    = false;
    bool   foundThird    = false;
    size_t selectedCount = 0;
    for (const SymbolFunction* function : compiler.nativeTestFunctions())
    {
        const SourceFile* sourceFile = compiler.ownerSourceFile(function->srcViewRef());
        if (!sourceFile)
            sourceFile = compiler.sourceViewFile(*function);
        if (!sourceFile)
            return failNativeArtifactTest("NativeArtifact_TestFileFilterKeepsReusableArtifactAndSelectsAtRunTime", "test has no source file");

        if (compiler.matchesTestFilter(*function))
        {
            selectedCount++;
            foundFirst |= sourceFile->path() == firstPath;
            foundThird |= sourceFile->path() == thirdPath;
        }
    }

    if (selectedCount != 2 || !foundFirst || !foundThird)
        return failNativeArtifactTest("NativeArtifact_TestFileFilterKeepsReusableArtifactAndSelectsAtRunTime", "runtime selection does not match the requested source files");

    const std::vector<Utf8> runArgs        = effectiveGeneratedArtifactRunArgs(cmdLine);
    const size_t            filterArgCount = std::ranges::count_if(runArgs, [](const Utf8& arg) {
        return arg.view().starts_with("swag.test-file=");
    });
    if (filterArgCount != 2)
        return failNativeArtifactTest("NativeArtifact_TestFileFilterKeepsReusableArtifactAndSelectsAtRunTime", "runtime file filters are missing from the artifact arguments");
}
SWC_TEST_END()

SWC_TEST_BEGIN(NativeArtifact_TestTagFilterKeepsReusableArtifactAndSelectsAtRunTime)
{
    static constexpr std::string_view GOLDEN_SOURCE      = R"(#[Swag.TestTag("golden")]
#test { Swag.require(true) }
)";
    static constexpr std::string_view SLOW_SOURCE        = R"(#[Swag.TestTag("slow")]
#test { Swag.require(true) }
)";
    static constexpr std::string_view PLAIN_SOURCE       = R"(#test { Swag.require(true) }
)";
    static constexpr std::string_view INTEGRATION_SOURCE = R"(#[Swag.TestTag("integration.renderer.opengl")]
#test { Swag.require(true) }
)";
    const fs::path                    goldenPath         = Unittest::makeTestSourcePath("NativeArtifact", "TestTagFilterGolden");
    const fs::path                    slowPath           = Unittest::makeTestSourcePath("NativeArtifact", "TestTagFilterSlow");
    const fs::path                    plainPath          = Unittest::makeTestSourcePath("NativeArtifact", "TestTagFilterPlain");
    const fs::path                    integrationPath    = Unittest::makeTestSourcePath("NativeArtifact", "TestTagFilterIntegration");

    CommandLine cmdLine;
    cmdLine.command          = CommandKind::Test;
    cmdLine.buildCfg         = "devmode";
    cmdLine.backendKind      = Runtime::BuildCfgBackendKind::Executable;
    cmdLine.name             = "test_tag_filter";
    cmdLine.sourceDrivenTest = true;
    cmdLine.files.insert(goldenPath);
    cmdLine.files.insert(slowPath);
    cmdLine.files.insert(plainPath);
    cmdLine.files.insert(integrationPath);
    cmdLine.testTagFilter.insert("golden");
    CommandLineParser::refreshBuildCfg(cmdLine);

    const uint64_t   errorsBefore = Stats::getNumErrors();
    CompilerInstance compiler(ctx.global(), cmdLine);
    Unittest::registerTestSource(compiler, goldenPath, GOLDEN_SOURCE);
    Unittest::registerTestSource(compiler, slowPath, SLOW_SOURCE);
    Unittest::registerTestSource(compiler, plainPath, PLAIN_SOURCE);
    Unittest::registerTestSource(compiler, integrationPath, INTEGRATION_SOURCE);
    Command::sema(compiler);
    if (Stats::getNumErrors() != errorsBefore)
        return failNativeArtifactTest("NativeArtifact_TestTagFilterKeepsReusableArtifactAndSelectsAtRunTime", "errors after sema");
    if (compiler.nativeTestFunctions().size() != 4)
        return failNativeArtifactTest("NativeArtifact_TestTagFilterKeepsReusableArtifactAndSelectsAtRunTime", "the reusable artifact does not keep all tests");
    if (artifactModeSuffix(cmdLine) != ".test")
        return failNativeArtifactTest("NativeArtifact_TestTagFilterKeepsReusableArtifactAndSelectsAtRunTime", "the tag filter changes the artifact name");

    size_t selectedCount = 0;
    for (const SymbolFunction* function : compiler.nativeTestFunctions())
    {
        if (!compiler.matchesTestFilter(*function))
            continue;
        selectedCount++;
        if (compiler.testTag(*function) != "golden")
            return failNativeArtifactTest("NativeArtifact_TestTagFilterKeepsReusableArtifactAndSelectsAtRunTime", "the selected test does not carry the requested tag");
    }

    if (selectedCount != 1)
        return failNativeArtifactTest("NativeArtifact_TestTagFilterKeepsReusableArtifactAndSelectsAtRunTime", "runtime selection does not match the requested tag");

    cmdLine.testTagFilter.insert("slow");
    selectedCount = std::ranges::count_if(compiler.nativeTestFunctions(), [&compiler](const SymbolFunction* function) {
        return function && compiler.matchesTestFilter(*function);
    });
    if (selectedCount != 2)
        return failNativeArtifactTest("NativeArtifact_TestTagFilterKeepsReusableArtifactAndSelectsAtRunTime", "repeated tag filters do not form a union");

    cmdLine.testFileFilter.insert("TestTagFilterSlow");
    selectedCount = std::ranges::count_if(compiler.nativeTestFunctions(), [&compiler](const SymbolFunction* function) {
        return function && compiler.matchesTestFilter(*function);
    });
    if (selectedCount != 1)
        return failNativeArtifactTest("NativeArtifact_TestTagFilterKeepsReusableArtifactAndSelectsAtRunTime", "file and tag filters do not form an intersection");

    cmdLine.testFileFilter.clear();
    cmdLine.testTagFilter.clear();
    selectedCount = std::ranges::count_if(compiler.nativeTestFunctions(), [&compiler](const SymbolFunction* function) {
        return function && compiler.matchesTestFilter(*function);
    });
    if (selectedCount != 3)
        return failNativeArtifactTest("NativeArtifact_TestTagFilterKeepsReusableArtifactAndSelectsAtRunTime", "the default campaign selected an integration test");

    cmdLine.testTagFilter.insert("!golden");
    selectedCount = std::ranges::count_if(compiler.nativeTestFunctions(), [&compiler](const SymbolFunction* function) {
        return function && compiler.matchesTestFilter(*function);
    });
    if (selectedCount != 2)
        return failNativeArtifactTest("NativeArtifact_TestTagFilterKeepsReusableArtifactAndSelectsAtRunTime", "exclusion did not preserve ordinary tests or admitted integration tests");
    cmdLine.testTagFilter.insert("golden");
    cmdLine.testTagFilter.insert("slow");
    selectedCount = std::ranges::count_if(compiler.nativeTestFunctions(), [&compiler](const SymbolFunction* function) {
        return function && compiler.matchesTestFilter(*function);
    });
    if (selectedCount != 1)
        return failNativeArtifactTest("NativeArtifact_TestTagFilterKeepsReusableArtifactAndSelectsAtRunTime", "exclusion did not take precedence over inclusion");
    cmdLine.testTagFilter.clear();

    cmdLine.testTagFilter.insert("integration.renderer.opengl");
    selectedCount = std::ranges::count_if(compiler.nativeTestFunctions(), [&compiler](const SymbolFunction* function) {
        return function && compiler.matchesTestFilter(*function);
    });
    if (selectedCount != 1)
        return failNativeArtifactTest("NativeArtifact_TestTagFilterKeepsReusableArtifactAndSelectsAtRunTime", "the explicit integration tag did not select its test");

    const std::vector<Utf8> runArgs        = effectiveGeneratedArtifactRunArgs(cmdLine);
    const size_t            filterArgCount = std::ranges::count_if(runArgs, [](const Utf8& arg) {
        return arg.view().starts_with("swag.test-tag=");
    });
    if (filterArgCount != 1)
        return failNativeArtifactTest("NativeArtifact_TestTagFilterKeepsReusableArtifactAndSelectsAtRunTime", "runtime tag filters are missing from the artifact arguments");
}
SWC_TEST_END()

SWC_TEST_BEGIN(NativeArtifact_ConcurrentCompilerInputsKeepEveryDependency)
{
    CommandLine                          cmdLine;
    CompilerInstance                     compiler(ctx.global(), cmdLine);
    constexpr uint32_t                   NUM_WORKERS = 6;
    constexpr uint32_t                   NUM_FILES   = 2048;
    std::barrier                         rendezvous(NUM_WORKERS);
    std::array<std::thread, NUM_WORKERS> writers;
    for (uint32_t worker = 0; worker < NUM_WORKERS; worker++)
    {
        writers[worker] = std::thread([&, worker] {
            rendezvous.arrive_and_wait();
            for (uint32_t index = 0; index < NUM_FILES; index++)
            {
                compiler.registerCompilerInputFile(fs::path("includes") / std::format("shared-{}.bin", index));
                compiler.registerCompilerInputFile(fs::path("includes") / std::format("worker-{}-{}.bin", worker, index));
                (void) compiler.registerModuleSetupLoad(fs::path("loads") / std::format("shared-{}.swg", index));
                (void) compiler.registerModuleSetupLoad(fs::path("loads") / std::format("worker-{}-{}.swg", worker, index));
                if (index % 64 == 0)
                {
                    (void) compiler.registerModuleSetupImport(std::format("shared{}", index), "", "");
                    (void) compiler.registerModuleSetupImport(std::format("worker{}module{}", worker, index), "", "");
                }
                if (index % 128 == 0)
                {
                    (void) compiler.compilerInputFiles();
                    (void) compiler.moduleSetupLoadedFiles();
                    (void) compiler.moduleSetupImports();
                }
            }
        });
    }
    for (auto& writer : writers)
        writer.join();

    compiler.registerCompilerInputFile({});
    const auto inputs  = compiler.compilerInputFiles();
    const auto loads   = compiler.moduleSetupLoadedFiles();
    const auto imports = compiler.moduleSetupImports();
    if (loads.size() != NUM_FILES * (NUM_WORKERS + 1) || imports.size() != (NUM_FILES / 64) * (NUM_WORKERS + 1))
        return Result::Error;
    std::set<std::string> importNames;
    for (const auto& import : imports)
        importNames.emplace(import.moduleName.view());
    if (inputs.size() != NUM_FILES * (NUM_WORKERS + 1))
        return Result::Error;
    for (uint32_t index = 0; index < NUM_FILES; index++)
    {
        if (!inputs.contains(FileSystem::normalizePath(fs::path("includes") / std::format("shared-{}.bin", index))))
            return Result::Error;
        if (!loads.contains(FileSystem::normalizePath(fs::path("loads") / std::format("shared-{}.swg", index))))
            return Result::Error;
        if (index % 64 == 0 && !importNames.contains(std::format("shared{}", index)))
            return Result::Error;
        for (uint32_t worker = 0; worker < NUM_WORKERS; worker++)
        {
            if (!loads.contains(FileSystem::normalizePath(fs::path("loads") / std::format("worker-{}-{}.swg", worker, index))))
                return Result::Error;
            if (index % 64 == 0 && !importNames.contains(std::format("worker{}module{}", worker, index)))
                return Result::Error;
            if (!inputs.contains(FileSystem::normalizePath(fs::path("includes") / std::format("worker-{}-{}.bin", worker, index))))
                return Result::Error;
        }
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(SymbolTable_DeduplicatesNamesAndOwnsSerializedStrings)
{
    constexpr std::string_view        name    = "Module.FunctionLongerThanSmallStringStorage";
    constexpr std::string_view        file    = "C:/symbol/table/test_source.swg";
    std::array<SymbolTable::Entry, 3> entries = {
        SymbolTable::Entry{.symbolName = "first", .name = name, .file = file, .line = 7, .size = 11},
        SymbolTable::Entry{.symbolName = "second", .file = file, .line = 9, .size = 22},
        SymbolTable::Entry{.symbolName = "third", .name = name, .line = 13, .size = 33},
    };
    ByteArray                            bytes;
    std::vector<SymbolTable::Relocation> relocations;
    SymbolTable::build(bytes, relocations, entries);
    ByteArray imageBytes;
    SymbolTable::build(imageBytes, entries);
    if (!std::ranges::equal(bytes.span(), imageBytes.span()))
        return Result::Error;

    constexpr uint32_t stringsBase = SymbolTable::HEADER_SIZE + 3 * SymbolTable::ENTRY_SIZE;
    const uint32_t     fileOffset  = stringsBase + static_cast<uint32_t>(name.size()) + 1;
    if (bytes.size() != fileOffset + file.size() + 1 || relocations.size() != entries.size() ||
        bytes.readLe32(0) != SymbolTable::MAGIC || bytes.readLe32(4) != SymbolTable::VERSION_PLAIN ||
        bytes.readLe32(8) != 3 || bytes.readLe32(12) != stringsBase)
        return Result::Error;
    if (bytes.readLe32(24) != stringsBase || bytes.readLe32(28) != fileOffset ||
        bytes.readLe32(44) != 0 || bytes.readLe32(48) != fileOffset ||
        bytes.readLe32(64) != stringsBase || bytes.readLe32(68) != 0)
        return Result::Error;

    // The finished table and relocations own all data needed to read it back.
    for (auto& entry : entries)
        entry = {};
    std::vector<SymbolTable::Entry> restored;
    if (!SymbolTable::read(restored, bytes.span(), relocations) || restored.size() != 3)
        return Result::Error;
    if (restored[0].symbolName != "first" || restored[0].name != name || restored[0].file != file || restored[0].line != 7 || restored[0].size != 11 ||
        restored[1].symbolName != "second" || !restored[1].name.empty() || restored[1].file != file || restored[1].line != 9 || restored[1].size != 22 ||
        restored[2].symbolName != "third" || restored[2].name != name || !restored[2].file.empty() || restored[2].line != 13 || restored[2].size != 33)
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SymbolTable_PacksRepeatedPrefixesAcrossWindowBoundaries)
{
    // Interleaved viewers put more than two competing names in each prefix
    // chain. The names alone span two LZ4 windows.
    constexpr uint32_t              count = 4096;
    std::vector<SymbolTable::Entry> entries(count);
    for (uint32_t i = 0; i < count; ++i)
    {
        entries[i].name = Utf8(std::format("Module.Viewer{}.openDocument{}", i % 32, i));
        entries[i].size = 16;
        entries[i].line = i + 1;
    }
    ByteArray table;
    SymbolTable::buildImage(table, entries);
    for (uint32_t i = 0; i < count; ++i)
        table.writeLe32(SymbolTable::HEADER_SIZE + i * SymbolTable::ENTRY_SIZE, i * 16);

    const ByteArray packed = SymbolTable::packRuntimeSymbols(table);
    // The two-position search alone needs 25,288 bytes for this table.
    if (packed.size() <= SymbolTable::COMPACT_HEADER_SIZE || packed.size() >= 24 * 1024 ||
        packed.readLe32(0) != SymbolTable::MAGIC || packed.readLe32(4) != SymbolTable::VERSION_COMPACT_LZ4 ||
        packed.readLe32(8) != table.size() || packed.readLe32(12) != packed.size() - SymbolTable::COMPACT_HEADER_SIZE ||
        packed.readLe32(20) != count)
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(SymbolTable_ImageKeepsSourcePathsTogether)
{
    const std::array<SymbolTable::Entry, 3> entries = {
        SymbolTable::Entry{.symbolName = "one", .name = "First", .file = "C:/source/zeta.swg", .line = 7, .size = 11},
        SymbolTable::Entry{.symbolName = "two", .name = "Second", .file = "C:/source/alpha.swg", .line = 9, .size = 22},
        SymbolTable::Entry{.symbolName = "three", .name = "Third", .file = "C:/source/zeta.swg", .line = 13, .size = 33},
    };
    ByteArray                            object;
    std::vector<SymbolTable::Relocation> relocations;
    SymbolTable::build(object, relocations, entries);
    ByteArray image;
    SymbolTable::buildImage(image, entries);
    if (image.size() != object.size() || image.readLe32(48) >= image.readLe32(28) || image.readLe32(68) != image.readLe32(28))
        return Result::Error;

    std::vector<SymbolTable::Entry> restored;
    if (!SymbolTable::read(restored, image.span(), relocations) || restored.size() != entries.size())
        return Result::Error;
    for (size_t index = 0; index < entries.size(); ++index)
    {
        const SymbolTable::Entry& expected = entries[index];
        const SymbolTable::Entry& actual   = restored[index];
        if (actual.symbolName != expected.symbolName || actual.name != expected.name || actual.file != expected.file ||
            actual.line != expected.line || actual.size != expected.size)
            return Result::Error;
    }
}
SWC_TEST_END()

#if defined(__linux__) && defined(__x86_64__)
SWC_FILESYSTEM_TEST_BEGIN(NativeArtifact_ElfArchiveKeepsGlobalConstantPointers)
{
    CommandLine commandLine = makeStandaloneNativeArtifactCmdLine("elf_archive_global_pointer", Runtime::BuildCfgBackendKind::StaticLibrary);
    commandLine.targetOs    = Runtime::TargetOs::Linux;
    const NativeArtifactTestFixture fixture(ctx.global(), commandLine);
    NativeBackendBuilder&           builder = *fixture.nativeBuilder;
    builder.mergedRData.name                = ".rdata";
    builder.mergedRData.bytes.append("padpayload");
    builder.mergedRData.bytes.pushBack(std::byte{0});
    builder.rdataAllocations.push_back({.sourceOffset = 0, .size = 11, .align = 1, .emittedOffset = 0});
    builder.mergedData.name            = ".data";
    builder.mergedData.characteristics = PE::SCN_CNT_INITIALIZED_DATA | PE::SCN_MEM_READ | PE::SCN_MEM_WRITE | PE::SCN_ALIGN_8BYTES;
    builder.mergedData.bytes.appendLe64(0);
    builder.mergedData.relocations.push_back({.offset = 0, .symbolName = builder.scopedSymbolNames().rdataBase, .addend = 3});

    const auto      writer = NativeObjFileWriter::create(builder);
    std::error_code directoryError;
    fs::create_directories(commandLine.workDir, directoryError);
    if (directoryError)
        return Result::Error;
    NativeObjDescription globals;
    globals.objPath              = commandLine.workDir / "globals.o";
    globals.includeData          = true;
    globals.splitRDataReferences = true;
    SWC_RESULT(writer->writeObjectFile(globals));
    NativeObjDescription constant;
    constant.objPath              = commandLine.workDir / "constant.o";
    constant.rdataAllocationIndex = 0;
    constant.rdataAllocationCount = 1;
    constant.splitRDataReferences = true;
    SWC_RESULT(writer->writeObjectFile(constant));

    const std::string       source = std::format("#include <cstring>\nextern const char* value asm(\"{}\");\nint main() {{ return std::strcmp(value, \"payload\") == 0 ? 0 : 1; }}\n", builder.scopedSymbolNames().dataBase);
    FileSystem::IoErrorInfo ioError;
    SWC_RESULT(FileSystem::writeBinaryFile(commandLine.workDir / "consumer.cpp", source.data(), source.size(), ioError));
    std::vector<LinkArchiveMember> members(2);
    SWC_RESULT(FileSystem::readBinaryFile(globals.objPath, members[0].bytes, ioError));
    SWC_RESULT(FileSystem::readBinaryFile(constant.objPath, members[1].bytes, ioError));
    ByteArray  archive;
    Diagnostic diagnostic;
    if (!buildElfStaticArchive(archive, diagnostic, members))
        return Result::Error;
    SWC_RESULT(FileSystem::writeBinaryFile(commandLine.workDir / "library.a", archive.data(), archive.size(), ioError));
    const std::array<std::pair<fs::path, std::vector<Utf8>>, 2> commands = {{
        {"c++", {"-no-pie", "consumer.cpp", "library.a", "-o", "consumer"}},
        {commandLine.workDir / "consumer", {}},
    }};
    for (const auto& [program, arguments] : commands)
    {
        std::string                 output;
        uint32_t                    exitCode = 0;
        const Os::ProcessRunOptions options{.capturedOutput = &output, .forwardOutput = false};
        if (Os::runProcess(exitCode, program, arguments, commandLine.workDir, &options) != Os::ProcessRunResult::Ok || exitCode != 0)
        {
            std::println(stderr, "[ELF archive consumer] {}: {}", Utf8(program), output);
            return Result::Error;
        }
    }
}
SWC_TEST_END()
#endif

SWC_FILESYSTEM_TEST_BEGIN(NativeArtifact_PrintRoundsFractionalCarries)
{
    static constexpr std::string_view SOURCE     = R"(#main
{
    Swag.print("rounding:", 0.9999999999_f64, "|", -1.9999999999_f64,
               "|", 0.000000009_f64, "|", -0.000000009_f64,
               "|", 0.0999999999_f64, "|", -0.0999999999_f64,
               "|", 0.0099999999_f64, "\n")
}
)";
    static constexpr std::string_view EXPECTED   = "rounding:1.0|-2.0|0.00000001|-0.00000001|0.10000000|-0.10000000|0.01000000";
    const fs::path                    sourcePath = Unittest::makeTestSourcePath("NativeArtifact", "PrintRoundsFractionalCarries");

    for (const std::string_view configuration : {"devmode", "release"})
    {
        CommandLine command = makeStandaloneNativeArtifactCmdLine(std::format("print_fractional_carries_{}", configuration), Runtime::BuildCfgBackendKind::Executable);
        command.targetOs    = hostTargetOs();
        command.directories.clear();
        command.files.insert(sourcePath);
        command.buildCfg          = Utf8(configuration);
        command.buildCfgExplicit  = true;
        command.numCores          = Unittest::compilerWorkerCount(ctx);
        command.runTimeoutSeconds = 10;
        CommandLineParser::refreshBuildCfg(command);

        const uint64_t   errorsBefore = Stats::getNumErrors();
        CompilerInstance compiler(ctx.global(), command);
        Unittest::registerTestSource(compiler, sourcePath, SOURCE);
        Command::sema(compiler);
        if (Stats::getNumErrors() != errorsBefore)
            return Result::Error;

        NativeBackendBuilder builder(compiler, false);
        SWC_RESULT(builder.run());
        builder.ctx().setMuteOutput(true);
        NativeBackendBuilder::ArtifactRunReport report;
        SWC_RESULT(builder.runExistingArtifact(&report));
        if (!report.completed || report.exitCode != 0 || report.output.find(EXPECTED) == std::string::npos)
        {
            std::println(stderr, "[fractional print, {}] {}", configuration, report.output);
            return Result::Error;
        }
    }
}
SWC_TEST_END()

SWC_END_NAMESPACE();

#endif
