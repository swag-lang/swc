#pragma once
#include "Support/Core/Result.h"
#include "Support/Core/Utf8.h"

#include "Backend/Debug/SymbolTable.h"
#include "Backend/Linker/Linker.h"

SWC_BEGIN_NAMESPACE();

class Archive;
struct CoffObject;

// Integrated Windows PE linker. Lowers the native backend state directly into a LinkImage, resolves
// the remaining undefined symbols against dependency and system import/static libraries (pulling
// static members and turning DLL imports into an import table), and hands the image to the PE writer
// without invoking an out-of-process toolchain.
class PELinker final : public Linker
{
public:
    explicit PELinker(NativeBackendBuilder& builder);

    Result prepareLink(LinkJob& outJob) override;
    Result tryPrepareIncrementalLink(bool& outPrepared, LinkJob& outJob, std::span<const fs::path> objectPaths, std::span<const Utf8> libraryNames) override;

    // Fold compiler-owned immutable allocations after archive extraction. Keep object indices
    // stable for function candidates; discarded objects become empty and aliases name survivors.
    // Names already in 'outAliases' are followed to their survivor.
    static void foldReadOnlyData(std::vector<CoffObject>& objects, std::unordered_map<Utf8, Utf8>& outAliases);

#if SWC_HAS_UNITTEST
    static void   foldIdenticalContentForTest(std::vector<CoffObject>& objects, std::unordered_map<Utf8, Utf8>& outAliases, const LinkImage& image);
    static void   reduceArchiveContentForTest(std::vector<CoffObject>& objects, std::unordered_map<Utf8, Utf8>& outAliases, const LinkImage& image, size_t ownObjectCount = 0);
    static Result buildOwnContentForTest(NativeBackendBuilder& builder, LinkImage& image, std::vector<CoffObject>& outOwnObjects);
#endif

private:
    Result buildImage(LinkImage& image, LinkDebugInfo& debugInfo) const;
    Result buildNativeImage(LinkImage& image, std::vector<CoffObject>& outOwnObjects) const;
    Result prepareImageLink(LinkJob& outJob, LinkJob::Output output) const;
    Result prepareImageLinkParallel(LinkJob& outJob) const;
    Result prepareStaticLibraryLink(LinkJob& outJob) const;
    Result prepareStaticLibrarySideArchive(LinkJob& outJob) const;
    Result prepareIncrementalObjects(LinkJob& outJob) const;
    Result prepareIncrementalFunctionCache(LinkJob& outJob) const;
    Result appendIncrementalFunctionArchive(std::vector<Archive>& outArchives) const;
    Result collectArchiveMembers(std::vector<LinkArchiveMember>& outMembers) const;
    Result loadArchives(std::vector<Archive>& outArchives) const;
    void   collectLibrarySearch(std::set<Utf8>& outLibNames, std::vector<fs::path>& outDirs) const;
    Result resolveSymbols(LinkImage& image, LinkDebugInfo& debugInfo, std::vector<SymbolTable::Entry>& ioSymbols, std::vector<Archive>& archives, std::vector<CoffObject>&& ownObjects) const;
    void   collectExports(LinkImage& image) const;
    Result collectWin32ApplicationConfig(LinkWin32ApplicationConfig& outConfig) const;
    void   finishImage(LinkImage& image, LinkWin32ApplicationConfig&& win32Config) const;
    void   collectDebugInfo(LinkJob& outJob) const;
    bool   canPrepareLinkInParallel() const;
    bool   shouldCollectDebugInfo() const;
};

SWC_END_NAMESPACE();
