#include "pch.h"

#if SWC_HAS_UNITTEST

#include "Support/Core/PointerSet.h"
#include "Support/Core/RefTypes.h"
#include "Unittest/Unittest.h"

SWC_BEGIN_NAMESPACE();

// A worker keeps these tables across functions. A large table that its last fill used only a
// little of is given back on clear: what it held must be gone, and the next fill must work.
SWC_TEST_BEGIN(FlatTables_PointerSetClearAfterLargeAndSmallFills)
{
    std::vector<int> storage(4096);
    PointerSet<int>  set;
    for (int& value : storage)
        set.insert(&value);
    if (set.size() != storage.size())
        return Result::Error;

    set.clear();
    if (!set.empty() || set.contains(&storage[17]))
        return Result::Error;

    // A small fill of the large table, then the clear that gives the table back.
    set.insert(&storage[3]);
    set.insert(&storage[5]);
    set.clear();
    set.clear();
    if (!set.empty() || set.contains(&storage[3]) || set.contains(&storage[5]))
        return Result::Error;

    for (size_t i = 0; i < storage.size(); i += 2)
    {
        if (!set.insert(&storage[i]))
            return Result::Error;
    }

    for (size_t i = 0; i < storage.size(); ++i)
    {
        if (set.contains(&storage[i]) != (i % 2 == 0))
            return Result::Error;
    }

    if (set.insert(&storage[0]))
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(FlatTables_TrackedClearFlatKeyMapAfterLargeAndSmallFills)
{
    constexpr uint32_t               K_ALL_ONES = std::numeric_limits<uint32_t>::max();
    TrackedClearFlatKeyMap<uint32_t> map;
    for (uint32_t key = 0; key < 4096; ++key)
        map.getOrInsert(key) = key + 1;
    map.getOrInsert(K_ALL_ONES) = 7;
    if (map.size() != 4097)
        return Result::Error;

    // A dense clear uses the saved occupied slots instead of scanning the full table.
    map.clear();
    if (!map.empty() || map.find(12) || map.find(K_ALL_ONES))
        return Result::Error;

    map.emplace(10, 11);
    map.emplace(10, 99);
    if (!map.find(10) || *map.find(10) != 11)
        return Result::Error;

    // A small fill of the retained table gives its large allocation back on clear.
    map.clear();
    map.clear();
    if (!map.empty() || map.find(10))
        return Result::Error;

    for (uint32_t key = 0; key < 3000; key += 3)
        map.getOrInsert(key) = key * 2;
    for (uint32_t key = 0; key < 3000; ++key)
    {
        const uint32_t* value = map.find(key);
        if ((value != nullptr) != (key % 3 == 0))
            return Result::Error;
        if (value && *value != key * 2)
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(FlatTables_TrackedClearFlatKeySetRefillsAfterClear)
{
    TrackedClearFlatKeySet set;
    for (uint32_t key = 0; key < 2048; ++key)
        set.insert(key);
    if (set.size() != 2048 || set.insert(17))
        return Result::Error;

    // Clearing resets the recorded slots; a refill sees none of the earlier keys.
    set.clear();
    if (!set.empty() || set.contains(17))
        return Result::Error;

    for (uint32_t key = 1; key < 100; key += 2)
        set.insert(key);
    for (uint32_t key = 0; key < 2048; ++key)
    {
        if (set.contains(key) != (key < 100 && key % 2 == 1))
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(FlatTables_FlatKeyMapClearAfterLargeAndSmallFills)
{
    constexpr uint32_t   K_ALL_ONES = std::numeric_limits<uint32_t>::max();
    FlatKeyMap<uint32_t> map;
    for (uint32_t key = 0; key < 4096; ++key)
        map.getOrInsert(key) = key + 1;
    map.getOrInsert(K_ALL_ONES) = 7;
    if (map.size() != 4097)
        return Result::Error;

    map.clear();
    if (!map.empty() || map.find(12) || map.find(K_ALL_ONES))
        return Result::Error;

    // A small fill of the large table, then the clear that gives the table back.
    map.emplace(10, 11);
    map.emplace(10, 99);
    if (!map.find(10) || *map.find(10) != 11)
        return Result::Error;
    map.clear();
    if (!map.empty() || map.find(10))
        return Result::Error;

    for (uint32_t key = 0; key < 3000; key += 3)
        map.getOrInsert(key) = key * 2;
    for (uint32_t key = 0; key < 3000; ++key)
    {
        const uint32_t* value = map.find(key);
        if ((value != nullptr) != (key % 3 == 0))
            return Result::Error;
        if (value && *value != key * 2)
            return Result::Error;
    }

    FlatKeySet set;
    set.reserve(2000);
    for (uint32_t key = 100; key < 2100; ++key)
        set.insert(key);
    set.reserve(5000);
    for (uint32_t key = 0; key < 2200; ++key)
    {
        if (set.contains(key) != (key >= 100 && key < 2100))
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(FlatTables_RefPointerMapEraseKeepsProbesAndLiveCounts)
{
    RefPointerMap<AstNodeRef, int> map;
    std::array<int, 257>           values{};
    map.erase(AstNodeRef::invalid());
    map.erase(AstNodeRef{3});
    for (uint32_t key = 0; key < values.size(); ++key)
        map.set(AstNodeRef{key}, &values[key]);
    if (map.size() != values.size())
        return Result::Error;

    for (uint32_t key = 0; key < values.size(); key += 3)
    {
        map.erase(AstNodeRef{key});
        map.erase(AstNodeRef{key});
    }
    map.set(AstNodeRef{1000}, nullptr);
    map.erase(AstNodeRef{1000});
    map.erase(AstNodeRef{1001});
    map.erase(AstNodeRef::invalid());
    if (map.size() != 171)
        return Result::Error;

    const auto& readOnly = map;
    for (uint32_t key = 0; key < values.size(); ++key)
    {
        int* expected = key % 3 ? &values[key] : nullptr;
        if (readOnly.find(AstNodeRef{key}) != expected)
            return Result::Error;
        map.set(AstNodeRef{key}, &values[key]);
    }
    map.set(AstNodeRef{1000}, &values[0]);
    if (map.size() != values.size() + 1 || map.find(AstNodeRef{1000}) != &values[0])
        return Result::Error;

    for (uint32_t key = 0; key < values.size(); ++key)
        map.erase(AstNodeRef{key});
    map.erase(AstNodeRef{1000});
    if (map.size() || map.find(AstNodeRef{1000}) || map.find(AstNodeRef::invalid()))
        return Result::Error;
}
SWC_TEST_END()

SWC_END_NAMESPACE();

#endif
