#pragma once

#include "Compiler/Lexer/SourceView.h"
#include "Compiler/SourceFile.h"
#include "Main/CompilerInstance.h"
#include "Support/Core/Utf8.h"
#include "Support/Math/Hash.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

namespace SymbolSort
{
    // The file part of a location key, ending with the separator. A section that '#ast' or a
    // compiled string generates is appended to the dump of whichever worker produced it, so its
    // path and its place in that dump follow scheduling. Such a section is located by the code
    // that generated it, then by a digest of its own text.
    inline void appendViewLocation(Utf8& key, const CompilerInstance& compiler, const SourceView& view, const uint32_t depth = 0)
    {
        const SourceFile* file = view.file();
        if (!file || !file->hasFlag(FileFlagsE::CustomSrc) || !file->mustSkipFormat())
        {
            if (file)
                key += Utf8(file->publishedPath());
            key += "|";
            return;
        }

        const SourceCodeRef owner = view.debugSourceCodeRef();
        if (owner.isValid() && depth < 64)
        {
            appendViewLocation(key, compiler, compiler.srcView(owner.srcViewRef), depth + 1);
            key += std::format("{:010}", owner.tokRef.get());
        }

        const std::string_view text = view.stringView();
        key += std::format("|gen:{:08x}:{}|", Math::hash(text), text.size());
    }

    template<typename T>
    Utf8 locationKey(const CompilerInstance& compiler, const T& symbol)
    {
        Utf8 key;
        appendViewLocation(key, compiler, compiler.srcView(symbol.srcViewRef()));
        key += std::format("{:010}", symbol.tokRef().get());
        return key;
    }

    // Cache each source path and separator once to avoid repeated path conversion.
    // Keys match locationKey(), including the zero-padded token suffix.
    class LocationKeyCache
    {
    public:
        explicit LocationKeyCache(const CompilerInstance& compiler) :
            compiler_(&compiler)
        {
        }

        // The file part of the symbol's key. The reference stays valid while the cache lives.
        template<typename T>
        const Utf8& prefix(const T& symbol)
        {
            const SourceView& view    = compiler_->srcView(symbol.srcViewRef());
            const auto [it, inserted] = filePrefixes_.try_emplace(view.file());
            if (inserted)
                appendViewLocation(it->second, *compiler_, view);

            // Every sort clears the flag, so a cached prefix reports its separator again.
            innerSeparator_ = innerSeparator_ || it->second.find('|') + 1 != it->second.size();

            return it->second;
        }

        template<typename T>
        Utf8 key(const T& symbol)
        {
            Utf8 result = prefix(symbol);
            result += std::format("{:010}", symbol.tokRef().get());
            return result;
        }

        // True when a path holds the separator itself, so a shorter file part can be a prefix of
        // a longer one and only the whole keys order the symbols.
        bool hasInnerSeparator() const { return innerSeparator_; }
        void clearInnerSeparator() { innerSeparator_ = false; }

    private:
        const CompilerInstance*                     compiler_ = nullptr;
        std::unordered_map<const SourceFile*, Utf8> filePrefixes_;
        bool                                        innerSeparator_ = false;
    };

    template<typename T>
    struct Entry
    {
        T*   symbol = nullptr;
        Utf8 key;
    };

    template<typename T>
    struct LocationKeyFactory
    {
        const CompilerInstance* compiler = nullptr;

        Utf8 operator()(const T& symbol) const
        {
            SWC_ASSERT(compiler != nullptr);
            return locationKey(*compiler, symbol);
        }
    };

    template<typename T>
    void sortByLocation(std::vector<T*>& values, const CompilerInstance& compiler, LocationKeyCache& keys);

    template<typename T, typename MAKE_KEY>
    void sortAndUnique(std::vector<T*>& values, const MAKE_KEY& makeKey)
    {
        values.erase(std::remove(values.begin(), values.end(), nullptr), values.end());
        if (values.size() < 2)
            return;

        std::vector<Entry<T>> entries;
        entries.reserve(values.size());
        for (T* symbol : values)
        {
            SWC_ASSERT(symbol != nullptr);
            entries.push_back({.symbol = symbol, .key = makeKey(*symbol)});
        }

        std::ranges::stable_sort(entries, {}, &Entry<T>::key);

        values.clear();
        values.reserve(entries.size());

        T* previous = nullptr;
        for (const auto& entry : entries)
        {
            if (entry.symbol == previous)
                continue;

            values.push_back(entry.symbol);
            previous = entry.symbol;
        }
    }

    template<typename T>
    void sortAndUniqueByLocation(std::vector<T*>& values, const CompilerInstance& compiler, LocationKeyCache& keys)
    {
        values.erase(std::remove(values.begin(), values.end(), nullptr), values.end());
        sortByLocation(values, compiler, keys);
        values.erase(std::unique(values.begin(), values.end()), values.end());
    }

    // Sort an already unique, non-null list in stable source location order.
    // Native dependency rounds maintain membership separately, so no cleanup is needed.
    template<typename T>
    void sortByLocation(std::vector<T*>& values, const CompilerInstance& compiler, LocationKeyCache& keys)
    {
        if (values.size() < 2)
            return;

        const SourceFile* file     = compiler.srcView(values.front()->srcViewRef()).file();
        const bool        sameFile = std::all_of(values.begin() + 1, values.end(), [&](const T* symbol) {
            return compiler.srcView(symbol->srcViewRef()).file() == file;
        });
        if (sameFile)
        {
            // Equal path prefixes leave only the ten-digit, zero-padded uint32 token.
            // Numeric order is identical, including the invalid token's UINT32_MAX value.
            std::ranges::stable_sort(values, {}, [](const T* symbol) { return symbol->tokRef().get(); });
            return;
        }

        // When paths contain no separator, comparing cached file prefixes and
        // token numbers preserves the full-key order without constructing keys.
        struct Located
        {
            T*          symbol = nullptr;
            const Utf8* prefix = nullptr;
            uint32_t    tokRef = 0;
        };

        keys.clearInnerSeparator();
        std::vector<Located> located;
        located.reserve(values.size());
        for (T* symbol : values)
            located.push_back({.symbol = symbol, .prefix = &keys.prefix(*symbol), .tokRef = symbol->tokRef().get()});

        if (keys.hasInnerSeparator())
        {
            std::vector<Entry<T>> entries;
            entries.reserve(values.size());
            for (T* symbol : values)
                entries.push_back({.symbol = symbol, .key = keys.key(*symbol)});

            std::ranges::stable_sort(entries, {}, &Entry<T>::key);

            values.clear();
            for (const auto& entry : entries)
                values.push_back(entry.symbol);

            return;
        }

        std::ranges::stable_sort(located, [](const Located& lhs, const Located& rhs) {
            if (lhs.prefix != rhs.prefix)
            {
                const int order = lhs.prefix->compare(*rhs.prefix);
                if (order)
                    return order < 0;
            }

            return lhs.tokRef < rhs.tokRef;
        });

        values.clear();
        for (const Located& entry : located)
            values.push_back(entry.symbol);
    }

    template<typename T>
    void sortAndUniqueByLocation(std::vector<T*>& values, const CompilerInstance& compiler)
    {
        LocationKeyCache keys(compiler);
        sortAndUniqueByLocation(values, compiler, keys);
    }
}

SWC_END_NAMESPACE();
