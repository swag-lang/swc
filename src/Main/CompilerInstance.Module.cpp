#include "pch.h"
#include "Main/CompilerInstance.h"
#include "Backend/Linker/Linker.h"
#include "Backend/Micro/MicroGuardReport.h"
#include "Backend/Micro/MicroOptimizerStats.h"
#include "Backend/Native/NativeArtifactBuilder.h"
#include "Backend/Native/NativeBackendBuilder.h"
#include "Backend/RuntimeName.h"
#include "Compiler/Lexer/SourceView.h"
#include "Compiler/ModuleApi/ModuleApi.h"
#include "Compiler/Parser/Ast/Ast.h"
#include "Compiler/Parser/Parser/ParserJob.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Sema/Core/SemaJob.h"
#include "Compiler/Sema/Helpers/SemaJIT.h"
#include "Compiler/Sema/Symbol/IdentifierManager.h"
#include "Compiler/Sema/Symbol/Symbols.h"
#include "Compiler/SourceFile.h"
#include "Compiler/Verify.h"
#include "Main/Command/Command.h"
#include "Main/Command/CommandLine.h"
#include "Main/Command/CommandLineParser.h"
#include "Main/ExternalModuleManager.h"
#include "Main/FileSystem.h"
#include "Main/Global.h"
#include "Main/OptimizerRemarks.h"
#include "Main/Stats.h"
#include "Main/TaskContext.h"
#include "Main/Version.h"
#include "Main/WorkspaceLayout.h"
#include "Support/Core/Utf8Helper.h"
#include "Support/Math/Hash.h"
#include "Support/Math/Sha256.h"
#include "Support/Os/Os.h"
#include "Support/Report/Assert.h"
#include "Support/Report/Diagnostic.h"
#include "Support/Report/Logger.h"
#include "Support/Report/ScopedTimedLog.h"
#include "Support/Thread/JobManager.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    void ownBuildCfgString(Runtime::String& value, std::vector<std::unique_ptr<Utf8>>& ownedStrings)
    {
        if (!value.ptr || !value.length)
        {
            value = {};
            return;
        }

        auto owned   = std::make_unique<Utf8>(value);
        value.ptr    = owned->data();
        value.length = owned->size();
        ownedStrings.push_back(std::move(owned));
    }

    void reapplyBuildCfgPresetOverrides(Runtime::BuildCfg& buildCfg, const Runtime::BuildCfg& explicitBuildCfg)
    {
        buildCfg.safetyGuards              = explicitBuildCfg.safetyGuards;
        buildCfg.sanityGuards              = explicitBuildCfg.sanityGuards;
        buildCfg.allocatorCaptureStack     = explicitBuildCfg.allocatorCaptureStack;
        buildCfg.allocatorLeaks            = explicitBuildCfg.allocatorLeaks;
        buildCfg.allocatorTrackAllocations = explicitBuildCfg.allocatorTrackAllocations;
        buildCfg.allocatorElectricMode     = explicitBuildCfg.allocatorElectricMode;
        buildCfg.allocatorFillMemory       = explicitBuildCfg.allocatorFillMemory;
        buildCfg.errorStackTrace           = explicitBuildCfg.errorStackTrace;
        buildCfg.backend.optimLevel        = explicitBuildCfg.backend.optimLevel;
        buildCfg.backend.vectorize         = explicitBuildCfg.backend.vectorize;
        buildCfg.backend.inlineMode        = explicitBuildCfg.backend.inlineMode;
        buildCfg.backend.debugInfo         = explicitBuildCfg.backend.debugInfo;
        buildCfg.backend.math.fma          = explicitBuildCfg.backend.math.fma;
        buildCfg.backend.math.noNaN        = explicitBuildCfg.backend.math.noNaN;
        buildCfg.backend.math.noInf        = explicitBuildCfg.backend.math.noInf;
        buildCfg.backend.math.noSignedZero = explicitBuildCfg.backend.math.noSignedZero;
    }

    void reapplyExplicitBuildCfgOverrides(Runtime::BuildCfg& buildCfg, const CommandLine& cmdLine)
    {
        if (cmdLine.buildCfgExplicit)
            reapplyBuildCfgPresetOverrides(buildCfg, cmdLine.defaultBuildCfg);

        buildCfg.backendKind = effectiveBackendKind(cmdLine, buildCfg.backendKind);
        if (cmdLine.optimLevelExplicit)
            buildCfg.backend.optimLevel = cmdLine.optimLevel;
        if (cmdLine.debugInfo)
            buildCfg.backend.debugInfo = true;

        if (cmdLine.artifactNameExplicit)
            buildCfg.name = cmdLine.defaultBuildCfg.name;
        if (cmdLine.moduleNamespaceExplicit)
            buildCfg.moduleNamespace = cmdLine.defaultBuildCfg.moduleNamespace;
        if (cmdLine.outDirExplicit)
            buildCfg.outDir = cmdLine.defaultBuildCfg.outDir;
        if (cmdLine.workDirExplicit)
            buildCfg.workDir = cmdLine.defaultBuildCfg.workDir;
    }

    // Every string a build configuration carries, in one place: ownership, the setup cache
    // writer and its reader all walk the same list, so a field added here reaches all three.
    template<typename Visit>
    void visitBuildCfgStrings(Runtime::BuildCfg& buildCfg, Visit&& visit)
    {
        visit(buildCfg.moduleNamespace);

        visit(buildCfg.warnings.asErrors);
        visit(buildCfg.warnings.asWarnings);
        visit(buildCfg.warnings.disabled);

        visit(buildCfg.name);
        visit(buildCfg.outDir);
        visit(buildCfg.workDir);
        visit(buildCfg.repoPath);

        visit(buildCfg.resAppIcoFileName);
        visit(buildCfg.resAppName);
        visit(buildCfg.resAppDescription);
        visit(buildCfg.resAppCompany);
        visit(buildCfg.resAppCopyright);

        visit(buildCfg.genDoc.outputName);
        visit(buildCfg.genDoc.titleToc);
        visit(buildCfg.genDoc.titleContent);
        visit(buildCfg.genDoc.css);
        visit(buildCfg.genDoc.icon);
        visit(buildCfg.genDoc.morePages);

        visit(buildCfg.genDoc.quoteIconNote);
        visit(buildCfg.genDoc.quoteIconTip);
        visit(buildCfg.genDoc.quoteIconWarning);
        visit(buildCfg.genDoc.quoteIconAttention);
        visit(buildCfg.genDoc.quoteIconExample);

        visit(buildCfg.genDoc.quoteTitleNote);
        visit(buildCfg.genDoc.quoteTitleTip);
        visit(buildCfg.genDoc.quoteTitleWarning);
        visit(buildCfg.genDoc.quoteTitleAttention);
        visit(buildCfg.genDoc.quoteTitleExample);

        visit(buildCfg.genDoc.brandName);
        visit(buildCfg.genDoc.brandUrl);
        visit(buildCfg.genDoc.navLinks);
        visit(buildCfg.genDoc.footer);
        visit(buildCfg.genDoc.banner);

        visit(buildCfg.registeredConfigs);
    }

    void ownBuildCfgStrings(Runtime::BuildCfg& buildCfg, std::vector<std::unique_ptr<Utf8>>& ownedStrings)
    {
        std::vector<std::unique_ptr<Utf8>> newOwnedStrings;
        visitBuildCfgStrings(buildCfg, [&newOwnedStrings](Runtime::String& value) { ownBuildCfgString(value, newOwnedStrings); });
        ownedStrings.swap(newOwnedStrings);
    }

    fs::path workspaceModulesDirectory(const fs::path& workspacePath)
    {
        return (workspacePath / "modules").lexically_normal();
    }

    fs::path workspaceModuleDirectory(const fs::path& workspacePath, std::string_view moduleName)
    {
        return (workspaceModulesDirectory(workspacePath) / fs::path(std::string(moduleName))).lexically_normal();
    }

    fs::path workspaceModuleOutputDirectory(const fs::path& workspacePath, const Utf8& moduleName, const CommandLine& cmdLine, const Runtime::BuildCfgBackendKind backendKind, const bool workDirectory)
    {
        const Runtime::BuildCfgBackendKind effectiveKind = effectiveBackendKind(cmdLine, backendKind);
        const bool                         transientTest = cmdLine.command == CommandKind::Test && effectiveKind != Runtime::BuildCfgBackendKind::Executable;
        fs::path                           result        = workDirectory || transientTest ? WorkspaceLayout::workspaceWorkDirectory(workspacePath) : WorkspaceLayout::workspaceOutputDirectory(workspacePath);
        result /= fs::path(moduleName.c_str());
        if (cmdLine.command == CommandKind::Test)
            result /= "test";
        else
            result /= fs::path(backendKindName(backendKind).c_str());
        result /= fs::path(artifactConfigurationName(cmdLine).c_str());
        result /= fs::path(targetArchName(cmdLine.targetArch).c_str());
        return result.lexically_normal();
    }

    fs::path dependencyModuleDirectory(const fs::path& dependencyRoot, std::string_view moduleName)
    {
        return (dependencyRoot / fs::path(std::string(moduleName))).lexically_normal();
    }

    // Answers where the standard library workspace lives.
    //
    // Look for std and runtime in the same resource root so a checkout consistently uses its own
    // files. SWAG_PATH still supplies std for an external compiler installed with only a runtime.
    Result resolveSwagStdWorkspaceRoot(fs::path& outRoot, TaskContext& ctx)
    {
        outRoot = FileSystem::standardLibraryWorkspaceRoot(Os::getExeFullName());
        if (outRoot.empty())
            return FileSystem::reportInvalidFolder(ctx, "SWAG_PATH", "environment variable is not defined, and the compiler resource folder has no standard library");
        SWC_RESULT(FileSystem::resolveFolder(ctx, outRoot));
        return Result::Continue;
    }

    Result resolveSwagStdOutputRoot(fs::path& outRoot, TaskContext& ctx)
    {
        SWC_RESULT(resolveSwagStdWorkspaceRoot(outRoot, ctx));
        outRoot = (outRoot / ".output").lexically_normal();
        return Result::Continue;
    }

    Result reportWorkspaceDependencySyncFailure(TaskContext& ctx, const fs::path& path, const Utf8& because)
    {
        return FileSystem::reportPathError(ctx, DiagnosticId::cmd_err_workspace_dependency_sync_failed, path, FileSystem::appendFileUsers(because, path));
    }

    bool pathIsCurrentOrParentDirectory(const fs::path& path)
    {
        return path == "." || path == "..";
    }

    bool tryFindDependencyArtifactStem(Utf8& outStem, const fs::path& dir, std::string_view preferredStem, std::string_view extension, const bool caseSensitive)
    {
        outStem.clear();
        if (dir.empty())
            return false;

        Utf8 preferredStemKey = preferredStem;
        if (!caseSensitive)
            preferredStemKey.make_lower();

        std::vector<Utf8> candidates;
        std::error_code   ec;
        for (fs::directory_iterator it(dir, fs::directory_options::skip_permission_denied, ec), end; it != end; it.increment(ec))
        {
            if (ec)
                return false;

            ec.clear();
            if (!it->is_regular_file(ec) || ec)
                continue;
            if (it->path().extension() != extension)
                continue;

            Utf8 candidate = it->path().stem().string();
            if (candidate.empty())
                continue;

            Utf8 candidateKey = candidate;
            if (!caseSensitive)
                candidateKey.make_lower();
            if (candidateKey == preferredStemKey)
            {
                outStem = std::move(candidate);
                return true;
            }

            candidates.push_back(std::move(candidate));
        }

        if (candidates.size() != 1)
            return false;

        outStem = std::move(candidates.front());
        return true;
    }

    // Whether this build could take its dependencies' code in at all, from the artifact it produces
    // alone. It is the cheap half of the question — the closure still has to allow it — and it is
    // what keeps a script from mirroring archives it will never link: a script has no artifact of
    // its own, it runs through the compiler, which calls into the shared libraries.
    bool mayLinkDependenciesIn(const CompilerInstance& compiler)
    {
        return compiler.buildCfg().backendKind == Runtime::BuildCfgBackendKind::Executable && !compiler.cmdLine().scriptMode;
    }

    // Two import requests share one dependency binding when they name the same module the same way.
    bool isSameImportRequest(const CompilerInstance::ModuleSetupImport& lhs, const CompilerInstance::ModuleSetupImport& rhs)
    {
        return lhs.moduleName == rhs.moduleName &&
               lhs.location == rhs.location &&
               lhs.version == rhs.version &&
               FileSystem::pathEquals(lhs.baseDir, rhs.baseDir) &&
               lhs.linkBackendKind == rhs.linkBackendKind;
    }

    Utf8 resolveDependencyLinkModuleName(const fs::path& linkDir, const std::string_view fallbackStem, const Runtime::TargetOs targetOs)
    {
        Utf8       result;
        const bool linuxTarget = targetOs == Runtime::TargetOs::Linux;
        if (tryFindDependencyArtifactStem(result, linkDir, fallbackStem, linuxTarget ? ".a" : ".lib", linuxTarget))
            return result;
        if (tryFindDependencyArtifactStem(result, linkDir, fallbackStem, linuxTarget ? ".so" : ".dll", linuxTarget))
            return result;
        return Utf8{fallbackStem};
    }

    // Extension of a dependency copy still being written. It belongs to the process whose id it
    // carries, so every other process leaves it alone: pruning one would break the rename it is
    // waiting for. One survives only a compiler killed mid-copy, and '--rebuild' or `swc clean`
    // takes it from there.
    constexpr std::string_view K_WORKSPACE_DEPENDENCY_TEMP_EXTENSION = ".swctmp";

    bool isWorkspaceDependencyTempPath(const fs::path& path)
    {
        return path.extension() == K_WORKSPACE_DEPENDENCY_TEMP_EXTENSION;
    }

    Utf8 dependencyConfigurationLabel(const CommandLine& cmdLine)
    {
        const std::string_view debugInfo = cmdLine.debugInfo ? " with debug information" : "";
        return std::format("build-cfg '{}'{} and arch '{}'", cmdLine.buildCfg.c_str(), debugInfo, targetArchName(cmdLine.targetArch).c_str());
    }

    struct DependencyConfigCandidate
    {
        fs::path                     path;
        Runtime::BuildCfgBackendKind backendKind = Runtime::BuildCfgBackendKind::None;
    };

    Runtime::BuildCfgBackendKind dependencyBackendKindFromFolderName(const std::string_view name)
    {
        if (name == backendKindName(Runtime::BuildCfgBackendKind::Executable).view())
            return Runtime::BuildCfgBackendKind::Executable;
        if (name == backendKindName(Runtime::BuildCfgBackendKind::SharedLibrary).view())
            return Runtime::BuildCfgBackendKind::SharedLibrary;
        if (name == backendKindName(Runtime::BuildCfgBackendKind::StaticLibrary).view())
            return Runtime::BuildCfgBackendKind::StaticLibrary;
        if (name == backendKindName(Runtime::BuildCfgBackendKind::Export).view())
            return Runtime::BuildCfgBackendKind::Export;
        return Runtime::BuildCfgBackendKind::None;
    }

    Utf8 joinDependencyPaths(const std::vector<fs::path>& paths)
    {
        Utf8 result;
        for (const fs::path& path : paths)
        {
            if (!result.empty())
                result += ", ";
            result += Utf8(path);
        }

        return result;
    }

    bool selectUniqueDependencyConfigMatch(fs::path& outPath, Runtime::BuildCfgBackendKind& outBackendKind, std::span<const DependencyConfigCandidate> matches, Runtime::BuildCfgBackendKind backendKind)
    {
        outPath.clear();
        outBackendKind = Runtime::BuildCfgBackendKind::None;

        for (const DependencyConfigCandidate& match : matches)
        {
            if (match.backendKind != backendKind)
                continue;

            if (outPath.empty())
            {
                outPath        = match.path;
                outBackendKind = match.backendKind;
                continue;
            }

            outPath.clear();
            outBackendKind = Runtime::BuildCfgBackendKind::None;
            return false;
        }

        return !outPath.empty();
    }

    Result collectDependencyConfigurationMatches(std::vector<DependencyConfigCandidate>& outMatches, Utf8& outBecause, const fs::path& dependencyRoot, std::string_view moduleName, const CommandLine& cmdLine)
    {
        outMatches.clear();
        outBecause.clear();

        const fs::path moduleDir         = dependencyModuleDirectory(dependencyRoot, moduleName);
        fs::path       resolvedModuleDir = moduleDir;
        if (FileSystem::resolveExistingFolder(resolvedModuleDir, outBecause) != Result::Continue)
            return Result::Error;

        const auto      buildCfgDir = fs::path(artifactConfigurationName(cmdLine).c_str());
        const auto      archDir     = fs::path(targetArchName(cmdLine.targetArch).c_str());
        std::error_code ec;
        for (fs::directory_iterator it(resolvedModuleDir, fs::directory_options::skip_permission_denied, ec), end; it != end; it.increment(ec))
        {
            if (ec)
            {
                outBecause = FileSystem::normalizeSystemMessage(ec);
                return Result::Error;
            }

            ec.clear();
            if (!it->is_directory(ec) || ec)
                continue;

            fs::path candidate = (it->path() / buildCfgDir / archDir).lexically_normal();
            ec.clear();
            if (!fs::is_directory(candidate, ec) || ec)
                continue;

            outMatches.push_back({.path        = FileSystem::normalizePath(candidate),
                                  .backendKind = dependencyBackendKindFromFolderName(it->path().filename().string())});
        }

        if (outMatches.empty())
        {
            outBecause = std::format("no configuration folder matches {}", dependencyConfigurationLabel(cmdLine).c_str());
            return Result::Error;
        }

        std::ranges::sort(outMatches, {}, &DependencyConfigCandidate::path);
        outMatches.erase(std::ranges::unique(outMatches, {}, &DependencyConfigCandidate::path).begin(), outMatches.end());
        return Result::Continue;
    }

    Result findDependencyConfigurationDirectory(fs::path& outDir, Utf8& outBecause, const fs::path& dependencyRoot, std::string_view moduleName, const CommandLine& cmdLine, Runtime::BuildCfgBackendKind* outBackendKind = nullptr)
    {
        outDir.clear();
        if (outBackendKind)
            *outBackendKind = Runtime::BuildCfgBackendKind::None;

        std::vector<DependencyConfigCandidate> matches;
        SWC_RESULT(collectDependencyConfigurationMatches(matches, outBecause, dependencyRoot, moduleName, cmdLine));
        fs::path selectedPath;
        auto     selectedBackendKind = Runtime::BuildCfgBackendKind::None;
        if (selectUniqueDependencyConfigMatch(selectedPath, selectedBackendKind, matches, Runtime::BuildCfgBackendKind::SharedLibrary))
        {
            if (outBackendKind)
                *outBackendKind = selectedBackendKind;
            outDir = std::move(selectedPath);
            return Result::Continue;
        }

        if (selectUniqueDependencyConfigMatch(selectedPath, selectedBackendKind, matches, Runtime::BuildCfgBackendKind::Export))
        {
            if (outBackendKind)
                *outBackendKind = selectedBackendKind;
            outDir = std::move(selectedPath);
            return Result::Continue;
        }

        if (selectUniqueDependencyConfigMatch(selectedPath, selectedBackendKind, matches, Runtime::BuildCfgBackendKind::StaticLibrary))
        {
            if (outBackendKind)
                *outBackendKind = selectedBackendKind;
            outDir = std::move(selectedPath);
            return Result::Continue;
        }

        if (matches.size() != 1)
        {
            std::vector<fs::path> paths;
            paths.reserve(matches.size());
            for (const DependencyConfigCandidate& match : matches)
                paths.push_back(match.path);

            outBecause = std::format("multiple configuration folders match {} ({})", dependencyConfigurationLabel(cmdLine).c_str(), joinDependencyPaths(paths).c_str());
            return Result::Error;
        }

        if (matches.front().backendKind == Runtime::BuildCfgBackendKind::Executable)
        {
            outBecause = std::format("no importable dependency backend matches {} (found executable output only)", dependencyConfigurationLabel(cmdLine).c_str());
            return Result::Error;
        }

        outDir = matches.front().path;
        if (outBackendKind)
            *outBackendKind = matches.front().backendKind;
        return Result::Continue;
    }

    const fs::path* findDependencyBackendDirectory(const std::span<const DependencyConfigCandidate> matches, const Runtime::BuildCfgBackendKind backendKind)
    {
        const auto it = std::ranges::find(matches, backendKind, &DependencyConfigCandidate::backendKind);
        return it == matches.end() ? nullptr : &it->path;
    }

    fs::path dependencyRootFromConfigurationDir(const fs::path& configDir)
    {
        fs::path result = configDir;
        for (uint32_t i = 0; i < 4 && result.has_parent_path(); ++i)
            result = result.parent_path();
        return result.lexically_normal();
    }

    // The caller holds DirectoryAccess until both these bytes and .swc-deps are captured.
    Result captureModuleApiSources(TaskContext& ctx, std::vector<ModuleApi::SourceSnapshot>& outFiles, const fs::path& directory)
    {
        std::vector<fs::directory_entry> entries;

        // An unreadable entry cannot be skipped: that would publish an incomplete snapshot
        // as a complete API even though the exporter itself finished successfully.
        std::error_code ec;
        for (fs::recursive_directory_iterator it(directory, ec), end; it != end; it.increment(ec))
        {
            if (ec)
                return FileSystem::reportInvalidFolder(ctx, directory, FileSystem::normalizeSystemMessage(ec));

            const bool regular = it->is_regular_file(ec);
            if (ec)
                return FileSystem::reportInvalidFolder(ctx, directory, FileSystem::normalizeSystemMessage(ec));
            if (!regular)
                continue;

            if (ModuleApi::isPublishedFile(it->path()))
                entries.push_back(*it);
        }

        if (ec)
            return FileSystem::reportInvalidFolder(ctx, directory, FileSystem::normalizeSystemMessage(ec));

        std::ranges::sort(entries, {}, &fs::directory_entry::path);
        outFiles.reserve(entries.size());

        for (const fs::directory_entry& entry : entries)
        {
            ModuleApi::SourceSnapshot source;
            source.path      = entry.path();
            source.writeTime = entry.last_write_time(ec);
            if (ec)
                return FileSystem::reportInvalidFolder(ctx, source.path, FileSystem::normalizeSystemMessage(ec));

            FileSystem::IoErrorInfo ioError;
            std::vector<char8_t>    bytes;
            if (FileSystem::readBinaryFile(source.path, bytes, ioError, SourceContent::TRAILING_0) != Result::Continue)
                return FileSystem::reportInvalidFolder(ctx, directory, FileSystem::describeIoFailure(ioError));

            source.content = std::make_shared<const SourceContent>(std::move(bytes));
            outFiles.push_back(std::move(source));
        }

        return Result::Continue;
    }

    // Without a snapshot handed over, captures the API sources of 'sourceDir' into 'outCaptured'
    // and points 'ioSnapshot' at them.
    Result captureMissingApiSnapshot(TaskContext& ctx, const std::vector<ModuleApi::SourceSnapshot>*& ioSnapshot, std::vector<ModuleApi::SourceSnapshot>& outCaptured, const fs::path& sourceDir)
    {
        if (ioSnapshot)
            return Result::Continue;

        ModuleApi::DirectoryAccess access;
        Utf8                       because;
        if (access.openRead(because, sourceDir) != Result::Continue)
            return reportWorkspaceDependencySyncFailure(ctx, sourceDir, because);
        SWC_RESULT(captureModuleApiSources(ctx, outCaptured, sourceDir));
        ioSnapshot = &outCaptured;
        return Result::Continue;
    }

    fs::path dependencyImportMetadataPath(const fs::path& apiDir)
    {
        return (apiDir / ".swc-deps").lexically_normal();
    }

    bool shouldSkipWorkspaceEntry(const fs::directory_entry& entry)
    {
        std::error_code ec;
        if (!entry.is_directory(ec) || ec)
            return true;

        const std::string name = entry.path().filename().string();
        return !name.empty() && name[0] == '.';
    }

    Utf8 formatWorkspaceStageStat(const TaskContext& ctx, const CompilerInstance::WorkspaceBuildLogState& workspaceLogState)
    {
        std::vector<Utf8> parts;
        if (ctx.cmdLine().workspaceDependencyBuild && workspaceLogState.builtModules == workspaceLogState.activeModules)
        {
            if (workspaceLogState.compiledModules)
                parts.push_back(ScopedTimedLog::formatStatCount(workspaceLogState.compiledModules, "module"));
            return ScopedTimedLog::joinStatItems(parts);
        }

        if (workspaceLogState.activeModules)
        {
            if (workspaceLogState.builtModules < workspaceLogState.activeModules)
                parts.push_back(ScopedTimedLog::formatStatRatio(workspaceLogState.builtModules, workspaceLogState.activeModules, "module"));
            else
                parts.push_back(ScopedTimedLog::formatStatCount(workspaceLogState.activeModules, "module"));
        }
        else if (workspaceLogState.discoveredModules)
        {
            parts.push_back(ScopedTimedLog::formatStatCount(workspaceLogState.discoveredModules, "module"));
        }

        return ScopedTimedLog::joinStatItems(parts);
    }

    Utf8 formatWorkspaceModuleStageStat(const TaskContext& ctx, const CompilerInstance& compiler, const ScopedTimedLog::StatsSnapshot& deltaSnapshot, const Utf8& reason)
    {
        std::vector<Utf8> parts;
        parts.push_back(reason);
        if (deltaSnapshot.numFiles)
            parts.push_back(ScopedTimedLog::formatStatCount(deltaSnapshot.numFiles, "file"));

        if (ctx.cmdLine().command == CommandKind::Test)
            ScopedTimedLog::appendTestStats(parts, deltaSnapshot.numTests, deltaSnapshot.numTestsFailed);

        const Utf8& artifactLabel = compiler.lastArtifactLabel();
        if (!artifactLabel.empty())
            parts.push_back(Utf8{artifactLabel});

        return ScopedTimedLog::joinStatItems(parts);
    }

    void collectSwagFilesRec(const CommandLine& cmdLine, const fs::path& folder, std::vector<fs::path>& files, const bool canFilter = true)
    {
        // A module's test root keeps the data its cases read beside them. Those folders hold
        // inputs, and a Swag source among them is a fixture, not part of the module.
        const bool      moduleTestRoot = WorkspaceLayout::isModuleTestDirectory(folder);
        std::error_code ec;
        for (fs::recursive_directory_iterator it(folder, fs::directory_options::skip_permission_denied, ec), end; it != end; it.increment(ec))
        {
            if (ec)
            {
                ec.clear();
                continue;
            }

            const fs::directory_entry& entry = *it;
            if (moduleTestRoot && it.depth() == 0 && WorkspaceLayout::isModuleTestDataDirectoryName(entry.path().filename()))
            {
                it.disable_recursion_pending();
                continue;
            }

            if (!entry.is_regular_file(ec))
            {
                ec.clear();
                continue;
            }

            const fs::path&   path = entry.path();
            const std::string ext  = path.extension().string();
            if (ext != ".swg" && ext != ".swgs")
                continue;

            if (canFilter && !cmdLine.fileFilter.empty())
            {
                const std::string pathString = path.string();
                bool              ignore     = false;
                for (const Utf8& filter : cmdLine.fileFilter)
                {
                    if (!pathString.contains(filter))
                    {
                        ignore = true;
                        break;
                    }
                }

                if (ignore)
                    continue;
            }

            files.push_back(path);
        }
    }

    constexpr std::string_view K_WORKSPACE_ARTIFACT_MANIFEST_FILE = ".swc-artifacts";

    // The version of an input that a build read. A replacement can carry an older write time than
    // the build, as a restored backup does, so any other time or size is a change.
    struct WorkspaceInputStamp
    {
        fs::file_time_type writeTime{};
        uint64_t           size = 0;

        bool operator==(const WorkspaceInputStamp&) const = default;
    };

    struct WorkspaceArtifactManifest
    {
        std::vector<fs::path>                  apiInputs;
        std::map<fs::path, fs::file_time_type> nativeReadTimes;
        std::vector<fs::path>                  inputs;
        std::map<fs::path, WorkspaceInputStamp> inputStamps;
        std::vector<fs::path>                  dependencyDirs;
        std::vector<fs::path>                  artifacts;
        std::vector<fs::path>                  linkObjects;
        std::vector<Utf8>                      linkLibraries;
        fs::file_time_type                     inputsReadTime{};
        fs::file_time_type                     dependenciesReadTime{};
        std::map<fs::path, fs::file_time_type> apiReadTimes;
        Utf8                                   configuration;
        Utf8                                   tagsFingerprint;
    };

    Utf8 workspaceTagsFingerprint(const std::span<const Utf8> tags)
    {
        // Tags can contain typed values and delimiters. Encode lengths and retain command-line
        // order so different lists cannot share an identity or change override precedence.
        Utf8 identity;
        for (const Utf8& tag : tags)
        {
            identity += std::format("{}:", tag.size());
            identity += tag;
        }
        const auto digest = sha256(std::span{reinterpret_cast<const std::byte*>(identity.data()), identity.size()});
        return Utf8Helper::toLowerHex(digest);
    }

    // What a command line changes in a module's code without changing where its artifacts go.
    // The configuration, the artifact kind and the architecture already name the output
    // directory; an artifact built with anything listed here set differently is another program.
    Utf8 workspaceArtifactConfiguration(const CompilerInstance& compiler)
    {
        const Runtime::BuildCfgBackend& backend = compiler.buildCfg().backend;
        return std::format("debug-info:{};no-runtime-symbols:{};optim-level:{};cpu:{}", backend.debugInfo ? 1 : 0, compiler.cmdLine().noRuntimeSymbols ? 1 : 0, static_cast<int>(backend.optimLevel), compiler.cmdLine().targetCpu.view());
    }

    // A shared library whose public API did not change can be replaced without rebuilding an
    // executable that imports it dynamically. Keep only the native generations whose code was
    // incorporated into the artifact. Compile-time execution remains stricter: its result may
    // depend on any imported native implementation, whether linked statically or loaded dynamically.
    const std::map<fs::path, fs::file_time_type>& workspaceNativeReadTimes(const CompilerInstance&                       compiler,
                                                                           const std::map<fs::path, fs::file_time_type>& allReadTimes,
                                                                           const std::map<fs::path, fs::file_time_type>& staticReadTimes)
    {
        if (compiler.importedNativeExecuted())
            return allReadTimes;

        return staticReadTimes;
    }

    // Each build mode keeps its own manifest, so alternating `test` and `run` does
    // not make each one look stale to the other and force a rebuild every time.
    fs::path workspaceArtifactManifestPath(const fs::path& outDir, const CommandLine& cmdLine)
    {
        return (outDir / std::format("{}{}", K_WORKSPACE_ARTIFACT_MANIFEST_FILE, artifactModeSuffix(cmdLine))).lexically_normal();
    }

    bool workspacePathIsArtifactManifest(const fs::path& path)
    {
        return path.filename().string().starts_with(K_WORKSPACE_ARTIFACT_MANIFEST_FILE);
    }

    void normalizeWorkspacePaths(std::vector<fs::path>& paths)
    {
        for (fs::path& path : paths)
            path = FileSystem::normalizePath(path);

        std::ranges::sort(paths, {}, &fs::path::native);
        paths.erase(std::ranges::unique(paths).begin(), paths.end());
    }

    void normalizeWorkspacePathsLexically(std::vector<fs::path>& paths)
    {
        for (fs::path& path : paths)
            path = path.lexically_normal();

        std::ranges::sort(paths, {}, &fs::path::native);
        paths.erase(std::ranges::unique(paths).begin(), paths.end());
    }

    bool sameWorkspacePathList(std::span<const fs::path> lhs, std::span<const fs::path> rhs)
    {
        return lhs.size() == rhs.size() && std::ranges::equal(lhs, rhs);
    }

    bool workspacePathListContainsAll(std::span<const fs::path> paths, std::span<const fs::path> expectedPaths)
    {
        return std::ranges::includes(paths, expectedPaths, {}, &fs::path::native, &fs::path::native);
    }

    bool tryGetWorkspacePathWriteTime(fs::file_time_type& outTime, const fs::path& path)
    {
        std::error_code ec;
        outTime = fs::last_write_time(path, ec);
        return !ec;
    }

    bool tryGetWorkspaceInputStamp(WorkspaceInputStamp& outStamp, const fs::path& path)
    {
        if (!tryGetWorkspacePathWriteTime(outStamp.writeTime, path))
            return false;

        // A directory has no size of its own: its write time tells which entries it holds.
        std::error_code ec;
        const uint64_t  size = fs::file_size(path, ec);
        outStamp.size        = ec ? 0 : size;
        return true;
    }

    void stampWorkspaceInputs(WorkspaceArtifactManifest& manifest)
    {
        manifest.inputStamps.clear();
        for (const fs::path& path : manifest.inputs)
        {
            WorkspaceInputStamp stamp;
            if (tryGetWorkspaceInputStamp(stamp, path))
                manifest.inputStamps.emplace(path, stamp);
        }
    }

    bool tryCollectLatestWorkspaceTreeWriteTime(fs::file_time_type& outTime, const fs::path& root)
    {
        if (!tryGetWorkspacePathWriteTime(outTime, root))
            return false;

        std::error_code ec;
        for (fs::recursive_directory_iterator it(root, fs::directory_options::skip_permission_denied, ec), end; it != end; it.increment(ec))
        {
            if (ec)
                return false;

            const auto entryTime = it->last_write_time(ec);
            if (ec)
                return false;
            if (entryTime > outTime)
                outTime = entryTime;
        }

        return true;
    }

    bool tryGetWorkspaceDependencyBuildTime(fs::file_time_type& outTime, const fs::path& dependencyDir, const fs::path& consumerManifestPath)
    {
        // A dependency output directory can hold normal and test artifacts side by side. Use the
        // manifest for the consuming mode so rebuilding one mode does not invalidate the other.
        const fs::path dependencyManifestPath = dependencyDir / consumerManifestPath.filename();
        if (tryGetWorkspacePathWriteTime(outTime, dependencyManifestPath))
            return true;

        // A native test imports normal dependency artifacts. Its own manifest suffix need not
        // exist beside those artifacts, even though their normal build manifest is available.
        if (tryGetWorkspacePathWriteTime(outTime, dependencyDir / K_WORKSPACE_ARTIFACT_MANIFEST_FILE))
            return true;

        // Mirroring creates and removes publication markers even when every input is unchanged.
        // Directory timestamps therefore date the reader's bookkeeping, not a dependency build.
        // Start below every file time: the clock's epoch is not one, since libstdc++ places it
        // in 2174 and every real write time on Linux is negative.
        outTime = fs::file_time_type::min();
        std::error_code ec;
        for (fs::recursive_directory_iterator it(dependencyDir, ec), end; it != end; it.increment(ec))
        {
            if (ec)
                return false;
            const bool regular = it->is_regular_file(ec);
            if (ec)
                return false;
            if (!regular || isWorkspaceDependencyTempPath(it->path()) || FileSystem::isMovedAsidePath(it->path()) || it->path().filename() == ".swc-api-incomplete")
                continue;
            const auto writeTime = it->last_write_time(ec);
            if (ec)
                return false;
            outTime = std::max(outTime, writeTime);
        }
        return !ec;
    }

    bool workspaceApiInputsAreUpToDate(std::vector<fs::path>& outInputs, const fs::path& directory, const fs::file_time_type readTime)
    {
        ModuleApi::DirectoryAccess access;
        Utf8                       because;
        if (access.openRead(because, directory) != Result::Continue)
            return false;

        // API bytes and import metadata are captured before native artifacts are consumed.
        // A later link or artifact manifest in the same directory does not date those bytes.
        std::error_code ec;
        for (fs::recursive_directory_iterator it(directory, ec), end; it != end; it.increment(ec))
        {
            if (ec)
                return false;
            const bool regular = it->is_regular_file(ec);
            if (ec)
                return false;
            if (!regular)
                continue;
            const fs::path path = it->path();
            if (!ModuleApi::isPublishedFile(path))
                continue;
            outInputs.push_back(path.lexically_normal());
            const auto writeTime = it->last_write_time(ec);
            if (ec || writeTime > readTime)
                return false;
        }
        return !ec;
    }

    // Dates the compiler that is about to consume a build.
    //
    // The embedded runtime sources (<resource root>/runtime/*.swg) are compiled into every
    // module, so a change there must invalidate a build exactly like a new compiler binary.
    bool tryGetCompilerBuildTime(fs::file_time_type& outTime, const fs::path& compilerPath)
    {
        if (!tryGetWorkspacePathWriteTime(outTime, compilerPath))
            return false;

        fs::file_time_type runtimeTime{};
        if (!tryCollectLatestWorkspaceTreeWriteTime(runtimeTime, FileSystem::compilerResourceRoot(compilerPath) / "runtime"))
            return false;

        outTime = std::max(outTime, runtimeTime);
        return true;
    }

    // ------------------------------------------------------------------ module setup cache
    //
    // Running a module's setup means parsing and sema'ing its module.swg on top of the whole
    // runtime prelude, and running its build-configuration block on the JIT. Measured at about
    // 120 ms per module on this machine, for a result that only changes when module.swg, a file
    // it loads, the command line or the compiler changes. So the result is kept in the module's
    // work directory, keyed on exactly those, and a command whose modules are all up to date no
    // longer pays the prelude once per module.
    //
    // The snapshot is a byte image: the build configuration is copied as it lies, and every
    // string it carries is written after it, in the order visitBuildCfgStrings walks them. The
    // reader restores each string into storage the snapshot owns, exactly as ownBuildCfgStrings
    // does after a live setup. A compiler of another build never reads it, because the compiler's
    // identity is part of the fingerprint.
    constexpr std::string_view K_MODULE_SETUP_CACHE_FILE  = ".swc-setup";
    constexpr uint32_t         K_MODULE_SETUP_CACHE_MAGIC = 0x50555357; // 'WSUP'

    struct ModuleSetupCacheWriter
    {
        std::vector<char> bytes;

        template<typename T>
        void integer(const T value)
        {
            const size_t offset = bytes.size();
            bytes.resize(offset + sizeof(value));
            std::memcpy(bytes.data() + offset, &value, sizeof(value));
        }

        void u32(const uint32_t value) { integer(value); }
        void u64(const uint64_t value) { integer(value); }

        void blob(const void* data, const size_t size)
        {
            u32(static_cast<uint32_t>(size));
            const size_t offset = bytes.size();
            bytes.resize(offset + size);
            if (size)
                std::memcpy(bytes.data() + offset, data, size);
        }

        void str(const std::string_view value)
        {
            blob(value.data(), value.size());
        }

        void path(const fs::path& value)
        {
            str(Utf8(value).view());
        }
    };

    struct ModuleSetupCacheReader
    {
        std::span<const char> bytes;
        size_t                offset = 0;
        bool                  failed = false;

        bool has(const size_t size)
        {
            if (failed || size > bytes.size() - offset)
                failed = true;
            return !failed;
        }

        template<typename T>
        T integer()
        {
            T value = 0;
            if (has(sizeof(value)))
            {
                std::memcpy(&value, bytes.data() + offset, sizeof(value));
                offset += sizeof(value);
            }
            return value;
        }

        uint32_t u32() { return integer<uint32_t>(); }
        uint64_t u64() { return integer<uint64_t>(); }

        std::string_view str()
        {
            const uint32_t size = u32();
            if (!has(size))
                return {};
            const std::string_view value(bytes.data() + offset, size);
            offset += size;
            return value;
        }

        fs::path path()
        {
            return fs::path(Utf8(str()).c_str());
        }
    };

    // One input of a setup, dated by write time and size, with a digest so equal-size rewrites
    // that preserve their timestamp still invalidate the cached result.
    bool stampModuleSetupInput(ModuleSetupCacheWriter& writer, const fs::path& path, const fs::file_time_type inputsReadTime)
    {
        std::error_code    ec;
        fs::file_time_type writeTime = fs::last_write_time(path, ec);
        if (ec || writeTime > inputsReadTime)
            return false;
        const uintmax_t size = fs::file_size(path, ec);
        if (ec)
            return false;

        std::vector<char>       contents;
        FileSystem::IoErrorInfo ioError;
        if (FileSystem::readBinaryFile(path, contents, ioError) != Result::Continue)
            return false;
        const auto digest = sha256(std::span{reinterpret_cast<const std::byte*>(contents.data()), contents.size()});

        writer.path(path);
        writer.u64(static_cast<uint64_t>(writeTime.time_since_epoch().count()));
        writer.u64(static_cast<uint64_t>(size));
        writer.blob(digest.data(), digest.size());
        return true;
    }

    bool moduleSetupInputMatches(ModuleSetupCacheReader& reader, fs::path& outPath)
    {
        outPath                   = reader.path();
        const uint64_t writeCount = reader.u64();
        const uint64_t storedSize = reader.u64();
        if (reader.failed)
            return false;

        const std::string_view storedDigest = reader.str();
        if (reader.failed || storedDigest.size() != 32)
            return false;

        std::error_code          ec;
        const fs::file_time_type writeTime = fs::last_write_time(outPath, ec);
        if (ec || static_cast<uint64_t>(writeTime.time_since_epoch().count()) != writeCount)
            return false;
        const uintmax_t size = fs::file_size(outPath, ec);
        if (ec || static_cast<uint64_t>(size) != storedSize)
            return false;

        std::vector<char>       contents;
        FileSystem::IoErrorInfo ioError;
        if (FileSystem::readBinaryFile(outPath, contents, ioError) != Result::Continue)
            return false;
        const auto digest = sha256(std::span{reinterpret_cast<const std::byte*>(contents.data()), contents.size()});
        return std::memcmp(storedDigest.data(), digest.data(), digest.size()) == 0;
    }

    // Where a module keeps what the compiler cached about it between runs. A workspace gives every
    // module a directory of its own under the workspace's work directory; a module built on its own
    // keeps one under its own root, since it has no workspace to share. Both are what `swc clean`
    // empties, so a cache never outlives the artifacts it was written beside.
    fs::path moduleWorkDirectory(const CommandLine& cmdLine, const Utf8& moduleName)
    {
        if (cmdLine.workspacePath.empty())
            return WorkspaceLayout::workspaceWorkDirectory(cmdLine.modulePath);
        return (WorkspaceLayout::workspaceWorkDirectory(cmdLine.workspacePath) / fs::path(moduleName.c_str())).lexically_normal();
    }

    fs::path moduleSetupCachePath(const CommandLine& cmdLine, const Utf8& moduleName)
    {
        fs::path result = moduleWorkDirectory(cmdLine, moduleName);
        result /= fs::path(std::format("{}-{}{}", K_MODULE_SETUP_CACHE_FILE, artifactConfigurationName(cmdLine), artifactModeSuffix(cmdLine)));
        return result.lexically_normal();
    }

    // Everything a setup can observe that is not a file: the compiler that runs it, and the
    // command line as the build-configuration block sees it through the compiler API. Anything
    // not listed here cannot invalidate a cached setup, so the list errs on the side of naming
    // an option the setup could read rather than one it probably does not.
    Utf8 moduleSetupFingerprint(const CommandLine& cmdLine, const fs::path& compilerPath)
    {
        fs::file_time_type compilerTime{};
        if (!tryGetCompilerBuildTime(compilerTime, compilerPath))
            return {};

        Utf8 result;
        result += std::format("swc={}.{}.{} compiler={} command={} os={} arch={} cpu={} kind={} cfg={} optim={}{} debug={} script={} sourceTest={}",
                              SWC_VERSION, SWC_REVISION, SWC_BUILD_NUM,
                              compilerTime.time_since_epoch().count(),
                              commandName(cmdLine.command),
                              static_cast<int>(cmdLine.targetOs), static_cast<int>(cmdLine.targetArch), cmdLine.targetCpu.view(),
                              static_cast<int>(cmdLine.backendKind), cmdLine.buildCfg.view(),
                              static_cast<int>(cmdLine.optimLevel), cmdLine.optimLevelExplicit ? "!" : "",
                              cmdLine.debugInfo, cmdLine.scriptMode, cmdLine.sourceDrivenTest);
        result += std::format(" explicit={}{}{}{}{}{}{} name={} namespace={} outDir={} workDir={} docOutput={} docCss={}",
                              cmdLine.buildCfgExplicit, cmdLine.artifactKindExplicit, cmdLine.artifactNameExplicit,
                              cmdLine.moduleNamespaceExplicit, cmdLine.outDirExplicit, cmdLine.workDirExplicit, cmdLine.output,
                              cmdLine.name.view(), cmdLine.moduleNamespace.view(), cmdLine.outDirStorage.view(), cmdLine.workDirStorage.view(),
                              Utf8(cmdLine.docOutputDir).view(), cmdLine.docCss.view());
        result += std::format(" tags={}", workspaceTagsFingerprint(cmdLine.tags).view());
        for (const Utf8& warning : cmdLine.warnAsErrors)
            result += std::format(" we={}", warning.view());
        for (const Utf8& warning : cmdLine.warnAsWarnings)
            result += std::format(" ww={}", warning.view());
        for (const Utf8& warning : cmdLine.warnDisabled)
            result += std::format(" wo={}", warning.view());
        return result;
    }

    void writeModuleSetupCache(const fs::path& cachePath, const Utf8& fingerprint, const fs::path& moduleFile, Runtime::BuildCfg& buildCfg, const std::vector<CompilerInstance::ModuleSetupImport>& imports, const std::set<fs::path>& loadedFiles, const std::set<fs::path>& compilerInputFiles, const fs::file_time_type inputsReadTime)
    {
        static_assert(std::is_trivially_copyable_v<Runtime::BuildCfg>);

        ModuleSetupCacheWriter writer;
        writer.u32(K_MODULE_SETUP_CACHE_MAGIC);
        writer.str(fingerprint.view());

        // The inputs the next command must find unchanged: module.swg, and every file the setup
        // pulled in through '#load' or registered as a compiler input. An input changed after
        // setup began cannot certify the snapshot captured from its earlier contents.
        writer.u32(static_cast<uint32_t>(1 + loadedFiles.size() + compilerInputFiles.size()));
        if (!stampModuleSetupInput(writer, moduleFile, inputsReadTime))
            return;
        for (const fs::path& path : loadedFiles)
        {
            if (!stampModuleSetupInput(writer, path, inputsReadTime))
                return;
        }
        for (const fs::path& path : compilerInputFiles)
        {
            if (!stampModuleSetupInput(writer, path, inputsReadTime))
                return;
        }

        writer.u32(static_cast<uint32_t>(imports.size()));
        for (const CompilerInstance::ModuleSetupImport& importRequest : imports)
        {
            writer.str(importRequest.moduleName.view());
            writer.str(importRequest.location.view());
            writer.str(importRequest.version.view());
            writer.path(importRequest.baseDir);
            writer.u32(static_cast<uint32_t>(importRequest.linkBackendKind));
        }

        writer.u32(static_cast<uint32_t>(loadedFiles.size()));
        for (const fs::path& path : loadedFiles)
            writer.path(path);
        writer.u32(static_cast<uint32_t>(compilerInputFiles.size()));
        for (const fs::path& path : compilerInputFiles)
            writer.path(path);

        writer.blob(&buildCfg, sizeof(buildCfg));
        visitBuildCfgStrings(buildCfg, [&writer](const Runtime::String& value) {
            writer.str(value.ptr && value.length ? std::string_view(value.ptr, value.length) : std::string_view{});
        });

        // A cache that cannot be written is a cache that is not there: the next command runs
        // the setup again, exactly as it does today.
        std::error_code ec;
        fs::create_directories(cachePath.parent_path(), ec);
        if (ec)
            return;
        FileSystem::IoErrorInfo ioError;
        FileSystem::writeBinaryFile(cachePath, writer.bytes.data(), writer.bytes.size(), ioError);
    }

    bool readModuleSetupCache(const fs::path& cachePath, const Utf8& fingerprint, const fs::path& moduleFile, Runtime::BuildCfg& outBuildCfg, std::vector<std::unique_ptr<Utf8>>& outOwnedStrings, std::vector<CompilerInstance::ModuleSetupImport>& outImports, std::set<fs::path>& outLoadedFiles, std::set<fs::path>& outCompilerInputFiles)
    {
        FileSystem::IoErrorInfo ioError;
        std::vector<char>       bytes;
        if (FileSystem::readBinaryFile(cachePath, bytes, ioError) != Result::Continue)
            return false;

        ModuleSetupCacheReader reader{.bytes = bytes};
        if (reader.u32() != K_MODULE_SETUP_CACHE_MAGIC || reader.str() != fingerprint.view())
            return false;

        const uint32_t inputCount = reader.u32();
        for (uint32_t i = 0; i < inputCount; ++i)
        {
            fs::path inputPath;
            if (!moduleSetupInputMatches(reader, inputPath))
                return false;
            if (i == 0 && !FileSystem::pathEquals(inputPath, moduleFile))
                return false;
        }

        const uint32_t importCount = reader.u32();
        if (reader.failed)
            return false;
        outImports.clear();
        outImports.reserve(importCount);
        for (uint32_t i = 0; i < importCount; ++i)
        {
            CompilerInstance::ModuleSetupImport importRequest;
            importRequest.moduleName      = Utf8(reader.str());
            importRequest.location        = Utf8(reader.str());
            importRequest.version         = Utf8(reader.str());
            importRequest.baseDir         = reader.path();
            importRequest.linkBackendKind = static_cast<Runtime::BuildCfgBackendKind>(reader.u32());
            outImports.push_back(std::move(importRequest));
        }

        outLoadedFiles.clear();
        const uint32_t loadedCount = reader.u32();
        for (uint32_t i = 0; i < loadedCount && !reader.failed; ++i)
            outLoadedFiles.insert(reader.path());
        outCompilerInputFiles.clear();
        const uint32_t compilerInputCount = reader.u32();
        for (uint32_t i = 0; i < compilerInputCount && !reader.failed; ++i)
            outCompilerInputFiles.insert(reader.path());

        const std::string_view image = reader.str();
        if (reader.failed || image.size() != sizeof(Runtime::BuildCfg))
            return false;
        std::memcpy(&outBuildCfg, image.data(), sizeof(Runtime::BuildCfg));

        std::vector<std::unique_ptr<Utf8>> ownedStrings;
        visitBuildCfgStrings(outBuildCfg, [&reader, &ownedStrings](Runtime::String& value) {
            value                         = {};
            const std::string_view stored = reader.str();
            if (stored.empty())
                return;
            auto owned   = std::make_unique<Utf8>(stored);
            value.ptr    = owned->data();
            value.length = owned->size();
            ownedStrings.push_back(std::move(owned));
        });
        if (reader.failed || reader.offset != bytes.size())
            return false;

        outOwnedStrings.swap(ownedStrings);
        return true;
    }

    void appendWorkspaceInputFiles(std::vector<fs::path>& outInputs, const std::set<fs::path>& inputFiles)
    {
        outInputs.reserve(outInputs.size() + inputFiles.size());
        for (const fs::path& filePath : inputFiles)
            outInputs.push_back(filePath);
    }

    // The inputs of a module are exactly the sources its compilation reads: a test case edit
    // never touches the artifact of a command that leaves the test folder out.
    void collectWorkspaceModuleInputs(std::vector<fs::path>& outInputs, const CommandLine& cmdLine, const fs::path& moduleFile, const fs::path& sourceDir, const fs::path& testDir, const std::set<fs::path>& loadedFiles, const std::set<fs::path>& setupCompilerInputFiles, const std::set<fs::path>& buildCompilerInputFiles)
    {
        outInputs.clear();
        if (!moduleFile.empty())
            outInputs.push_back(moduleFile);
        if (!sourceDir.empty())
            collectSwagFilesRec(cmdLine, sourceDir, outInputs, true);
        if (!testDir.empty() && commandReadsModuleTests(cmdLine.command))
            collectSwagFilesRec(cmdLine, testDir, outInputs, true);

        appendWorkspaceInputFiles(outInputs, loadedFiles);
        appendWorkspaceInputFiles(outInputs, setupCompilerInputFiles);
        appendWorkspaceInputFiles(outInputs, buildCompilerInputFiles);

        // Every path here is already canonical: the module directory was normalized when the
        // workspace was scanned, the enumeration below it yields on-disk names, and a loaded or
        // registered file was normalized when it was registered. Resolving each one again on
        // disk was a third of a no-op build.
        normalizeWorkspacePathsLexically(outInputs);
    }

    void collectWorkspaceOutputArtifacts(std::vector<fs::path>& outArtifacts, const fs::path& outDir)
    {
        outArtifacts.clear();
        if (outDir.empty())
            return;

        std::error_code ec;
        for (fs::recursive_directory_iterator it(outDir, fs::directory_options::skip_permission_denied, ec), end; it != end; it.increment(ec))
        {
            if (ec)
                return;

            ec.clear();
            if (!it->is_regular_file(ec) || ec)
                continue;

            const fs::path normalizedPath = FileSystem::normalizePath(it->path());

            // Other manifests and a competing publisher's staging files are not artifacts:
            // replacing or removing them must not invalidate this completed build.
            if (workspacePathIsArtifactManifest(normalizedPath) || isWorkspaceDependencyTempPath(normalizedPath) || normalizedPath.filename() == ".swc-api-incomplete")
                continue;

            fs::path relativePath = normalizedPath.lexically_relative(outDir);
            if (relativePath.empty())
                relativePath = normalizedPath.filename();
            outArtifacts.push_back(relativePath.lexically_normal());
        }

        normalizeWorkspacePathsLexically(outArtifacts);
    }

    // '<write time>\t<size>\t<path>'
    bool parseWorkspaceInputLine(std::string_view& outPath, WorkspaceInputStamp& outStamp, const std::string_view line)
    {
        const char* const                 end = line.data() + line.size();
        fs::file_time_type::duration::rep ticks{};
        const auto [timeEnd, timeError] = std::from_chars(line.data(), end, ticks);
        if (timeError != std::errc{} || timeEnd == end || *timeEnd != '\t')
            return false;

        const auto [sizeEnd, sizeError] = std::from_chars(timeEnd + 1, end, outStamp.size);
        if (sizeError != std::errc{} || sizeEnd == end || *sizeEnd != '\t' || sizeEnd + 1 == end)
            return false;

        outStamp.writeTime = fs::file_time_type{fs::file_time_type::duration{ticks}};
        outPath            = {sizeEnd + 1, end};
        return true;
    }

    bool readWorkspaceArtifactManifest(WorkspaceArtifactManifest& outManifest, const fs::path& manifestPath)
    {
        outManifest = {};

        FileSystem::IoErrorInfo ioError;
        std::vector<char>       bytes;
        if (FileSystem::readBinaryFile(manifestPath, bytes, ioError) != Result::Continue || bytes.empty())
            return false;
        const std::string_view content(bytes.data(), bytes.size());

        enum class Section : uint8_t
        {
            None,
            Inputs,
            ApiInputs,
            Dependencies,
            ApiReadTimes,
            NativeReadTimes,
            Artifacts,
            LinkObjects,
            LinkLibraries,
        };

        auto   currentSection          = Section::None;
        bool   validVersion            = false;
        bool   hasConfiguration        = false;
        bool   hasTags                 = false;
        bool   hasInputsReadTime       = false;
        bool   hasDependenciesReadTime = false;
        size_t start                   = 0;
        while (start <= content.size())
        {
            size_t end = content.find('\n', start);
            if (end == std::string_view::npos)
                end = content.size();

            std::string_view line(content.data() + start, end - start);
            if (!line.empty() && line.back() == '\r')
                line.remove_suffix(1);

            if (line.empty())
            {
                if (end == content.size())
                    break;
                start = end + 1;
                continue;
            }

            if (line == "version=10")
            {
                validVersion = true;
                if (end == content.size())
                    break;
                start = end + 1;
                continue;
            }

            if (line.starts_with("configuration="))
            {
                outManifest.configuration = line.substr(14);
                hasConfiguration          = true;
                if (end == content.size())
                    break;
                start = end + 1;
                continue;
            }

            if (line.starts_with("tags=") && line.size() == 69)
            {
                outManifest.tagsFingerprint = line.substr(5);
                hasTags                     = true;
                if (end == content.size())
                    break;
                start = end + 1;
                continue;
            }

            if (line.starts_with("inputs-read-at=") || line.starts_with("dependencies-read-at="))
            {
                const bool                        isInputs = line.starts_with("inputs-read-at=");
                const std::string_view            value    = line.substr(isInputs ? 15 : 21);
                fs::file_time_type::duration::rep ticks{};
                const auto [last, error] = std::from_chars(value.data(), value.data() + value.size(), ticks);
                if (error != std::errc{} || last != value.data() + value.size())
                    return false;
                const fs::file_time_type readTime{fs::file_time_type::duration{ticks}};
                if (isInputs)
                {
                    outManifest.inputsReadTime = readTime;
                    hasInputsReadTime          = true;
                }
                else
                {
                    outManifest.dependenciesReadTime = readTime;
                    hasDependenciesReadTime          = true;
                }
                if (end == content.size())
                    break;
                start = end + 1;
                continue;
            }

            if (line == "[inputs]")
                currentSection = Section::Inputs;
            else if (line == "[api-inputs]")
                currentSection = Section::ApiInputs;
            else if (line == "[dependencies]")
                currentSection = Section::Dependencies;
            else if (line == "[api-read-times]")
                currentSection = Section::ApiReadTimes;
            else if (line == "[native-read-times]")
                currentSection = Section::NativeReadTimes;
            else if (line == "[artifacts]")
                currentSection = Section::Artifacts;
            else if (line == "[link-objects]")
                currentSection = Section::LinkObjects;
            else if (line == "[link-libraries]")
                currentSection = Section::LinkLibraries;
            else
            {
                if (currentSection == Section::None)
                    return false;

                switch (currentSection)
                {
                    case Section::Inputs:
                    {
                        WorkspaceInputStamp stamp;
                        std::string_view    path;
                        if (!parseWorkspaceInputLine(path, stamp, line))
                            return false;

                        const fs::path inputPath = fs::path{path}.lexically_normal();
                        outManifest.inputs.push_back(inputPath);
                        outManifest.inputStamps.emplace(inputPath, stamp);
                        break;
                    }
                    case Section::ApiInputs:
                        outManifest.apiInputs.emplace_back(line);
                        break;
                    case Section::Dependencies:
                        outManifest.dependencyDirs.emplace_back(line);
                        break;

                    case Section::ApiReadTimes:
                    case Section::NativeReadTimes:
                    {
                        const size_t separator = line.find('\t');
                        if (separator == std::string_view::npos || separator + 1 == line.size())
                            return false;

                        fs::file_time_type::duration::rep ticks{};
                        const auto [last, error] = std::from_chars(line.data(), line.data() + separator, ticks);
                        if (error != std::errc{} || last != line.data() + separator)
                            return false;

                        fs::path directory{line.substr(separator + 1)};
                        if (!directory.is_absolute())
                            return false;

                        auto& readTimes           = currentSection == Section::ApiReadTimes ? outManifest.apiReadTimes : outManifest.nativeReadTimes;
                        const auto [it, inserted] = readTimes.emplace(directory.lexically_normal(), fs::file_time_type{fs::file_time_type::duration{ticks}});
                        SWC_UNUSED(it);
                        if (!inserted)
                            return false;

                        break;
                    }

                    case Section::Artifacts:
                        outManifest.artifacts.emplace_back(line);
                        break;

                    case Section::LinkObjects:
                    {
                        fs::path path{line};
                        if (!path.is_absolute())
                            return false;

                        outManifest.linkObjects.push_back(std::move(path));
                        break;
                    }

                    case Section::LinkLibraries:
                        outManifest.linkLibraries.emplace_back(line);
                        break;

                    case Section::None:
                        break;
                }
            }

            if (end == content.size())
                break;

            start = end + 1;
        }

        // Written canonical by the build that produced it, so read as it is.
        normalizeWorkspacePathsLexically(outManifest.inputs);
        normalizeWorkspacePathsLexically(outManifest.apiInputs);
        normalizeWorkspacePathsLexically(outManifest.dependencyDirs);
        normalizeWorkspacePathsLexically(outManifest.artifacts);
        normalizeWorkspacePathsLexically(outManifest.linkObjects);
        std::ranges::sort(outManifest.linkLibraries);
        outManifest.linkLibraries.erase(std::ranges::unique(outManifest.linkLibraries).begin(), outManifest.linkLibraries.end());
        return validVersion && hasConfiguration && hasTags && hasInputsReadTime && hasDependenciesReadTime;
    }

    Result writeWorkspaceArtifactManifest(TaskContext& ctx, const WorkspaceArtifactManifest& manifest, const fs::path& manifestPath)
    {
        Utf8 content = std::format("version=10\nconfiguration={}\ntags={}\ninputs-read-at={}\ndependencies-read-at={}\n[inputs]\n", manifest.configuration.view(), manifest.tagsFingerprint.view(), manifest.inputsReadTime.time_since_epoch().count(), manifest.dependenciesReadTime.time_since_epoch().count());
        for (const fs::path& path : manifest.inputs)
        {
            // An input that disappeared during the build keeps an empty stamp, which nothing matches.
            const auto                stampIt = manifest.inputStamps.find(path);
            const WorkspaceInputStamp stamp   = stampIt != manifest.inputStamps.end() ? stampIt->second : WorkspaceInputStamp{};
            content += std::format("{}\t{}\t{}\n", stamp.writeTime.time_since_epoch().count(), stamp.size, Utf8(path).view());
        }

        content += "[dependencies]\n";
        for (const fs::path& path : manifest.dependencyDirs)
        {
            content += Utf8(path);
            content += '\n';
        }

        content += "[api-inputs]\n";
        for (const fs::path& path : manifest.apiInputs)
        {
            content += Utf8(path);
            content += '\n';
        }

        content += "[api-read-times]\n";
        for (const auto& [directory, readTime] : manifest.apiReadTimes)
            content += std::format("{}\t{}\n", readTime.time_since_epoch().count(), Utf8(directory).view());

        content += "[native-read-times]\n";
        for (const auto& [directory, readTime] : manifest.nativeReadTimes)
            content += std::format("{}\t{}\n", readTime.time_since_epoch().count(), Utf8(directory).view());

        content += "[artifacts]\n";
        for (const fs::path& path : manifest.artifacts)
        {
            content += Utf8(path);
            content += '\n';
        }

        content += "[link-objects]\n";
        for (const fs::path& path : manifest.linkObjects)
        {
            content += Utf8(path);
            content += '\n';
        }

        content += "[link-libraries]\n";
        for (const Utf8& library : manifest.linkLibraries)
        {
            content += library;
            content += '\n';
        }

        std::error_code ec;
        fs::create_directories(manifestPath.parent_path(), ec);
        if (ec)
            return FileSystem::reportPathError(ctx, DiagnosticId::cmd_err_api_file_write_failed, manifestPath, FileSystem::normalizeSystemMessage(ec));

        FileSystem::IoErrorInfo ioError;
        if (FileSystem::writeBinaryFileAtomic(manifestPath, content.data(), content.size(), ioError) == Result::Continue)
            return Result::Continue;

        return FileSystem::reportPathError(ctx, DiagnosticId::cmd_err_api_file_write_failed, manifestPath, FileSystem::describeIoFailure(ioError));
    }

    bool workspaceManifestContainsArtifact(const WorkspaceArtifactManifest& manifest, const fs::path& outDir, const fs::path& artifactPath)
    {
        const fs::path normalizedArtifactPath = FileSystem::normalizePath(artifactPath);
        for (const fs::path& relativePath : manifest.artifacts)
        {
            if (FileSystem::pathEquals(FileSystem::normalizePath(outDir / relativePath), normalizedArtifactPath))
                return true;
        }

        return false;
    }

    enum class WorkspaceArtifactState : uint8_t
    {
        Stale,
        UpToDate,
        Relink,
    };

    // The check that decided a module's state. Each reuse check reports the first condition it
    // finds, so the stage line names the actual cause of a rebuild, a relink or a hit.
    enum class WorkspaceArtifactReason : uint8_t
    {
        None,
        InputsUnchanged,
        RebuildRequested,
        NoPreviousBuild,
        BuildRecordOutdated,
        DebugOutputPresent,
        ConfigurationChanged,
        TagsChanged,
        CompilerChanged,
        InputAdded,
        InputChanged,
        DependenciesChanged,
        OutputMissing,
        OutputReplaced,
        ImportedApiChanged,
        NativeDependencyChanged,
        LinkObjectsUnusable,
    };

    struct WorkspaceArtifactDecision
    {
        WorkspaceArtifactState  state  = WorkspaceArtifactState::Stale;
        WorkspaceArtifactReason reason = WorkspaceArtifactReason::None;
        fs::path                path;
    };

    WorkspaceArtifactDecision staleWorkspaceArtifact(const WorkspaceArtifactReason reason, const fs::path& path = {})
    {
        return {.state = WorkspaceArtifactState::Stale, .reason = reason, .path = path};
    }

    Utf8 formatWorkspaceArtifactReason(const WorkspaceArtifactDecision& decision)
    {
        const Utf8 path = FileSystem::formatFileName(decision.path);
        switch (decision.reason)
        {
            case WorkspaceArtifactReason::None:
                return {};
            case WorkspaceArtifactReason::InputsUnchanged:
                return "inputs unchanged";
            case WorkspaceArtifactReason::RebuildRequested:
                return "rebuild requested";
            case WorkspaceArtifactReason::NoPreviousBuild:
                return "no previous build";
            case WorkspaceArtifactReason::BuildRecordOutdated:
                return "build record outdated";
            case WorkspaceArtifactReason::DebugOutputPresent:
                return std::format("unexpected debug output '{}'", path.c_str());
            case WorkspaceArtifactReason::ConfigurationChanged:
                return "configuration changed";
            case WorkspaceArtifactReason::TagsChanged:
                return "tags changed";
            case WorkspaceArtifactReason::CompilerChanged:
                return "compiler changed";
            case WorkspaceArtifactReason::InputAdded:
                return std::format("input '{}' added", path.c_str());
            case WorkspaceArtifactReason::InputChanged:
                return std::format("input '{}' changed", path.c_str());
            case WorkspaceArtifactReason::DependenciesChanged:
                return "dependency set changed";
            case WorkspaceArtifactReason::OutputMissing:
                return std::format("output '{}' missing", path.c_str());
            case WorkspaceArtifactReason::OutputReplaced:
                return std::format("output '{}' replaced", path.c_str());
            case WorkspaceArtifactReason::ImportedApiChanged:
                return std::format("imported API '{}' changed", path.c_str());
            case WorkspaceArtifactReason::NativeDependencyChanged:
                return std::format("native dependency '{}' changed", path.c_str());
            case WorkspaceArtifactReason::LinkObjectsUnusable:
                return std::format("native dependency '{}' changed without usable link objects", path.c_str());
        }

        SWC_UNREACHABLE();
    }

    bool workspaceIncrementalObjectsAreUsable(const WorkspaceArtifactManifest& manifest, const fs::file_time_type buildTime)
    {
        if (manifest.linkObjects.empty())
            return false;

        for (const fs::path& path : manifest.linkObjects)
        {
            fs::file_time_type writeTime;
            if (!tryGetWorkspacePathWriteTime(writeTime, path) || writeTime > buildTime)
                return false;

            std::error_code ec;
            if (!fs::is_regular_file(path, ec) || ec || fs::file_size(path, ec) == 0 || ec)
                return false;
        }

        return true;
    }

    // Both lists are sorted: report the first current input the previous build did not read.
    WorkspaceArtifactDecision workspaceInputsDecision(const WorkspaceArtifactManifest& manifest, const fs::path& compilerPath, const std::span<const fs::path> currentInputs)
    {
        if (!workspacePathListContainsAll(manifest.inputs, currentInputs))
        {
            std::vector<fs::path> added;
            std::ranges::set_difference(currentInputs, manifest.inputs, std::back_inserter(added), {}, &fs::path::native, &fs::path::native);
            return staleWorkspaceArtifact(WorkspaceArtifactReason::InputAdded, added.empty() ? fs::path{} : added.front());
        }

        fs::file_time_type compilerTime;
        if (!tryGetCompilerBuildTime(compilerTime, compilerPath) || manifest.inputsReadTime < compilerTime)
            return staleWorkspaceArtifact(WorkspaceArtifactReason::CompilerChanged);
        for (const fs::path& path : manifest.inputs)
        {
            // A write after the inputs were read may have come too late for the build.
            WorkspaceInputStamp stamp;
            if (!tryGetWorkspaceInputStamp(stamp, path) || manifest.inputsReadTime < stamp.writeTime)
                return staleWorkspaceArtifact(WorkspaceArtifactReason::InputChanged, path);

            const auto recordedIt = manifest.inputStamps.find(path);
            if (recordedIt == manifest.inputStamps.end() || recordedIt->second != stamp)
                return staleWorkspaceArtifact(WorkspaceArtifactReason::InputChanged, path);
        }
        return {.state = WorkspaceArtifactState::UpToDate, .reason = WorkspaceArtifactReason::InputsUnchanged};
    }

    WorkspaceArtifactDecision workspaceArtifactState(const WorkspaceArtifactManifest& manifest, const fs::path& outDir, const fs::path& manifestPath, const fs::path& compilerPath, const std::span<const fs::path> currentInputs, const std::span<const fs::path> currentDependencyDirs, const std::span<const fs::path> requiredArtifacts, const Utf8& configuration, const std::span<const Utf8> tags)
    {
        if (manifest.configuration != configuration)
            return staleWorkspaceArtifact(WorkspaceArtifactReason::ConfigurationChanged);
        if (manifest.tagsFingerprint != workspaceTagsFingerprint(tags))
            return staleWorkspaceArtifact(WorkspaceArtifactReason::TagsChanged);
        const WorkspaceArtifactDecision inputs = workspaceInputsDecision(manifest, compilerPath, currentInputs);
        if (inputs.state != WorkspaceArtifactState::UpToDate)
            return inputs;
        if (!sameWorkspacePathList(manifest.dependencyDirs, currentDependencyDirs))
            return staleWorkspaceArtifact(WorkspaceArtifactReason::DependenciesChanged);

        // Every recorded artifact must still exist, but we deliberately do not use the
        // earliest artifact mtime as the build timestamp. Some artifacts (notably the
        // linker-generated import library) are preserved as-is across rebuilds when their
        // contents are unchanged, so their mtime lags far behind the actual build. Using
        // that lagging mtime would make the module appear permanently stale.
        for (const fs::path& relativeArtifactPath : manifest.artifacts)
        {
            fs::file_time_type artifactTime;
            const fs::path     artifactPath = (outDir / relativeArtifactPath).lexically_normal();
            if (!tryGetWorkspacePathWriteTime(artifactTime, artifactPath))
                return staleWorkspaceArtifact(WorkspaceArtifactReason::OutputMissing, artifactPath);
        }

        // The manifest is rewritten at the end of every successful build, so its write time
        // reliably reflects when this module was last produced by the compiler.
        fs::file_time_type buildTime{};
        if (!tryGetWorkspacePathWriteTime(buildTime, manifestPath))
            return staleWorkspaceArtifact(WorkspaceArtifactReason::NoPreviousBuild);
        if (manifest.inputsReadTime > buildTime || manifest.dependenciesReadTime > buildTime)
            return staleWorkspaceArtifact(WorkspaceArtifactReason::BuildRecordOutdated);
        std::vector<fs::path> currentApiInputs;
        for (const auto& [directory, readTime] : manifest.apiReadTimes)
        {
            if (readTime > buildTime)
                return staleWorkspaceArtifact(WorkspaceArtifactReason::BuildRecordOutdated);
            if (!workspaceApiInputsAreUpToDate(currentApiInputs, directory, readTime))
                return staleWorkspaceArtifact(WorkspaceArtifactReason::ImportedApiChanged, directory);
        }
        normalizeWorkspacePathsLexically(currentApiInputs);
        if (!sameWorkspacePathList(manifest.apiInputs, currentApiInputs))
            return staleWorkspaceArtifact(WorkspaceArtifactReason::DependenciesChanged);
        fs::path changedNativeDependency;
        for (const auto& [directory, readTime] : manifest.nativeReadTimes)
        {
            fs::file_time_type dependencyTime;
            if (readTime > buildTime)
                return staleWorkspaceArtifact(WorkspaceArtifactReason::BuildRecordOutdated);
            if (!tryGetWorkspaceDependencyBuildTime(dependencyTime, directory, manifestPath))
                return staleWorkspaceArtifact(WorkspaceArtifactReason::OutputMissing, directory);
            if (dependencyTime > readTime && changedNativeDependency.empty())
                changedNativeDependency = directory;
        }

        // Backstop for an artifact replaced behind the compiler's back. Build modes no
        // longer share an artifact name, so this no longer covers test-versus-run.
        for (const fs::path& artifactPath : requiredArtifacts)
        {
            fs::file_time_type artifactTime;
            if (!tryGetWorkspacePathWriteTime(artifactTime, artifactPath))
                return staleWorkspaceArtifact(WorkspaceArtifactReason::OutputMissing, artifactPath);
            if (artifactTime > buildTime)
                return staleWorkspaceArtifact(WorkspaceArtifactReason::OutputReplaced, artifactPath);
        }

        // API and native read boundaries own dependency freshness at the granularity
        // this module consumed; an unrelated artifact generation does not date it.
        if (changedNativeDependency.empty())
            return inputs;
        if (!workspaceIncrementalObjectsAreUsable(manifest, buildTime))
            return staleWorkspaceArtifact(WorkspaceArtifactReason::LinkObjectsUnusable, changedNativeDependency);
        return {.state = WorkspaceArtifactState::Relink, .reason = WorkspaceArtifactReason::NativeDependencyChanged, .path = changedNativeDependency};
    }

    bool shouldTryReuseWorkspaceArtifacts(const CommandLine& cmdLine, const Runtime::BuildCfgBackendKind backendKind)
    {
        // Reusing the module artifact would skip all its optimizer passes.
        if (cmdLine.rebuild || cmdLine.dryRun || cmdLine.showConfig || cmdLine.optimizerStats || !cmdLine.optimizerRemarks.empty())
            return false;

        if (cmdLine.command == CommandKind::Test)
        {
            if (effectiveBackendKind(cmdLine, backendKind) != Runtime::BuildCfgBackendKind::Executable)
                return false;
            return !cmdLine.testJit && cmdLine.testNative && cmdLine.output;
        }

        return cmdLine.command != CommandKind::Doc;
    }

    bool hasWorkspaceVerifyDirectives(const CompilerInstance& compiler)
    {
        for (const SourceFile* file : compiler.files())
        {
            if (file && file->unitTest().hasExpectedDirectives())
                return true;
        }

        return false;
    }

    bool shouldWriteWorkspaceArtifactManifest(const CompilerInstance& compiler)
    {
        const CommandLine& cmdLine = compiler.cmdLine();
        if (cmdLine.dryRun || cmdLine.showConfig || cmdLine.command == CommandKind::Doc)
            return false;
        if (cmdLine.command != CommandKind::Test)
            return true;

        // A cached test has no AST against which source-driven expectations can be checked.
        // Keep compiling those inputs so every Verify directive is evaluated on every run.
        return compiler.buildCfg().backendKind == Runtime::BuildCfgBackendKind::Executable &&
               cmdLine.testNative && cmdLine.output && !hasWorkspaceVerifyDirectives(compiler);
    }

    bool isLegacyWorkspaceTestArtifact(const fs::path& path, const bool focusedOnly)
    {
        const std::string name = path.filename().string();
        if (!focusedOnly && name == ".swc-artifacts.test")
            return true;

        const fs::path extension = path.extension();
        if (extension != ".dll" && extension != ".exe" && extension != ".lib" && extension != ".pdb")
            return false;
        return focusedOnly ? name.contains(".test.focused.") : name.contains(".test.");
    }

    Result removeLegacyWorkspaceTestArtifacts(TaskContext& ctx, const fs::path& directory, const bool focusedOnly)
    {
        std::error_code ec;
        fs::path        failedPath = directory;
        const bool      exists     = fs::exists(directory, ec);
        if (ec)
            return FileSystem::reportPathError(ctx, DiagnosticId::cmd_err_clean_remove_failed, directory, FileSystem::normalizeSystemMessage(ec));
        if (!exists)
            return Result::Continue;

        for (fs::directory_iterator it(directory, fs::directory_options::skip_permission_denied, ec), end; it != end; it.increment(ec))
        {
            if (ec)
                break;

            ec.clear();
            const bool isRegularFile = it->is_regular_file(ec);
            if (ec)
                break;
            if (!isRegularFile || !isLegacyWorkspaceTestArtifact(it->path(), focusedOnly))
                continue;

            failedPath = it->path();
            fs::remove(it->path(), ec);
            if (ec)
                break;
        }

        if (!ec)
            return Result::Continue;

        return FileSystem::reportPathError(ctx, DiagnosticId::cmd_err_clean_remove_failed, failedPath, FileSystem::normalizeSystemMessage(ec));
    }

    // An empty state adds nothing: the stage line already says a module is up to date.
    Utf8 formatWorkspaceArtifactStat(const CompilerInstance& compiler, const WorkspaceArtifactDecision& decision, const std::string_view state = {})
    {
        std::vector<Utf8> parts;
        parts.push_back(Utf8{state});
        parts.push_back(formatWorkspaceArtifactReason(decision));
        if (!compiler.lastArtifactLabel().empty())
            parts.push_back(Utf8{compiler.lastArtifactLabel()});
        return ScopedTimedLog::joinStatItems(parts);
    }

    // Where a dependency directory sits inside the root it was found through. A copy keeps that
    // shape — '<module>/<backend>/<build-cfg>/<arch>' — so a path in a diagnostic still says which
    // module and which configuration the compiler was reading.
    Result resolveDependencyMirrorRelativePath(fs::path& outRelativePath, TaskContext& ctx, const fs::path& normalizedSourceDir, const fs::path& normalizedSourceRoot)
    {
        if (!FileSystem::pathStartsWith(normalizedSourceDir, normalizedSourceRoot))
        {
            const Utf8 because = std::format("dependency folder '{}' is not under root '{}'", Utf8(normalizedSourceDir).c_str(), Utf8(normalizedSourceRoot).c_str());
            return reportWorkspaceDependencySyncFailure(ctx, normalizedSourceDir, because);
        }

        outRelativePath = normalizedSourceDir.lexically_relative(normalizedSourceRoot);
        if (outRelativePath.empty() || pathIsCurrentOrParentDirectory(outRelativePath))
        {
            const Utf8 because = std::format("cannot mirror dependency folder '{}' from root '{}'", Utf8(normalizedSourceDir).c_str(), Utf8(normalizedSourceRoot).c_str());
            return reportWorkspaceDependencySyncFailure(ctx, normalizedSourceDir, because);
        }

        return Result::Continue;
    }

    // One file an entry must hold, named relative to the directory it was copied from.
    struct DependencyCacheFile
    {
        fs::path             relativePath;
        uintmax_t            size       = 0;
        const SourceContent* apiContent = nullptr;
    };

    // Cache identity describes the bytes and their paths, not where one workspace happened to
    // build them or when it did so.
    bool tryCollectDependencyCacheSignature(Utf8& outSignature, std::vector<DependencyCacheFile>& outFiles, const fs::path& srcDir, const std::vector<ModuleApi::SourceSnapshot>* apiSnapshot)
    {
        std::vector<Utf8> entries;
        std::error_code   ec;
        outFiles.clear();
        for (fs::recursive_directory_iterator it(srcDir, fs::directory_options::skip_permission_denied, ec), end; it != end; it.increment(ec))
        {
            if (ec)
                return false;
            if (apiSnapshot && (ModuleApi::isPublishedFile(it->path()) || it->path().filename() == ".swc-api-incomplete"))
                continue;
            if (isWorkspaceDependencyTempPath(it->path()) || FileSystem::isMovedAsidePath(it->path()))
                continue;

            ec.clear();
            if (!it->is_regular_file(ec) || ec)
                continue;

            std::vector<char>       content;
            FileSystem::IoErrorInfo ioError;
            if (FileSystem::readBinaryFile(it->path(), content, ioError) != Result::Continue)
                return false;

            const fs::path relativePath = it->path().lexically_relative(srcDir);
            const auto     digest       = sha256(std::as_bytes(std::span{content.data(), content.size()}));
            entries.emplace_back(std::format("{}\t{}\t{}", Utf8(relativePath).c_str(), content.size(), Utf8Helper::toLowerHex(digest).c_str()));
            outFiles.push_back({.relativePath = relativePath, .size = content.size()});
        }

        if (apiSnapshot)
        {
            for (const ModuleApi::SourceSnapshot& file : *apiSnapshot)
            {
                const std::string_view content      = file.content->view();
                const fs::path         relativePath = file.path.lexically_relative(srcDir);
                const auto             digest       = sha256(std::span{reinterpret_cast<const std::byte*>(content.data()), content.size()});
                entries.emplace_back(std::format("{}\t{}\t{}", Utf8(relativePath).c_str(), content.size(), Utf8Helper::toLowerHex(digest).c_str()));
                outFiles.push_back({.relativePath = relativePath, .size = content.size(), .apiContent = file.content.get()});
            }
        }

        // The order a directory is walked in is not part of what it holds.
        std::ranges::sort(entries);
        outSignature = Utf8Helper::join(entries, "\n");
        return true;
    }

    fs::path dependencyCacheEntryDirectory(const fs::path& relativePath, const Utf8& signature)
    {
        // Keep the module/configuration layout in the key while allowing identical builds from
        // different workspace roots to share the same immutable entry.
        Utf8 identity = "version=2\nrelative=";
        identity += Utf8(relativePath);
        identity += '\n';
        identity += signature;

        const std::string_view identityView = identity.view();
        const auto             digest       = sha256(std::span{reinterpret_cast<const std::byte*>(identityView.data()), identityView.size()});
        return (WorkspaceLayout::dependencyCacheRoot() / fs::path(Utf8Helper::toLowerHex(digest).c_str())).lexically_normal();
    }

    // Re-dates the entry, so that a trim can tell what is still in use from what nothing has asked
    // for in weeks. It is the one thing ever written to a published entry, it says nothing about
    // the copy, and a cache that fails to record it still answers every question correctly.
    void touchDependencyCacheEntry(const fs::path& entryDir)
    {
        std::error_code ec;
        fs::last_write_time(WorkspaceLayout::dependencyCacheUsedMarkerPath(entryDir), fs::file_time_type::clock::now(), ec);
    }

    Result writeDependencyCacheUsedMarker(TaskContext& ctx, const fs::path& entryDir, const fs::path& srcDir)
    {
        const fs::path          markerPath = WorkspaceLayout::dependencyCacheUsedMarkerPath(entryDir);
        const Utf8              content    = std::format("{}\n", Utf8(srcDir).c_str());
        FileSystem::IoErrorInfo ioError;
        if (FileSystem::writeBinaryFile(markerPath, content.data(), content.size(), ioError) == Result::Continue)
            return Result::Continue;

        return reportWorkspaceDependencySyncFailure(ctx, markerPath, FileSystem::describeIoFailure(ioError));
    }

    // Moves an entry out of the cache, then removes it. The rename is what makes the entry stop
    // existing for everyone else; a removal that stops halfway only leaves debris in staging.
    bool retireDependencyCacheEntry(const fs::path& entryDir)
    {
        const Utf8     retiredName = std::format("{}.retired.{}", entryDir.filename().string(), Os::currentProcessId());
        const fs::path retiredDir  = (WorkspaceLayout::dependencyCacheStagingRoot() / fs::path(retiredName.c_str())).lexically_normal();

        std::error_code ec;
        fs::remove_all(retiredDir, ec);
        ec.clear();
        fs::create_directories(retiredDir.parent_path(), ec);
        ec.clear();
        fs::rename(entryDir, retiredDir, ec);
        if (ec)
            return false;

        ec.clear();
        fs::remove_all(retiredDir, ec);
        return true;
    }

    // A published entry is never rewritten, but nothing stops something outside the compiler from
    // removing part of it: an age-based sweep of the temporary directory deletes the old copied
    // files and keeps the marker every use re-dates, leaving a directory that only looks like an
    // entry. Check every file's size and compare API sources with the captured bytes: a
    // different API can have the same size even when its timestamp was preserved.
    bool isCompleteDependencyCacheEntry(const fs::path& mirroredDir, std::span<const DependencyCacheFile> files)
    {
        std::error_code ec;
        if (!fs::is_directory(mirroredDir, ec) || ec)
            return false;

        std::vector<char> apiBytes;
        for (const DependencyCacheFile& file : files)
        {
            const fs::path path = mirroredDir / file.relativePath;
            if (file.apiContent)
            {
                if (!ModuleApi::sourceMatches(apiBytes, path, file.apiContent->view()))
                    return false;
                continue;
            }

            ec.clear();
            const uintmax_t size = fs::file_size(path, ec);
            if (ec || size != file.size)
                return false;
        }

        return true;
    }

    // Days a copy may go unused before a newly published one takes it. Long enough that a
    // configuration returned to after a weekend is still there, short enough that a week of
    // rebuilding the library does not keep every intermediate state of it.
    constexpr uint32_t K_DEPENDENCY_CACHE_UNUSED_DAYS = 7;

    // Removes what nothing has used in a while, and only right after a new entry is published:
    // that is exactly when the cache grew, and it is rare enough for one directory scan to cost
    // nothing. Everything here is a cache operation, so a failure is not reported — it only means
    // the disk is given back later, by the next publication or by `swc clean --cache`.
    //
    // An entry is renamed out of the way before it is removed, because a copy in use cannot be
    // renamed — Windows holds the directory of a library it has loaded — while a removal that
    // failed halfway would leave a gutted entry that still looks complete to the next run.
    void trimUnusedDependencyCacheEntries(const fs::path& publishedEntryDir)
    {
        std::vector<fs::path> unusedEntryDirs;
        const bool            scanned = WorkspaceLayout::visitUnusedDependencyCacheEntries(K_DEPENDENCY_CACHE_UNUSED_DAYS, [&](const fs::path& entryDir) {
            if (!FileSystem::pathEquals(entryDir, publishedEntryDir))
                unusedEntryDirs.push_back(entryDir);
        });
        if (!scanned)
            return;

        for (const fs::path& entryDir : unusedEntryDirs)
            retireDependencyCacheEntry(entryDir);
    }

    Result copyDependencyCacheTree(TaskContext& ctx, const fs::path& srcDir, const fs::path& dstDir, const std::vector<ModuleApi::SourceSnapshot>* apiSnapshot)
    {
        std::error_code ec;
        for (fs::recursive_directory_iterator it(srcDir, fs::directory_options::skip_permission_denied, ec), end; it != end; it.increment(ec))
        {
            if (ec)
                return reportWorkspaceDependencySyncFailure(ctx, srcDir, FileSystem::normalizeSystemMessage(ec));

            const fs::path relativePath = it->path().lexically_relative(srcDir);
            if (relativePath.empty())
                continue;
            if (apiSnapshot && (ModuleApi::isPublishedFile(relativePath) || relativePath == ".swc-api-incomplete"))
                continue;
            if (isWorkspaceDependencyTempPath(it->path()) || FileSystem::isMovedAsidePath(it->path()))
                continue;

            const fs::path dstPath = (dstDir / relativePath).lexically_normal();
            ec.clear();
            if (it->is_directory(ec))
            {
                ec.clear();
                fs::create_directories(dstPath, ec);
                if (ec)
                    return reportWorkspaceDependencySyncFailure(ctx, dstPath, FileSystem::normalizeSystemMessage(ec));
                continue;
            }

            ec.clear();
            if (!it->is_regular_file(ec) || ec)
                continue;

            ec.clear();
            fs::copy_file(it->path(), dstPath, fs::copy_options::overwrite_existing, ec);
            if (ec)
                return reportWorkspaceDependencySyncFailure(ctx, dstPath, FileSystem::normalizeSystemMessage(ec));

            // The copy keeps the date of its source, so what an entry holds stays recognizable as
            // what it was made from.
            ec.clear();
            const auto srcTime = fs::last_write_time(it->path(), ec);
            if (!ec)
            {
                ec.clear();
                fs::last_write_time(dstPath, srcTime, ec);
            }
        }

        if (apiSnapshot)
            SWC_RESULT(ModuleApi::writeSnapshot(ctx, *apiSnapshot, srcDir, dstDir));
        return Result::Continue;
    }

    // Fills an entry, and makes it exist for everyone else in one step.
    //
    // The copy is assembled under a name only this process uses and moved into place by a single
    // rename, so no other compiler can find a directory that is still being written. Losing that
    // rename is the ordinary outcome of two scripts starting at once rather than a failure: the
    // entry the other one published holds the same bytes, and this copy is dropped.
    Result publishDependencyCacheEntry(TaskContext& ctx, const fs::path& entryDir, const fs::path& srcDir, const fs::path& relativePath, const std::vector<ModuleApi::SourceSnapshot>* apiSnapshot)
    {
        const Utf8     stagingName = std::format("{}.{}", entryDir.filename().string(), Os::currentProcessId());
        const fs::path stagingDir  = (WorkspaceLayout::dependencyCacheStagingRoot() / fs::path(stagingName.c_str())).lexically_normal();

        std::error_code ec;
        fs::remove_all(stagingDir, ec);

        ec.clear();
        fs::create_directories(stagingDir / relativePath, ec);
        if (ec)
            return reportWorkspaceDependencySyncFailure(ctx, stagingDir, FileSystem::normalizeSystemMessage(ec));

        Result result = copyDependencyCacheTree(ctx, srcDir, (stagingDir / relativePath).lexically_normal(), apiSnapshot);
        if (result == Result::Continue)
            result = writeDependencyCacheUsedMarker(ctx, stagingDir, srcDir);

        if (result == Result::Continue)
        {
            ec.clear();
            fs::create_directories(entryDir.parent_path(), ec);
            ec.clear();
            fs::rename(stagingDir, entryDir, ec);
            if (ec && !fs::is_directory(entryDir))
                result = reportWorkspaceDependencySyncFailure(ctx, entryDir, FileSystem::normalizeSystemMessage(ec));
        }

        ec.clear();
        fs::remove_all(stagingDir, ec);

        if (result == Result::Continue)
            trimUnusedDependencyCacheEntries(entryDir);
        return result;
    }

    // Answers with a directory holding the same files as `srcDir`, that nothing will rewrite.
    //
    // A tool consumes its dependencies from a copy rather than from where they were built,
    // because the compiler loads their shared libraries into its own process: pointed at the build
    // output, a script that rebuilds a library it uses would be asked to replace a DLL Windows
    // has locked. Naming the copy after what it holds is what makes
    // the copy affordable: every tool importing the same build shares one, and a rebuilt
    // dependency lands in a new entry beside the one a running compiler is still reading.
    Result resolveDependencyCacheEntry(fs::path& outMirroredDir, TaskContext& ctx, const fs::path& srcDir, const fs::path& relativePath, const std::vector<ModuleApi::SourceSnapshot>* apiSnapshot)
    {
        Utf8                             signature;
        std::vector<DependencyCacheFile> files;
        if (!tryCollectDependencyCacheSignature(signature, files, srcDir, apiSnapshot))
            return reportWorkspaceDependencySyncFailure(ctx, srcDir, "cannot read what the dependency holds");

        const fs::path  entryDir    = dependencyCacheEntryDirectory(relativePath, signature);
        const fs::path  mirroredDir = (entryDir / relativePath).lexically_normal();
        std::error_code ec;
        if (fs::is_directory(entryDir, ec) && !isCompleteDependencyCacheEntry(mirroredDir, files))
        {
            // A damaged entry is replaced by a fresh copy under the same name. Another compiler
            // repairing it at the same moment publishes the same bytes, so whichever copy ends up
            // under that name holds what this one would have.
            if (!retireDependencyCacheEntry(entryDir) && fs::is_directory(entryDir, ec) && !isCompleteDependencyCacheEntry(mirroredDir, files))
                return reportWorkspaceDependencySyncFailure(ctx, mirroredDir, "cannot replace the damaged dependency copy");
        }

        ec.clear();
        if (!fs::is_directory(entryDir, ec))
            SWC_RESULT(publishDependencyCacheEntry(ctx, entryDir, srcDir, relativePath, apiSnapshot));

        touchDependencyCacheEntry(entryDir);
        outMirroredDir = mirroredDir;
        return Result::Continue;
    }

}

struct DependencyPlanBuilder
{
    explicit DependencyPlanBuilder(CompilerInstance& compilerInstance, TaskContext& taskContext);

    Result build(CompilerInstance::DependencyPlan& outPlan, std::span<const CompilerInstance::ModuleSetupImport> imports);
    Result resolveExplicitDependencyRoot(fs::path& outRoot, const CompilerInstance::ModuleSetupImport& importRequest) const;
    Result resolveLinkAndSharedDirs(CompilerInstance::ResolvedDependencyPaths& outPaths, const fs::path& dependencyRoot, const CompilerInstance::ModuleSetupImport& importRequest) const;
    bool   mirrorsDependencies() const;
    Result mirrorDependencyDir(fs::path& ioDir, const fs::path& sourceDependencyRoot, const std::vector<ModuleApi::SourceSnapshot>* apiSnapshot = nullptr);
    bool   tryResolveDependencyApiDir(CompilerInstance::ResolvedDependencyPaths& outPaths, Utf8& outBecause, const fs::path& dependencyRoot, const CompilerInstance::ModuleSetupImport& importRequest) const;
    Result resolveDependencyImportDir(CompilerInstance::ResolvedDependencyPaths& outPaths, const CompilerInstance::ModuleSetupImport& importRequest, const fs::path* preferredDependencyRoot);
    Result captureDependencyImportSnapshot(const fs::path& depsFile, CompilerInstance::ModuleSetupSnapshot& outSnapshot) const;
    // Parsing and checking dependency metadata is expensive, and several roots can reach the same
    // file. Cache its import list so the global resolution visits it once.
    Result      captureDependencyImports(const fs::path& depsFile, const std::vector<CompilerInstance::ModuleSetupImport>** outImports);
    Result      resolveNode(size_t& outIndex, CompilerInstance::DependencyPlan& plan, const CompilerInstance::ModuleSetupImport& importRequest, const fs::path* preferredDependencyRoot);
    static void collectClosure(std::vector<size_t>& outClosure, std::vector<Utf8>& outModules, const CompilerInstance::DependencyPlan& plan, size_t nodeIndex);

    CompilerInstance& instance() const
    {
        SWC_ASSERT(compiler);
        return *compiler;
    }

    TaskContext& taskCtx() const
    {
        SWC_ASSERT(ctx);
        return *ctx;
    }

    CompilerInstance*                                                          compiler = nullptr;
    TaskContext*                                                               ctx      = nullptr;
    fs::path                                                                   workspaceOutputRoot;
    std::unordered_map<Utf8, fs::path>                                         dependencyCacheEntries;
    std::unordered_map<Utf8, size_t>                                           nodeIndices;
    std::unordered_map<Utf8, std::vector<CompilerInstance::ModuleSetupImport>> dependencyImportsCache;
};

struct ModuleSetupInputApplier
{
    explicit ModuleSetupInputApplier(CompilerInstance& compilerInstance, TaskContext& taskContext);

    // One resolved import: which plan owns it, and which binding inside that plan. A workspace-wide
    // plan is shared by every module it builds, so the link kind is decided against the module
    // being built and never written back into the plan.
    struct ResolvedImport
    {
        const CompilerInstance::ModuleSetupImport*         request = nullptr;
        const CompilerInstance::DependencyPlan*            plan    = nullptr;
        const CompilerInstance::ResolvedDependencyBinding* binding = nullptr;
    };

    Result apply(const CompilerInstance::ModuleSetupSnapshot& setupSnapshot, const CompilerInstance::DependencyPlan& dependencyPlan);
    bool   shouldLinkDependenciesIn(std::span<const ResolvedImport> resolvedImports) const;

    CompilerInstance& instance() const
    {
        SWC_ASSERT(compiler);
        return *compiler;
    }

    TaskContext& taskCtx() const
    {
        SWC_ASSERT(ctx);
        return *ctx;
    }

    CompilerInstance* compiler = nullptr;
    TaskContext*      ctx      = nullptr;
};

DependencyPlanBuilder::DependencyPlanBuilder(CompilerInstance& compilerInstance, TaskContext& taskContext)
{
    compiler = &compilerInstance;
    ctx      = &taskContext;
    if (!instance().cmdLine().workspacePath.empty())
    {
        workspaceOutputRoot = FileSystem::normalizePath(WorkspaceLayout::workspaceOutputDirectory(instance().cmdLine().workspacePath));
    }
}

ModuleSetupInputApplier::ModuleSetupInputApplier(CompilerInstance& compilerInstance, TaskContext& taskContext)
{
    compiler = &compilerInstance;
    ctx      = &taskContext;
}

// Whether this module takes its dependencies' code in rather than importing it, for the whole
// import closure at once.
//
// Only an executable does: a library keeps importing, so that everything loading it shares one copy
// of a module's code and of the runtime state that comes with it. And the answer covers the closure
// or nothing, because an executable that links one module in while loading another built against
// that same module's DLL runs two copies of it — two allocators, two runtime contexts, and memory
// that cannot cross between them. A module pinned with `link:` states its own kind, which settles
// the question for every other.
bool ModuleSetupInputApplier::shouldLinkDependenciesIn(const std::span<const ModuleSetupInputApplier::ResolvedImport> resolvedImports) const
{
    if (!mayLinkDependenciesIn(instance()))
        return false;

    for (const ResolvedImport& resolvedImport : resolvedImports)
    {
        // The request is read as well as the node it resolved to: one node answers for every import
        // naming the same module, and keeps the kind of the import that created it.
        if (resolvedImport.request->linkBackendKind == Runtime::BuildCfgBackendKind::SharedLibrary)
            return false;

        for (const size_t nodeIndex : resolvedImport.binding->closure)
        {
            const CompilerInstance::ResolvedDependencyNode& node = resolvedImport.plan->nodes[nodeIndex];

            // Only a module asked for as a shared library settles the question, and it settles it
            // against linking anything in: it puts a DLL in the process whatever we do here. One
            // asked for as a static library already answers the way we would.
            if (node.linkBackendKind == Runtime::BuildCfgBackendKind::SharedLibrary)
                return false;

            // A module publishing a shared library but no archive of its own code cannot be linked
            // in. One publishing neither ('export') contributes no code at all and takes part in
            // either answer.
            if (!node.paths.sharedDir.empty() && node.paths.staticDir.empty())
                return false;
        }
    }

    return true;
}

Result ModuleSetupInputApplier::apply(const CompilerInstance::ModuleSetupSnapshot& setupSnapshot, const CompilerInstance::DependencyPlan& dependencyPlan)
{
    instance().moduleSetupImports_ = setupSnapshot.imports;
    instance().nativeRuntimeImports_.clear();
    instance().moduleSetupLoadedFiles_ = setupSnapshot.loadedFiles;
    instance().moduleApiReadTimes_.clear();
    instance().moduleNativeReadTimes_.clear();
    instance().moduleStaticLinkReadTimes_.clear();
    instance().moduleApiInputs_.clear();

    std::vector<std::unique_ptr<CompilerInstance::DependencyPlan>> localPlans;
    std::vector<ResolvedImport>                                    resolvedImports;
    resolvedImports.reserve(setupSnapshot.imports.size());

    for (const CompilerInstance::ModuleSetupImport& importRequest : setupSnapshot.imports)
    {
        const CompilerInstance::ResolvedDependencyBinding* binding = nullptr;
        for (const CompilerInstance::ResolvedDependencyBinding& candidate : dependencyPlan.bindings)
        {
            if (isSameImportRequest(candidate.request, importRequest))
            {
                binding = &candidate;
                break;
            }
        }

        // Workspace-local imports become resolvable in build order, after their producer has
        // published its artifacts. External imports are always present in the command-wide plan.
        const CompilerInstance::DependencyPlan* bindingPlan = &dependencyPlan;
        if (!binding)
        {
            auto                  localPlan = std::make_unique<CompilerInstance::DependencyPlan>();
            DependencyPlanBuilder builder(instance(), taskCtx());
            SWC_RESULT(builder.build(*localPlan, std::span{&importRequest, 1}));
            SWC_ASSERT(localPlan->bindings.size() == 1);
            binding     = &localPlan->bindings.front();
            bindingPlan = localPlan.get();
            localPlans.push_back(std::move(localPlan));
        }

        resolvedImports.push_back({.request = &importRequest, .plan = bindingPlan, .binding = binding});
    }

    const bool linkDependenciesIn = shouldLinkDependenciesIn(resolvedImports);

    for (const ResolvedImport& resolvedImport : resolvedImports)
    {
        for (const size_t nodeIndex : resolvedImport.binding->closure)
        {
            const CompilerInstance::ResolvedDependencyNode& node = resolvedImport.plan->nodes[nodeIndex];
            instance().appendImportedApiSnapshot(node.apiFiles, node.moduleName.view(), node.paths.apiDir, node.apiSourceDir);
            for (const ModuleApi::SourceSnapshot& source : node.apiFiles)
                instance().moduleApiInputs_.push_back((node.apiSourceDir / source.path.lexically_relative(node.paths.apiDir)).lexically_normal());
            auto [readTime, inserted] = instance().moduleApiReadTimes_.emplace(node.apiSourceDir, node.apiReadTime);
            if (!inserted)
                readTime->second = std::min(readTime->second, node.apiReadTime);
            const fs::path& linkSourceDir = linkDependenciesIn && !node.paths.staticDir.empty() ? node.sourcePaths.staticDir : node.sourcePaths.linkDir;
            if (!node.sourcePaths.staticDir.empty() && FileSystem::pathEquals(linkSourceDir, node.sourcePaths.staticDir))
            {
                auto [staticReadTime, staticInserted] = instance().moduleStaticLinkReadTimes_.emplace(linkSourceDir, node.nativeReadTime);
                if (!staticInserted)
                    staticReadTime->second = std::min(staticReadTime->second, node.nativeReadTime);
            }
            for (const fs::path& sourceDir : {linkSourceDir, node.sourcePaths.sharedDir})
            {
                if (sourceDir.empty())
                    continue;
                auto [nativeReadTime, nativeInserted] = instance().moduleNativeReadTimes_.emplace(sourceDir, node.nativeReadTime);
                if (!nativeInserted)
                    nativeReadTime->second = std::min(nativeReadTime->second, node.nativeReadTime);
            }
            instance().registerImportedDependencyLinkDir(linkDependenciesIn && !node.paths.staticDir.empty() ? node.paths.staticDir : node.paths.linkDir);
            instance().registerImportedSharedModuleDir(node.paths.sharedDir);
            if (hostTargetOs() == Runtime::TargetOs::Linux && !node.paths.sharedDir.empty())
            {
                std::vector<size_t> closure;
                std::vector<Utf8>   transitiveModules;
                DependencyPlanBuilder::collectClosure(closure, transitiveModules, *resolvedImport.plan, nodeIndex);
                std::vector<Utf8> sharedDependencies;
                for (const size_t dependencyIndex : closure)
                {
                    const auto& dependency = resolvedImport.plan->nodes[dependencyIndex];
                    if (dependencyIndex != nodeIndex && !dependency.paths.sharedDir.empty())
                        sharedDependencies.push_back(resolveDependencyLinkModuleName(dependency.paths.sharedDir, dependency.moduleName.view(), instance().cmdLine().targetOs));
                }
                const Utf8 library = resolveDependencyLinkModuleName(node.paths.sharedDir, node.moduleName.view(), instance().cmdLine().targetOs);
                instance().externalModuleMgr().registerDependencies(library, std::move(sharedDependencies));
            }
        }

        const CompilerInstance::ResolvedDependencyNode& directNode = resolvedImport.plan->nodes[resolvedImport.binding->nodeIndex];
        const fs::path&                                 linkDir    = linkDependenciesIn && !directNode.paths.staticDir.empty() ? directNode.paths.staticDir : directNode.paths.linkDir;
        if (!linkDir.empty())
        {
            CompilerInstance::NativeRuntimeImport runtimeImport;
            runtimeImport.moduleName           = resolvedImport.request->moduleName;
            runtimeImport.linkModuleName       = resolveDependencyLinkModuleName(linkDir, resolvedImport.request->moduleName.view(), instance().cmdLine().targetOs);
            runtimeImport.transitiveImports    = resolvedImport.binding->transitiveImports;
            runtimeImport.hasSharedRuntimeHook = !directNode.paths.sharedDir.empty();
            instance().nativeRuntimeImports_.push_back(std::move(runtimeImport));
        }
    }

    for (const fs::path& filePath : setupSnapshot.loadedFiles)
    {
        fs::path resolvedPath = filePath;
        SWC_RESULT(FileSystem::resolveFile(taskCtx(), resolvedPath));
        if (instance().hasResolvedFilePath(resolvedPath))
            continue;

        // 'SetupLoaded' is what tells the regular pass to skip the module setup directives this
        // file states: the setup pass has already read them, and reading them again here would
        // report them as directives outside a module setup file.
        instance().addResolvedFile(resolvedPath, FileFlagsE::ModuleSrc | FileFlagsE::SetupLoaded);
    }

    return Result::Continue;
}

Result DependencyPlanBuilder::resolveExplicitDependencyRoot(fs::path& outRoot, const CompilerInstance::ModuleSetupImport& importRequest) const
{
    if (importRequest.location == "swag@std")
        return resolveSwagStdOutputRoot(outRoot, taskCtx());

    outRoot = fs::path(importRequest.location.c_str());
    if (outRoot.is_relative())
    {
        const fs::path baseDir = !importRequest.baseDir.empty() ? importRequest.baseDir : (instance().cmdLine().moduleFilePath.empty() ? FileSystem::currentPathNoThrow() : instance().cmdLine().moduleFilePath.parent_path());
        if (!baseDir.empty())
            outRoot = (baseDir / outRoot).lexically_normal();
    }

    SWC_RESULT(FileSystem::resolveFolder(taskCtx(), outRoot));
    return Result::Continue;
}

Result DependencyPlanBuilder::resolveLinkAndSharedDirs(CompilerInstance::ResolvedDependencyPaths& outPaths, const fs::path& dependencyRoot, const CompilerInstance::ModuleSetupImport& importRequest) const
{
    outPaths.linkDir.clear();
    outPaths.sharedDir.clear();
    outPaths.staticDir.clear();
    outPaths.sourceRoot = FileSystem::normalizePath(dependencyRoot);

    const CommandLine&                     cmdLine = instance().cmdLine();
    Utf8                                   because;
    std::vector<DependencyConfigCandidate> matches;
    const Result                           collected = collectDependencyConfigurationMatches(matches, because, dependencyRoot, importRequest.moduleName.view(), cmdLine);
    if (collected == Result::Continue)
    {
        if (const fs::path* sharedDir = findDependencyBackendDirectory(matches, Runtime::BuildCfgBackendKind::SharedLibrary))
            outPaths.sharedDir = *sharedDir;

        if (const fs::path* staticDir = findDependencyBackendDirectory(matches, Runtime::BuildCfgBackendKind::StaticLibrary))
            outPaths.staticDir = *staticDir;
    }

    if (importRequest.linkBackendKind != Runtime::BuildCfgBackendKind::None)
    {
        if (collected == Result::Continue)
        {
            if (const fs::path* linkDir = findDependencyBackendDirectory(matches, importRequest.linkBackendKind))
            {
                outPaths.linkDir = *linkDir;
                return Result::Continue;
            }
            because = std::format("no '{}' dependency backend matches {}", backendKindName(importRequest.linkBackendKind).c_str(), dependencyConfigurationLabel(cmdLine).c_str());
        }
        return FileSystem::reportInvalidFolder(taskCtx(), dependencyModuleDirectory(dependencyRoot, importRequest.moduleName.view()), because);
    }

    if (!outPaths.sharedDir.empty())
    {
        outPaths.linkDir = outPaths.sharedDir;
        return Result::Continue;
    }

    if (outPaths.apiBackendKind == Runtime::BuildCfgBackendKind::StaticLibrary)
        outPaths.linkDir = outPaths.apiDir;
    return Result::Continue;
}

// Workspace and script builds read external dependencies from immutable global cache entries.
bool DependencyPlanBuilder::mirrorsDependencies() const
{
    return !instance().cmdLine().workspacePath.empty() || instance().cmdLine().scriptMode;
}

Result DependencyPlanBuilder::mirrorDependencyDir(fs::path& ioDir, const fs::path& sourceDependencyRoot, const std::vector<ModuleApi::SourceSnapshot>* apiSnapshot)
{
    if (ioDir.empty())
        return Result::Continue;
    const fs::path normalizedSourceDir = FileSystem::normalizePath(ioDir);

    // Dependencies built in this workspace already belong to its output tree.
    if (!workspaceOutputRoot.empty() && FileSystem::pathEquals(FileSystem::normalizePath(sourceDependencyRoot), workspaceOutputRoot))
    {
        ioDir = normalizedSourceDir;
        return Result::Continue;
    }

    // What already lives in the cache is never copied into it again.
    if (FileSystem::pathStartsWith(normalizedSourceDir, FileSystem::normalizePath(WorkspaceLayout::dependencyCacheRoot())))
    {
        ioDir = normalizedSourceDir;
        return Result::Continue;
    }

    // One directory is asked for as many times as it answers for — an API directory that is also
    // the link directory, a module two others import — and reading what it holds is the expensive
    // half of the answer.
    const auto entryKey = Utf8(normalizedSourceDir);
    const auto it       = dependencyCacheEntries.find(entryKey);
    if (it != dependencyCacheEntries.end())
    {
        ioDir = it->second;
        return Result::Continue;
    }

    fs::path relativePath;
    SWC_RESULT(resolveDependencyMirrorRelativePath(relativePath, taskCtx(), normalizedSourceDir, FileSystem::normalizePath(sourceDependencyRoot)));

    std::vector<ModuleApi::SourceSnapshot> capturedApi;
    SWC_RESULT(captureMissingApiSnapshot(taskCtx(), apiSnapshot, capturedApi, normalizedSourceDir));

    fs::path mirroredDir;
    SWC_RESULT(resolveDependencyCacheEntry(mirroredDir, taskCtx(), normalizedSourceDir, relativePath, apiSnapshot));
    dependencyCacheEntries.emplace(entryKey, mirroredDir);
    ioDir = std::move(mirroredDir);
    return Result::Continue;
}

bool DependencyPlanBuilder::tryResolveDependencyApiDir(CompilerInstance::ResolvedDependencyPaths& outPaths, Utf8& outBecause, const fs::path& dependencyRoot, const CompilerInstance::ModuleSetupImport& importRequest) const
{
    return findDependencyConfigurationDirectory(outPaths.apiDir, outBecause, dependencyRoot, importRequest.moduleName.view(), instance().cmdLine(), &outPaths.apiBackendKind) == Result::Continue;
}

Result DependencyPlanBuilder::resolveDependencyImportDir(CompilerInstance::ResolvedDependencyPaths& outPaths, const CompilerInstance::ModuleSetupImport& importRequest, const fs::path* preferredDependencyRoot)
{
    outPaths = {};

    if (!importRequest.location.empty())
    {
        fs::path dependencyRoot;
        SWC_RESULT(resolveExplicitDependencyRoot(dependencyRoot, importRequest));

        Utf8 because;
        if (!tryResolveDependencyApiDir(outPaths, because, dependencyRoot, importRequest))
            return FileSystem::reportInvalidFolder(taskCtx(), dependencyModuleDirectory(dependencyRoot, importRequest.moduleName.view()), because);

        return resolveLinkAndSharedDirs(outPaths, dependencyRoot, importRequest);
    }

    if (preferredDependencyRoot && !preferredDependencyRoot->empty())
    {
        Utf8 because;
        if (findDependencyConfigurationDirectory(outPaths.apiDir, because, *preferredDependencyRoot, importRequest.moduleName.view(), instance().cmdLine(), &outPaths.apiBackendKind) == Result::Continue)
            return resolveLinkAndSharedDirs(outPaths, *preferredDependencyRoot, importRequest);
    }

    if (!instance().cmdLine().workspacePath.empty())
    {
        fs::path        workspaceModuleDir = workspaceModuleDirectory(instance().cmdLine().workspacePath, importRequest.moduleName.view());
        std::error_code ec;
        if (fs::is_directory(workspaceModuleDir, ec))
        {
            const fs::path dependencyRoot = WorkspaceLayout::workspaceOutputDirectory(instance().cmdLine().workspacePath);
            Utf8           because;
            if (findDependencyConfigurationDirectory(outPaths.apiDir, because, dependencyRoot, importRequest.moduleName.view(), instance().cmdLine(), &outPaths.apiBackendKind) != Result::Continue)
                return FileSystem::reportInvalidFolder(taskCtx(), dependencyModuleDirectory(dependencyRoot, importRequest.moduleName.view()), because);
            return resolveLinkAndSharedDirs(outPaths, dependencyRoot, importRequest);
        }
    }

    std::vector<DependencyConfigCandidate> matches;
    for (const fs::path& dependencyRoot : instance().cmdLine().importApiDirs)
    {
        DependencyConfigCandidate match;
        Utf8                      because;
        if (findDependencyConfigurationDirectory(match.path, because, dependencyRoot, importRequest.moduleName.view(), instance().cmdLine(), &match.backendKind) != Result::Continue)
            continue;

        matches.push_back(std::move(match));
    }

    if (matches.empty())
    {
        if (instance().cmdLine().importApiDirs.empty())
            return FileSystem::reportInvalidFolder(taskCtx(), importRequest.moduleName.c_str(), "no workspace dependency was found and no --import-api-dir root was provided");

        const Utf8 because = std::format("module '{}' was not found in any dependency root for {}", importRequest.moduleName.c_str(), dependencyConfigurationLabel(instance().cmdLine()).c_str());
        return FileSystem::reportInvalidFolder(taskCtx(), importRequest.moduleName.c_str(), because);
    }

    std::ranges::sort(matches, {}, &DependencyConfigCandidate::path);
    matches.erase(std::ranges::unique(matches, {}, &DependencyConfigCandidate::path).begin(), matches.end());
    if (matches.size() != 1)
    {
        std::vector<fs::path> paths;
        paths.reserve(matches.size());
        for (const DependencyConfigCandidate& match : matches)
            paths.push_back(match.path);

        const Utf8 because = std::format("multiple dependency roots match {} ({})", dependencyConfigurationLabel(instance().cmdLine()).c_str(), joinDependencyPaths(paths).c_str());
        return FileSystem::reportInvalidFolder(taskCtx(), importRequest.moduleName.c_str(), because);
    }

    outPaths.apiDir         = matches.front().path;
    outPaths.apiBackendKind = matches.front().backendKind;
    return resolveLinkAndSharedDirs(outPaths, dependencyRootFromConfigurationDir(outPaths.apiDir), importRequest);
}

Result DependencyPlanBuilder::captureDependencyImportSnapshot(const fs::path& depsFile, CompilerInstance::ModuleSetupSnapshot& outSnapshot) const
{
    CommandLine setupCmdLine = instance().cmdLine();
    setupCmdLine.directories.clear();
    setupCmdLine.files.clear();
    setupCmdLine.importApiModules.clear();
    setupCmdLine.importApiFiles.clear();
    setupCmdLine.exportApiDir.clear();
    setupCmdLine.modulePath.clear();
    setupCmdLine.moduleFilePath = depsFile;
    CommandLineParser::refreshBuildCfg(setupCmdLine);
    return instance().captureModuleSetupSnapshot(taskCtx(), setupCmdLine, outSnapshot);
}

// Generated dependency metadata and small declarative module files share the same literal import
// grammar. Returning false is deliberately silent: the regular parser and semantic pass then own
// every diagnostic and every more expressive setup form.
static bool tryCaptureLiteralModuleImports(const fs::path& depsFile, std::vector<CompilerInstance::ModuleSetupImport>& outImports)
{
    std::string             content;
    FileSystem::IoErrorInfo ioError;
    if (FileSystem::readTextFile(depsFile, content, ioError) != Result::Continue)
        return false;

    const auto skipSpaces = [](const std::string_view line, size_t& pos) {
        while (pos < line.size() && (line[pos] == ' ' || line[pos] == '\t'))
            pos++;
    };
    const auto readQuoted = [](Utf8& outValue, const std::string_view line, size_t& pos) {
        if (pos >= line.size() || line[pos] != '"')
            return false;
        const size_t end = line.find('"', ++pos);
        if (end == std::string_view::npos)
            return false;
        outValue = line.substr(pos, end - pos);
        pos      = end + 1;
        return true;
    };

    size_t contentPos = 0;
    while (contentPos < content.size())
    {
        const size_t                        lineEnd = content.find('\n', contentPos);
        std::string_view                    line{content.data() + contentPos, (lineEnd == std::string::npos ? content.size() : lineEnd) - contentPos};
        CompilerInstance::ModuleSetupImport importRequest;
        contentPos = lineEnd == std::string::npos ? content.size() : lineEnd + 1;
        if (!line.empty() && line.back() == '\r')
            line.remove_suffix(1);

        size_t pos = 0;
        skipSpaces(line, pos);
        constexpr std::string_view prefix = "#import(";
        if (!line.substr(pos).starts_with(prefix))
            return false;

        pos += prefix.size();
        if (!readQuoted(importRequest.moduleName, line, pos))
            return false;

        while (true)
        {
            skipSpaces(line, pos);
            if (pos < line.size() && line[pos] == ')')
            {
                pos++;
                break;
            }
            if (pos >= line.size() || line[pos++] != ',')
                return false;

            skipSpaces(line, pos);

            Utf8* target = nullptr;
            if (line.substr(pos).starts_with("location:"))
            {
                pos += 9;
                target = &importRequest.location;
            }
            else if (line.substr(pos).starts_with("version:"))
            {
                pos += 8;
                target = &importRequest.version;
            }
            else if (line.substr(pos).starts_with("link:"))
            {
                pos += 5;
                Utf8 link;
                skipSpaces(line, pos);
                if (!readQuoted(link, line, pos))
                    return false;

                if (link == backendKindName(Runtime::BuildCfgBackendKind::SharedLibrary))
                    importRequest.linkBackendKind = Runtime::BuildCfgBackendKind::SharedLibrary;
                else if (link == backendKindName(Runtime::BuildCfgBackendKind::StaticLibrary))
                    importRequest.linkBackendKind = Runtime::BuildCfgBackendKind::StaticLibrary;
                else
                    return false;

                continue;
            }
            else
            {
                return false;
            }

            skipSpaces(line, pos);
            if (!readQuoted(*target, line, pos))
                return false;
        }

        skipSpaces(line, pos);
        if (pos != line.size() || importRequest.moduleName.empty())
            return false;

        importRequest.baseDir = depsFile.parent_path();
        outImports.push_back(std::move(importRequest));
    }

    return true;
}

Result DependencyPlanBuilder::captureDependencyImports(const fs::path& depsFile, const std::vector<CompilerInstance::ModuleSetupImport>** outImports)
{
    // depsFile has already been resolved to an absolute path by the caller, so a lexical key is
    // enough to identify it without paying for another weakly_canonical() disk round-trip.
    const auto key = Utf8(depsFile.lexically_normal().string());
    const auto it  = dependencyImportsCache.find(key);
    if (it != dependencyImportsCache.end())
    {
        *outImports = &it->second;
        return Result::Continue;
    }

    std::vector<CompilerInstance::ModuleSetupImport> imports;
    if (!tryCaptureLiteralModuleImports(depsFile, imports))
    {
        CompilerInstance::ModuleSetupSnapshot snapshot;
        SWC_RESULT(captureDependencyImportSnapshot(depsFile, snapshot));
        imports = std::move(snapshot.imports);
    }

    const auto [insertedIt, inserted] = dependencyImportsCache.emplace(key, std::move(imports));
    SWC_UNUSED(inserted);
    *outImports = &insertedIt->second;
    return Result::Continue;
}

Result DependencyPlanBuilder::resolveNode(size_t& outIndex, CompilerInstance::DependencyPlan& plan, const CompilerInstance::ModuleSetupImport& importRequest, const fs::path* preferredDependencyRoot)
{
    CompilerInstance::ResolvedDependencyPaths paths;
    SWC_RESULT(resolveDependencyImportDir(paths, importRequest, preferredDependencyRoot));

    const fs::path sourceApiDir = FileSystem::normalizePath(paths.apiDir);
    const Utf8     nodeKey      = std::format("{}|{}|{}", Utf8(sourceApiDir).c_str(), importRequest.moduleName.c_str(), importRequest.version.c_str());
    const auto     existingIt   = nodeIndices.find(nodeKey);
    if (existingIt != nodeIndices.end())
    {
        outIndex = existingIt->second;
        return Result::Continue;
    }

    const fs::path                                          sourceRoot    = paths.sourceRoot;
    const std::vector<CompilerInstance::ModuleSetupImport>* nestedImports = nullptr;
    CompilerInstance::ResolvedDependencyNode                node;
    node.moduleName      = importRequest.moduleName;
    node.location        = importRequest.location;
    node.version         = importRequest.version;
    node.linkBackendKind = importRequest.linkBackendKind;
    node.apiSourceDir    = sourceApiDir;
    node.sourcePaths     = paths;
    {
        ModuleApi::DirectoryAccess access;
        Utf8                       because;
        if (access.openRead(because, sourceApiDir) != Result::Continue)
            return FileSystem::reportInvalidFolder(taskCtx(), sourceApiDir, because);

        node.apiReadTime = fs::file_time_type::clock::now();
        SWC_RESULT(captureModuleApiSources(taskCtx(), node.apiFiles, sourceApiDir));
        fs::path depsFile = dependencyImportMetadataPath(sourceApiDir);
        if (FileSystem::resolveExistingFile(depsFile, because) == Result::Continue)
            SWC_RESULT(captureDependencyImports(depsFile, &nestedImports));
    }

    // API mirroring can copy the native files in the same directory as well. Keep the source
    // boundary before any mirror: a later module entry time would certify intervening rebuilds.
    node.nativeReadTime = fs::file_time_type::clock::now();

    // An API mirror publishes the captured bytes after releasing the source lock. Inverse
    // mirrors therefore never acquire A then B while another process acquires B then A.
    if (mirrorsDependencies())
    {
        SWC_RESULT(mirrorDependencyDir(paths.apiDir, sourceRoot, &node.apiFiles));
        SWC_RESULT(mirrorDependencyDir(paths.linkDir, sourceRoot));
        SWC_RESULT(mirrorDependencyDir(paths.sharedDir, sourceRoot));
        if (mayLinkDependenciesIn(instance()))
            SWC_RESULT(mirrorDependencyDir(paths.staticDir, sourceRoot));
        else
            paths.staticDir.clear();
    }

    for (ModuleApi::SourceSnapshot& source : node.apiFiles)
        source.path = paths.apiDir / source.path.lexically_relative(sourceApiDir);
    node.paths = std::move(paths);
    outIndex   = plan.nodes.size();
    nodeIndices.emplace(nodeKey, outIndex);
    plan.nodes.push_back(std::move(node));

    if (nestedImports)
        for (const CompilerInstance::ModuleSetupImport& nestedImport : *nestedImports)
        {
            size_t dependencyIndex = 0;
            SWC_RESULT(resolveNode(dependencyIndex, plan, nestedImport, &sourceRoot));
            plan.nodes[outIndex].dependencies.push_back(dependencyIndex);
        }

    return Result::Continue;
}

void DependencyPlanBuilder::collectClosure(std::vector<size_t>& outClosure, std::vector<Utf8>& outModules, const CompilerInstance::DependencyPlan& plan, const size_t nodeIndex)
{
    if (std::ranges::find(outClosure, nodeIndex) != outClosure.end())
        return;

    outClosure.push_back(nodeIndex);
    const CompilerInstance::ResolvedDependencyNode& node = plan.nodes[nodeIndex];
    for (const size_t dependencyIndex : node.dependencies)
    {
        if (std::ranges::find(outClosure, dependencyIndex) != outClosure.end())
            continue;

        const CompilerInstance::ResolvedDependencyNode& dependency = plan.nodes[dependencyIndex];
        if (std::ranges::find(outModules, dependency.moduleName) == outModules.end())
            outModules.push_back(dependency.moduleName);
        collectClosure(outClosure, outModules, plan, dependencyIndex);
    }
}

Result DependencyPlanBuilder::build(CompilerInstance::DependencyPlan& outPlan, const std::span<const CompilerInstance::ModuleSetupImport> imports)
{
    outPlan = {};
    for (const CompilerInstance::ModuleSetupImport& importRequest : imports)
    {
        bool alreadyBound = false;
        for (const CompilerInstance::ResolvedDependencyBinding& binding : outPlan.bindings)
        {
            if (isSameImportRequest(binding.request, importRequest))
            {
                alreadyBound = true;
                break;
            }
        }
        if (alreadyBound)
            continue;

        CompilerInstance::ResolvedDependencyBinding binding;
        binding.request = importRequest;
        SWC_RESULT(resolveNode(binding.nodeIndex, outPlan, importRequest, nullptr));
        collectClosure(binding.closure, binding.transitiveImports, outPlan, binding.nodeIndex);
        outPlan.bindings.push_back(std::move(binding));
    }

    return Result::Continue;
}

Result CompilerInstance::prepareDependencyPlan(TaskContext& ctx, DependencyPlan& outPlan, const std::span<const ModuleSetupImport> imports)
{
    // Materialization precedes resolution. The compiler distribution already owns swag@std's
    // sources, so its provider only has to build the requested roots. A future repository provider
    // can fetch and build its source here, then hand the same flat resolver an output root.
    std::set<Utf8> stdModules;
    for (const ModuleSetupImport& importRequest : imports)
    {
        if (importRequest.location == "swag@std")
            stdModules.insert(importRequest.moduleName);
    }

    if (!stdModules.empty())
    {
        fs::path workspacePath;
        SWC_RESULT(resolveSwagStdWorkspaceRoot(workspacePath, ctx));

        CommandLine stdCmdLine              = cmdLine();
        stdCmdLine.command                  = CommandKind::Build;
        stdCmdLine.commandExplicit          = true;
        stdCmdLine.scriptMode               = false;
        stdCmdLine.sourceDrivenTest         = false;
        stdCmdLine.workspaceDependencyBuild = true;
        stdCmdLine.workspacePath            = workspacePath;

        stdCmdLine.workspaceModuleFilter.clear();
        stdCmdLine.workspaceModuleSelection = std::move(stdModules);
        stdCmdLine.rebuild                  = cmdLine().rebuild && !cmdLine().rebuildModule;
        stdCmdLine.rebuildModule            = false;

        stdCmdLine.moduleFilePath.clear();
        stdCmdLine.modulePath.clear();
        stdCmdLine.directories.clear();
        stdCmdLine.files.clear();

        stdCmdLine.importApiModules.clear();
        stdCmdLine.importApiDirs.clear();
        stdCmdLine.importApiFiles.clear();
        stdCmdLine.exportApiDir.clear();

        stdCmdLine.outDir.clear();
        stdCmdLine.workDir.clear();
        stdCmdLine.outDirStorage.clear();
        stdCmdLine.workDirStorage.clear();
        stdCmdLine.outDirExplicit  = false;
        stdCmdLine.workDirExplicit = false;

        stdCmdLine.name.clear();
        stdCmdLine.artifactNameExplicit = false;
        stdCmdLine.backendKind          = Runtime::BuildCfgBackendKind::Executable;
        stdCmdLine.artifactKindExplicit = false;

        stdCmdLine.moduleNamespace.clear();
        stdCmdLine.moduleNamespaceStorage.clear();
        stdCmdLine.moduleNamespaceExplicit = false;

        stdCmdLine.runArgs = effectiveGeneratedArtifactRunArgs(cmdLine());
        CommandLineParser::refreshBuildCfg(stdCmdLine);

        CompilerInstance stdCompiler(global(), stdCmdLine);
        const ExitCode   stdExit = stdCompiler.runWorkspace();
        if (optimizerStats_ && stdCompiler.optimizerStats())
            optimizerStats_->merge(*stdCompiler.optimizerStats());
        if (optimizerRemarks_ && stdCompiler.optimizerRemarks())
            optimizerRemarks_->merge(*stdCompiler.optimizerRemarks());
        if (stdExit != ExitCode::Success)
            return Result::Error;
    }

    DependencyPlanBuilder builder(*this, ctx);
    return builder.build(outPlan, imports);
}

bool CompilerInstance::isWorkspaceModuleActive(const WorkspaceModuleBuild& moduleBuild)
{
    return !moduleBuild.ignoreInWorkspace && !moduleBuild.filteredOut;
}

// A module's native link, run as a normal job on the shared JobManager. The owned CommandLine,
// CompilerInstance and NativeBackendBuilder must stay alive until the link job is joined and finished:
// the compiler is referenced (by pointer) by the builder, and the CommandLine is referenced (by
// pointer) by the compiler. Declaration order matters for teardown: the job is drained first, then
// the builder, then the compiler, then the CommandLine.
//
// The link runs on its own job client so the next module's (CPU-bound) compilation, which waits only
// on its own client, can overlap it instead of stalling. The job object is owned here so it outlives
// its execution and is torn down with the rest of the retained module state.
struct WorkspaceModuleLink
{
    Utf8                                  moduleName;
    std::unique_ptr<CommandLine>          cmdLine;
    std::unique_ptr<CompilerInstance>     compiler;
    std::unique_ptr<NativeBackendBuilder> builder;
    bool                                  writeManifest  = false;
    size_t                                warningsBefore = 0;
    WorkspaceArtifactManifest             manifest;
    fs::path                              manifestPath;
    fs::path                              outDir;
    std::unique_ptr<NativeLinkJob>        linkJob;
    JobClientId                           linkClientId = 0;
    bool                                  linkInFlight = false;

    // Enqueue the prepared link on the shared JobManager under a fresh client, then return so the
    // caller can move on to the next module while a worker thread runs the link.
    void launchLink()
    {
        JobManager& jobMgr = builder->ctx().global().jobMgr();
        linkClientId       = jobMgr.newClientId();
        linkJob            = std::make_unique<NativeLinkJob>(builder->ctx(), builder->deferredToolRun());
        linkInFlight       = true;
        jobMgr.enqueue(*linkJob, JobPriority::Normal, linkClientId);
    }

    // Block until the link job has run to completion (a no-op if it was never launched or already
    // joined). Required before the retained builder/compiler/cmdLine the job references are destroyed.
    void joinLink()
    {
        if (!linkInFlight)
            return;
        builder->ctx().global().jobMgr().waitAll(linkClientId);
        linkInFlight = false;
    }

    ~WorkspaceModuleLink()
    {
        // Defensive drain: an early/error return may drop a link without finalizing it. The job
        // references this object's retained builder, so it must complete before teardown.
        joinLink();
    }
};

namespace
{
    // Foreground completion of a backgrounded module link: drain the link job, interpret its result
    // and report any diagnostics in order, then record the artifact manifest now that the output exists.
    Result finalizeWorkspaceModuleLink(WorkspaceModuleLink& link)
    {
        link.joinLink();

        SWC_RESULT(link.builder->finishDeferredLink());

        if (link.writeManifest && Stats::get().numWarnings.load(std::memory_order_relaxed) == link.warningsBefore)
        {
            const LinkJob& linkJob = link.builder->deferredToolRun();
            if (linkJob.incrementalCachePublished)
            {
                link.manifest.linkObjects.reserve(linkJob.incrementalObjects.size());
                for (const LinkJob::IncrementalObject& object : linkJob.incrementalObjects)
                    link.manifest.linkObjects.push_back(object.path);
                normalizeWorkspacePathsLexically(link.manifest.linkObjects);

                link.manifest.linkLibraries = linkJob.incrementalLibraries;
                std::ranges::sort(link.manifest.linkLibraries);
                link.manifest.linkLibraries.erase(std::ranges::unique(link.manifest.linkLibraries).begin(), link.manifest.linkLibraries.end());
            }

            collectWorkspaceOutputArtifacts(link.manifest.artifacts, link.outDir);
            SWC_RESULT(writeWorkspaceArtifactManifest(link.builder->ctx(), link.manifest, link.manifestPath));
        }

        return Result::Continue;
    }
}

Result CompilerInstance::completeWorkspaceDependency()
{
    if (!pendingWorkspaceLink_)
        return Result::Continue;
    const std::unique_ptr<WorkspaceModuleLink> link = std::move(*pendingWorkspaceLink_);
    pendingWorkspaceLink_                           = nullptr;
    if (!link)
        return Result::Continue;

    SWC_SCHED_PHASE(global().jobMgr(), "workspace link wait");
    SWC_RESULT(finalizeWorkspaceModuleLink(*link));

    // Setup captured the API while the native image was still being linked.
    // Date native consumption after that link, without advancing the API boundary:
    // otherwise a subsequent no-op would incorrectly see a late dependency edit.
    const auto      readTime  = fs::file_time_type::clock::now();
    const fs::path& staticDir = link->cmdLine->staticLibraryOutDir;
    for (auto* readTimes : {&moduleNativeReadTimes_, &moduleStaticLinkReadTimes_})
        for (auto& [directory, time] : *readTimes)
            if (FileSystem::pathEquals(directory, link->outDir) || (!staticDir.empty() && FileSystem::pathEquals(directory, staticDir)))
                time = readTime;
    return Result::Continue;
}

Result CompilerInstance::collectWorkspaceModuleDependencyDirs(TaskContext& ctx, std::vector<fs::path>& outDirs, const DependencyPlan& dependencyPlan, const std::span<const ModuleSetupImport> imports)
{
    outDirs.clear();
    outDirs.reserve(imports.size() * 3);
    for (const ModuleSetupImport& importRequest : imports)
    {
        const DependencyPlan*            selectedPlan = &dependencyPlan;
        const ResolvedDependencyBinding* binding      = nullptr;
        for (const ResolvedDependencyBinding& candidate : dependencyPlan.bindings)
        {
            if (isSameImportRequest(candidate.request, importRequest))
            {
                binding = &candidate;
                break;
            }
        }

        DependencyPlan localPlan;
        if (!binding)
        {
            DependencyPlanBuilder builder(*this, ctx);
            SWC_RESULT(builder.build(localPlan, std::span{&importRequest, 1}));
            SWC_ASSERT(localPlan.bindings.size() == 1);
            selectedPlan = &localPlan;
            binding      = &localPlan.bindings.front();
        }

        const ResolvedDependencyPaths& paths = selectedPlan->nodes[binding->nodeIndex].paths;
        if (!paths.apiDir.empty())
            outDirs.push_back(paths.apiDir);
        if (!paths.linkDir.empty())
            outDirs.push_back(paths.linkDir);
        if (!paths.sharedDir.empty())
            outDirs.push_back(paths.sharedDir);
    }

    normalizeWorkspacePaths(outDirs);
    return Result::Continue;
}

// Builds the same workspace selection this consuming command covers, so every imported module has
// published its interface and link artifacts before tests or documentation are compiled. The
// nested run is an ordinary build, so it cannot come back here.
ExitCode CompilerInstance::runWorkspacePublishPass(const DependencyPlan& dependencies) const
{
    // `publish` is deliberately inherited: this is a build of the workspace the consuming command
    // requested, and a link that does not publish removes runtime files a previous link placed
    // beside the artifact.
    CommandLine buildCmdLine          = cmdLine();
    buildCmdLine.command              = CommandKind::Build;
    buildCmdLine.commandExplicit      = true;
    buildCmdLine.sourceDrivenTest     = false;
    buildCmdLine.artifactKindExplicit = false;
    buildCmdLine.outDir.clear();
    buildCmdLine.workDir.clear();
    buildCmdLine.outDirStorage.clear();
    buildCmdLine.workDirStorage.clear();
    buildCmdLine.outDirExplicit  = false;
    buildCmdLine.workDirExplicit = false;
    // This pass can be the first code in the process to load and initialize a shared module, and
    // those lifecycle hooks are process-wide: they must close over the arguments of the command
    // that asked for the build, not over a plain build's. In particular, test isolation must not be
    // decided once by a build that is not under test.
    buildCmdLine.runArgs = effectiveGeneratedArtifactRunArgs(cmdLine());
    CommandLineParser::refreshBuildCfg(buildCmdLine);

    CompilerInstance buildCompiler(global(), buildCmdLine);
    const ExitCode   buildExit = buildCompiler.runWorkspace(&dependencies);
    if (optimizerStats_ && buildCompiler.optimizerStats())
        optimizerStats_->merge(*buildCompiler.optimizerStats());
    if (optimizerRemarks_ && buildCompiler.optimizerRemarks())
        optimizerRemarks_->merge(*buildCompiler.optimizerRemarks());
    return buildExit;
}

ExitCode CompilerInstance::runWorkspace(const DependencyPlan* preparedDependencies)
{
    TaskContext    ctx(*this);
    ScopedTimedLog workspaceStage(ctx, ScopedTimedLog::Stage::Workspace);
    fs::path       workspacePath = cmdLine().workspacePath;
    fs::path       modulesPath   = workspaceModulesDirectory(workspacePath);
    Utf8           because;

    workspaceBuildLogState_  = {};
    const size_t testsBefore = Stats::get().numTests.load(std::memory_order_relaxed);

    if (FileSystem::resolveExistingFolder(modulesPath, because) != Result::Continue)
    {
        FileSystem::reportPathError(ctx, DiagnosticId::cmd_err_workspace_modules_missing, workspacePath);
        return ExitCode::CompileError;
    }

    std::vector<WorkspaceModuleBuild> modules;
    std::error_code                   ec;
    for (fs::directory_iterator it(modulesPath, fs::directory_options::skip_permission_denied, ec), end; it != end; it.increment(ec))
    {
        if (ec)
        {
            Diagnostic diag = Diagnostic::get(DiagnosticId::cmd_err_invalid_folder);
            FileSystem::setDiagnosticPathAndBecause(diag, modulesPath, FileSystem::normalizeSystemMessage(ec));
            diag.report(ctx);
            return ExitCode::CompileError;
        }

        const fs::directory_entry& entry = *it;
        if (shouldSkipWorkspaceEntry(entry))
            continue;

        WorkspaceModuleBuild moduleBuild;
        moduleBuild.moduleDir  = FileSystem::normalizePath(entry.path());
        moduleBuild.moduleFile = (moduleBuild.moduleDir / "module.swg").lexically_normal();
        moduleBuild.sourceDir  = WorkspaceLayout::moduleSourceDirectory(moduleBuild.moduleDir);
        moduleBuild.testDir    = WorkspaceLayout::moduleTestDirectory(moduleBuild.moduleDir);
        moduleBuild.name       = moduleBuild.moduleDir.filename().string();

        if (FileSystem::resolveExistingFile(moduleBuild.moduleFile, because) != Result::Continue)
        {
            FileSystem::reportPathError(ctx, DiagnosticId::cmd_err_workspace_module_file_missing, moduleBuild.moduleDir);
            return ExitCode::CompileError;
        }

        // A module ships the sources in 'src' and tests itself with those in 'tests'. Either may
        // be absent: a module can exist only to be tested.
        if (FileSystem::resolveExistingFolder(moduleBuild.sourceDir, because) != Result::Continue)
            moduleBuild.sourceDir.clear();
        if (FileSystem::resolveExistingFolder(moduleBuild.testDir, because) != Result::Continue)
            moduleBuild.testDir.clear();
        if (moduleBuild.sourceDir.empty() && moduleBuild.testDir.empty())
        {
            FileSystem::reportPathError(ctx, DiagnosticId::cmd_err_workspace_module_sources_missing, moduleBuild.moduleDir);
            return ExitCode::CompileError;
        }

        modules.push_back(std::move(moduleBuild));
    }

    std::ranges::sort(modules, {}, &WorkspaceModuleBuild::name);
    if (modules.empty())
    {
        const Diagnostic diag = Diagnostic::get(DiagnosticId::cmd_err_no_input);
        diag.report(ctx);
        return ExitCode::CompileError;
    }

    std::unordered_map<Utf8, size_t> moduleIndices;
    moduleIndices.reserve(modules.size());
    for (size_t i = 0; i < modules.size(); ++i)
        moduleIndices.emplace(modules[i].name, i);

    // Running a module's setup means parsing and sema'ing its module.swg, including its
    // #run build-configuration block on the main JIT thread. That is the dominant cost of a
    // workspace command, so when a module filter is active we only snapshot the requested
    // module and the transitive closure of its workspace dependencies, discovered lazily by
    // following each module's imports as it is snapshotted. Every other module stays
    // filtered out and is never set up.
    std::set<Utf8> requestedModules = cmdLine().workspaceModuleSelection;
    if (!cmdLine().workspaceModuleFilter.empty())
        requestedModules.insert(cmdLine().workspaceModuleFilter);

    const bool          hasFilter = !requestedModules.empty();
    std::vector<size_t> requestedModuleIndices;
    std::vector<size_t> snapshotOrder;
    std::vector         snapshotQueued(modules.size(), false);
    if (hasFilter)
    {
        for (const Utf8& requestedModule : requestedModules)
        {
            const auto it = moduleIndices.find(requestedModule);
            if (it == moduleIndices.end())
            {
                Diagnostic diag = Diagnostic::get(DiagnosticId::cmd_err_workspace_requested_module_missing);
                FileSystem::setDiagnosticPath(diag, cmdLine().workspacePath);
                diag.addArgument(Diagnostic::ARG_SYM, requestedModule);
                diag.report(ctx);
                return ExitCode::CompileError;
            }

            requestedModuleIndices.push_back(it->second);
            snapshotOrder.push_back(it->second);
            snapshotQueued[it->second]        = true;
            modules[it->second].commandTarget = true;
        }

        for (auto& module : modules)
            module.filteredOut = true;
    }
    else
    {
        snapshotOrder.reserve(modules.size());
        for (size_t i = 0; i < modules.size(); ++i)
        {
            snapshotOrder.push_back(i);
            snapshotQueued[i]        = true;
            modules[i].commandTarget = true;
        }
    }

    for (size_t cursor = 0; cursor < snapshotOrder.size(); ++cursor)
    {
        WorkspaceModuleBuild& moduleBuild = modules[snapshotOrder[cursor]];
        if (hasFilter)
            moduleBuild.filteredOut = false;

        CommandLine setupCmdLine = cmdLine();
        setupCmdLine.rebuild     = cmdLine().rebuild || (cmdLine().rebuildModule && moduleBuild.commandTarget);
        setupCmdLine.workspacePath.clear();
        setupCmdLine.modulePath     = moduleBuild.moduleDir;
        setupCmdLine.moduleFilePath = moduleBuild.moduleFile;
        setupCmdLine.directories.clear();
        setupCmdLine.files.clear();
        CommandLineParser::refreshBuildCfg(setupCmdLine);

        {
            SWC_SCHED_PHASE(ctx.global().jobMgr(), "workspace module setup");
            if (resolveModuleSetupSnapshot(ctx, setupCmdLine, moduleBuild.name, moduleBuild.moduleFile, moduleBuild.setup) != Result::Continue)
                return ExitCode::CompileError;
        }

        moduleBuild.ignoreInWorkspace = moduleBuild.setup.buildCfg.ignoreInWorkspace;
        for (const ModuleSetupImport& importRequest : moduleBuild.setup.imports)
        {
            if (!importRequest.location.empty())
                continue;

            const auto depIt = moduleIndices.find(importRequest.moduleName);
            if (depIt == moduleIndices.end())
                continue;

            moduleBuild.workspaceDependencies.push_back(importRequest.moduleName);
            if (hasFilter && !snapshotQueued[depIt->second])
            {
                snapshotQueued[depIt->second] = true;
                snapshotOrder.push_back(depIt->second);
            }
        }
    }

    for (const size_t requestedModuleIndex : requestedModuleIndices)
    {
        if (!modules[requestedModuleIndex].ignoreInWorkspace)
            continue;

        Diagnostic diag = Diagnostic::get(DiagnosticId::cmd_err_workspace_requested_module_ignored);
        diag.addArgument(Diagnostic::ARG_SYM, modules[requestedModuleIndex].name);
        diag.report(ctx);
        return ExitCode::CompileError;
    }

    for (const WorkspaceModuleBuild& moduleBuild : modules)
    {
        if (!isWorkspaceModuleActive(moduleBuild))
            continue;

        for (const Utf8& dependency : moduleBuild.workspaceDependencies)
        {
            const WorkspaceModuleBuild& dependencyModule = modules[moduleIndices.at(dependency)];
            if (!dependencyModule.ignoreInWorkspace)
                continue;

            Diagnostic diag = Diagnostic::get(DiagnosticId::cmd_err_workspace_ignored_dependency);
            diag.addArgument(Diagnostic::ARG_SYM, moduleBuild.name);
            diag.addArgument(Diagnostic::ARG_TARGET, dependency);
            diag.report(ctx);
            return ExitCode::CompileError;
        }
    }

    const auto isCommandTarget = [this, hasFilter](const WorkspaceModuleBuild& moduleBuild) {
        if (!isWorkspaceModuleActive(moduleBuild))
            return false;
        return cmdLine().command != CommandKind::Test || !hasFilter || moduleBuild.commandTarget;
    };

    std::vector<uint32_t>            indegree(modules.size(), 0);
    std::vector<std::vector<size_t>> dependents(modules.size());
    size_t                           activeModuleCount   = 0;
    size_t                           filteredModuleCount = 0;
    size_t                           ignoredModuleCount  = 0;
    for (size_t i = 0; i < modules.size(); ++i)
    {
        if (modules[i].ignoreInWorkspace)
        {
            ignoredModuleCount++;
            continue;
        }
        if (modules[i].filteredOut || !isCommandTarget(modules[i]))
        {
            filteredModuleCount++;
            continue;
        }

        activeModuleCount++;
        for (const Utf8& dependency : modules[i].workspaceDependencies)
        {
            const size_t dependencyIndex = moduleIndices.at(dependency);
            if (!isCommandTarget(modules[dependencyIndex]))
                continue;

            indegree[i]++;
            dependents[dependencyIndex].push_back(i);
        }
    }

    workspaceBuildLogState_.discoveredModules = modules.size();
    workspaceBuildLogState_.activeModules     = activeModuleCount;
    workspaceBuildLogState_.filteredModules   = filteredModuleCount;
    workspaceBuildLogState_.ignoredModules    = ignoredModuleCount;
    workspaceStage.setStat(formatWorkspaceStageStat(ctx, workspaceBuildLogState_));

    // Older compilers emitted test DLLs and libraries into normal publication directories, and
    // focused executables into the reusable test directory. Remove those exact legacy products
    // before the publish pass reads a manifest or copies a dependency beside an executable.
    if (cmdLine().command == CommandKind::Test)
    {
        CommandLine buildCmdLine      = cmdLine();
        buildCmdLine.command          = CommandKind::Build;
        buildCmdLine.sourceDrivenTest = false;
        buildCmdLine.testFileFilter.clear();
        buildCmdLine.testTagFilter.clear();
        for (const WorkspaceModuleBuild& moduleBuild : modules)
        {
            if (!isCommandTarget(moduleBuild))
                continue;

            const Runtime::BuildCfgBackendKind backendKind = moduleBuild.setup.buildCfg.backendKind;
            if (backendKind == Runtime::BuildCfgBackendKind::Executable)
            {
                const fs::path publishedDirectory = workspaceModuleOutputDirectory(workspacePath, moduleBuild.name, buildCmdLine, backendKind, false);
                if (removeLegacyWorkspaceTestArtifacts(ctx, publishedDirectory, false) != Result::Continue)
                    return ExitCode::CompileError;

                CommandLine testCmdLine = cmdLine();
                testCmdLine.testFileFilter.clear();
                testCmdLine.testTagFilter.clear();
                const fs::path testDirectory = workspaceModuleOutputDirectory(workspacePath, moduleBuild.name, testCmdLine, backendKind, false);
                if (removeLegacyWorkspaceTestArtifacts(ctx, testDirectory, true) != Result::Continue)
                    return ExitCode::CompileError;
            }
            else
            {
                const fs::path publishedDirectory = workspaceModuleOutputDirectory(workspacePath, moduleBuild.name, buildCmdLine, backendKind, false);
                if (removeLegacyWorkspaceTestArtifacts(ctx, publishedDirectory, false) != Result::Continue)
                    return ExitCode::CompileError;
            }
        }
    }

    DependencyPlan ownedDependencies;
    if (!preparedDependencies)
    {
        std::vector<ModuleSetupImport> externalImports;
        for (const WorkspaceModuleBuild& moduleBuild : modules)
        {
            if (!isWorkspaceModuleActive(moduleBuild))
                continue;
            for (const ModuleSetupImport& importRequest : moduleBuild.setup.imports)
            {
                if (!importRequest.location.empty())
                    externalImports.push_back(importRequest);
            }
        }

        if (prepareDependencyPlan(ctx, ownedDependencies, externalImports) != Result::Continue)
            return ExitCode::CompileError;
        preparedDependencies = &ownedDependencies;
    }
    SWC_ASSERT(preparedDependencies);

    // Test and documentation compiles consume native dependency artifacts without publishing their
    // own. Build the selected workspace first so both commands read complete artifacts from
    // '.output'. The build is artifact-cached, and a workspace whose active modules do not import
    // one another skips it.
    if (cmdLine().command == CommandKind::Test || cmdLine().command == CommandKind::Doc)
    {
        bool hasActiveWorkspaceDependency = false;
        for (const WorkspaceModuleBuild& moduleBuild : modules)
        {
            if (!isCommandTarget(moduleBuild))
                continue;
            for (const Utf8& dependency : moduleBuild.workspaceDependencies)
            {
                if (isWorkspaceModuleActive(modules[moduleIndices.at(dependency)]))
                {
                    hasActiveWorkspaceDependency = true;
                    break;
                }
            }
            if (hasActiveWorkspaceDependency)
                break;
        }

        if (hasActiveWorkspaceDependency)
        {
            const ExitCode buildExitCode = runWorkspacePublishPass(*preparedDependencies);
            if (buildExitCode != ExitCode::Success)
                return buildExitCode;
        }
    }

    // A workspace narrowed down to a single module reads like a plain build, so it gets the same
    // phase-by-phase report. Any wider selection keeps one summary line per module. The choice is
    // scoped because this function nests: a standard-library dependency built on demand runs a
    // whole workspace build in the middle of an enclosing command, and its verbosity must not
    // leak into the run that triggered it.
    const Logger::ScopedStagesDetailed stagesDetailedScope(global().logger(), activeModuleCount == 1);

    std::vector<size_t> buildOrder;
    buildOrder.reserve(activeModuleCount);
    std::vector scheduled(modules.size(), false);
    while (buildOrder.size() < activeModuleCount)
    {
        size_t nextIndex = static_cast<size_t>(-1);
        for (size_t i = 0; i < modules.size(); ++i)
        {
            if (!isCommandTarget(modules[i]) || scheduled[i] || indegree[i] != 0)
                continue;

            nextIndex = i;
            break;
        }

        if (std::cmp_equal(nextIndex, -1))
        {
            for (size_t i = 0; i < modules.size(); ++i)
            {
                if (!isCommandTarget(modules[i]) || scheduled[i])
                    continue;

                Diagnostic diag = Diagnostic::get(DiagnosticId::cmd_err_workspace_dependency_cycle);
                diag.addArgument(Diagnostic::ARG_SYM, modules[i].name);
                diag.report(ctx);
                return ExitCode::CompileError;
            }

            break;
        }

        scheduled[nextIndex] = true;
        buildOrder.push_back(nextIndex);
        for (const size_t dependentIndex : dependents[nextIndex])
        {
            SWC_ASSERT(indegree[dependentIndex] > 0);
            indegree[dependentIndex]--;
        }
    }

    // One native link can overlap the next module's frontend. API publication
    // precedes linking, so parsing can consume it immediately; the driving thread
    // joins before semantic analysis can execute imported code. The pipeline keeps
    // at most one retained producer and never blocks a worker on its own pool.
    std::unique_ptr<WorkspaceModuleLink> pendingLink;

    const auto joinPendingLink = [&]() -> Result {
        if (!pendingLink)
            return Result::Continue;
        const std::unique_ptr<WorkspaceModuleLink> link = std::move(pendingLink);
        SWC_SCHED_PHASE(global().jobMgr(), "workspace link wait");
        return finalizeWorkspaceModuleLink(*link);
    };

    const uint32_t buildCount = static_cast<uint32_t>(buildOrder.size());
    for (uint32_t buildIndex = 0; buildIndex < buildCount; ++buildIndex)
    {
        const size_t                moduleIndex = buildOrder[buildIndex];
        const WorkspaceModuleBuild& moduleBuild = modules[moduleIndex];

        const bool pendingDependency = pendingLink && std::ranges::find(moduleBuild.workspaceDependencies, pendingLink->moduleName) != moduleBuild.workspaceDependencies.end();
        // Renamed artifacts need their published library to discover the link name.
        // Keep that case synchronous until the interface carries the artifact name.
        const bool parseAhead = pendingDependency && cmdLine().command == CommandKind::Build && pendingLink->builder->artifactPath.stem() == fs::path(pendingLink->moduleName.c_str());
        if (pendingDependency && !parseAhead && joinPendingLink() != Result::Continue)
            return ExitCode::CompileError;

        // A documentation leaf renders directly from its in-memory symbols. Only modules with
        // active dependents need an API file for a later module to import.
        const bool                           importableArtifact = moduleBuild.setup.buildCfg.backendKind != Runtime::BuildCfgBackendKind::Executable;
        const bool                           writeModuleApi     = importableArtifact && (cmdLine().command != CommandKind::Doc || !dependents[moduleIndex].empty());
        std::unique_ptr<WorkspaceModuleLink> modulePending;
        bool                                 compiled = false;

        const WorkspaceModuleRun moduleRun = {
            .moduleBuild    = &moduleBuild,
            .dependencyPlan = preparedDependencies,
            .logState       = {.name = moduleBuild.name, .ordinal = buildIndex + 1, .total = buildCount},
            .writeModuleApi = writeModuleApi,
            // Host semantic analysis can execute an imported function in #run. Publish
            // only its dependencies; the selected leaves remain semantic-only, even
            // when they have no entry point. Cross-target analysis retains its policy.
            .buildNativeDependency = cmdLine().command == CommandKind::Sema && cmdLine().targetOs == hostTargetOs() && !dependents[moduleIndex].empty(),
            .pendingDependency     = parseAhead ? &pendingLink : nullptr,
        };
        if (runWorkspaceModule(moduleRun, compiled, modulePending) != Result::Continue)
        {
            joinPendingLink();
            return ExitCode::CompileError;
        }

        if (modulePending)
        {
            // Drain the previous in-flight link (it overlapped this module's compilation) before
            // launching this one, keeping the pipeline depth at one.
            if (joinPendingLink() != Result::Continue)
                return ExitCode::CompileError;

            // The pool is idle: drop the code generation scratch the workers sized for this
            // module's largest functions before the link adds its own working set.
            global().jobMgr().retireWorkers();
            modulePending->launchLink();
            pendingLink = std::move(modulePending);
        }
        else if (!pendingLink)
            global().jobMgr().retireWorkers();

        workspaceBuildLogState_.builtModules++;
        if (compiled)
            workspaceBuildLogState_.compiledModules++;
        workspaceStage.setStat(formatWorkspaceStageStat(ctx, workspaceBuildLogState_));
    }

    if (joinPendingLink() != Result::Continue)
        return ExitCode::CompileError;

    if (cmdLine().command == CommandKind::Test && (!cmdLine().testFileFilter.empty() || !cmdLine().testTagFilter.empty()) && Stats::get().numTests.load(std::memory_order_relaxed) == testsBefore)
    {
        Command::reportTestFilterNoMatch(ctx);
        return ExitCode::CompileError;
    }

    if (cmdLine().workspaceDependencyBuild && workspaceBuildLogState_.compiledModules == 0)
        workspaceStage.dismiss();

    return Stats::getNumErrors() > 0 ? ExitCode::CompileError : ExitCode::Success;
}

Result CompilerInstance::runWorkspaceModule(const WorkspaceModuleRun& moduleRun, bool& outCompiled, std::unique_ptr<WorkspaceModuleLink>& outPending) const
{
    const WorkspaceModuleBuild& moduleBuild          = *moduleRun.moduleBuild;
    const DependencyPlan&       dependencies         = *moduleRun.dependencyPlan;
    const fs::file_time_type    dependenciesReadTime = fs::file_time_type::clock::now();
    outPending.reset();
    outCompiled = false;

    CommandLine moduleCmdLine = cmdLine();
    moduleCmdLine.rebuild     = cmdLine().rebuild || (cmdLine().rebuildModule && moduleBuild.commandTarget);
    if (moduleRun.buildNativeDependency)
        moduleCmdLine.command = CommandKind::Build;
    moduleCmdLine.modulePath     = moduleBuild.moduleDir;
    moduleCmdLine.moduleFilePath = moduleBuild.moduleFile;
    moduleCmdLine.directories.clear();
    if (!moduleBuild.sourceDir.empty())
        moduleCmdLine.directories.insert(moduleBuild.sourceDir);
    if (!moduleBuild.testDir.empty() && commandReadsModuleTests(moduleCmdLine.command))
        moduleCmdLine.directories.insert(moduleBuild.testDir);
    moduleCmdLine.files.clear();
    moduleCmdLine.outDir  = workspaceModuleOutputDirectory(cmdLine().workspacePath, moduleBuild.name, moduleCmdLine, moduleBuild.setup.buildCfg.backendKind, false);
    moduleCmdLine.workDir = workspaceModuleOutputDirectory(cmdLine().workspacePath, moduleBuild.name, moduleCmdLine, moduleBuild.setup.buildCfg.backendKind, true);

    // A shared library publishes its code twice from one compilation: the DLL the compiler loads to
    // run this module at compile time, and the archive an executable links instead of importing.
    // Only a 'build' produces both; a test compile owns a directory of its own and links nothing.
    moduleCmdLine.staticLibraryOutDir.clear();
    if (moduleBuild.setup.buildCfg.backendKind == Runtime::BuildCfgBackendKind::SharedLibrary &&
        moduleCmdLine.command != CommandKind::Test)
    {
        moduleCmdLine.staticLibraryOutDir = workspaceModuleOutputDirectory(cmdLine().workspacePath, moduleBuild.name, moduleCmdLine, Runtime::BuildCfgBackendKind::StaticLibrary, false);
    }
    // Executables do not publish an API. Keeping their output directory here lets the module API
    // pass remove files left by an older compiler before suppressing the export.
    if (moduleRun.writeModuleApi || moduleBuild.setup.buildCfg.backendKind == Runtime::BuildCfgBackendKind::Executable)
        moduleCmdLine.exportApiDir = moduleCmdLine.outDir;
    else
        moduleCmdLine.exportApiDir.clear();
    moduleCmdLine.outDirExplicit  = true;
    moduleCmdLine.workDirExplicit = true;
    moduleCmdLine.outDirStorage   = Utf8(moduleCmdLine.outDir);
    moduleCmdLine.workDirStorage  = Utf8(moduleCmdLine.workDir);
    CommandLineParser::refreshBuildCfg(moduleCmdLine);

    bool                      tryReuse = shouldTryReuseWorkspaceArtifacts(moduleCmdLine, moduleBuild.setup.buildCfg.backendKind);
    WorkspaceArtifactDecision artifactDecision;
    if (moduleCmdLine.rebuild)
        artifactDecision.reason = WorkspaceArtifactReason::RebuildRequested;
    std::vector<fs::path> currentInputs;
    if (tryReuse)
    {
        collectWorkspaceModuleInputs(currentInputs, moduleCmdLine, moduleBuild.moduleFile, moduleBuild.sourceDir, moduleBuild.testDir, moduleBuild.setup.loadedFiles, moduleBuild.setup.compilerInputFiles, {});
        if (moduleRun.pendingDependency && *moduleRun.pendingDependency)
        {
            // An owned input edit already proves that compilation is required.
            // Do not join a dependency just to confirm that through an artifact probe.
            WorkspaceArtifactManifest manifest;
            if (!readWorkspaceArtifactManifest(manifest, workspaceArtifactManifestPath(moduleCmdLine.outDir, moduleCmdLine)))
                artifactDecision = staleWorkspaceArtifact(WorkspaceArtifactReason::NoPreviousBuild);
            else
                artifactDecision = workspaceInputsDecision(manifest, exeFullName_, currentInputs);
            tryReuse = artifactDecision.state == WorkspaceArtifactState::UpToDate;
        }
    }

    if (tryReuse)
    {
        CompilerInstance probeCompiler(global(), moduleCmdLine);
        probeCompiler.precomputedModuleSetup_    = &moduleBuild.setup;
        probeCompiler.precomputedDependencyPlan_ = &dependencies;
        probeCompiler.workspaceModuleLogState_   = moduleRun.logState;
        probeCompiler.pendingWorkspaceLink_      = moduleRun.pendingDependency;
        SWC_RESULT(probeCompiler.completeWorkspaceDependency());

        TaskContext probeCtx(probeCompiler);
        if (probeCompiler.prepareModuleBuildConfig(probeCtx) != Result::Continue)
            return Result::Error;

        std::vector<fs::path> requiredArtifacts;
        fs::path              testArtifactPath;
        fs::path              unexpectedPdbPath;

        const bool needsRequiredArtifact  = moduleCmdLine.command == CommandKind::Build || isRunLikeCommand(moduleCmdLine.command);
        const bool needsTestArtifactProbe = moduleCmdLine.command == CommandKind::Test && probeCompiler.buildCfg().backendKind == Runtime::BuildCfgBackendKind::Executable;

        if ((needsRequiredArtifact || needsTestArtifactProbe) &&
            Runtime::backendKindProducesNativeArtifact(probeCompiler.buildCfg().backendKind))
        {
            NativeBackendBuilder        nativeProbeBuilder(probeCompiler, false);
            const NativeArtifactBuilder artifactProbeBuilder(nativeProbeBuilder);
            NativeArtifactPaths         artifactPaths;
            artifactProbeBuilder.queryPaths(artifactPaths);

            if (!probeCompiler.buildCfg().backend.debugInfo &&
                (probeCompiler.buildCfg().backendKind == Runtime::BuildCfgBackendKind::Executable ||
                 probeCompiler.buildCfg().backendKind == Runtime::BuildCfgBackendKind::SharedLibrary))
                unexpectedPdbPath = artifactPaths.pdbPath;

            if (needsRequiredArtifact)
            {
                requiredArtifacts.push_back(artifactPaths.artifactPath);
                if (!artifactPaths.staticLibraryPath.empty())
                    requiredArtifacts.push_back(artifactPaths.staticLibraryPath);

                if (probeCompiler.buildCfg().backend.debugInfo &&
                    (probeCompiler.buildCfg().backendKind == Runtime::BuildCfgBackendKind::Executable ||
                     probeCompiler.buildCfg().backendKind == Runtime::BuildCfgBackendKind::SharedLibrary))
                    requiredArtifacts.push_back(artifactPaths.pdbPath);

                probeCompiler.setLastArtifactLabel(artifactPaths.artifactLabel());
            }
            else
            {
                testArtifactPath = artifactPaths.artifactPath;
            }
        }

        std::vector<fs::path> currentDependencyDirs;
        if (probeCompiler.collectWorkspaceModuleDependencyDirs(probeCtx, currentDependencyDirs, dependencies, moduleBuild.setup.imports) != Result::Continue)
            return Result::Error;

        WorkspaceArtifactManifest manifest;
        const fs::path            manifestPath = workspaceArtifactManifestPath(moduleCmdLine.outDir, moduleCmdLine);
        std::error_code           unexpectedPdbError;
        const bool                hasUnexpectedPdb = !unexpectedPdbPath.empty() && fs::exists(unexpectedPdbPath, unexpectedPdbError);
        if (hasUnexpectedPdb || unexpectedPdbError)
            artifactDecision = staleWorkspaceArtifact(WorkspaceArtifactReason::DebugOutputPresent, unexpectedPdbPath);
        else if (!readWorkspaceArtifactManifest(manifest, manifestPath))
            artifactDecision = staleWorkspaceArtifact(WorkspaceArtifactReason::NoPreviousBuild);
        else
            artifactDecision = workspaceArtifactState(manifest, moduleCmdLine.outDir, manifestPath, exeFullName_, currentInputs, currentDependencyDirs, requiredArtifacts, workspaceArtifactConfiguration(probeCompiler), moduleCmdLine.tags);

        if (artifactDecision.state == WorkspaceArtifactState::UpToDate)
        {
            const bool     runReusedTestArtifact = !testArtifactPath.empty() && workspaceManifestContainsArtifact(manifest, moduleCmdLine.outDir, testArtifactPath);
            ScopedTimedLog moduleStage(probeCtx, ScopedTimedLog::Stage::Module);
            bool           moduleSetupApplied = false;
            if (moduleBuild.setup.buildCfg.publishDependencies && probeCompiler.buildCfg().backendKind == Runtime::BuildCfgBackendKind::Executable)
            {
                if (probeCompiler.applyModuleSetupInputs(probeCtx, moduleBuild.setup) != Result::Continue)
                    return Result::Error;
                moduleSetupApplied = true;

                NativeBackendBuilder publishBuilder(probeCompiler, false);
                if (publishBuilder.publishExistingArtifact() != Result::Continue)
                    return Result::Error;
            }

            if (isRunLikeCommand(moduleCmdLine.command))
            {
                if (probeCompiler.buildCfg().backendKind == Runtime::BuildCfgBackendKind::Executable)
                {
                    if (!moduleSetupApplied && probeCompiler.applyModuleSetupInputs(probeCtx, moduleBuild.setup) != Result::Continue)
                        return Result::Error;

                    NativeBackendBuilder runBuilder(probeCompiler, true);
                    if (runBuilder.runExistingArtifact() != Result::Continue)
                        return Result::Error;
                }
            }

            if (runReusedTestArtifact)
            {
                if (!moduleSetupApplied && probeCompiler.applyModuleSetupInputs(probeCtx, moduleBuild.setup) != Result::Continue)
                    return Result::Error;

                NativeBackendBuilder testBuilder(probeCompiler, true);
                const Result         testResult = testBuilder.runExistingArtifact();

                // The successful compile that wrote the manifest already checked the static
                // test count. The reused artifact's fresh tally proves that it ran again.
                Stats::get().numTests.fetch_add(testBuilder.nativeTestsExecuted, std::memory_order_relaxed);
                Stats::get().numTestsFailed.fetch_add(testBuilder.nativeTestsFailed, std::memory_order_relaxed);
                if (testResult != Result::Continue)
                    return Result::Error;
            }

            if (moduleCmdLine.workspaceDependencyBuild)
                moduleStage.dismiss();
            else
            {
                moduleStage.markUpToDate();
                moduleStage.setStat(formatWorkspaceArtifactStat(probeCompiler, artifactDecision));
            }
            return Result::Continue;
        }

        if (artifactDecision.state == WorkspaceArtifactState::Relink)
        {
            ScopedTimedLog moduleStage(probeCtx, ScopedTimedLog::Stage::Module);
            if (probeCompiler.applyModuleSetupInputs(probeCtx, moduleBuild.setup) != Result::Continue)
                return Result::Error;

            NativeBackendBuilder relinkBuilder(probeCompiler, isRunLikeCommand(moduleCmdLine.command));
            bool                 prepared = false;
            if (relinkBuilder.tryPrepareIncrementalLink(prepared, manifest.linkObjects, manifest.linkLibraries) != Result::Continue)
                return Result::Error;
            if (prepared)
            {
                Linker::executeLink(relinkBuilder.deferredToolRun());
                if (relinkBuilder.finishDeferredLink() != Result::Continue)
                    return Result::Error;

                manifest.dependenciesReadTime = dependenciesReadTime;
                manifest.apiReadTimes         = probeCompiler.moduleApiReadTimes_;
                manifest.nativeReadTimes      = workspaceNativeReadTimes(probeCompiler,
                                                                         probeCompiler.moduleNativeReadTimes_,
                                                                         probeCompiler.moduleStaticLinkReadTimes_);
                manifest.apiInputs            = probeCompiler.moduleApiInputs_;
                normalizeWorkspacePathsLexically(manifest.apiInputs);
                collectWorkspaceOutputArtifacts(manifest.artifacts, moduleCmdLine.outDir);
                if (writeWorkspaceArtifactManifest(probeCtx, manifest, manifestPath) != Result::Continue)
                    return Result::Error;

                moduleStage.setStat(formatWorkspaceArtifactStat(probeCompiler, artifactDecision, "relinked"));
                return Result::Continue;
            }
        }
    }

    const uint64_t errorsBefore   = Stats::getNumErrors();
    const size_t   warningsBefore = Stats::get().numWarnings.load(std::memory_order_relaxed);

    // The compiler outlives this call when its link is deferred (the builder holds a pointer to it,
    // and the compiler holds a pointer to the CommandLine), so both are heap-owned and handed to the
    // caller in the pending link. Native-artifact builds run only the build half here and leave a
    // prepared link to be executed off the main thread.
    auto moduleCmdLineOwned                    = std::make_unique<CommandLine>(moduleCmdLine);
    auto moduleCompiler                        = std::make_unique<CompilerInstance>(global(), *moduleCmdLineOwned);
    moduleCompiler->precomputedModuleSetup_    = &moduleBuild.setup;
    moduleCompiler->precomputedDependencyPlan_ = &dependencies;
    moduleCompiler->workspaceModuleLogState_   = moduleRun.logState;
    moduleCompiler->pendingWorkspaceLink_      = moduleRun.pendingDependency;
    moduleCompiler->setDeferNativeLink(true);
    outCompiled = true;

    std::unique_ptr<NativeBackendBuilder> deferredBuilder;
    {
        TaskContext    moduleCtx(*moduleCompiler);
        ScopedTimedLog moduleStage(moduleCtx, ScopedTimedLog::Stage::Module);
        {
            SWC_SCHED_PHASE(global().jobMgr(), "module command");
            moduleCompiler->processCommand();
        }
        if (optimizerStats_ && moduleCompiler->optimizerStats())
            optimizerStats_->merge(*moduleCompiler->optimizerStats());
        if (optimizerRemarks_ && moduleCompiler->optimizerRemarks())
            optimizerRemarks_->merge(*moduleCompiler->optimizerRemarks());
        if (guardReport_ && moduleCompiler->guardReport())
            guardReport_->merge(*moduleCompiler->guardReport());
        moduleStage.setStat(formatWorkspaceModuleStageStat(moduleCtx, *moduleCompiler, moduleStage.delta(), formatWorkspaceArtifactReason(artifactDecision)));
        const bool commandFailed = Stats::getNumErrors() != errorsBefore;
        // An artifact hit skips semantic analysis, so a build that reported warnings
        // needs to run that phase again on the next invocation.
        const bool canWriteManifest = Stats::get().numWarnings.load(std::memory_order_relaxed) == warningsBefore &&
                                      shouldWriteWorkspaceArtifactManifest(*moduleCompiler);

        deferredBuilder = moduleCompiler->takeDeferredBuilder();
        if (!deferredBuilder)
        {
            // No deferred link to finalize (non-native backend, or a test run): finalize synchronously,
            // exactly as before. The artifacts, if any, were already produced by processCommand.
            // A test executable is a successful build even when running it reports a failing
            // test. Persist that build manifest so the next test run reuses and re-executes the
            // same artifact, exactly as `run` reuses an executable whose program returned nonzero.
            if (canWriteManifest && (!commandFailed || moduleCompiler->nativeArtifactBuilt()))
            {
                WorkspaceArtifactManifest manifest;
                manifest.inputsReadTime       = moduleBuild.setup.inputsReadTime;
                manifest.dependenciesReadTime = dependenciesReadTime;
                manifest.apiReadTimes         = moduleCompiler->moduleApiReadTimes_;
                manifest.nativeReadTimes      = workspaceNativeReadTimes(*moduleCompiler,
                                                                         moduleCompiler->moduleNativeReadTimes_,
                                                                         moduleCompiler->moduleStaticLinkReadTimes_);
                manifest.apiInputs            = moduleCompiler->moduleApiInputs_;
                normalizeWorkspacePathsLexically(manifest.apiInputs);
                manifest.configuration   = workspaceArtifactConfiguration(*moduleCompiler);
                manifest.tagsFingerprint = workspaceTagsFingerprint(moduleCmdLine.tags);
                collectWorkspaceModuleInputs(manifest.inputs, moduleCmdLine, moduleBuild.moduleFile, moduleBuild.sourceDir, moduleBuild.testDir, moduleBuild.setup.loadedFiles, moduleBuild.setup.compilerInputFiles, moduleCompiler->compilerInputFiles());
                stampWorkspaceInputs(manifest);
                if (moduleCompiler->collectWorkspaceModuleDependencyDirs(moduleCtx, manifest.dependencyDirs, dependencies, moduleBuild.setup.imports) != Result::Continue)
                    return Result::Error;
                collectWorkspaceOutputArtifacts(manifest.artifacts, moduleCmdLine.outDir);
                if (writeWorkspaceArtifactManifest(moduleCtx, manifest, workspaceArtifactManifestPath(moduleCmdLine.outDir, moduleCmdLine)) != Result::Continue)
                    return Result::Error;
            }

            return commandFailed ? Result::Error : Result::Continue;
        }

        if (commandFailed)
            return Result::Error;

        // Capture the manifest inputs now, while the compiler state is fully available; the artifact
        // list and the manifest write happen once the background link finishes (finalizeWorkspaceModuleLink).
        auto link            = std::make_unique<WorkspaceModuleLink>();
        link->moduleName     = moduleBuild.name;
        link->outDir         = moduleCmdLine.outDir;
        link->manifestPath   = workspaceArtifactManifestPath(moduleCmdLine.outDir, moduleCmdLine);
        link->writeManifest  = canWriteManifest;
        link->warningsBefore = warningsBefore;
        if (link->writeManifest)
        {
            link->manifest.inputsReadTime       = moduleBuild.setup.inputsReadTime;
            link->manifest.dependenciesReadTime = dependenciesReadTime;
            link->manifest.apiReadTimes         = moduleCompiler->moduleApiReadTimes_;
            link->manifest.nativeReadTimes      = workspaceNativeReadTimes(*moduleCompiler,
                                                                           moduleCompiler->moduleNativeReadTimes_,
                                                                           moduleCompiler->moduleStaticLinkReadTimes_);
            link->manifest.apiInputs            = moduleCompiler->moduleApiInputs_;
            normalizeWorkspacePathsLexically(link->manifest.apiInputs);
            link->manifest.configuration   = workspaceArtifactConfiguration(*moduleCompiler);
            link->manifest.tagsFingerprint = workspaceTagsFingerprint(moduleCmdLine.tags);
            collectWorkspaceModuleInputs(link->manifest.inputs, moduleCmdLine, moduleBuild.moduleFile, moduleBuild.sourceDir, moduleBuild.testDir, moduleBuild.setup.loadedFiles, moduleBuild.setup.compilerInputFiles, moduleCompiler->compilerInputFiles());
            stampWorkspaceInputs(link->manifest);
            if (moduleCompiler->collectWorkspaceModuleDependencyDirs(moduleCtx, link->manifest.dependencyDirs, dependencies, moduleBuild.setup.imports) != Result::Continue)
                return Result::Error;
        }

        link->builder  = std::move(deferredBuilder);
        link->compiler = std::move(moduleCompiler);
        link->cmdLine  = std::move(moduleCmdLineOwned);
        outPending     = std::move(link);
    }

    return Result::Continue;
}

Result CompilerInstance::registerModuleSetupImport(const std::string_view moduleName, const std::string_view location, const std::string_view version, const Runtime::BuildCfgBackendKind linkBackendKind)
{
    if (moduleName.empty())
        return Result::Continue;

    fs::path baseDir;
    if (!modulePathFile_.empty())
        baseDir = modulePathFile_.parent_path();
    else if (!cmdLine().moduleFilePath.empty())
        baseDir = cmdLine().moduleFilePath.parent_path();
    else
        baseDir = FileSystem::currentPathNoThrow();

    if (!baseDir.empty())
        baseDir = FileSystem::normalizePath(baseDir);

    const std::scoped_lock lock(moduleInputsMutex_);
    for (const ModuleSetupImport& existingImport : moduleSetupImports_)
    {
        if (existingImport.moduleName == moduleName &&
            existingImport.location == location &&
            existingImport.version == version &&
            FileSystem::pathEquals(existingImport.baseDir, baseDir) &&
            existingImport.linkBackendKind == linkBackendKind)
            return Result::Continue;
    }

    ModuleSetupImport importRequest;
    importRequest.moduleName      = moduleName;
    importRequest.location        = location;
    importRequest.version         = version;
    importRequest.baseDir         = std::move(baseDir);
    importRequest.linkBackendKind = linkBackendKind;
    moduleSetupImports_.push_back(std::move(importRequest));
    return Result::Continue;
}

Result CompilerInstance::registerModuleSetupLoad(const fs::path& filePath)
{
    if (filePath.empty())
        return Result::Continue;

    const fs::path         normalizedPath = FileSystem::normalizePath(filePath);
    const std::scoped_lock lock(moduleInputsMutex_);
    moduleSetupLoadedFiles_.insert(normalizedPath);
    return Result::Continue;
}

std::vector<CompilerInstance::ModuleSetupImport> CompilerInstance::moduleSetupImports() const
{
    const std::scoped_lock lock(moduleInputsMutex_);
    return moduleSetupImports_;
}

std::set<fs::path> CompilerInstance::moduleSetupLoadedFiles() const
{
    const std::scoped_lock lock(moduleInputsMutex_);
    return moduleSetupLoadedFiles_;
}

void CompilerInstance::registerCompilerInputFile(const fs::path& filePath)
{
    if (filePath.empty())
        return;

    const fs::path normalizedPath = FileSystem::normalizePath(filePath);
#if SWC_DEV_MODE
    const bool rendezvousParty = devArriveIncludeRendezvous();
#endif

    const std::scoped_lock lock(moduleInputsMutex_);
    SWC_RACE_CONDITION_WRITE(rcCompilerInputFiles_);
#if SWC_DEV_MODE
    // A party stays inside long enough for every other one to reach the race guard above unless
    // the lock keeps it out, so a missing lock fails at the guard instead of by chance.
    if (rendezvousParty)
        std::this_thread::sleep_for(std::chrono::milliseconds(20));
#endif
    compilerInputFiles_.insert(normalizedPath);
}

#if SWC_DEV_MODE
// Holds the first registrations until every party has arrived, so they all go for the shared
// registration state together. Later registrations pass straight through. A party blocks its
// worker, so there can be no more parties than workers.
bool CompilerInstance::devArriveIncludeRendezvous()
{
    std::call_once(devIncludeRendezvousOnce_, [this] {
        const JobManager& jobMgr     = global().jobMgr();
        const uint32_t    workers    = jobMgr.isSingleThreaded() ? 1 : jobMgr.numWorkers();
        devIncludeRendezvousParties_ = std::min(cmdLine().devIncludeRendezvous, workers);
        if (devIncludeRendezvousParties_ > 1)
            devIncludeRendezvous_ = std::make_unique<std::latch>(devIncludeRendezvousParties_);
    });

    if (!devIncludeRendezvous_)
        return false;
    if (devIncludeRendezvousArrivals_.fetch_add(1, std::memory_order_relaxed) >= devIncludeRendezvousParties_)
        return false;
    devIncludeRendezvous_->arrive_and_wait();
    return true;
}
#endif

std::set<fs::path> CompilerInstance::compilerInputFiles() const
{
    const std::scoped_lock lock(moduleInputsMutex_);
    SWC_RACE_CONDITION_READ(rcCompilerInputFiles_);
    return compilerInputFiles_;
}

void CompilerInstance::registerImportedDependencyLinkDir(const fs::path& path)
{
    if (path.empty())
        return;

    const fs::path normalizedPath = FileSystem::normalizePath(path);
    if (!importedDependencyLinkDirSet_.insert(normalizedPath).second)
        return;

    importedDependencyLinkDirs_.push_back(normalizedPath);
}

void CompilerInstance::registerImportedSharedModuleDir(const fs::path& path)
{
    if (path.empty())
        return;

    const fs::path normalizedPath = FileSystem::normalizePath(path);
    if (importedDependencySharedDirSet_.insert(normalizedPath).second)
        importedDependencySharedDirs_.push_back(normalizedPath);

    externalModuleMgr().registerSearchPath(normalizedPath);
}

// Imported interfaces name their origin module ('core'); dependency resolution may have
// selected a differently named artifact for it — 'core.test' when a test compile binds
// the test variants of its dependencies. Names that are not imports answer unchanged,
// so foreign system modules ('kernel32') pass through.
std::string_view CompilerInstance::runtimeImportLinkName(const std::string_view moduleName) const
{
    for (const NativeRuntimeImport& runtimeImport : nativeRuntimeImports_)
    {
        if (runtimeImport.moduleName.view() == moduleName)
            return runtimeImport.linkModuleName.view();
    }

    return moduleName;
}

Result CompilerInstance::validateAllocatorConfig(TaskContext& ctx) const
{
    if (findCompilerTag("Swag.AllocatorDiagnostics"))
        return Result::Continue;
    if (!buildCfg_.allocatorCaptureStack && !buildCfg_.allocatorLeaks && !buildCfg_.allocatorTrackAllocations &&
        !buildCfg_.allocatorElectricMode && !buildCfg_.allocatorFillMemory)
        return Result::Continue;

    Diagnostic::get(DiagnosticId::cmd_err_allocator_diagnostics_tag).report(ctx);
    return Result::Error;
}

void CompilerInstance::adoptBuildCfg(const Runtime::BuildCfg& buildCfg)
{
    buildCfg_ = buildCfg;
    ownBuildCfgStrings(buildCfg_, ownedBuildCfgStrings_);
}

Result CompilerInstance::adoptModuleBuildCfg(TaskContext& ctx, const Runtime::BuildCfg& buildCfg)
{
    adoptBuildCfg(buildCfg);
    reapplyExplicitBuildCfgOverrides(buildCfg_, cmdLine());
    ownBuildCfgStrings(buildCfg_, ownedBuildCfgStrings_);

    struct WarningField
    {
        const Runtime::String* value;
        WarningLevel           level;
        std::string_view       name;
    };

    // Read in this order, so the last field that names a warning decides it.
    const WarningField fields[] = {
        {&buildCfg_.warnings.asErrors, WarningLevel::Error, "asErrors"},
        {&buildCfg_.warnings.asWarnings, WarningLevel::Warning, "asWarnings"},
        {&buildCfg_.warnings.disabled, WarningLevel::Disable, "disabled"},
    };

    warningPolicy_.reset();

    for (const WarningField& field : fields)
    {
        if (!field.value->ptr || !field.value->length)
            continue;

        const std::string_view    names   = {field.value->ptr, field.value->length};
        const std::optional<Utf8> unknown = warningPolicy_.addList(names, field.level);
        if (!unknown.has_value())
            continue;

        Diagnostic diag = Diagnostic::get(DiagnosticId::cmd_err_build_cfg_unknown_warning);
        diag.addArgument(Diagnostic::ARG_ARG, field.name);
        diag.addArgument(Diagnostic::ARG_VALUE, unknown.value());
        diag.addDidYouMeanNote(Utf8Helper::bestMatch(unknown.value(), WarningPolicy::allIdNames()));
        diag.report(ctx);
        return Result::Error;
    }

    return Result::Continue;
}

// Adds the files a setup '#load' named and that have not been read yet, parses them, and returns
// them ready for semantic analysis.
//
// They are flagged like the setup file itself, so their own '#import' and '#load' are directives
// the setup pass acts on rather than statements it refuses.
Result CompilerInstance::collectModuleSetupLoadedFiles(TaskContext& ctx, const std::set<fs::path>& alreadyRead, std::vector<SourceFile*>& outFiles)
{
    std::vector<SourceFile*> added;
    for (const fs::path& filePath : moduleSetupLoadedFiles())
    {
        const fs::path normalizedPath = FileSystem::normalizePath(filePath);
        if (alreadyRead.contains(normalizedPath) || hasResolvedFilePath(normalizedPath))
            continue;

        SourceFile& file = addResolvedFile(normalizedPath, FileFlagsE::Module | FileFlagsE::SetupLoaded);
        added.push_back(&file);
    }

    if (added.empty())
        return Result::Continue;

    const uint64_t errorsBefore = Stats::getNumErrors();
    parseSourceFiles(ctx, added);
    if (Stats::getNumErrors() != errorsBefore)
        return Result::Error;

    for (SourceFile* file : added)
    {
        const SourceView& srcView = file->ast().srcView();
        if (srcView.mustSkip() || !srcView.runsSema() || file->hasError())
            continue;
        outFiles.push_back(file);
    }

    return Result::Continue;
}

Result CompilerInstance::captureModuleSetupSnapshot(const TaskContext& ctx, const CommandLine& setupCmdLine, ModuleSetupSnapshot& outSnapshot) const
{
    SWC_UNUSED(ctx);
    outSnapshot                     = {};
    outSnapshot.inputsReadTime      = fs::file_time_type::clock::now();
    const size_t     warningsBefore = Stats::get().numWarnings.load(std::memory_order_relaxed);
    CompilerInstance setupCompiler(global(), setupCmdLine);
    setupCompiler.moduleSetupMode_ = true;
    struct ConstCallCacheResetGuard
    {
        ~ConstCallCacheResetGuard()
        {
            SemaJIT::clearConstCallCache();
        }
    } constCallCacheResetGuard;

    TaskContext setupCtx(setupCompiler);
    SWC_RESULT(setupCompiler.collectFiles(setupCtx));

    const Global&     global       = setupCtx.global();
    JobManager&       jobMgr       = global.jobMgr();
    const JobClientId clientId     = setupCompiler.jobClientId();
    const uint64_t    errorsBefore = Stats::getNumErrors();

    parseSourceFiles(setupCtx, setupCompiler.files());
    if (Stats::getNumErrors() != errorsBefore)
        return Result::Error;

    std::vector<SourceFile*> files;
    files.reserve(setupCompiler.files().size());
    for (SourceFile* file : setupCompiler.files())
    {
        const SourceView& srcView = file->ast().srcView();
        if (srcView.mustSkip())
            continue;
        if (!srcView.runsSema())
            continue;
        if (file->hasError())
            continue;
        files.push_back(file);
    }

    // What the setup leaves behind: the build configuration, owning its strings, and what it imported and read.
    const auto captureSnapshot = [&] {
        outSnapshot.buildCfg           = setupCompiler.buildCfg();
        outSnapshot.imports            = setupCompiler.moduleSetupImports();
        outSnapshot.loadedFiles        = setupCompiler.moduleSetupLoadedFiles();
        outSnapshot.compilerInputFiles = setupCompiler.compilerInputFiles();
        outSnapshot.cacheable          = Stats::get().numWarnings.load(std::memory_order_relaxed) == warningsBefore;
        ownBuildCfgStrings(outSnapshot.buildCfg, outSnapshot.ownedStrings);
    };

    if (files.empty())
    {
        captureSnapshot();
        return Result::Continue;
    }

    SWC_RESULT(setupCompiler.setupSema(setupCtx));

    auto*      symModule           = Symbol::make<SymbolModule>(setupCtx, nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    const Utf8 moduleNamespaceName = setupCompiler.moduleNamespaceName();

    constexpr SymbolFlags namespaceFlags  = SymbolFlagsE::Declared | SymbolFlagsE::Typed | SymbolFlagsE::SemaCompleted;
    const IdentifierRef   idRef           = setupCtx.idMgr().addIdentifierOwned(moduleNamespaceName, Math::hash(moduleNamespaceName));
    auto*                 moduleNamespace = Symbol::make<SymbolNamespace>(setupCtx, nullptr, TokenRef::invalid(), idRef, namespaceFlags);
    symModule->addSingleSymbol(setupCtx, moduleNamespace);
    setupCompiler.setSymModule(symModule);

    // Empty-named root namespace hosting symbols imported from other modules (see importRootNamespace).
    // Owned by the module symbol (like the module namespace) so it is treated as a module-root when
    // collecting namespace paths (collectSymbolMapNamespacePath) and contributes no name prefix.
    auto* importRootNamespace = Symbol::make<SymbolNamespace>(setupCtx, nullptr, TokenRef::invalid(), IdentifierRef::invalid(), namespaceFlags);
    importRootNamespace->setOwnerSymMap(symModule);
    setupCompiler.setImportRootNamespace(importRootNamespace);

    // '#load' nests: a loaded file states its own imports and loads, and they are only known once
    // that file has been read. So each round sema's what is known and then looks at what it
    // discovered; a round that discovers nothing new ends the walk. A file is added once, which is
    // what makes a cycle between two files that load each other terminate rather than spin.
    std::set<fs::path> semaDone;
    while (!files.empty())
    {
        for (SourceFile* file : files)
        {
            semaDone.insert(FileSystem::normalizePath(file->path()));
            file->setModuleNamespace(*moduleNamespace);
            auto* job = setupCompiler.makeJob<SemaJob>(setupCtx, file->nodePayloadContext(), true);
            jobMgr.enqueue(*job, JobPriority::Normal, clientId);
        }

        jobMgr.waitAll(clientId);
        if (Stats::getNumErrors() != errorsBefore)
            return Result::Error;

        for (SourceFile* file : files)
        {
            auto* job = setupCompiler.makeJob<SemaJob>(setupCtx, file->nodePayloadContext(), false);
            jobMgr.enqueue(*job, JobPriority::Normal, clientId);
        }

        Sema::waitDone(setupCtx, clientId);
        if (Stats::getNumErrors() != errorsBefore)
            return Result::Error;

        files.clear();
        SWC_RESULT(setupCompiler.collectModuleSetupLoadedFiles(setupCtx, semaDone, files));
    }

    SWC_RESULT(setupCompiler.validateAllocatorConfig(setupCtx));
    captureSnapshot();
    return Result::Continue;
}

// Answers a module's setup from the cache when its inputs, the command line and the compiler
// are the ones that produced it, and runs the setup otherwise. A '--rebuild' never reads the
// cache, so the one command that promises to redo everything redoes this too; it still writes
// it, since the next command is not a rebuild.
Result CompilerInstance::resolveModuleSetupSnapshot(const TaskContext& ctx, const CommandLine& setupCmdLine, const Utf8& moduleName, const fs::path& moduleFile, ModuleSetupSnapshot& outSnapshot) const
{
    ModuleSetupSnapshot literalImports;
    literalImports.inputsReadTime = fs::file_time_type::clock::now();
    if (tryCaptureLiteralModuleImports(moduleFile, literalImports.imports))
    {
        literalImports.buildCfg = setupCmdLine.defaultBuildCfg;
        ownBuildCfgStrings(literalImports.buildCfg, literalImports.ownedStrings);
        outSnapshot = std::move(literalImports);
        return Result::Continue;
    }

    const fs::path cachePath   = moduleSetupCachePath(cmdLine(), moduleName);
    const Utf8     fingerprint = moduleSetupFingerprint(setupCmdLine, exeFullName_);
    if (fingerprint.empty())
        return captureModuleSetupSnapshot(ctx, setupCmdLine, outSnapshot);

    if (!setupCmdLine.rebuild)
    {
        ModuleSetupSnapshot cached;
        cached.inputsReadTime = fs::file_time_type::clock::now();
        if (readModuleSetupCache(cachePath, fingerprint, moduleFile, cached.buildCfg, cached.ownedStrings, cached.imports, cached.loadedFiles, cached.compilerInputFiles))
        {
            outSnapshot = std::move(cached);
            return Result::Continue;
        }
    }

    SWC_RESULT(captureModuleSetupSnapshot(ctx, setupCmdLine, outSnapshot));
    if (outSnapshot.cacheable)
        writeModuleSetupCache(cachePath, fingerprint, moduleFile, outSnapshot.buildCfg, outSnapshot.imports, outSnapshot.loadedFiles, outSnapshot.compilerInputFiles, outSnapshot.inputsReadTime);
    return Result::Continue;
}

Result CompilerInstance::applyModuleSetupInputs(TaskContext& ctx, const ModuleSetupSnapshot& setupSnapshot)
{
    SWC_ASSERT(precomputedDependencyPlan_);
    ModuleSetupInputApplier applier(*this, ctx);
    return applier.apply(setupSnapshot, *precomputedDependencyPlan_);
}

Result CompilerInstance::resolveModuleInputPaths(TaskContext& ctx)
{
    const CommandLine& cmdLine = ctx.cmdLine();
    if (!cmdLine.moduleFilePath.empty())
    {
        if (modulePathFile_.empty())
        {
            modulePathFile_ = cmdLine.moduleFilePath;
            SWC_RESULT(FileSystem::resolveFile(ctx, modulePathFile_));
        }

        return Result::Continue;
    }

    if (cmdLine.modulePath.empty())
        return Result::Continue;

    if (modulePathFile_.empty())
    {
        modulePathFile_ = cmdLine.modulePath / "module.swg";
        SWC_RESULT(FileSystem::resolveFile(ctx, modulePathFile_));
    }

    if (modulePathSrc_.empty())
    {
        modulePathSrc_ = WorkspaceLayout::moduleSourceDirectory(cmdLine.modulePath);
        Utf8 because;
        if (FileSystem::resolveExistingFolder(modulePathSrc_, because) != Result::Continue)
            modulePathSrc_.clear();
    }

    if (modulePathTests_.empty() && commandReadsModuleTests(cmdLine.command))
    {
        modulePathTests_ = WorkspaceLayout::moduleTestDirectory(cmdLine.modulePath);
        Utf8 because;
        if (FileSystem::resolveExistingFolder(modulePathTests_, because) != Result::Continue)
            modulePathTests_.clear();
    }

    return Result::Continue;
}

Result CompilerInstance::runModuleSetup(TaskContext& ctx)
{
    SWC_RESULT(resolveModuleInputPaths(ctx));
    if (modulePathFile_.empty() || cmdLine().moduleFilePath.empty())
        return Result::Continue;

    if (precomputedModuleSetup_)
    {
        SWC_RESULT(adoptModuleBuildCfg(ctx, precomputedModuleSetup_->buildCfg));
        return applyModuleSetupInputs(ctx, *precomputedModuleSetup_);
    }

    CommandLine setupCmdLine = cmdLine();
    setupCmdLine.directories.clear();
    setupCmdLine.files.clear();
    setupCmdLine.importApiModules.clear();
    setupCmdLine.importApiDirs.clear();
    setupCmdLine.importApiFiles.clear();
    setupCmdLine.exportApiDir.clear();
    setupCmdLine.moduleFilePath = modulePathFile_;
    setupCmdLine.modulePath     = modulePathFile_.parent_path();
    CommandLineParser::refreshBuildCfg(setupCmdLine);

    // A module built on its own answers its setup from the same cache a workspace module does.
    // It carries no workspace name, and needs none: its cache sits under its own root, so the
    // directory already tells the module apart.
    ModuleSetupSnapshot setupSnapshot;
    SWC_RESULT(resolveModuleSetupSnapshot(ctx, setupCmdLine, Utf8{}, modulePathFile_, setupSnapshot));
    SWC_RESULT(adoptModuleBuildCfg(ctx, setupSnapshot.buildCfg));
    ownedDependencyPlan_ = std::make_unique<DependencyPlan>();
    SWC_RESULT(prepareDependencyPlan(ctx, *ownedDependencyPlan_, setupSnapshot.imports));
    precomputedDependencyPlan_ = ownedDependencyPlan_.get();
    return applyModuleSetupInputs(ctx, setupSnapshot);
}

// Adopts the module build configuration without applying its input set. This is the cheap
// half of runModuleSetup: it makes buildCfg() (backend kind, debug info, artifact naming)
// available so the workspace up-to-date probe can compute artifact paths, but it skips
// applyModuleSetupInputs/processImports, which would recursively re-parse and sema every
// transitive dependency's metadata file just to register imports the probe never uses.
Result CompilerInstance::prepareModuleBuildConfig(TaskContext& ctx)
{
    SWC_RESULT(resolveModuleInputPaths(ctx));
    if (modulePathFile_.empty() || cmdLine().moduleFilePath.empty())
        return Result::Continue;

    SWC_ASSERT(precomputedModuleSetup_ != nullptr);
    return adoptModuleBuildCfg(ctx, precomputedModuleSetup_->buildCfg);
}

void CompilerInstance::appendResolvedFiles(std::vector<fs::path>& paths, FileFlags flags, const std::string_view apiModuleName)
{
    if (paths.empty())
        return;

    files_.reserve(files_.size() + paths.size());
    for (fs::path& path : paths)
    {
        if (hasResolvedFilePath(path))
            continue;
        addResolvedFile(std::move(path), flags).setApiModuleName(apiModuleName);
    }
}

void CompilerInstance::collectFolderFiles(const fs::path& folder, FileFlags flags, const bool canFilter)
{
    std::vector<fs::path> paths;
    collectSwagFilesRec(cmdLine(), folder, paths, canFilter);
    std::ranges::sort(paths);
    appendResolvedFiles(paths, flags);
}

// A generated public API file sits at '<module>/<backend>/<build-cfg>/<arch>/<file>', so the
// module it describes is the fourth directory above it. An explicit '--import-api-file' carries
// no import request to read that name from, and every entry of a module API resolves its foreign
// module through it.
Utf8 CompilerInstance::apiModuleNameFromPath(const fs::path& file)
{
    fs::path dir = file.parent_path();
    for (uint32_t level = 0; level < 3; ++level)
        dir = dir.parent_path();

    return dir.has_filename() ? Utf8(dir.filename().string().c_str()) : Utf8{};
}

void CompilerInstance::appendImportedApiSnapshot(const std::span<const ModuleApi::SourceSnapshot> files, const std::string_view moduleName, const fs::path& snapshotDir, const fs::path& publishedDir)
{
    files_.reserve(files_.size() + files.size());
    for (const ModuleApi::SourceSnapshot& source : files)
    {
        const fs::path extension = source.path.extension();
        if (extension != ".swg" && extension != ".swgs")
            continue;
        if (hasResolvedFilePath(source.path))
            continue;
        SourceFile& file = addResolvedFile(source.path, FileFlagsE::ImportedApi);
        file.setApiModuleName(moduleName);
        file.setPublishedPath((publishedDir / source.path.lexically_relative(snapshotDir)).lexically_normal());
        file.setContent(source.content);
        Stats::get().numFiles.fetch_add(1, std::memory_order_relaxed);
    }
}

Result CompilerInstance::collectImportedApiFolderFiles(TaskContext& ctx, const fs::path& folder, const std::string_view moduleName)
{
    ModuleApi::DirectoryAccess access;
    Utf8                       because;
    if (access.openRead(because, folder) != Result::Continue)
        return FileSystem::reportInvalidFolder(ctx, folder, because);

    std::vector<ModuleApi::SourceSnapshot> sources;
    SWC_RESULT(captureModuleApiSources(ctx, sources, folder));
    appendImportedApiSnapshot(sources, moduleName, folder, folder);
    return Result::Continue;
}

Result CompilerInstance::collectImportedApiFiles(TaskContext& ctx)
{
    const CommandLine& cmdLine = ctx.cmdLine();

    if (!cmdLine.importApiModules.empty())
    {
        fs::path dependencyRoot;
        SWC_RESULT(resolveSwagStdOutputRoot(dependencyRoot, ctx));
        for (const Utf8& moduleName : cmdLine.importApiModules)
        {
            fs::path importDir;
            auto     importBackendKind = Runtime::BuildCfgBackendKind::None;
            Utf8     because;
            if (findDependencyConfigurationDirectory(importDir, because, dependencyRoot, moduleName.view(), cmdLine, &importBackendKind) != Result::Continue)
                return FileSystem::reportInvalidFolder(ctx, dependencyModuleDirectory(dependencyRoot, moduleName.view()), because);

            SWC_RESULT(collectImportedApiFolderFiles(ctx, importDir, moduleName.view()));
            std::vector<DependencyConfigCandidate> matches;
            if (collectDependencyConfigurationMatches(matches, because, dependencyRoot, moduleName.view(), cmdLine) != Result::Continue)
                matches.clear();
            const fs::path* sharedDir = findDependencyBackendDirectory(matches, Runtime::BuildCfgBackendKind::SharedLibrary);
            if (sharedDir)
            {
                registerImportedSharedModuleDir(*sharedDir);
                registerImportedDependencyLinkDir(*sharedDir);
            }
            else if (importBackendKind == Runtime::BuildCfgBackendKind::StaticLibrary)
            {
                registerImportedDependencyLinkDir(importDir);
            }
        }
    }

    if (cmdLine.importApiFiles.empty())
        return Result::Continue;

    std::map<fs::path, std::vector<fs::path>> filesByDirectory;
    for (const fs::path& file : cmdLine.importApiFiles)
        filesByDirectory[FileSystem::normalizePath(file.parent_path())].push_back(file);

    files_.reserve(files_.size() + cmdLine.importApiFiles.size());
    for (const auto& [directory, paths] : filesByDirectory)
    {
        ModuleApi::DirectoryAccess access;
        Utf8                       because;
        if (access.openRead(because, directory) != Result::Continue)
            return FileSystem::reportInvalidFolder(ctx, directory, because);

        for (const fs::path& path : paths)
        {
            if (hasResolvedFilePath(path))
                continue;
            SourceFile& file = addResolvedFile(path, FileFlagsE::ImportedApi);
            file.setApiModuleName(apiModuleNameFromPath(path).view());
            SWC_RESULT(file.loadContent(ctx));
        }
        registerImportedDependencyLinkDir(directory);
    }

    return Result::Continue;
}

Result CompilerInstance::collectFiles(TaskContext& ctx)
{
    const CommandLine& cmdLine        = ctx.cmdLine();
    const FileFlags    directSrcFlags = cmdLine.moduleFilePath.empty() ? FileFlagsE::CustomSrc : FileFlagsE::ModuleSrc;

    // Collect direct folders from the command line
    for (const fs::path& folder : cmdLine.directories)
        collectFolderFiles(folder, directSrcFlags, true);

    // Collect direct files from the command line
    if (!cmdLine.files.empty())
    {
        files_.reserve(files_.size() + cmdLine.files.size());
        for (const fs::path& file : cmdLine.files)
        {
            if (hasResolvedFilePath(file))
                continue;
            addResolvedFile(file, directSrcFlags);
        }
    }

    // Collect files for the module
    SWC_RESULT(resolveModuleInputPaths(ctx));
    if (!modulePathFile_.empty())
    {
        if (!hasResolvedFilePath(modulePathFile_))
            addResolvedFile(modulePathFile_, FileFlagsE::Module);
    }
    if (!cmdLine.modulePath.empty())
    {
        if (!modulePathSrc_.empty())
            collectFolderFiles(modulePathSrc_, FileFlagsE::ModuleSrc, true);
        if (!modulePathTests_.empty())
            collectFolderFiles(modulePathTests_, FileFlagsE::ModuleSrc, true);
    }

    SWC_RESULT(collectImportedApiFiles(ctx));

    // Collect runtime files. The runtime bootstrap (which declares compiler intrinsics such
    // as `Swag.compiler()`) must always be part of the input set, including the module-setup pass
    // that runs module-setup directives and `#run` blocks, so those blocks can reach it too.
    {
        fs::path runtimePath = FileSystem::compilerResourceRoot(exeFullName_) / "runtime";
        SWC_RESULT(FileSystem::resolveFolder(ctx, runtimePath));
        collectFolderFiles(runtimePath, FileFlagsE::Runtime, false);
    }

    srcViews_.reserve(files_.size());

    if (files_.empty())
    {
        const Diagnostic diag = Diagnostic::get(DiagnosticId::cmd_err_no_input);
        diag.report(ctx);
        return Result::Error;
    }

    return Result::Continue;
}

Result CompilerInstance::exportModuleApi(TaskContext& ctx)
{
    const Result result = ModuleApi::exportFiles(ctx);

    // The export indexed every file's reachable nodes to answer its lookups. Nothing after it
    // asks at that rate, so the indexes go before code generation starts allocating.
    for (SourceFile* file : ctx.compiler().files())
    {
        if (file)
            file->ast().releaseReachableNodeIndex();
    }

    return result;
}

SWC_END_NAMESPACE();
