#include "pch.h"
#include "Compiler/ModuleApi/ModuleApiExport.Internal.h"
#include "Compiler/Parser/Ast/Ast.h"
#include "Compiler/Parser/Ast/AstNodes.h"
#include "Compiler/Sema/Symbol/Symbols.h"
#include "Compiler/SourceFile.h"
#include "Main/Command/CommandLine.h"
#include "Main/CompilerInstance.h"
#include "Main/FileSystem.h"
#include "Main/Global.h"
#include "Support/Report/Diagnostic.h"
#include "Support/Thread/JobManager.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    bool moduleApiFileMatches(std::vector<char>& existingContent, const fs::path& path, const std::string_view content)
    {
        std::error_code ec;
        const uintmax_t existingSize = fs::file_size(path, ec);
        if (ec || existingSize != content.size())
            return false;

        FileSystem::IoErrorInfo readError;
        return FileSystem::readBinaryFile(path, existingContent, readError) == Result::Continue &&
               std::ranges::equal(existingContent, content);
    }

    Result writeModuleApiContents(TaskContext& ctx, const fs::path& path, const std::string_view content)
    {
        FileSystem::IoErrorInfo ioError;
        if (FileSystem::writeBinaryFile(path, content.data(), content.size(), ioError) == Result::Continue)
            return Result::Continue;

        return FileSystem::reportPathError(ctx, DiagnosticId::cmd_err_api_file_write_failed, path, FileSystem::describeIoFailure(ioError));
    }

    struct ModuleApiFileInfo
    {
        bool wholeFileExported  = false;
        bool hasModuleNamespace = false;
    };

    bool isWholeFileExported(const SourceFile& file)
    {
        const AstNodeRef rootRef = file.ast().root();
        if (rootRef.isInvalid())
            return false;

        const AstNode& rootNode = file.ast().node(rootRef);
        if (rootNode.isNot(AstNodeId::File))
            return false;

        SmallVector<AstNodeRef> globalRefs;
        file.ast().appendNodes(globalRefs, rootNode.cast<AstFile>().spanGlobalsRef);
        // The export directive leads the file's directives; a file attribute list is not one of them.
        for (const AstNodeRef globalRef : globalRefs)
        {
            if (globalRef.isInvalid())
                return false;

            const AstNode& globalNode = file.ast().node(globalRef);
            if (globalNode.isNot(AstNodeId::CompilerGlobal))
                return false;

            const auto& global = globalNode.cast<AstCompilerGlobal>();
            if (global.mode != AstCompilerGlobal::Mode::AttributeList)
                return global.mode == AstCompilerGlobal::Mode::Export;
        }

        return false;
    }

    ModuleApiFileInfo analyzeModuleApiFile(const SourceFile& file, std::string_view moduleNamespace)
    {
        ModuleApiFileInfo result;
        const AstNodeRef  rootRef = file.ast().root();
        if (rootRef.isInvalid())
            return result;

        const AstNode& rootNode = file.ast().node(rootRef);
        if (rootNode.isNot(AstNodeId::File))
            return result;

        result.wholeFileExported = isWholeFileExported(file);

        const auto& fileNode = rootNode.cast<AstFile>();

        SmallVector<AstNodeRef> globalRefs;
        file.ast().appendNodes(globalRefs, fileNode.spanGlobalsRef);

        for (auto globalRef : globalRefs)
        {
            if (globalRef.isInvalid())
                continue;

            const AstNode& globalNode = file.ast().node(globalRef);
            if (globalNode.isNot(AstNodeId::CompilerGlobal))
                continue;

            const auto& global = globalNode.cast<AstCompilerGlobal>();
            if (global.mode != AstCompilerGlobal::Mode::Namespace)
                continue;

            SmallVector<TokenRef> nameRefs;
            file.ast().appendTokens(nameRefs, global.spanNameRef);
            if (nameRefs.size() != 1)
                continue;

            const std::string_view namespaceName = file.ast().srcView().tokenString(nameRefs[0]);
            if (namespaceName == moduleNamespace)
                result.hasModuleNamespace = true;
        }

        return result;
    }

    fs::path buildGeneratedModuleApiPath(const CompilerInstance& compiler, const fs::path& exportApiDir)
    {
        Utf8 moduleName = defaultArtifactName(compiler.cmdLine());
        if (moduleName.empty())
            moduleName = "module";

        fs::path result = exportApiDir / fs::path(moduleName.c_str());
        result.replace_extension(".swg");

        return result.lexically_normal();
    }

    Result ensureModuleApiDirectory(TaskContext& ctx, const fs::path& path)
    {
        if (path.empty())
            return Result::Continue;

        return FileSystem::createDirectories(ctx, path, DiagnosticId::cmd_err_api_dir_create_failed);
    }

    Result reportModuleApiDirectoryClearError(TaskContext& ctx, const fs::path& path, const Utf8& because)
    {
        return FileSystem::reportPathError(ctx, DiagnosticId::cmd_err_api_dir_clear_failed, path, because);
    }

    Result removeStaleGeneratedModuleApiFiles(TaskContext& ctx, const fs::path& path, std::span<const fs::path> publishedPaths)
    {
        if (path.empty())
            return Result::Continue;

        std::error_code ec;
        const bool      exists = fs::exists(path, ec);
        if (ec)
            return reportModuleApiDirectoryClearError(ctx, path, FileSystem::normalizeSystemMessage(ec));

        if (!exists)
            return Result::Continue;

        const bool isDirectory = fs::is_directory(path, ec);
        if (ec)
            return reportModuleApiDirectoryClearError(ctx, path, FileSystem::normalizeSystemMessage(ec));

        if (!isDirectory)
            return reportModuleApiDirectoryClearError(ctx, path, FileSystem::describePathProblem(FileSystem::PathProblem::NotDirectory));

        std::unordered_set<fs::path> normalizedPublishedPaths;
        for (const fs::path& publishedPath : publishedPaths)
            normalizedPublishedPaths.insert(publishedPath.lexically_normal());

        for (fs::directory_iterator it(path, fs::directory_options::skip_permission_denied, ec), end; it != end; it.increment(ec))
        {
            if (ec)
                return reportModuleApiDirectoryClearError(ctx, path, FileSystem::normalizeSystemMessage(ec));

            const fs::path entryPath = it->path();
            if (!ModuleApi::isPublishedFile(entryPath) || normalizedPublishedPaths.contains(entryPath.lexically_normal()))
                continue;

            std::error_code removeEc;
            fs::remove(entryPath, removeEc);
            if (removeEc)
                return reportModuleApiDirectoryClearError(ctx, entryPath, FileSystem::normalizeSystemMessage(removeEc));
        }

        return Result::Continue;
    }
}

namespace ModuleApiExport
{
    Utf8 buildModuleArtifactName(const CompilerInstance& compiler)
    {
        Utf8 artifactName = compiler.artifactName();
        if (!artifactName.empty())
            return artifactName;

        return "module";
    }

    bool isWholeFileExportedSymbol(const CompilerInstance& compiler, const Symbol& symbol)
    {
        const SourceFile* sourceFile = compiler.sourceViewFile(symbol);
        return sourceFile && isWholeFileExported(*sourceFile);
    }

    std::string_view preferredLineEnding(const SourceFile& file)
    {
        const std::string_view content = file.sourceView();
        if (content.find("\r\n") != std::string_view::npos)
            return "\r\n";
        if (content.find('\n') != std::string_view::npos)
            return "\n";

        return "\r\n";
    }

    Result writeModuleApiFile(TaskContext& ctx, const fs::path& dstPath, std::string_view content)
    {
        std::vector<char> existingContent;
        if (moduleApiFileMatches(existingContent, dstPath, content))
            return Result::Continue;

        return writeModuleApiContents(ctx, dstPath, content);
    }
}

namespace ModuleApi
{
    bool isPublishedFile(const fs::path& path)
    {
        // Per-worker .swgsrc dumps are diagnostic artifacts, flushed independently after
        // compilation. They travel with native artifacts, not the imported source snapshot.
        const fs::path extension = path.extension();
        return extension == ".swg" || extension == ".swgs" || extension == ".deps" || path.filename() == ".swc-deps";
    }

    Result writeSnapshot(TaskContext& ctx, const std::span<const SourceSnapshot> files, const fs::path& sourceDirectory, const fs::path& destinationDirectory)
    {
        std::unordered_set<fs::path> paths;
        for (const SourceSnapshot& file : files)
            paths.insert((destinationDirectory / file.path.lexically_relative(sourceDirectory)).lexically_normal());

        // Mutable mirrors hold DirectoryAccess here; cache staging is private until rename.
        // Never reread the source: its publisher can already be writing another generation.
        std::error_code ec;
        for (fs::recursive_directory_iterator it(destinationDirectory, ec), end; it != end; it.increment(ec))
        {
            if (ec)
                return FileSystem::reportInvalidFolder(ctx, destinationDirectory, FileSystem::normalizeSystemMessage(ec));

            if (!isPublishedFile(it->path()) || paths.contains(it->path().lexically_normal()))
                continue;

            fs::remove(it->path(), ec);
            if (ec)
                return FileSystem::reportInvalidFolder(ctx, it->path(), FileSystem::normalizeSystemMessage(ec));
        }

        if (ec)
            return FileSystem::reportInvalidFolder(ctx, destinationDirectory, FileSystem::normalizeSystemMessage(ec));

        std::vector<char> existingContent;
        for (const SourceSnapshot& file : files)
        {
            const std::string_view captured = file.content->view();
            const fs::path         path     = (destinationDirectory / file.path.lexically_relative(sourceDirectory)).lexically_normal();

            // Restored timestamps do not establish that a mirror holds the captured bytes.
            if (moduleApiFileMatches(existingContent, path, captured))
            {
                const auto writeTime = fs::last_write_time(path, ec);
                if (!ec && writeTime == file.writeTime)
                    continue;
            }
            else
            {
                SWC_RESULT(ensureModuleApiDirectory(ctx, path.parent_path()));
                SWC_RESULT(writeModuleApiContents(ctx, path, captured));
            }

            fs::last_write_time(path, file.writeTime, ec);
            if (ec)
                return FileSystem::reportInvalidFolder(ctx, path, FileSystem::normalizeSystemMessage(ec));
        }

        return Result::Continue;
    }

    Result DirectoryAccess::openRead(Utf8& outBecause, const fs::path& directory)
    {
        if (!lock_.lock(outBecause, directory))
            return Result::Error;

        std::error_code ec;
        const bool      incomplete = fs::exists(directory / ".swc-api-incomplete", ec);
        if (ec)
        {
            outBecause = FileSystem::normalizeSystemMessage(ec);
            return Result::Error;
        }

        if (incomplete)
        {
            outBecause = "module API publication did not complete; rebuild the exporting module";
            return Result::Error;
        }

        return Result::Continue;
    }

    Result DirectoryAccess::beginPublication(Utf8& outBecause, const fs::path& directory)
    {
        if (!lock_.lock(outBecause, directory))
            return Result::Error;

        incompletePath_ = directory / ".swc-api-incomplete";

        FileSystem::IoErrorInfo ioError;

        constexpr std::string_view marker = "module API publication in progress\n";

        if (FileSystem::writeBinaryFile(incompletePath_, marker.data(), marker.size(), ioError) != Result::Continue)
        {
            outBecause = FileSystem::describeIoFailure(ioError);
            return Result::Error;
        }

        return Result::Continue;
    }

    Result DirectoryAccess::completePublication(Utf8& outBecause)
    {
        SWC_ASSERT(!incompletePath_.empty());

        std::error_code ec;
        fs::remove(incompletePath_, ec);
        if (ec)
        {
            outBecause = FileSystem::normalizeSystemMessage(ec);
            return Result::Error;
        }

        incompletePath_.clear();
        return Result::Continue;
    }

    static Result finishPublication(TaskContext& ctx, DirectoryAccess& publication, const fs::path& directory, std::span<const fs::path> publishedPaths)
    {
        SWC_RESULT(removeStaleGeneratedModuleApiFiles(ctx, directory, publishedPaths));

        Utf8 because;
        if (publication.completePublication(because) != Result::Continue)
            return FileSystem::reportInvalidFolder(ctx, directory, because);

        return Result::Continue;
    }

    Result exportFiles(TaskContext& ctx)
    {
        using ModuleApiExport::appendGeneratedRootsForFile;
        using ModuleApiExport::buildExportedModuleApiContent;
        using ModuleApiExport::buildGeneratedModuleApiSingleFileContent;
        using ModuleApiExport::ModuleApiGeneratedRoot;
        using ModuleApiExport::preferredLineEnding;
        using ModuleApiExport::sortGeneratedModuleApiRoots;
        using ModuleApiExport::writeGeneratedModuleImports;
        using ModuleApiExport::writeModuleApiFile;

        CompilerInstance& compiler     = ctx.compiler();
        const fs::path&   exportApiDir = compiler.cmdLine().exportApiDir;
        JobManager&       jobMgr       = ctx.global().jobMgr();

        ModuleApiFileEntries localEntries;

        // Documentation consumes the same resolved entries immediately after sema. Retain
        // them on the compiler so the renderer does not repeat the AST classification pass.
        ModuleApiFileEntries& collectedEntries = compiler.cmdLine().command == CommandKind::Doc ? compiler.prepareModuleApiPublicEntries() : localEntries;

        // Test-only publics have no matching symbols in normal artifacts. Keep them
        // out of the persistent API used by later builds.
        const bool suppressExport = compiler.cmdLine().sourceDrivenTest || compiler.buildCfg().backendKind == Runtime::BuildCfgBackendKind::Executable;

        // Semantic analysis is complete; collect public diagnostics even when no
        // API is published.
        const bool diagnosticsOnly = (exportApiDir.empty() || suppressExport) && compiler.cmdLine().command != CommandKind::Doc;
        SWC_RESULT(collectPublicEntries(ctx, collectedEntries, diagnosticsOnly));

        if (exportApiDir.empty() || compiler.cmdLine().sourceDrivenTest)
            return Result::Continue;

        SWC_RESULT(ensureModuleApiDirectory(ctx, exportApiDir));

        DirectoryAccess publication;
        Utf8            because;
        if (publication.beginPublication(because, exportApiDir) != Result::Continue)
            return FileSystem::reportInvalidFolder(ctx, exportApiDir, because);

        std::vector<fs::path> publishedPaths;
        if (suppressExport)
            return finishPublication(ctx, publication, exportApiDir, publishedPaths);

        const Utf8 moduleNamespace = compiler.moduleNamespaceName();

        const SourceFile* firstSourceFile  = nullptr;
        bool              hasModuleSources = false;

        // Gather module sources and choose the file that supplies line endings.
        std::vector<const SourceFile*> moduleFiles;
        for (const SourceFile* file : compiler.files())
        {
            if (!file || !isCurrentModuleSourceFile(*file))
                continue;

            if (file->hasFlag(FileFlagsE::ModuleSrc))
            {
                hasModuleSources = true;
                if (!firstSourceFile)
                    firstSourceFile = file;
            }

            moduleFiles.push_back(file);
        }

        if (!hasModuleSources)
            return finishPublication(ctx, publication, exportApiDir, publishedPaths);

        // Extract roots independently, then merge in file order so the first
        // occurrence of each root remains stable.
        const auto& entries = collectedEntries;

        std::vector<std::vector<ModuleApiGeneratedRoot>> perFileRoots(moduleFiles.size());
        jobMgr.parallelForIndexed(
            ctx,
            static_cast<uint32_t>(moduleFiles.size()),
            JobKind::ModuleApiExport,
            compiler.jobClientId(),
            [&](TaskContext& workerCtx, uint32_t i) {
                const SourceFile*       file     = moduleFiles[i];
                const ModuleApiFileInfo fileInfo = analyzeModuleApiFile(*file, moduleNamespace.view());
                if (fileInfo.wholeFileExported)
                    return;

                const auto fileEntryIt = entries.find(file->ast().srcView().ref());
                if (fileEntryIt == entries.end())
                    return;

                appendGeneratedRootsForFile(workerCtx, *file, fileEntryIt->second, perFileRoots[i]);
            });

        std::vector<ModuleApiGeneratedRoot> generatedRoots;
        ModuleApiExport::mergeGeneratedRootsUnique(generatedRoots, perFileRoots);
        SWC_RESULT(ModuleApiExport::appendSupportingDeclarationRoots(ctx, generatedRoots));

        // Resolve whole-file destinations serially because duplicate names share a map.
        // Content generation and writes can then run independently.
        struct WholeFileExport
        {
            const SourceFile* file;
            fs::path          dstPath;

            bool hasModuleNamespace;
        };

        std::vector<WholeFileExport>       wholeExports;
        std::unordered_map<Utf8, fs::path> wholeFileExportNames;

        for (const SourceFile* file : compiler.files())
        {
            if (!file || !file->hasFlag(FileFlagsE::ModuleSrc))
                continue;

            const ModuleApiFileInfo fileInfo = analyzeModuleApiFile(*file, moduleNamespace.view());
            if (!fileInfo.wholeFileExported)
                continue;

            fs::path   dstPath  = (exportApiDir / file->path().filename()).lexically_normal();
            const Utf8 fileName = dstPath.filename().string();
            const auto inserted = wholeFileExportNames.emplace(fileName, file->path());
            if (!inserted.second)
            {
                const Utf8 because = std::format("duplicate exported API file name from '{}' and '{}'", inserted.first->second.string(), file->path().string());
                return FileSystem::reportInvalidFolder(ctx, dstPath, because);
            }

            wholeExports.push_back({file, std::move(dstPath), fileInfo.hasModuleNamespace});
            publishedPaths.push_back(wholeExports.back().dstPath);
        }

        // Each whole-file export has an independent destination.
        std::vector wholeExportResults(wholeExports.size(), Result::Continue);
        jobMgr.parallelForIndexed(
            ctx,
            static_cast<uint32_t>(wholeExports.size()),
            JobKind::ModuleApiExport,
            compiler.jobClientId(),
            [&](TaskContext& workerCtx, uint32_t i) {
                const WholeFileExport& we = wholeExports[i];

                wholeExportResults[i] = ModuleApiExport::validateWholeFileFunctionBodies(workerCtx, *we.file);
                if (wholeExportResults[i] != Result::Continue)
                    return;

                const Utf8 content = buildExportedModuleApiContent(workerCtx, *we.file, moduleNamespace.view(), we.hasModuleNamespace);

                wholeExportResults[i] = writeModuleApiFile(workerCtx, we.dstPath, content.view());
            });

        for (const Result r : wholeExportResults)
            if (r != Result::Continue)
                return Result::Error;

        if (!firstSourceFile)
            return finishPublication(ctx, publication, exportApiDir, publishedPaths);

        SWC_RESULT(writeGeneratedModuleImports(ctx, exportApiDir, preferredLineEnding(*firstSourceFile)));
        if (!compiler.moduleSetupImports().empty())
            publishedPaths.push_back((exportApiDir / ".swc-deps").lexically_normal());

        if (generatedRoots.empty())
            return finishPublication(ctx, publication, exportApiDir, publishedPaths);

        sortGeneratedModuleApiRoots(ctx, generatedRoots);

        const fs::path generatedDstPath  = buildGeneratedModuleApiPath(compiler, exportApiDir);
        const Utf8     generatedFileName = generatedDstPath.filename().string();
        if (const auto it = wholeFileExportNames.find(generatedFileName); it != wholeFileExportNames.end())
        {
            const Utf8 because = std::format("generated module API file name '{}' conflicts with exported file '{}'", generatedFileName.c_str(), it->second.string());
            return FileSystem::reportInvalidFolder(ctx, generatedDstPath, because);
        }

        Utf8 content;
        SWC_RESULT(buildGeneratedModuleApiSingleFileContent(ctx, generatedRoots, moduleNamespace.view(), preferredLineEnding(*firstSourceFile), content));
        if (writeModuleApiFile(ctx, generatedDstPath, content.view()) != Result::Continue)
            return Result::Error;

        publishedPaths.push_back(generatedDstPath);

        return finishPublication(ctx, publication, exportApiDir, publishedPaths);
    }
}

SWC_END_NAMESPACE();
