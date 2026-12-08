#include "pch.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Backend/ABI/CallConv.h"
#include "Backend/Micro/MicroGuardReport.h"
#include "Compiler/Parser/Ast/AstNodes.h"
#include "Compiler/Parser/Ast/AstPrinter.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Compiler/Sema/Constant/ConstantValue.h"
#include "Compiler/Sema/Core/SemaFrame.h"
#include "Compiler/Sema/Core/SemaNodeView.h"
#include "Compiler/Sema/Helpers/SemaCheck.h"
#include "Compiler/Sema/Helpers/SemaError.h"
#include "Compiler/Sema/Helpers/SemaHelpers.h"
#include "Compiler/Sema/Match/Match.h"
#include "Compiler/Sema/Type/TypeInfo.h"
#include "Compiler/SourceFile.h"
#include "Main/Command/CommandLine.h"
#include "Main/Global.h"
#include "Support/Core/Utf8Helper.h"
#include "Support/Report/Assert.h"
#include "Support/Report/Logger.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    constexpr std::string_view K_AST_STAGE_PRE_SEMA  = "pre-sema";
    constexpr std::string_view K_AST_STAGE_POST_SEMA = "post-sema";

    bool shouldPrintAstStage(const AttributeList& attributes, std::string_view stageName)
    {
        for (const Utf8& stage : attributes.printAstStageOptions)
        {
            if (std::string_view{stage} == stageName)
                return true;
        }

        return false;
    }

    bool isSwagUsingAttribute(const Sema& sema, const AttributeInstance& attribute)
    {
        if (!attribute.symbol)
            return false;
        return attribute.symbol->inSwagNamespace(sema.ctx()) && attribute.symbol->name(sema.ctx()) == "Using";
    }

    TypeRef attributeParamTypeValueRef(Sema& sema, const AttributeParamInstance& param)
    {
        if (!param.valueCstRef.isValid())
            return TypeRef::invalid();

        const ConstantValue& value = sema.cstMgr().get(param.valueCstRef);
        if (value.isTypeValue())
            return value.getTypeValue();
        return sema.cstMgr().makeTypeValue(sema, param.valueCstRef);
    }

    SymbolMap* usingAttributeSymMap(Sema& sema, const AttributeParamInstance& param)
    {
        const TypeRef typeRef = attributeParamTypeValueRef(sema, param);
        if (typeRef.isInvalid())
            return nullptr;

        const TypeInfo& typeInfo   = sema.typeMgr().get(typeRef);
        const TypeInfo& symbolType = typeInfo.unwrapAliasTypeOrSelf(sema.ctx());
        Symbol*         symbol     = symbolType.getSymbol();
        if (!symbol || !symbol->isSymMap())
            return nullptr;

        return symbol->asSymMap();
    }

    void addSwagUsingAttributeSymMaps(Sema& sema, SemaScope& scope, const AttributeInstance& attribute)
    {
        if (!isSwagUsingAttribute(sema, attribute))
            return;

        for (const AttributeParamInstance& param : attribute.params)
        {
            if (SymbolMap* usingSymMap = usingAttributeSymMap(sema, param))
                SemaScope::addUsingSymMapIfMissing(scope, usingSymMap);
        }
    }

    void addSwagUsingAttributeSymMaps(Sema& sema, SemaScope& scope, const AttributeList& attributes)
    {
        for (const AttributeInstance& attribute : attributes.attributes)
            addSwagUsingAttributeSymMaps(sema, scope, attribute);
    }

    void printAstStage(Sema& sema, AstNodeRef nodeRef, std::string_view stageName)
    {
        const AstNode&        node     = sema.node(nodeRef);
        const TaskContext&    ctx      = sema.ctx();
        const SourceCodeRange codeLoc  = node.codeRange(ctx);
        const SourceView&     srcView  = sema.srcView(node.srcViewRef());
        const SourceFile*     srcFile  = srcView.file();
        const Utf8            filePath = srcFile ? srcFile->formatFileLocation(codeLoc.line) : Utf8("<unknown-file>");

        const Logger::ScopedLock lock(ctx.global().logger());
        Logger::print(ctx, "\n");
        Logger::print(ctx, "[ast]");
        Logger::print(ctx, "\n");

        Logger::print(ctx, "  stage");
        Logger::print(ctx, "    : ");
        Logger::print(ctx, stageName);
        Logger::print(ctx, "\n");

        Logger::print(ctx, "  node");
        Logger::print(ctx, "     : ");
        Logger::print(ctx, Ast::nodeIdName(node.id()));
        Logger::print(ctx, " #");
        Logger::print(ctx, std::format("{}", nodeRef.get()));
        Logger::print(ctx, "\n");

        Logger::print(ctx, "  location");
        Logger::print(ctx, " : ");
        Logger::print(ctx, filePath);
        Logger::print(ctx, "\n");

        AstPrinter::print(ctx, sema.ast(), nodeRef, &sema);
    }

    RtAttributeFlags predefinedRtAttributeFlag(const Sema& sema, IdentifierRef idRef)
    {
        const IdentifierManager& idMgr = sema.idMgr();

        struct PredefinedRtFlag
        {
            IdentifierManager::PredefinedName name;
            RtAttributeFlags                  flag;
        };

        static constexpr PredefinedRtFlag PREDEFINED_RT_FLAGS[] = {
            {.name = IdentifierManager::PredefinedName::AttrMulti, .flag = RtAttributeFlagsE::AttrMulti},
            {.name = IdentifierManager::PredefinedName::ConstExpr, .flag = RtAttributeFlagsE::ConstExpr},
            {.name = IdentifierManager::PredefinedName::ReadOnly, .flag = RtAttributeFlagsE::ReadOnly},
            {.name = IdentifierManager::PredefinedName::PrintMicro, .flag = RtAttributeFlagsE::PrintMicro},
            {.name = IdentifierManager::PredefinedName::PrintAst, .flag = RtAttributeFlagsE::PrintAst},
            {.name = IdentifierManager::PredefinedName::Compiler, .flag = RtAttributeFlagsE::Compiler},
            {.name = IdentifierManager::PredefinedName::Inline, .flag = RtAttributeFlagsE::Inline},
            {.name = IdentifierManager::PredefinedName::NoInline, .flag = RtAttributeFlagsE::NoInline},
            {.name = IdentifierManager::PredefinedName::PlaceHolder, .flag = RtAttributeFlagsE::PlaceHolder},
            {.name = IdentifierManager::PredefinedName::Macro, .flag = RtAttributeFlagsE::Macro},
            {.name = IdentifierManager::PredefinedName::Mixin, .flag = RtAttributeFlagsE::Mixin},
            {.name = IdentifierManager::PredefinedName::Implicit, .flag = RtAttributeFlagsE::Implicit},
            {.name = IdentifierManager::PredefinedName::EnumFlags, .flag = RtAttributeFlagsE::EnumFlags},
            {.name = IdentifierManager::PredefinedName::Incomplete, .flag = RtAttributeFlagsE::Incomplete},
            {.name = IdentifierManager::PredefinedName::Named, .flag = RtAttributeFlagsE::Named},
            {.name = IdentifierManager::PredefinedName::NoDuplicate, .flag = RtAttributeFlagsE::NoDuplicate},
            {.name = IdentifierManager::PredefinedName::FullInit, .flag = RtAttributeFlagsE::FullInit},
            {.name = IdentifierManager::PredefinedName::CalleeReturn, .flag = RtAttributeFlagsE::CalleeReturn},
            {.name = IdentifierManager::PredefinedName::NoReturn, .flag = RtAttributeFlagsE::NoReturn},
            {.name = IdentifierManager::PredefinedName::Discardable, .flag = RtAttributeFlagsE::Discardable},
            {.name = IdentifierManager::PredefinedName::Propagate, .flag = RtAttributeFlagsE::Propagate},
            {.name = IdentifierManager::PredefinedName::NoCopy, .flag = RtAttributeFlagsE::NoCopy},
            {.name = IdentifierManager::PredefinedName::DynCast, .flag = RtAttributeFlagsE::DynCast},
            {.name = IdentifierManager::PredefinedName::Signal, .flag = RtAttributeFlagsE::Signal},
            {.name = IdentifierManager::PredefinedName::Opaque, .flag = RtAttributeFlagsE::Opaque},
            {.name = IdentifierManager::PredefinedName::NoDoc, .flag = RtAttributeFlagsE::NoDoc},
            {.name = IdentifierManager::PredefinedName::Strict, .flag = RtAttributeFlagsE::Strict},
            {.name = IdentifierManager::PredefinedName::OperatorIgnore, .flag = RtAttributeFlagsE::OperatorIgnore},
            {.name = IdentifierManager::PredefinedName::Owns, .flag = RtAttributeFlagsE::Owns},
        };

        for (const auto& mapping : PREDEFINED_RT_FLAGS)
        {
            if (idRef == idMgr.predefined(mapping.name))
                return mapping.flag;
        }

        return RtAttributeFlagsE::Zero;
    }

    Result validateRtAttributeConstraints(Sema& sema, const AttributeList& currentAttributes, RtAttributeFlags attrFlags, AstNodeRef errorRef)
    {
        const bool hasInline   = currentAttributes.hasRtFlag(RtAttributeFlagsE::Inline);
        const bool hasNoInline = currentAttributes.hasRtFlag(RtAttributeFlagsE::NoInline);
        if ((attrFlags.has(RtAttributeFlagsE::Inline) && hasNoInline) ||
            (attrFlags.has(RtAttributeFlagsE::NoInline) && hasInline))
        {
            return SemaError::raise(sema, DiagnosticId::sema_err_attribute_inline_noinline_conflict, errorRef);
        }

        const bool nextHasInline = hasInline || attrFlags.has(RtAttributeFlagsE::Inline);
        const bool nextHasMacro  = currentAttributes.hasRtFlag(RtAttributeFlagsE::Macro) || attrFlags.has(RtAttributeFlagsE::Macro);
        const bool nextHasMixin  = currentAttributes.hasRtFlag(RtAttributeFlagsE::Mixin) || attrFlags.has(RtAttributeFlagsE::Mixin);
        if ((nextHasInline && nextHasMacro) || (nextHasInline && nextHasMixin) || (nextHasMacro && nextHasMixin))
            return SemaError::raise(sema, DiagnosticId::sema_err_attribute_inline_macro_mixin_conflict, errorRef);

        // A macro or a mixin body is spliced into its caller, and its failures follow the
        // caller's handling like any code written there, so it has no propagation of its own.
        const bool nextHasPropagate = currentAttributes.hasRtFlag(RtAttributeFlagsE::Propagate) || attrFlags.has(RtAttributeFlagsE::Propagate);
        if (nextHasPropagate && (nextHasMacro || nextHasMixin))
            return SemaError::raise(sema, DiagnosticId::sema_err_attribute_propagate_macro_mixin_conflict, errorRef);

        return Result::Continue;
    }

    // The stage names a print attribute lists, or 'defaultOption' when it lists none.
    Result collectPrintOptions(Sema& sema, std::span<const AstNodeRef> args, std::vector<Utf8>& outOptions, std::string_view defaultOption)
    {
        if (args.empty())
        {
            outOptions.push_back(Utf8{defaultOption});
            return Result::Continue;
        }

        for (const auto argValueRef : args)
        {
            SWC_RESULT(SemaCheck::isConstant(sema, argValueRef));
            const SemaNodeView argView = sema.viewConstant(argValueRef);
            outOptions.push_back(Utf8{argView.cst()->getString()});
        }

        return Result::Continue;
    }

    Result collectOptimizeLevel(Sema& sema, std::span<const AstNodeRef> args, AttributeList& outAttributes)
    {
        const AstNodeRef argValueRef = args[0];
        SWC_RESULT(SemaCheck::isConstant(sema, argValueRef));

        const SemaNodeView argView = sema.viewConstant(argValueRef);
        SWC_ASSERT(argView.cst() != nullptr);
        SWC_ASSERT(argView.cst()->isBool());
        outAttributes.setBackendOptimize(argView.cst()->getBool());

        return Result::Continue;
    }

    const ConstantValue* unwrapAttributeConstant(Sema& sema, const ConstantValue& value)
    {
        if (!value.isEnumValue())
            return &value;
        return &sema.cstMgr().get(value.getEnumValue());
    }

    Result collectResolvedConstantValue(Sema& sema, const ResolvedCallArgument& arg, const ConstantValue*& outValue)
    {
        outValue = nullptr;
        if (arg.argRef.isValid())
        {
            SWC_RESULT(SemaCheck::isConstant(sema, arg.argRef));
            const SemaNodeView argView = sema.viewConstant(arg.argRef);
            SWC_ASSERT(argView.cst() != nullptr);
            outValue = unwrapAttributeConstant(sema, *argView.cst());
            return Result::Continue;
        }

        if (!arg.defaultCstRef.isValid())
            return Result::Continue;

        outValue = unwrapAttributeConstant(sema, sema.cstMgr().get(arg.defaultCstRef));
        return Result::Continue;
    }

    Result collectResolvedBoolValue(Sema& sema, const ResolvedCallArgument& arg, bool& outValue)
    {
        const ConstantValue* value = nullptr;
        SWC_RESULT(collectResolvedConstantValue(sema, arg, value));
        SWC_ASSERT(value != nullptr);
        SWC_ASSERT(value->isBool());
        outValue = value->getBool();
        return Result::Continue;
    }

    Result collectResolvedEnumMaskValue(Sema& sema, const ResolvedCallArgument& arg, uint64_t& outValue)
    {
        const ConstantValue* value = nullptr;
        SWC_RESULT(collectResolvedConstantValue(sema, arg, value));
        SWC_ASSERT(value != nullptr);
        SWC_ASSERT(value->isInt());
        SWC_ASSERT(value->getInt().fits64());
        outValue = static_cast<uint64_t>(value->getInt().asI64());
        return Result::Continue;
    }

    // '#[Swag.Safety]' and '#[Swag.Sanity]' take the same (what, enabled) pair.
    Result collectSafetyOverride(Sema& sema, std::span<const ResolvedCallArgument> args, AttributeList& outAttributes, void (AttributeList::*addOverride)(Runtime::SafetyWhat, bool))
    {
        SWC_ASSERT(args.size() >= 2);

        uint64_t whatValue = 0;
        bool     enabled   = false;
        SWC_RESULT(collectResolvedEnumMaskValue(sema, args[0], whatValue));
        SWC_RESULT(collectResolvedBoolValue(sema, args[1], enabled));

        // Turning a class off where 'Swag.Proven' asks for it would satisfy the contract by
        // emitting no guard at all.
        if (!enabled && addOverride == &AttributeList::addRuntimeSafetyOverride)
        {
            const SymbolFunction* function   = sema.currentFunction();
            const uint16_t        provenMask = outAttributes.provenMask() | (function ? function->attributes().provenMask() : 0);
            const uint16_t        disabled   = provenMask & SemaSafety::mask(static_cast<Runtime::SafetyWhat>(whatValue));
            if (disabled)
            {
                const AstNodeRef errorRef = args[0].argRef.isValid() ? args[0].argRef : sema.curNodeRef();
                auto             diag     = SemaError::report(sema, DiagnosticId::sema_err_proven_safety_disabled, errorRef);
                diag.addArgument(Diagnostic::ARG_WHAT, MicroGuardReport::className(static_cast<uint8_t>(std::countr_zero(disabled) + 1)));
                diag.report(sema.ctx());
                return Result::Error;
            }
        }

        (outAttributes.*addOverride)(static_cast<Runtime::SafetyWhat>(whatValue), enabled);
        return Result::Continue;
    }

    Result collectProven(Sema& sema, std::span<const ResolvedCallArgument> args, AttributeList& outAttributes)
    {
        SWC_ASSERT(!args.empty());

        uint64_t whatValue = 0;
        SWC_RESULT(collectResolvedEnumMaskValue(sema, args[0], whatValue));
        outAttributes.addProven(static_cast<Runtime::SafetyWhat>(whatValue));
        return Result::Continue;
    }

    Result collectWarningOptions(Sema& sema, std::span<const ResolvedCallArgument> args, AttributeList& outAttributes)
    {
        SWC_ASSERT(args.size() >= 2);

        const ConstantValue* what = nullptr;
        SWC_RESULT(collectResolvedConstantValue(sema, args[0], what));
        SWC_ASSERT(what != nullptr);
        SWC_ASSERT(what->isString());

        uint64_t levelValue = 0;
        SWC_RESULT(collectResolvedEnumMaskValue(sema, args[1], levelValue));

        const auto                level   = static_cast<WarningLevel>(levelValue);
        const std::optional<Utf8> unknown = outAttributes.warnings.addList(what->getString(), level);
        if (!unknown.has_value())
            return Result::Continue;

        const AstNodeRef errorRef = args[0].argRef.isValid() ? args[0].argRef : sema.curNodeRef();
        auto             diag     = SemaError::report(sema, DiagnosticId::sema_err_unknown_warning, errorRef);
        diag.addArgument(Diagnostic::ARG_VALUE, unknown.value());
        diag.addDidYouMeanNote(Utf8Helper::bestMatch(unknown.value(), WarningPolicy::allIdNames()));
        diag.report(sema.ctx());
        return Result::Error;
    }

    Result collectBorrowSummaryFieldOrigins(Sema& sema, const ResolvedCallArgument& arg, std::vector<BorrowFieldOrigin>& fields)
    {
        const ConstantValue* encoded = nullptr;
        SWC_RESULT(collectResolvedConstantValue(sema, arg, encoded));
        SWC_ASSERT(encoded && encoded->isString());

        const auto invalid = [&]() {
            return SemaError::raise(sema, DiagnosticId::sema_err_borrow_summary_invalid_fields,
                                    arg.argRef.isValid() ? arg.argRef : sema.curNodeRef());
        };
        const auto hexDigit = [](char ch) -> int {
            if (ch >= '0' && ch <= '9')
                return ch - '0';
            if (ch >= 'a' && ch <= 'f')
                return ch - 'a' + 10;
            if (ch >= 'A' && ch <= 'F')
                return ch - 'A' + 10;
            return -1;
        };

        std::string_view remaining = encoded->getString();
        while (!remaining.empty())
        {
            const size_t           end   = remaining.find(';');
            const std::string_view entry = remaining.substr(0, end);
            const size_t           colon = entry.find(':');
            if (colon == std::string_view::npos || !colon || colon + 1 == entry.size() || (entry.size() - colon - 1) % 2)
                return invalid();

            uint32_t paramIndex = 0;
            for (const char ch : entry.substr(0, colon))
            {
                if (ch < '0' || ch > '9')
                    return invalid();
                const auto digit = static_cast<uint32_t>(ch - '0');
                if (paramIndex > (63 - digit) / 10)
                    return invalid();
                paramIndex = paramIndex * 10 + digit;
            }

            std::string fieldName;
            fieldName.reserve((entry.size() - colon - 1) / 2);
            for (size_t i = colon + 1; i < entry.size(); i += 2)
            {
                const int high = hexDigit(entry[i]);
                const int low  = hexDigit(entry[i + 1]);
                if (high < 0 || low < 0)
                    return invalid();
                fieldName.push_back(static_cast<char>(high * 16 + low));
            }
            BorrowFieldOrigin origin{static_cast<uint8_t>(paramIndex), std::move(fieldName)};
            if (std::ranges::find(fields, origin) == fields.end())
                fields.push_back(std::move(origin));

            if (end == std::string_view::npos)
                break;
            remaining.remove_prefix(end + 1);
            if (remaining.empty())
                return invalid();
        }
        return Result::Continue;
    }

    Result collectBorrowSummaryGlobalKeys(Sema& sema, const ResolvedCallArgument& arg, std::vector<std::string>& keys)
    {
        const ConstantValue* encoded = nullptr;
        SWC_RESULT(collectResolvedConstantValue(sema, arg, encoded));
        SWC_ASSERT(encoded && encoded->isString());

        const auto invalid = [&]() {
            return SemaError::raise(sema, DiagnosticId::sema_err_borrow_summary_invalid_fields,
                                    arg.argRef.isValid() ? arg.argRef : sema.curNodeRef());
        };
        const auto hexDigit = [](char ch) -> int {
            if (ch >= '0' && ch <= '9')
                return ch - '0';
            if (ch >= 'a' && ch <= 'f')
                return ch - 'a' + 10;
            if (ch >= 'A' && ch <= 'F')
                return ch - 'A' + 10;
            return -1;
        };

        std::string_view remaining = encoded->getString();
        while (!remaining.empty())
        {
            const size_t           end   = remaining.find(';');
            const std::string_view entry = remaining.substr(0, end);
            if (entry.empty() || entry.size() % 2)
                return invalid();

            std::string key;
            key.reserve(entry.size() / 2);
            for (size_t i = 0; i < entry.size(); i += 2)
            {
                const int high = hexDigit(entry[i]);
                const int low  = hexDigit(entry[i + 1]);
                if (high < 0 || low < 0)
                    return invalid();
                key.push_back(static_cast<char>(high * 16 + low));
            }
            if (key.empty() || std::ranges::find(keys, key) != keys.end())
                return invalid();
            keys.push_back(std::move(key));

            if (end == std::string_view::npos)
                break;
            remaining.remove_prefix(end + 1);
            if (remaining.empty())
                return invalid();
        }
        return Result::Continue;
    }

    Result collectBorrowSummaryOptions(Sema& sema, std::span<const ResolvedCallArgument> args, AttributeList& outAttributes)
    {
        SWC_ASSERT(!args.empty());

        uint64_t returnsMask         = 0;
        uint64_t storesMask          = 0;
        uint64_t intoPairs           = 0;
        uint64_t freesMask           = 0;
        uint64_t reallocatesMask     = 0;
        uint64_t returnsPayloadMask  = 0;
        uint64_t returnsStorageMask  = UINT64_MAX;
        bool     observesExternal    = true;
        uint64_t returnsIndirectMask = 0;
        uint64_t storesIndirectMask  = 0;
        uint64_t intoIndirectPairs   = 0;
        uint64_t freesIndirectMask   = 0;
        SWC_RESULT(collectResolvedEnumMaskValue(sema, args[0], returnsMask));
        if (args.size() >= 2)
            SWC_RESULT(collectResolvedEnumMaskValue(sema, args[1], storesMask));
        if (args.size() >= 3)
            SWC_RESULT(collectResolvedEnumMaskValue(sema, args[2], intoPairs));
        if (args.size() >= 4)
            SWC_RESULT(collectResolvedEnumMaskValue(sema, args[3], freesMask));
        if (args.size() >= 5)
            SWC_RESULT(collectResolvedEnumMaskValue(sema, args[4], reallocatesMask));
        if (args.size() >= 6)
            SWC_RESULT(collectResolvedEnumMaskValue(sema, args[5], returnsPayloadMask));
        if (args.size() >= 7)
            SWC_RESULT(collectResolvedEnumMaskValue(sema, args[6], returnsStorageMask));

        if (args.size() >= 8)
            SWC_RESULT(collectResolvedBoolValue(sema, args[7], observesExternal));
        if (args.size() >= 9)
            SWC_RESULT(collectResolvedEnumMaskValue(sema, args[8], returnsIndirectMask));
        if (args.size() >= 10)
            SWC_RESULT(collectResolvedEnumMaskValue(sema, args[9], storesIndirectMask));
        if (args.size() >= 11)
            SWC_RESULT(collectResolvedEnumMaskValue(sema, args[10], intoIndirectPairs));

        if (args.size() >= 12)
            SWC_RESULT(collectResolvedEnumMaskValue(sema, args[11], freesIndirectMask));

        if (args.size() >= 13 && args[12].argRef.isValid())
            SWC_RESULT(collectBorrowSummaryFieldOrigins(sema, args[12], outAttributes.returnFieldBorrows));
        if (args.size() >= 14 && args[13].argRef.isValid())
            SWC_RESULT(collectBorrowSummaryFieldOrigins(sema, args[13], outAttributes.freesParamFields));
        if (args.size() >= 15 && args[14].argRef.isValid())
            SWC_RESULT(collectBorrowSummaryFieldOrigins(sema, args[14], outAttributes.resetsParamFields));
        if (args.size() >= 16 && args[15].argRef.isValid())
            SWC_RESULT(collectBorrowSummaryFieldOrigins(sema, args[15], outAttributes.writesParamFields));
        if (args.size() >= 17 && args[16].argRef.isValid())
            SWC_RESULT(collectResolvedBoolValue(sema, args[16], outAttributes.writesParamFieldsComplete));
        if (args.size() >= 18 && args[17].argRef.isValid())
            SWC_RESULT(collectBorrowSummaryGlobalKeys(sema, args[17], outAttributes.returnGlobalKeys));
        if (args.size() >= 19 && args[18].argRef.isValid())
            SWC_RESULT(collectBorrowSummaryGlobalKeys(sema, args[18], outAttributes.freeGlobalKeys));
        if (args.size() >= 20 && args[19].argRef.isValid())
            SWC_RESULT(collectBorrowSummaryGlobalKeys(sema, args[19], outAttributes.writeGlobalKeys));
        if (args.size() >= 21 && args[20].argRef.isValid())
            SWC_RESULT(collectBorrowSummaryGlobalKeys(sema, args[20], outAttributes.resetGlobalKeys));

        outAttributes.addBorrowSummary(returnsMask, storesMask, intoPairs, freesMask, reallocatesMask, returnsPayloadMask, returnsStorageMask, observesExternal, returnsIndirectMask, storesIndirectMask, intoIndirectPairs, freesIndirectMask);
        return Result::Continue;
    }

    Result collectForeignStringValue(Sema& sema, Utf8& outValue, const ResolvedCallArgument& arg)
    {
        outValue.clear();
        if (arg.argRef.isValid())
        {
            SWC_RESULT(SemaCheck::isConstant(sema, arg.argRef));
            const SemaNodeView argView = sema.viewConstant(arg.argRef);
            SWC_ASSERT(argView.cst() != nullptr);
            SWC_ASSERT(argView.cst()->isString());
            outValue = Utf8{argView.cst()->getString()};
            return Result::Continue;
        }

        if (!arg.defaultCstRef.isValid())
            return Result::Continue;

        const ConstantValue& constant = sema.cstMgr().get(arg.defaultCstRef);
        SWC_ASSERT(constant.isString());
        outValue = Utf8{constant.getString()};
        return Result::Continue;
    }

    Result collectForeignCallConvValue(Sema& sema, CallConvKind& outValue, const ResolvedCallArgument& arg, DiagnosticId invalidCallConvDiagnostic = DiagnosticId::sema_err_foreign_invalid_callconv)
    {
        const ConstantValue* value = nullptr;
        SWC_RESULT(collectResolvedConstantValue(sema, arg, value));
        SWC_ASSERT(value != nullptr);
        SWC_ASSERT(value->isInt());
        SWC_ASSERT(value->getInt().fits64());

        const auto callConvKind = static_cast<CallConvKind>(value->getInt().asI64());
        // The concrete System V profile is internal; source selects the target ABI with .C.
        if (!isValidCallConvKind(callConvKind) || callConvKind == CallConvKind::SystemVAMD64)
            return SemaError::raise(sema, invalidCallConvDiagnostic, arg.argRef.isValid() ? arg.argRef : sema.curNodeRef());

        // Compiler instances can target different platforms under the same Global.
        // Freeze the concrete ABI here instead of inheriting the process-wide C alias.
        outValue = CallConv::resolveKind(callConvKind, sema.ctx().cmdLine().targetOs);
        return Result::Continue;
    }

    Result collectForeignOptions(Sema& sema, std::span<const ResolvedCallArgument> args, AttributeList& outAttributes)
    {
        Utf8                        moduleName;
        Utf8                        functionName;
        Utf8                        fwdMoveFunctionName;
        Utf8                        linkModuleName;
        std::optional<CallConvKind> callConvKind;
        if (!args.empty())
            SWC_RESULT(collectForeignStringValue(sema, moduleName, args[0]));
        if (args.size() > 1)
            SWC_RESULT(collectForeignStringValue(sema, functionName, args[1]));
        if (args.size() > 2)
            SWC_RESULT(collectForeignStringValue(sema, linkModuleName, args[2]));
        if (args.size() > 3 && args[3].argRef.isValid())
        {
            auto explicitCallConvKind = CallConvKind::Swag;
            SWC_RESULT(collectForeignCallConvValue(sema, explicitCallConvKind, args[3]));
            callConvKind = explicitCallConvKind;
        }

        if (args.size() > 4)
            SWC_RESULT(collectForeignStringValue(sema, fwdMoveFunctionName, args[4]));

        outAttributes.setForeign(moduleName, functionName, linkModuleName, callConvKind, fwdMoveFunctionName);
        return Result::Continue;
    }

    GeneratedOperatorFlags operatorFlagFromName(Sema& sema, std::string_view name)
    {
        struct GeneratedOperatorName
        {
            IdentifierManager::PredefinedName name;
            GeneratedOperatorFlags            flag;
        };

        static constexpr GeneratedOperatorName GENERATED_OPERATOR_NAMES[] = {
            {.name = IdentifierManager::PredefinedName::OpEquals, .flag = GeneratedOperatorFlagsE::OpEquals},
            {.name = IdentifierManager::PredefinedName::OpCompare, .flag = GeneratedOperatorFlagsE::OpCompare},
        };

        const IdentifierManager& idMgr = sema.idMgr();
        for (const auto& mapping : GENERATED_OPERATOR_NAMES)
        {
            if (name == idMgr.get(idMgr.predefined(mapping.name)).name)
                return mapping.flag;
        }

        return GeneratedOperatorFlagsE::Zero;
    }

    Result collectOperatorOptions(Sema& sema, std::span<const AstNodeRef> args, AttributeList& outAttributes)
    {
        for (const AstNodeRef argValueRef : args)
        {
            SWC_RESULT(SemaCheck::isConstant(sema, argValueRef));
            const SemaNodeView argView = sema.viewConstant(argValueRef);
            SWC_ASSERT(argView.cst() != nullptr);
            SWC_ASSERT(argView.cst()->isString());

            const std::string_view       operatorName = argView.cst()->getString();
            const GeneratedOperatorFlags flag         = operatorFlagFromName(sema, operatorName);
            if (flag.none())
            {
                auto diag = SemaError::report(sema, DiagnosticId::sema_err_operator_attribute_invalid_operator, argValueRef);
                diag.addArgument(Diagnostic::ARG_VALUE, operatorName);
                diag.report(sema.ctx());
                return Result::Error;
            }

            outAttributes.addGeneratedOperator(flag, sema.node(argValueRef).codeRef());
        }

        return Result::Continue;
    }

    Result normalizeAttributeParamConstantRef(Sema& sema, ConstantRef& ioCstRef, const TypeInfo& paramType, AstNodeRef ownerNodeRef)
    {
        if (!ioCstRef.isValid())
            return Result::Continue;
        if (!paramType.isAnyTypeInfo(sema.ctx()))
            return Result::Continue;

        return SemaHelpers::normalizeTypeInfoConstantRef(sema, ioCstRef, ownerNodeRef);
    }

    Result collectPredefinedAttributeData(Sema& sema, std::span<const AstNodeRef> args, std::span<const ResolvedCallArgument> resolvedArgs, const SymbolFunction& attrSym, AttributeList& outAttributes)
    {
        if (!attrSym.inSwagNamespace(sema.ctx()))
            return Result::Continue;

        const IdentifierManager& idMgr                  = sema.idMgr();
        const IdentifierRef      idRef                  = attrSym.idRef();
        const IdentifierRef      safetyIdRef            = sema.idMgr().addIdentifier("Safety");
        const IdentifierRef      sanityIdRef            = sema.idMgr().addIdentifier("Sanity");
        const IdentifierRef      provenIdRef            = sema.idMgr().addIdentifier("Proven");
        const IdentifierRef      borrowSummaryIdRef     = sema.idMgr().addIdentifier("BorrowSummary");
        const IdentifierRef      callingConventionIdRef = sema.idMgr().addIdentifier("CallingConvention");
        const IdentifierRef      warningIdRef           = sema.idMgr().addIdentifier("Warning");

        if (idRef == idMgr.predefined(IdentifierManager::PredefinedName::Optimize))
            return collectOptimizeLevel(sema, args, outAttributes);
        if (idRef == idMgr.predefined(IdentifierManager::PredefinedName::PrintMicro))
            return collectPrintOptions(sema, args, outAttributes.printMicroPassOptions, "pre-emit");
        if (idRef == idMgr.predefined(IdentifierManager::PredefinedName::PrintAst))
            return collectPrintOptions(sema, args, outAttributes.printAstStageOptions, "post-sema");

        if (idRef == safetyIdRef)
            return collectSafetyOverride(sema, resolvedArgs, outAttributes, &AttributeList::addRuntimeSafetyOverride);
        if (idRef == sanityIdRef)
            return collectSafetyOverride(sema, resolvedArgs, outAttributes, &AttributeList::addSanityOverride);
        if (idRef == provenIdRef)
            return collectProven(sema, resolvedArgs, outAttributes);
        if (idRef == borrowSummaryIdRef)
            return collectBorrowSummaryOptions(sema, resolvedArgs, outAttributes);

        if (idRef == callingConventionIdRef)
        {
            CallConvKind kind = CallConvKind::Swag;
            SWC_RESULT(collectForeignCallConvValue(sema, kind, resolvedArgs[0], DiagnosticId::sema_err_calling_convention_invalid_callconv));
            outAttributes.declaredCallConvKind = kind;
            return Result::Continue;
        }

        if (idRef == warningIdRef)
            return collectWarningOptions(sema, resolvedArgs, outAttributes);
        if (idRef == idMgr.predefined(IdentifierManager::PredefinedName::Foreign))
            return collectForeignOptions(sema, resolvedArgs, outAttributes);
        if (idRef == idMgr.predefined(IdentifierManager::PredefinedName::Operators))
            return collectOperatorOptions(sema, args, outAttributes);

        return Result::Continue;
    }

    using AttributeUsageFlags = EnumFlags<Runtime::AttributeUsage>;

    // An enum-typed attribute argument is stored as an 'EnumValue' constant that points at
    // the underlying integer, so reading the raw bits needs one indirection.
    bool attributeParamIntValue(const Sema& sema, ConstantRef cstRef, uint64_t& outValue)
    {
        if (!cstRef.isValid())
            return false;

        const ConstantValue& cst = sema.ctx().cstMgr().get(cstRef);
        if (cst.isEnumValue())
            return attributeParamIntValue(sema, cst.getEnumValue(), outValue);
        if (!cst.isInt())
            return false;

        outValue = cst.getInt().as64();
        return true;
    }

    // The usage an attribute restricts itself to with 'Swag.AttrUsage'. Empty means the
    // attribute declared no restriction, so it is accepted everywhere.
    AttributeUsageFlags declaredAttributeUsage(const Sema& sema, const SymbolFunction& attrSym)
    {
        const IdentifierRef attrUsageIdRef = sema.idMgr().predefined(IdentifierManager::PredefinedName::AttrUsage);

        AttributeUsageFlags usage;
        for (const AttributeInstance& attribute : attrSym.attributes().attributes)
        {
            if (!attribute.symbol || attribute.symbol->idRef() != attrUsageIdRef || !attribute.symbol->inSwagNamespace(sema.ctx()))
                continue;

            for (const AttributeParamInstance& param : attribute.params)
            {
                uint64_t bits = 0;
                if (attributeParamIntValue(sema, param.valueCstRef, bits))
                    usage.add(static_cast<Runtime::AttributeUsage>(bits));
            }
        }

        return usage;
    }

    Utf8 attributeDisplayName(const Sema& sema, const SymbolFunction& attrSym)
    {
        Utf8 name;
        if (attrSym.inSwagNamespace(sema.ctx()))
            name.append("Swag.");
        name.append(attrSym.name(sema.ctx()));
        return name;
    }

    AstNodeRef attributeTarget(const Ast& ast, AstNodeRef targetRef)
    {
        while (targetRef.isValid())
        {
            const AstNode& target = ast.node(targetRef);
            if (const auto* attrs = target.safeCast<AstAttributeList>())
                targetRef = attrs->nodeBodyRef;
            else if (const auto* access = target.safeCast<AstAccessModifier>())
                targetRef = access->nodeWhatRef;
            else
                break;
        }

        return targetRef;
    }

    bool hasVarDeclFlag(const AstNode& varNode, AstVarDeclFlagsE flag)
    {
        if (varNode.is(AstNodeId::SingleVarDecl))
            return varNode.cast<AstSingleVarDecl>().hasFlag(flag);
        return varNode.cast<AstMultiVarDecl>().hasFlag(flag);
    }

    AttributeUsageFlags variableTargetUsage(const Sema& sema, const AstNode& varNode)
    {
        // 'Variable' means "any variable", so a parameter, a struct field and a global all
        // answer to it on top of their own, narrower kind.
        if (hasVarDeclFlag(varNode, AstVarDeclFlagsE::Parameter))
            return Runtime::AttributeUsage::FunctionParameter | Runtime::AttributeUsage::Variable;
        if (hasVarDeclFlag(varNode, AstVarDeclFlagsE::Const))
            return Runtime::AttributeUsage::Constant;

        const SemaScope& scope = sema.curScope();
        if (scope.isType())
            return Runtime::AttributeUsage::StructVariable | Runtime::AttributeUsage::Variable;
        if (scope.isLocal())
            return Runtime::AttributeUsage::Variable;
        return Runtime::AttributeUsage::GlobalVariable | Runtime::AttributeUsage::Variable;
    }

    // What the attribute list is written on. An empty result means the target is not a kind
    // 'AttrUsage' can name, so nothing is checked. A block is one of those on purpose:
    // attributes on a block are broadcast to the declarations inside, and each of those
    // declarations carries its own list and is checked there.
    AttributeUsageFlags attributeTargetUsage(const Sema& sema, const AstNode& bodyNode)
    {
        switch (bodyNode.id())
        {
            case AstNodeId::FunctionDecl:
            case AstNodeId::CompilerFunc:
                return Runtime::AttributeUsage::Function;
            case AstNodeId::StructDecl:
            case AstNodeId::UnionDecl:
            case AstNodeId::AnonymousStructDecl:
            case AstNodeId::AnonymousUnionDecl:
                return Runtime::AttributeUsage::Struct;
            case AstNodeId::EnumDecl:
                return Runtime::AttributeUsage::Enum;
            case AstNodeId::EnumValue:
                return Runtime::AttributeUsage::EnumValue;
            case AstNodeId::AliasDecl:
                return Runtime::AttributeUsage::Alias;
            case AstNodeId::SingleVarDecl:
            case AstNodeId::MultiVarDecl:
                return variableTargetUsage(sema, bodyNode);
            default:
                return {};
        }
    }

    std::string_view attributeTargetName(AttributeUsageFlags target)
    {
        if (target.has(Runtime::AttributeUsage::File))
            return "'#global'";
        if (target.has(Runtime::AttributeUsage::Function))
            return "a function";
        if (target.has(Runtime::AttributeUsage::Struct))
            return "a struct";
        if (target.has(Runtime::AttributeUsage::Enum))
            return "an enum";
        if (target.has(Runtime::AttributeUsage::EnumValue))
            return "an enum value";
        if (target.has(Runtime::AttributeUsage::Alias))
            return "an alias";
        if (target.has(Runtime::AttributeUsage::FunctionParameter))
            return "a function parameter";
        if (target.has(Runtime::AttributeUsage::Constant))
            return "a constant";
        if (target.has(Runtime::AttributeUsage::StructVariable))
            return "a struct field";
        if (target.has(Runtime::AttributeUsage::GlobalVariable))
            return "a global variable";
        return "a local variable";
    }

    Result checkAttributeUsage(Sema& sema, AstNodeRef attrRef, AttributeUsageFlags target)
    {
        const AstNode& attrNode = sema.node(attrRef);
        if (!attrNode.is(AstNodeId::Attribute))
            return Result::Continue;

        const Symbol* sym = sema.viewSymbol(attrNode.cast<AstAttribute>().nodeCallRef).sym();
        if (!sym || !sym->isAttribute())
            return Result::Continue;

        // 'All' names every declaration kind, and a file is not one: '#global' applies the
        // attribute to everything the file declares, so it has to be accepted explicitly.
        const AttributeUsageFlags declared  = declaredAttributeUsage(sema, sym->cast<SymbolFunction>());
        const bool                acceptAll = declared.has(Runtime::AttributeUsage::All) && !target.has(Runtime::AttributeUsage::File);
        if (declared.none() || acceptAll || declared.hasAny(target))
            return Result::Continue;

        auto diag = SemaError::report(sema, DiagnosticId::sema_err_attribute_usage, attrRef);
        diag.addArgument(Diagnostic::ARG_SYM, attributeDisplayName(sema, sym->cast<SymbolFunction>()));
        diag.addArgument(Diagnostic::ARG_WHAT, attributeTargetName(target));
        diag.addNote(DiagnosticId::sema_note_attribute_declared_usage);
        diag.last().addSpan(sym->codeRange(sema.ctx()));
        diag.report(sema.ctx());
        return Result::Error;
    }

    Result checkAttributeUsages(Sema& sema, const AstAttributeList& list)
    {
        const AttributeUsageFlags target = attributeTargetUsage(sema, sema.node(list.nodeBodyRef));
        if (target.none())
            return Result::Continue;

        const auto attributes = sema.ast().nodeSpan(list.spanChildrenRef);
        for (auto chunk = attributes.chunksBegin(); chunk != attributes.chunksEnd(); ++chunk)
        {
            const std::span attributeRefs(static_cast<const AstNodeRef*>(chunk->ptr), chunk->count);
            for (const AstNodeRef attributeRef : attributeRefs)
                SWC_RESULT(checkAttributeUsage(sema, attributeRef, target));
        }

        return Result::Continue;
    }

}

Result AstAccessModifier::semaPreDecl(Sema& sema) const
{
    const Token&     tok      = sema.token(codeRef());
    const bool       isMember = hasFlag(AstAccessModifierFlagsE::Member);
    const SymbolMap* symMap   = isMember ? SemaFrame::currentSymMap(sema) : nullptr;

    // A bare 'readonly' names no level, so it rides on the one already in effect: the enclosing
    // access block, or the language default when there is none.
    MemberAccessSpec spec   = isMember ? sema.frame().memberAccessFor(symMap) : MemberAccessSpec{};
    SymbolAccess     access = sema.frame().currentAccess();

    switch (tok.id)
    {
        case TokenId::KwdInternal:
            access      = SymbolAccess::Internal;
            spec.access = MemberAccess::Internal;
            break;
        case TokenId::KwdPrivate:
            access      = SymbolAccess::Private;
            spec.access = MemberAccess::Private;
            break;
        case TokenId::KwdPublic:
            access      = SymbolAccess::Public;
            spec.access = MemberAccess::Public;
            break;
        case TokenId::KwdReadOnly:
            break;
        default:
            SWC_UNREACHABLE();
    }

    if (hasFlag(AstAccessModifierFlagsE::ReadOnly))
    {
        // 'private' already withholds every write from outside the declaring type, so 'readonly'
        // on top of it restricts nothing; a spelling that changes nothing hides a misreading.
        if (spec.access == MemberAccess::Private)
        {
            SemaError::report(sema, DiagnosticId::sema_err_readonly_on_private, codeRef()).report(sema.ctx());
            return Result::Error;
        }

        spec.readOnly = true;
    }

    SemaFrame newFrame = sema.frame();
    if (isMember)
        newFrame.setCurrentMemberAccess(spec, symMap);
    newFrame.setCurrentAccess(access);
    sema.pushFramePopOnPostNode(std::move(newFrame));

    return Result::Continue;
}

Result AstAccessModifier::semaPreNode(Sema& sema) const
{
    return semaPreDecl(sema);
}

Result AstAccessModifier::semaPostNode(const Sema& sema)
{
    return semaPostDecl(sema);
}

Result AstAttrDecl::semaPreDecl(Sema& sema) const
{
    auto& sym = SemaHelpers::registerSymbol<SymbolFunction>(sema, *this, tokNameRef);
    sym.addExtraFlag(SymbolFunctionFlagsE::Attribute);

    if (sym.inSwagNamespace(sema.ctx()))
    {
        const RtAttributeFlags attrFlag = predefinedRtAttributeFlag(sema, sym.idRef());
        if (attrFlag != RtAttributeFlagsE::Zero)
            sym.setRtAttributeFlags(attrFlag);
    }

    return Result::SkipChildren;
}

Result AstAttrDecl::semaPreNode(Sema& sema) const
{
    if (sema.enteringState())
        SemaHelpers::declareSymbol(sema, *this);
    return Result::Continue;
}

Result AstAttrDecl::semaPreNodeChild(Sema& sema, const AstNodeRef& childRef) const
{
    if (childRef != nodeParamsRef)
        return Result::Continue;

    auto& sym = sema.curViewSymbol().sym()->cast<SymbolFunction>();
    sema.pushScopePopOnPostChild(SemaScopeFlagsE::Parameters, nodeParamsRef);
    sema.curScope().setSymMap(&sym);
    return Result::Continue;
}

Result AstAttrDecl::semaPostNode(Sema& sema)
{
    auto& sym = sema.curViewSymbol().sym()->cast<SymbolFunction>();
    sym.setReturnTypeRef(sema.typeMgr().typeVoid());
    const TypeRef typeRef = sema.typeMgr().addType(TypeInfo::makeFunction(&sym, TypeInfoFlagsE::Zero));
    sym.setTypeRef(typeRef);
    SWC_RESULT(SemaCheck::isValidSignature(sema, sym.parameters(), true));
    sym.setTyped(sema.ctx());
    SWC_RESULT(Match::ghosting(sema, sym));
    sym.setSemaCompleted(sema.ctx());
    return Result::Continue;
}

Result AstAttributeList::semaPreNode(Sema& sema)
{
    const AstNode* parentNode = sema.visit().parentNode();
    if (parentNode && parentNode->is(AstNodeId::CompilerGlobal))
    {
        const auto& parentGlobal = parentNode->cast<AstCompilerGlobal>();
        if (parentGlobal.mode == AstCompilerGlobal::Mode::AttributeList)
            return Result::Continue;
    }

    const auto&  node            = sema.curNode().cast<AstAttributeList>();
    const size_t attributesCount = sema.ast().spanSize(node.spanChildrenRef);

    // Adjacent lists share a target even when sema schedules them as separate jobs.
    // An enclosing block broadcasts its attributes under a different target.
    SemaFrame newFrame = sema.frame();
    newFrame.setAttributeTarget(attributeTarget(sema.ast(), node.nodeBodyRef));
    sema.pushFramePopOnPostNode(std::move(newFrame));

    if (attributesCount)
    {
        const AstNodeRef lastAttributeRef = sema.ast().nthNode(node.spanChildrenRef, attributesCount - 1);
        SemaScope*       attributeScope   = sema.pushScopePopOnPostChild(SemaScopeFlagsE::Zero, lastAttributeRef);
        addSwagUsingAttributeSymMaps(sema, *attributeScope, sema.frame().currentAttributes());
    }

    return Result::Continue;
}

Result AstAttributeList::semaPreNodeChild(Sema& sema, const AstNodeRef& childRef) const
{
    if (childRef != nodeBodyRef)
        return Result::Continue;

    if (nodeBodyRef.isInvalid())
        return Result::Continue;

    SWC_RESULT(checkAttributeUsages(sema, *this));

    const AttributeList& attributes = sema.frame().currentAttributes();
    // Lowering revisits the body after this semantic frame has gone away.
    if (!attributes.warnings.empty())
        sema.ensureSemaPayload<WarningPolicy>(sema.curNodeRef()) = attributes.warnings;
    if (!attributes.hasRtFlag(RtAttributeFlagsE::PrintAst))
        return Result::Continue;

    if (!shouldPrintAstStage(attributes, K_AST_STAGE_PRE_SEMA))
        return Result::Continue;

    printAstStage(sema, nodeBodyRef, K_AST_STAGE_PRE_SEMA);
    return Result::Continue;
}

Result AstAttributeList::semaPostNodeChild(Sema& sema, const AstNodeRef& childRef) const
{
    if (childRef != nodeBodyRef)
        return Result::Continue;

    if (nodeBodyRef.isInvalid())
        return Result::Continue;

    const AttributeList& attributes = sema.frame().currentAttributes();
    if (!attributes.hasRtFlag(RtAttributeFlagsE::PrintAst))
        return Result::Continue;

    if (!shouldPrintAstStage(attributes, K_AST_STAGE_POST_SEMA))
        return Result::Continue;

    printAstStage(sema, nodeBodyRef, K_AST_STAGE_POST_SEMA);
    return Result::Continue;
}

Result AstAttribute::semaPostNode(Sema& sema) const
{
    const AstCallExpr& callNode = sema.node(nodeCallRef).cast<AstCallExpr>();

    const SemaNodeView callView = sema.viewSymbol(nodeCallRef);
    SWC_ASSERT(callView.sym());

    AstNodeRef errorRef = nodeCallRef;
    if (callNode.nodeExprRef.isValid())
        errorRef = callNode.nodeExprRef;

    if (!callView.sym()->isAttribute())
        return SemaError::raise(sema, DiagnosticId::sema_err_not_attribute, errorRef);

    // A '#global' list has no declaration of its own to check against: it is the file.
    const AstNode* listOwner = sema.visit().parentNode(1);
    if (listOwner && listOwner->is(AstNodeId::CompilerGlobal) && listOwner->cast<AstCompilerGlobal>().mode == AstCompilerGlobal::Mode::AttributeList)
        SWC_RESULT(checkAttributeUsage(sema, sema.curNodeRef(), Runtime::AttributeUsage::File));

    const SymbolFunction& attrSym = callView.sym()->cast<SymbolFunction>();
    if (!attrSym.attributes().hasRtFlag(RtAttributeFlagsE::AttrMulti) &&
        std::ranges::any_of(sema.frame().targetAttributes(), [&](const AttributeInstance& instance) { return instance.symbol == &attrSym; }))
    {
        auto diag = SemaError::report(sema, DiagnosticId::sema_err_attribute_repeated, errorRef);
        diag.addArgument(Diagnostic::ARG_SYM, attributeDisplayName(sema, attrSym));
        diag.report(sema.ctx());
        return Result::Error;
    }

    SmallVector<AstNodeRef> args;
    callNode.collectArguments(args, sema.ast());
    SmallVector<AstNodeRef> argValues;
    Match::resolveCallArgumentValues(sema, argValues, args.span());
    SmallVector<ResolvedCallArgument> resolvedArgs;
    sema.appendResolvedCallArguments(nodeCallRef, resolvedArgs);
    SWC_RESULT(collectPredefinedAttributeData(sema, argValues.span(), resolvedArgs.span(), attrSym, sema.frame().currentAttributes()));

    const RtAttributeFlags attrFlags = attrSym.rtAttributeFlags();
    if (attrFlags != RtAttributeFlagsE::Zero)
    {
        const AttributeList& currentAttributes = sema.frame().currentAttributes();
        SWC_RESULT(validateRtAttributeConstraints(sema, currentAttributes, attrFlags, errorRef));

        // A built-in attribute is recorded as a fast-lookup rt-flag, but it must also stay
        // in the reflected attribute list so user code can query it (Reflection.hasAttribute,
        // getAttributeValue, ...). Fall through to record the attribute instance as well.
        sema.frame().currentAttributes().addRtFlag(attrFlags);

        // A signal hands its callbacks to the object that owns it: a copy would give them
        // another owner, whose type they were not written for.
        if (attrFlags.has(RtAttributeFlagsE::Signal))
            sema.frame().currentAttributes().addRtFlag(RtAttributeFlagsE::NoCopy);
    }

    AttributeInstance inst;
    inst.symbol = &attrSym;

    const auto& params           = attrSym.parameters();
    const bool  hasVariadicParam = !params.empty() && params.back()->type(sema.ctx()).isAnyVariadic();
    for (size_t i = 0; i < resolvedArgs.size(); ++i)
    {
        size_t paramIndex = i;
        if (paramIndex >= params.size())
        {
            SWC_ASSERT(hasVariadicParam);
            paramIndex = params.size() - 1;
        }

        const SymbolVariable* symParam = params[paramIndex];
        SWC_ASSERT(symParam);

        AttributeParamInstance paramInst;
        paramInst.nameIdRef       = symParam->idRef();
        const TypeInfo& paramType = symParam->type(sema.ctx());

        const ResolvedCallArgument& resolvedArg = resolvedArgs[i];
        if (resolvedArg.argRef.isValid())
        {
            const SemaNodeView argView = sema.viewConstant(resolvedArg.argRef);
            paramInst.valueCstRef      = argView.cstRef();
            SWC_RESULT(normalizeAttributeParamConstantRef(sema, paramInst.valueCstRef, paramType, resolvedArg.argRef));
        }
        else if (resolvedArg.defaultCstRef.isValid())
        {
            paramInst.valueCstRef = resolvedArg.defaultCstRef;
            SWC_RESULT(normalizeAttributeParamConstantRef(sema, paramInst.valueCstRef, paramType, nodeCallRef));
        }

        inst.params.push_back(paramInst);
    }

    sema.frame().currentAttributes().attributes.push_back(inst);
    addSwagUsingAttributeSymMaps(sema, sema.curScope(), inst);

    return Result::Continue;
}

SWC_END_NAMESPACE();
