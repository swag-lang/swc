#pragma once

SWC_BEGIN_NAMESPACE();

#if SWC_HAS_RACE_CONDITION
struct RaceCondition
{
    struct Instance
    {
        mutable std::mutex mu;
        std::thread::id    writer{};
        int                writeDepth = 0;
        int                readers    = 0;
    };

    enum class Mode
    {
        Read,
        Write
    };

    RaceCondition(Instance* inst, Mode mode);
    ~RaceCondition();

    RaceCondition(const RaceCondition&)            = delete;
    RaceCondition& operator=(const RaceCondition&) = delete;

private:
    Instance* inst_;
    Mode      mode_;
};

#define SWC_RACE_CONDITION_WRITE(__x)    RaceCondition _swc_rcg_write(&__x, RaceCondition::Mode::Write)
#define SWC_RACE_CONDITION_READ(__x)     RaceCondition _swc_rcg_read(&__x, RaceCondition::Mode::Read)
#define SWC_RACE_CONDITION_INSTANCE(__x) mutable RaceCondition::Instance __x
#else
#define SWC_RACE_CONDITION_WRITE(__x)    ((void) 0)
#define SWC_RACE_CONDITION_READ(__x)     ((void) 0)
#define SWC_RACE_CONDITION_INSTANCE(__x) using __dummy##__x = int
#endif

SWC_END_NAMESPACE();
