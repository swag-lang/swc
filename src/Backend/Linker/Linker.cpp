#include "pch.h"
#include "Backend/Linker/Linker.h"
#include "Backend/Linker/ImageWriter.PE.h"
#include "Backend/Linker/ImageWriter.h"
#include "Backend/Linker/Linker.ELF.h"
#include "Backend/Linker/Linker.PE.h"
#include "Backend/Native/NativeBackendBuilder.h"
#include "Backend/Native/NativeObjectFormat.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Main/Command/CommandLine.h"
#include "Main/CompilerInstance.h"
#include "Main/FileSystem.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    // Writes the produced bytes through the shared FileSystem helper, recording a ready-to-report
    // diagnostic on the job if the write fails (finishLink reports it on the foreground thread).
    bool writeJobArtifact(LinkJob& job, const fs::path& path, const ByteArray& bytes, FileSystem::FileReplacement replacement = FileSystem::FileReplacement::Ordinary)
    {
        FileSystem::IoErrorInfo ioError;
        if (FileSystem::writeBinaryFileAtomic(path, bytes.data(), bytes.size(), ioError, replacement) != Result::Continue)
        {
            job.error = Diagnostic::get(DiagnosticId::cmd_err_link_artifact_write_failed);
            job.error.addArgument(Diagnostic::ARG_PATH, Utf8(path));

            // Windows locks a running image, so the usual cause here is a previous run of this
            // very artifact still alive; naming the process is what makes the failure actionable.
            job.error.addArgument(Diagnostic::ARG_BECAUSE, FileSystem::appendFileUsers(FileSystem::describeIoFailure(ioError), path));
            return false;
        }

        return true;
    }

    void publishIncrementalCache(LinkJob& job)
    {
        if (job.incrementalObjects.empty() && job.incrementalCacheFiles.empty())
            return;

        const auto publish = [](std::vector<LinkJob::IncrementalObject>& objects, FileSystem::FileReplacement replacement) {
            for (LinkJob::IncrementalObject& object : objects)
            {
                std::error_code ec;
                fs::create_directories(object.path.parent_path(), ec);
                if (ec)
                    return false;

                FileSystem::IoErrorInfo ioError;
                if (FileSystem::writeBinaryFileAtomic(object.path, object.bytes.data(), object.bytes.size(), ioError, replacement) != Result::Continue)
                    return false;
            }

            return true;
        };

        // Cached function archives can still be mapped by another linker.
        if (!publish(job.incrementalObjects, FileSystem::FileReplacement::Ordinary) || !publish(job.incrementalCacheFiles, FileSystem::FileReplacement::Mapped))
            return;

        job.incrementalCachePublished = true;
        for (LinkJob::IncrementalObject& object : job.incrementalObjects)
            object.bytes.clear();
        for (LinkJob::IncrementalObject& object : job.incrementalCacheFiles)
            object.bytes.clear();
    }

    // Build and publish the artifact, leaving a diagnostic in job.error on failure.
    // executePreparedLink records the outcome in job.ok.
    bool runInternalLink(LinkJob& job, ImageWriter& writer)
    {
        ByteArray bytes;
        ByteArray pdbBytes;
        switch (job.output)
        {
            case LinkJob::Output::Executable:
            case LinkJob::Output::SharedLibrary:
                if (!writer.writeImage(bytes, pdbBytes, job.error, job.image, job.debugInfo, job.pdbPath))
                    return false;
                break;

            case LinkJob::Output::StaticLibrary:
                if (!writer.buildStaticArchive(bytes, job.error, job.archiveMembers))
                    return false;
                break;
        }

        const auto replacement = job.output == LinkJob::Output::StaticLibrary ? FileSystem::FileReplacement::Mapped : FileSystem::FileReplacement::Ordinary;
        if (!writeJobArtifact(job, job.outputPath, bytes, replacement))
            return false;

        // Replace the PDB when generated; otherwise remove debug data from an earlier build.
        if (!pdbBytes.empty() && !writeJobArtifact(job, job.pdbPath, pdbBytes))
            return false;

        if (pdbBytes.empty())
        {
            fs::path stalePdbPath = job.pdbPath;
            if (stalePdbPath.empty() && !job.outputPath.empty())
            {
                stalePdbPath = job.outputPath;
                stalePdbPath.replace_extension(".pdb");
            }

            if (!stalePdbPath.empty())
            {
                std::error_code ec;
                fs::remove(stalePdbPath, ec);
                if (ec)
                {
                    job.error = Diagnostic::get(DiagnosticId::cmd_err_link_artifact_write_failed);
                    job.error.addArgument(Diagnostic::ARG_PATH, Utf8(stalePdbPath));
                    job.error.addArgument(Diagnostic::ARG_BECAUSE, FileSystem::appendFileUsers(FileSystem::normalizeSystemMessage(ec), stalePdbPath));
                    return false;
                }
            }
        }

        // A shared library also produces an import library next to it so dependents can link by name.
        if (job.output == LinkJob::Output::SharedLibrary)
        {
            std::vector<Utf8> exportNames;
            exportNames.reserve(job.image.exports.size());
            for (const LinkExport& exported : job.image.exports)
                exportNames.push_back(exported.name);

            ByteArray libBytes;
            if (!writer.buildImportLibrary(libBytes, job.error, Utf8(job.outputPath.filename()).view(), exportNames))
                return false;

            const fs::path libPath = fs::path(job.outputPath).replace_extension(".lib");
            if (!writeJobArtifact(job, libPath, libBytes, FileSystem::FileReplacement::Mapped))
                return false;
        }

        // Publish the same code as a static archive in its own directory, separate
        // from the DLL's import library with the same file name.
        if (!job.staticLibraryPath.empty())
        {
            ByteArray archiveBytes;
            if (!writer.buildStaticArchive(archiveBytes, job.error, job.staticLibraryMembers))
                return false;

            if (!writeJobArtifact(job, job.staticLibraryPath, archiveBytes, FileSystem::FileReplacement::Mapped))
                return false;
        }

        publishIncrementalCache(job);

        return true;
    }

    bool nativeLinkError(LinkJob& job, std::string_view reason)
    {
        job.error = Diagnostic::get(DiagnosticId::cmd_err_link_external_failed);
        job.error.addArgument(Diagnostic::ARG_PATH, Utf8(job.outputPath));
        job.error.addArgument(Diagnostic::ARG_BECAUSE, Utf8(reason));
        return false;
    }

    struct NativeLinkDirectory
    {
        fs::path path;

        ~NativeLinkDirectory()
        {
            std::error_code ec;
            fs::remove_all(path, ec);
        }
    };

    bool runNativeLink(LinkJob& job)
    {
        const bool                  windows  = job.targetOs == Runtime::TargetOs::Windows;
        static std::atomic_uint64_t sequence = 0;
        std::error_code             ec;
        const auto                  outputDir = fs::absolute(job.outputPath, ec).parent_path();
        if (ec)
            return nativeLinkError(job, FileSystem::normalizeSystemMessage(ec));

        // Stage each link on the destination volume so publication is an atomic rename.
        const auto dir = outputDir / std::format(".swc-link-{}.{}", Os::currentProcessId(), sequence.fetch_add(1, std::memory_order_relaxed));
        if (!fs::create_directory(dir, ec))
            return nativeLinkError(job, ec ? FileSystem::normalizeSystemMessage(ec) : Utf8("the native link staging directory already exists"));
        const NativeLinkDirectory staging{dir};

        const auto        executable = dir / job.outputPath.filename();
        const auto        pdb        = dir / job.pdbPath.filename();
        std::vector<Utf8> args;
        if (windows)
        {
            args = {"/NOLOGO", "/INCREMENTAL:NO", "/MANIFEST:NO", "/STACK:8388608", std::format("/OUT:{}", Utf8(executable))};
            args.emplace_back(job.nativeDynamicRuntime ? "/DEFAULTLIB:msvcrt" : "/DEFAULTLIB:libcmt");
            args.emplace_back(job.image.win32.subsystem == LinkWin32Subsystem::Windows ? "/SUBSYSTEM:WINDOWS" : "/SUBSYSTEM:CONSOLE");
            args.emplace_back("/ENTRY:mainCRTStartup");
            if (!job.pdbPath.empty())
            {
                args.emplace_back("/DEBUG");
                args.emplace_back(std::format("/PDB:{}", Utf8(pdb)));
                args.emplace_back(std::format("/PDBALTPATH:{}", Utf8(job.pdbPath.filename())));
            }
            for (const fs::path& path : job.nativeLibraryDirs)
                args.emplace_back(std::format("/LIBPATH:{}", Utf8(path)));
            if (!job.nativeWindowsResources.empty())
            {
                const auto resources = dir / "application.res";
                if (!writeJobArtifact(job, resources, job.nativeWindowsResources))
                    return false;
                args.emplace_back(resources);
            }
        }
        else
        {
            args = {"-no-pie", "-o", Utf8(executable)};
            for (const fs::path& path : job.elfSearchDirs)
                args.emplace_back(std::format("-L{}", Utf8(path)));
        }

        for (size_t i = 0; i < job.archiveMembers.size(); ++i)
        {
            const auto path = dir / std::format("object-{}{}", i, windows ? ".obj" : ".o");
            if (!writeJobArtifact(job, path, job.archiveMembers[i].bytes))
                return false;
            args.emplace_back(path);
        }

        if (windows)
        {
            for (const Utf8& library : job.nativeLibraryNames)
            {
                // The integrated Win32 link uses the UCRT import archive. For a static CRT
                // the same direct C symbols come from libucrt through libcmt instead.
                if (!job.nativeDynamicRuntime && (library == "ucrt.lib" || library == "msvcrt.lib"))
                    continue;
                args.push_back(library);
            }
        }
        else
        {
            args.emplace_back("-Wl,--start-group");
            for (const fs::path& library : job.elfLibraries)
            {
                if (library.has_parent_path())
                    args.emplace_back(library);
                else
                    args.emplace_back(std::format("{}{}", library.has_extension() ? "-l:" : "-l", Utf8(library)));
            }
        }
        if (!job.nativeLinkResponse.empty())
            args.emplace_back(std::format("@{}", Utf8(job.nativeLinkResponse)));
        if (!windows)
            args.emplace_back("-Wl,--end-group");

        uint32_t                    exitCode = 0;
        std::string                 output;
        const Os::ProcessRunOptions options{.capturedOutput = &output, .forwardOutput = false};
        const auto                  result = Os::runProcess(exitCode, job.nativeLinker, args, dir, &options);
        if (result == Os::ProcessRunResult::StartFailed)
            return nativeLinkError(job, std::format("cannot start linker '{}'", Utf8(job.nativeLinker)));
        if (result != Os::ProcessRunResult::Ok)
            return nativeLinkError(job, std::format("cannot read the exit status of linker '{}'", Utf8(job.nativeLinker)));
        if (exitCode != 0)
            return nativeLinkError(job, output.empty() ? std::format("{} exited with code {}", Utf8(job.nativeLinker), exitCode) : output);

        FileSystem::IoErrorInfo error;
        if (!job.pdbPath.empty() && FileSystem::renameOverFile(pdb, job.pdbPath, error) != Result::Continue)
            return nativeLinkError(job, FileSystem::describeIoFailure(error));
        if (FileSystem::renameOverFile(executable, job.outputPath, error) != Result::Continue)
            return nativeLinkError(job, FileSystem::describeIoFailure(error));

        return true;
    }

    // The prepared job owns all state, including target selection, so a detached
    // background thread can write the artifact without touching the builder.
    void executePreparedLink(LinkJob& job)
    {
        if (!job.nativeLinker.empty())
        {
            job.ok = runNativeLink(job);
            return;
        }

        if (job.targetOs == Runtime::TargetOs::Linux)
        {
            ELFLinker::execute(job);
            if (job.ok)
                publishIncrementalCache(job);
            return;
        }
        const std::unique_ptr<ImageWriter> writer = ImageWriter::create(job.targetOs);
        SWC_ASSERT(writer != nullptr);
        job.ok = runInternalLink(job, *writer);
    }
}

std::unique_ptr<ImageWriter> ImageWriter::create(const Runtime::TargetOs targetOs)
{
    const auto format = getNativeObjFormat(targetOs);
    SWC_ASSERT(format.has_value());

    switch (*format)
    {
        case NativeObjectFormat::LinuxElf:
            return nullptr; // Linux final-image linking is handled separately from PE serialization.
        case NativeObjectFormat::WindowsCoff:
            return std::make_unique<PEWriter>();
    }

    SWC_UNREACHABLE();
}

Linker::Linker(NativeBackendBuilder& builder) :
    builder_(&builder)
{
}

Result Linker::prepareNativeLinker(LinkJob& job) const
{
    const auto& compiler   = builder_->compiler();
    const auto* linker     = compiler.findCompilerTag("Swag.NativeLinker");
    const auto* response   = compiler.findCompilerTag("Swag.NativeLinkResponse");
    const auto& constants  = builder_->ctx().cstMgr();
    const auto& executable = constants.get(linker->cstRef);
    if (!executable.isString() || executable.getString().empty() || compiler.cmdLine().targetOs != hostTargetOs())
        return builder_->reportError(DiagnosticId::cmd_err_link_external_failed, Diagnostic::ARG_PATH, Utf8(job.outputPath), Diagnostic::ARG_BECAUSE, "Swag.NativeLinker needs a linker path for the host target");

    job.nativeLinker         = fs::absolute(fs::path(Utf8(executable.getString()).c_str()));
    job.nativeDynamicRuntime = compiler.findCompilerTag("Swag.NativeDynamicRuntime") != nullptr;
    if (response)
    {
        const auto& value = constants.get(response->cstRef);
        if (!value.isString() || value.getString().empty())
            return builder_->reportError(DiagnosticId::cmd_err_link_external_failed, Diagnostic::ARG_PATH, Utf8(job.outputPath), Diagnostic::ARG_BECAUSE, "Swag.NativeLinkResponse needs a response file path");
        job.nativeLinkResponse = fs::absolute(fs::path(Utf8(value.getString()).c_str()));
    }
    return Result::Continue;
}

std::unique_ptr<Linker> Linker::create(NativeBackendBuilder& builder)
{
    switch (builder.ctx().cmdLine().targetOs)
    {
        case Runtime::TargetOs::Linux:
            return std::make_unique<ELFLinker>(builder);
        case Runtime::TargetOs::Windows:
            return std::make_unique<PELinker>(builder);
    }

    SWC_UNREACHABLE();
}

Os::WindowsToolchainDiscoveryResult Linker::queryToolchainPaths(const NativeBackendBuilder& builder, Os::WindowsToolchainPaths& outToolchain)
{
    switch (builder.ctx().cmdLine().targetOs)
    {
        case Runtime::TargetOs::Windows:
            outToolchain = {};
            return Os::discoverWindowsToolchainPaths(outToolchain);
        default:
            SWC_UNREACHABLE();
    }
}

Result Linker::link()
{
    LinkJob job;
    SWC_RESULT(prepareLink(job));
    executeLink(job);
    return finishLink(job);
}

void Linker::executeLink(LinkJob& job)
{
    job.executed = true;
    executePreparedLink(job);
}

Result Linker::finishLink(const LinkJob& job) const
{
    SWC_ASSERT(builder_ != nullptr);
    SWC_ASSERT(job.executed);

    if (!job.ok)
        return builder_->reportError(job.error);
    if (!fs::exists(builder_->artifactPath))
        return builder_->reportError(DiagnosticId::cmd_err_native_artifact_missing, Diagnostic::ARG_PATH, Utf8(builder_->artifactPath));

    SWC_RESULT(builder_->publishExecutableDependencies());
    return Result::Continue;
}

SWC_END_NAMESPACE();
