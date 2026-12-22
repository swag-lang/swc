#pragma once

SWC_BEGIN_NAMESPACE();

// The slot of the running thread in the tables that keep one entry per thread. The job manager
// numbers its workers and its setup thread; any other thread reads zero.
class ThreadIndex
{
public:
    static size_t current() noexcept { return current_; }

private:
    friend class JobManager;

    static thread_local size_t current_;
};

SWC_END_NAMESPACE();
