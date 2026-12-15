#pragma once
#include "Support/Os/Os.h"

SWC_BEGIN_NAMESPACE();

// Where the compiler writes what it did not receive: the artifacts of a build, and the caches it
// keeps between runs. A build fills these directories and `swc clean` empties them, so both read
// the layout from here rather than each spelling the names again.
//
// A dependency exists in more than one place, and each copy answers a question the others cannot:
//
//   `<ws>/.output/<module>/...`   what building that module produced, and what other modules in
//                                 the same workspace consume. This is the original, and the only
//                                 one anything is ever built from.
//   `<cache>/dep/<hash>/<module>/...` the immutable copy the compiler consumes for an external
//                                 dependency. Its content identity lets workspaces share identical
//                                 modules, and a new build publishes a new entry rather than
//                                 replacing a library held open by compile-time execution.
//   beside the executable         the copy that lets the program run with nothing else present.
//                                 A module asks for it with `publishDependencies`, because
//                                 whether a program has to stand on its own is a fact about the
//                                 program and not about the command that happened to build it.
//
// So: `.output` is written and consumed inside a workspace, the global dependency cache holds
// immutable external dependencies, and a published copy is what ships.
namespace WorkspaceLayout
{
    // A module directory holds its setup file, the sources it ships and the sources that only
    // test it, side by side:
    //
    //   `<module>/module.swg`   the setup file.
    //   `<module>/src`          the implementation. Every source below it is compiled by every
    //                           command, and nothing else belongs there.
    //   `<module>/tests`        the test cases and their helpers. They join the module's own
    //                           compilation, so they see what the module keeps private, but only
    //                           for the commands that read tests (`commandReadsModuleTests`).
    //   `<module>/tests/fixtures`, `<module>/tests/goldens`
    //                           the data those cases read and compare against. Never compiled,
    //                           so a Swag source can be a fixture like any other file.
    inline fs::path moduleSourceDirectory(const fs::path& moduleDir)
    {
        return (moduleDir / "src").lexically_normal();
    }

    inline fs::path moduleTestDirectory(const fs::path& moduleDir)
    {
        return (moduleDir / "tests").lexically_normal();
    }

    inline constexpr std::string_view MODULE_TEST_DATA_DIRECTORIES[] = {"fixtures", "goldens"};

    // Whether 'folder' is the test root of a module: a `tests` folder beside a `module.swg`.
    inline bool isModuleTestDirectory(const fs::path& folder)
    {
        fs::path normalized = folder.lexically_normal();
        if (normalized.filename().empty())
            normalized = normalized.parent_path();
        if (normalized.filename() != "tests")
            return false;

        std::error_code ec;
        return fs::is_regular_file(normalized.parent_path() / "module.swg", ec);
    }

    // Whether a folder directly below a module's test root holds test data rather than sources.
    inline bool isModuleTestDataDirectoryName(const fs::path& name)
    {
        for (const std::string_view dataDir : MODULE_TEST_DATA_DIRECTORIES)
        {
            if (name == dataDir)
                return true;
        }

        return false;
    }

    // Artifacts a workspace build publishes, and the intermediate files it does not.
    inline fs::path workspaceOutputDirectory(const fs::path& workspacePath)
    {
        return (workspacePath / ".output").lexically_normal();
    }

    inline fs::path workspaceWorkDirectory(const fs::path& workspacePath)
    {
        return (workspacePath / ".tmp").lexically_normal();
    }

    // Root of compiler-owned caches outside a workspace. Linux uses a verified private directory
    // for the current user; other hosts keep it under the system temporary directory. Only the
    // subdirectories below this root are removed wholesale.
    inline fs::path cacheRoot()
    {
#ifdef __linux__
        return Os::compilerCacheRoot();
#else
        return (Os::getTemporaryPath() / "swag").lexically_normal();
#endif
    }

    // One directory per build of a dependency, holding a copy of it. An entry is named after the
    // bytes it holds, so every script that imports the same build shares it and none of them can
    // observe it being filled.
    inline fs::path dependencyCacheRoot()
    {
        return (cacheRoot() / "dep").lexically_normal();
    }

    inline fs::path machineCacheRoot()
    {
        return (cacheRoot() / "machine").lexically_normal();
    }

    // Where an entry is assembled before it is renamed into place, which is the moment it starts
    // to exist for everyone else.
    inline fs::path dependencyCacheStagingRoot()
    {
        return (dependencyCacheRoot() / ".staging").lexically_normal();
    }

    // Written when an entry is published and re-dated every time one is used, so a cache can be
    // trimmed by what nothing has needed for a while. Its presence is also what tells a trim that
    // the directory is an entry rather than something else a user left here.
    inline constexpr std::string_view DEPENDENCY_CACHE_USED_MARKER = ".swc-used";

    inline fs::path dependencyCacheUsedMarkerPath(const fs::path& entryDir)
    {
        return (entryDir / fs::path(std::string(DEPENDENCY_CACHE_USED_MARKER))).lexically_normal();
    }

    // Calls 'visit' with every entry whose marker is at least 'days' old. Returns false when the
    // scan of the cache root failed partway, after the entries it had already reached.
    template<typename F>
    bool visitUnusedDependencyCacheEntries(const uint32_t days, F&& visit)
    {
        const auto      maxAge = std::chrono::seconds(86400ULL * days);
        const auto      now    = fs::file_time_type::clock::now();
        std::error_code ec;
        for (fs::directory_iterator it(dependencyCacheRoot(), fs::directory_options::skip_permission_denied, ec), end; it != end; it.increment(ec))
        {
            if (ec)
                return false;

            ec.clear();
            if (!it->is_directory(ec) || ec)
                continue;

            ec.clear();
            const auto usedTime = fs::last_write_time(dependencyCacheUsedMarkerPath(it->path()), ec);
            if (ec || std::chrono::duration_cast<std::chrono::seconds>(now - usedTime) < maxAge)
                continue;

            visit(it->path());
        }

        return true;
    }

    // Where compilers before 0.0.2 mirrored a script's dependencies: one directory per set of
    // imports, each with its own copy of every one of them. Nothing fills it any more, and it is
    // named here so that `swc clean --cache` can still give back the disk it holds.
    inline fs::path legacyScriptCacheRoot()
    {
        return (cacheRoot() / "scripts").lexically_normal();
    }
}

SWC_END_NAMESPACE();
