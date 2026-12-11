#pragma once

SWC_BEGIN_NAMESPACE();

class JITMemory;

namespace Os
{
    bool addHostJitFunctionTable(JITMemory& executableMemory);
    void removeHostJitFunctionTable(JITMemory& executableMemory);
}

class JITMemory
{
public:
    JITMemory() noexcept = default;
    ~JITMemory();

    JITMemory(const JITMemory&)            = delete;
    JITMemory& operator=(const JITMemory&) = delete;
    JITMemory(JITMemory&& other) noexcept;
    JITMemory& operator=(JITMemory&& other) noexcept;

    void     reset();
    // Forget this code without unregistering its unwind table: code that cannot be stopped
    // may still run and unwind through it until the process exits.
    void     retainUntilExit() noexcept;
    uint32_t size() const { return size_; }
    bool     empty() const { return ptr_ == nullptr; }
    void*    entryPoint() const { return ptr_; }
    bool     hasUnwindInfo() const { return unwindInfoSize_ != 0; }

private:
    friend bool Os::addHostJitFunctionTable(JITMemory& executableMemory);
    friend void Os::removeHostJitFunctionTable(JITMemory& executableMemory);
    friend class JIT;
    friend class JITMemoryManager;

    void*    ptr_            = nullptr;
    uint32_t size_           = 0;
    uint32_t allocationSize_ = 0;

    uint32_t unwindInfoOffset_  = 0;
    uint32_t unwindBeginOffset_ = 0;
    uint32_t unwindInfoSize_   = 0;

    // Nearby fallback thunks for relative calls whose final target lies outside rel32 reach.
    uint32_t constantIslandOffset_ = 0;
    uint32_t constantIslandSize_   = 0;

    void* hostRuntimeFunction_ = nullptr;
};

SWC_END_NAMESPACE();
