#include "pch.h"
#include "Support/Os/Os.h"
#include "Main/ExitCodes.h"

#ifdef __linux__

SWC_BEGIN_NAMESPACE();

void Os::initialize()
{
}

void Os::panicBox(const std::string_view expr)
{
    std::println(stderr, "panic: {}", expr.empty() ? "<null>" : expr);
    // Leave without static destructors, as the Windows exit does: they join the job workers, and a
    // worker blocked on a lock the panicking thread holds would keep the process alive forever.
    std::fflush(nullptr);
    std::_Exit(static_cast<int>(ExitCode::PanicBox));
}

SWC_END_NAMESPACE();
#endif
