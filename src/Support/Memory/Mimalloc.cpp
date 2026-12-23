#if SWC_DEV_MODE
#define MI_SECURE 3
#define MI_DEBUG  3
#endif

// A transparent huge page makes the first byte touched in 2 MiB cost all of it, and each worker
// thread opens pages in many size classes. This limit makes mimalloc refuse huge pages for its
// own mappings, leaves the process setting its children inherit alone, and purges by OS page.
#define MI_UNIX_MAX_THP_PAGE_SIZE 0

// Every configuration defines NDEBUG, including DevMode, which deliberately turns mimalloc's
// internal checks back on. mimalloc warns about that combination; the pairing is the intent here.
#ifdef _MSC_VER
#pragma warning(push)
#pragma warning(disable : 5295)
#endif

// ReSharper disable once CppUnusedIncludeDirective
#include "Support/Memory/mimalloc/src/static.c" // NOLINT(bugprone-suspicious-include)

#ifdef _MSC_VER
#pragma warning(pop)
#endif
