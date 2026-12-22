#include "pch.h"
#include "Main/Command/Command.h"
#include "Main/Command/CommandLine.h"
#include "Main/Command/CommandPrint.h"
#include "Main/FileSystem.h"
#include "Main/TaskContext.h"
#include "Support/Core/Utf8Helper.h"
#include "Support/Math/Sha256.h"
#include "Support/Report/DiagnosticTypes.h"
#include "Support/Report/Logger.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    // One 'edit' record of the compiler output: replace the bytes [begin, end) of a file whose
    // digest was the one printed, so a file changed since then is recognized and left alone.
    struct FixEdit
    {
        fs::path path;
        size_t   begin = 0;
        size_t   end   = 0;
        Utf8     digest;
        Utf8     text;
    };

    struct FixFile
    {
        fs::path             path;
        std::vector<FixEdit> edits;
    };

    constexpr std::string_view K_EDIT_MARK  = ": edit: replace bytes ";
    constexpr std::string_view K_EDIT_TEXT  = " with '";
    constexpr size_t           K_DIGEST_LEN = 16;

    bool parseNumber(std::string_view& view, size_t& outValue)
    {
        size_t count = 0;
        outValue     = 0;
        while (count < view.size() && view[count] >= '0' && view[count] <= '9')
        {
            outValue = outValue * 10 + static_cast<size_t>(view[count] - '0');
            count++;
        }

        view.remove_prefix(count);
        return count != 0;
    }

    // A location is '<path>:<line>:<column>-<end>'; the path may hold ':' itself (a drive letter).
    std::string_view stripLocationSuffix(std::string_view location)
    {
        for (int part = 0; part < 2; part++)
        {
            const size_t colon = location.rfind(':');
            if (colon == std::string_view::npos)
                return location;
            const std::string_view tail = location.substr(colon + 1);
            if (tail.empty() || tail.find_first_not_of("0123456789-") != std::string_view::npos)
                return location;
            location = location.substr(0, colon);
        }

        return location;
    }

    bool parseEditLine(std::string_view line, FixEdit& outEdit)
    {
        const size_t mark = line.find(K_EDIT_MARK);
        if (mark == std::string_view::npos)
            return false;

        const std::string_view location = stripLocationSuffix(line.substr(0, mark));
        std::string_view       rest     = line.substr(mark + K_EDIT_MARK.size());
        if (location.empty() || !parseNumber(rest, outEdit.begin) || !rest.starts_with("-"))
            return false;

        rest.remove_prefix(1);
        if (!parseNumber(rest, outEdit.end) || !rest.starts_with(" of source "))
            return false;

        rest.remove_prefix(11);
        if (rest.size() < K_DIGEST_LEN || !rest.substr(K_DIGEST_LEN).starts_with(K_EDIT_TEXT))
            return false;

        outEdit.digest = Utf8(rest.substr(0, K_DIGEST_LEN));
        rest.remove_prefix(K_DIGEST_LEN + K_EDIT_TEXT.size());
        if (!rest.ends_with("'"))
            return false;

        // The compiler escapes bytes outside printable ASCII; such a replacement is not applied.
        rest.remove_suffix(1);
        if (rest.find("\\x") != std::string_view::npos)
            return false;

        outEdit.text = Utf8(rest);
        outEdit.path = fs::path(std::u8string(location.begin(), location.end()));
        return outEdit.begin <= outEdit.end;
    }

    Utf8 digestPrefix(const std::vector<char>& data)
    {
        const auto digest = sha256(std::as_bytes(std::span{data.data(), data.size()}));
        Utf8       text;
        for (size_t i = 0; i < K_DIGEST_LEN / 2; i++)
            text += std::format("{:02x}", digest[i]);
        return text;
    }

    FixFile& fileFor(std::vector<FixFile>& files, const fs::path& path)
    {
        for (FixFile& file : files)
        {
            if (FileSystem::pathEquals(file.path, path))
                return file;
        }

        files.emplace_back();
        files.back().path = path;
        return files.back();
    }

    // Applies one file's edits from the end backwards so earlier offsets stay valid. Returns false
    // and sets 'because' when the file is not the one the edits were measured on.
    bool checkAndApply(const FixFile& file, std::vector<char>& ioData, Utf8& because)
    {
        const Utf8                  current = digestPrefix(ioData);
        std::vector<const FixEdit*> order;
        for (const FixEdit& edit : file.edits)
        {
            if (edit.digest != current)
            {
                because = std::format("it changed since the compiler measured its edits (recorded source {}, found {}); [help] run the compiler again to get current edits", edit.digest.c_str(), current.c_str());
                return false;
            }

            if (edit.end > ioData.size())
            {
                because = "an edit reaches past the end of the file";
                return false;
            }

            order.push_back(&edit);
        }

        std::ranges::sort(order, [](const FixEdit* a, const FixEdit* b) { return a->begin > b->begin; });
        for (size_t i = 1; i < order.size(); i++)
        {
            if (order[i]->end > order[i - 1]->begin || (order[i]->begin == order[i - 1]->begin && order[i]->end == order[i - 1]->end && order[i]->text == order[i - 1]->text))
            {
                // Two records for the same span (the compiler reported it twice) apply once.
                if (order[i]->begin == order[i - 1]->begin && order[i]->end == order[i - 1]->end && order[i]->text == order[i - 1]->text)
                {
                    order.erase(order.begin() + static_cast<std::ptrdiff_t>(i));
                    i--;
                    continue;
                }

                because = "two edits overlap";
                return false;
            }
        }

        for (const FixEdit* edit : order)
        {
            const auto first = ioData.erase(ioData.begin() + static_cast<std::ptrdiff_t>(edit->begin), ioData.begin() + static_cast<std::ptrdiff_t>(edit->end));
            ioData.insert(first, edit->text.begin(), edit->text.end());
        }
        return true;
    }
}

namespace Command
{
    Result fix(TaskContext& ctx)
    {
        const CommandLine&      cmdLine   = ctx.cmdLine();
        fs::path                editsPath = cmdLine.editsFile;
        FileSystem::IoErrorInfo error;
        std::string             text;
        if (FileSystem::readTextFile(editsPath, text, error) != Result::Continue)
            return FileSystem::reportPathError(ctx, DiagnosticId::cmd_err_invalid_file, editsPath, FileSystem::describeIoFailure(error));

        // Records name files relative to the directory the compiler ran from, which is this one.
        std::vector<FixFile> files;
        size_t               total = 0;
        for (const Utf8& line : Utf8Helper::splitLines(text))
        {
            FixEdit edit;
            if (!parseEditLine(Utf8Helper::trim(line.view()), edit))
                continue;

            fs::path path = edit.path;
            if (path.is_relative())
                path = FileSystem::displayRoot() / path;
            edit.path = FileSystem::normalizePath(path);
            fileFor(files, edit.path).edits.push_back(std::move(edit));
            total++;
        }

        if (!total)
            return FileSystem::reportPathError(ctx, DiagnosticId::cmd_err_invalid_file, editsPath, "it holds no edit record; [help] save the compiler output that reports 'edit' lines");

        // Nothing is written before every file has been checked: a stale file refuses the lot.
        std::vector<std::vector<char>> contents(files.size());
        for (size_t i = 0; i < files.size(); i++)
        {
            if (FileSystem::readBinaryFile(files[i].path, contents[i], error) != Result::Continue)
                return FileSystem::reportPathError(ctx, DiagnosticId::cmd_err_invalid_file, files[i].path, FileSystem::describeIoFailure(error));

            Utf8 because;
            if (!checkAndApply(files[i], contents[i], because))
                return FileSystem::reportPathError(ctx, DiagnosticId::cmd_err_invalid_file, files[i].path, because);
        }

        std::vector<Logger::FieldEntry> entries;
        for (size_t i = 0; i < files.size(); i++)
        {
            if (!cmdLine.dryRun && FileSystem::writeBinaryFileAtomic(files[i].path, contents[i].data(), contents[i].size(), error) != Result::Continue)
                return FileSystem::reportPathError(ctx, DiagnosticId::cmd_err_invalid_file, files[i].path, FileSystem::describeIoFailure(error));

            CommandPrint::addInfoEntry(entries, FileSystem::formatFileName(files[i].path).view(), Utf8Helper::countWithLabel(files[i].edits.size(), "edit"));
        }

        Logger::printFieldGroup(ctx, cmdLine.dryRun ? "Would apply" : "Applied", entries);
        return Result::Continue;
    }
}

SWC_END_NAMESPACE();
