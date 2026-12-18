#pragma once
#include "Backend/Linker/LinkDebugInfo.CodeView.h"
#include "Backend/Linker/LinkImage.h"
#include "Backend/RuntimeBase.h"
#include "Support/Report/Diagnostic.h"

SWC_BEGIN_NAMESPACE();

// A fully self-contained description of one integrated link.
//
// prepareLink() fills the inputs from compiler state on the foreground thread; executeLink() turns
// them into the final artifact, touching no compiler/logger/diagnostic state so it can run on a
// background thread overlapped with other module work; finishLink() reports the result and validates
// the artifact back on the foreground thread.
struct LinkJob
{
    struct IncrementalObject
    {
        fs::path  path;
        ByteArray bytes;
    };

    enum class Output : uint8_t
    {
        Executable,
        SharedLibrary,
        StaticLibrary,
    };

    // Inputs filled by prepareLink.
    Output            output   = Output::Executable;
    Runtime::TargetOs targetOs = Runtime::TargetOs::Windows; // selects the artifact writer
    fs::path          outputPath;
    fs::path          pdbPath; // debug-info sidecar; empty when debug info is disabled
    fs::path          buildDir;

    LinkImage                      image;                     // Executable / SharedLibrary
    std::vector<LinkArchiveMember> archiveMembers;            // Static libraries, or prepared ELF link objects
    std::vector<fs::path>          elfLibraries;              // Ordered static/shared ELF library inputs
    std::vector<fs::path>          elfSearchDirs;             // Module dependency and foreign-library search
    Utf8                           elfRuntimeHook;            // Scoped definition exported by a shared module
    bool                           elfStripSymbols   = false; // Omit non-loaded static symbols; dynamic symbols stay available.
    bool                           elfRuntimeSymbols = true;  // Emit the non-loaded .swagdbg runtime trace table.
    LinkDebugInfo                  debugInfo;                 // self-contained debug records lowered by prepareLink

    fs::path              nativeLinker;
    fs::path              nativeLinkResponse;
    std::vector<fs::path> nativeLibraryDirs;
    std::vector<Utf8>     nativeLibraryNames;
    ByteArray             nativeWindowsResources;
    bool                  nativeDynamicRuntime = false;

    // The archive a shared library publishes beside its DLL, holding the very same code one
    // function per member so an executable links only what it reaches. Empty path when the build
    // publishes the image alone.
    fs::path                       staticLibraryPath;
    std::vector<LinkArchiveMember> staticLibraryMembers;

    // Best-effort persistent inputs for a later incremental relink. They are published only after
    // the primary artifact succeeds, and never make an otherwise successful build fail.
    std::vector<IncrementalObject> incrementalObjects;
    std::vector<IncrementalObject> incrementalCacheFiles;
    std::vector<Utf8>              incrementalLibraries;
    bool                           incrementalCachePublished = false;

    // Outputs filled by executeLink. On failure, error carries a ready-to-report diagnostic built off
    // the foreground thread (Diagnostic::get/addArgument touch no compiler/logger state); finishLink
    // reports it back on the foreground thread.
    bool       executed = false;
    bool       ok       = false;
    Diagnostic error;
};

SWC_END_NAMESPACE();
