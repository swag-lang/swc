#include "pch.h"
#include "Compiler/Sema/Type/TypeInfo.h"
#include "Backend/Runtime.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Compiler/Sema/Symbol/Symbols.h"
#include "Compiler/Sema/Type/TypeManager.h"
#include "Support/Core/Utf8Helper.h"
#include "Support/Math/Hash.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    enum class TypeNameMode
    {
        Short,
        Full,
    };

    void appendTypeName(const TaskContext& ctx, Utf8& out, const TypeInfo& typeInfo, TypeNameMode mode);

    void appendGenericStructInstanceArgs(Utf8& out, const SymbolStruct& instance, const TaskContext& ctx, const TypeNameMode mode)
    {
        SmallVector<GenericInstanceKey> args;
        if (!instance.tryGetGenericInstanceArgs(args))
            return;

        out += "!{";

        for (size_t i = 0; i < args.size(); ++i)
        {
            if (i != 0)
                out += ", ";

            if (args[i].typeRef.isValid())
            {
                const TypeInfo& argType = ctx.typeMgr().get(args[i].typeRef);
                appendTypeName(ctx, out, argType, mode);
            }
            else if (args[i].cstRef.isValid())
            {
                out += ctx.cstMgr().get(args[i].cstRef).toString(ctx);
            }
            else
            {
                out += "?";
            }
        }

        out += "}";
    }

    Symbol* typeBlockingSymbol(TaskContext& ctx, TypeRef tr)
    {
        if (!tr.isValid())
            return nullptr;

        return ctx.typeMgr().get(tr).getNotCompletedSymbol(ctx);
    }

    Symbol* directBlockingSymbol(Symbol* sym)
    {
        if (!sym || sym->isSemaCompleted())
            return nullptr;

        return sym;
    }

    bool sameFunctionTypeInfoSignature(const SymbolFunction& lhs, const SymbolFunction& rhs) noexcept
    {
        // Function types normally use symbol identity. Synthesized signatures use
        // structural identity, including parameter names in their visible type shape.
        if (!lhs.usesStructuralTypeIdentity() || !rhs.usesStructuralTypeIdentity())
            return &lhs == &rhs;

        if (!lhs.sameTypeSignature(rhs))
            return false;

        const auto& lhsParams = lhs.parameters();
        const auto& rhsParams = rhs.parameters();

        for (uint32_t i = 0; i < lhsParams.size(); ++i)
        {
            SWC_ASSERT(lhsParams[i] != nullptr);
            SWC_ASSERT(rhsParams[i] != nullptr);
            if (lhsParams[i]->idRef() != rhsParams[i]->idRef())
                return false;
        }

        return true;
    }

    bool parseImplicitAggregateItemIndex(size_t& outIndex, const std::string_view name)
    {
        // Unnamed aggregate fields are rendered as itemN. Keep the parser strict so
        // real user fields such as item01 never collide with generated positions.
        constexpr std::string_view prefix = "item";
        if (!name.starts_with(prefix) || name.size() == prefix.size())
            return false;

        const std::string_view digits = name.substr(prefix.size());
        if (digits.size() > 1 && digits.front() == '0')
            return false;

        size_t index = 0;
        for (const char c : digits)
        {
            if (c < '0' || c > '9')
                return false;

            const size_t digit = static_cast<size_t>(c - '0');
            if (index > (std::numeric_limits<size_t>::max() - digit) / 10)
                return false;

            index = index * 10 + digit;
        }

        outIndex = index;
        return true;
    }
}

TypeInfo::TypeInfo(const TypeInfo& other) :
    kind_(other.kind_),
    flags_(other.flags_)
{
    // TypeInfo stores several non-trivial payloads in a manual union. Every new
    // TypeInfoKind with owned state must be wired in copy/move/destruction here.
    switch (kind_)
    {
        case TypeInfoKind::Bool:
        case TypeInfoKind::Char:
        case TypeInfoKind::String:
        case TypeInfoKind::Void:
        case TypeInfoKind::Null:
        case TypeInfoKind::Any:
        case TypeInfoKind::Rune:
        case TypeInfoKind::CString:
        case TypeInfoKind::Variadic:
        case TypeInfoKind::TypeInfo:
            break;

        case TypeInfoKind::Int:
            payloadInt_ = other.payloadInt_;
            break;

        case TypeInfoKind::Float:
            payloadFloat_ = other.payloadFloat_;
            break;

        case TypeInfoKind::ValuePointer:
        case TypeInfoKind::BlockPointer:
        case TypeInfoKind::MoveReference:
        case TypeInfoKind::Slice:
        case TypeInfoKind::TypeValue:
        case TypeInfoKind::TypedVariadic:
        case TypeInfoKind::CodeBlock:
            payloadTypeRef_ = other.payloadTypeRef_;
            break;

        case TypeInfoKind::AggregateStruct:
        case TypeInfoKind::AggregateArray:
            std::construct_at(&payloadAggregate_.types, other.payloadAggregate_.types);
            std::construct_at(&payloadAggregate_.names, other.payloadAggregate_.names);
            break;

        case TypeInfoKind::Enum:
            payloadEnum_ = other.payloadEnum_;
            break;

        case TypeInfoKind::Struct:
            payloadStruct_ = other.payloadStruct_;
            break;

        case TypeInfoKind::Interface:
            payloadInterface_ = other.payloadInterface_;
            break;

        case TypeInfoKind::Alias:
            payloadAlias_ = other.payloadAlias_;
            break;

        case TypeInfoKind::Array:
            std::construct_at(&payloadArray_.dims, other.payloadArray_.dims);
            std::construct_at(&payloadArray_.indexTypeRefs, other.payloadArray_.indexTypeRefs);
            payloadArray_.typeRef = other.payloadArray_.typeRef;
            break;

        case TypeInfoKind::Function:
            payloadFunction_ = other.payloadFunction_;
            break;

        case TypeInfoKind::Simd:
            payloadSimd_ = other.payloadSimd_;
            break;

        default:
            SWC_UNREACHABLE();
    }
}

TypeInfo::TypeInfo(TypeInfo&& other) noexcept :
    kind_(other.kind_),
    flags_(other.flags_)
{
    switch (kind_)
    {
        case TypeInfoKind::Bool:
        case TypeInfoKind::Char:
        case TypeInfoKind::String:
        case TypeInfoKind::Void:
        case TypeInfoKind::Null:
        case TypeInfoKind::Any:
        case TypeInfoKind::Rune:
        case TypeInfoKind::CString:
        case TypeInfoKind::Variadic:
        case TypeInfoKind::TypeInfo:
            break;

        case TypeInfoKind::Int:
            payloadInt_ = other.payloadInt_;
            break;

        case TypeInfoKind::Float:
            payloadFloat_ = other.payloadFloat_;
            break;

        case TypeInfoKind::ValuePointer:
        case TypeInfoKind::BlockPointer:
        case TypeInfoKind::MoveReference:
        case TypeInfoKind::Slice:
        case TypeInfoKind::TypeValue:
        case TypeInfoKind::TypedVariadic:
        case TypeInfoKind::CodeBlock:
            payloadTypeRef_ = other.payloadTypeRef_;
            break;

        case TypeInfoKind::AggregateStruct:
        case TypeInfoKind::AggregateArray:
            std::construct_at(&payloadAggregate_.types, std::move(other.payloadAggregate_.types));
            std::construct_at(&payloadAggregate_.names, std::move(other.payloadAggregate_.names));
            break;

        case TypeInfoKind::Enum:
            payloadEnum_ = other.payloadEnum_;
            break;

        case TypeInfoKind::Struct:
            payloadStruct_ = other.payloadStruct_;
            break;

        case TypeInfoKind::Interface:
            payloadInterface_ = other.payloadInterface_;
            break;

        case TypeInfoKind::Alias:
            payloadAlias_ = other.payloadAlias_;
            break;

        case TypeInfoKind::Array:
            std::construct_at(&payloadArray_.dims, std::move(other.payloadArray_.dims));
            std::construct_at(&payloadArray_.indexTypeRefs, std::move(other.payloadArray_.indexTypeRefs));
            payloadArray_.typeRef = other.payloadArray_.typeRef;
            break;

        case TypeInfoKind::Function:
            payloadFunction_ = other.payloadFunction_;
            break;

        case TypeInfoKind::Simd:
            payloadSimd_ = other.payloadSimd_;
            break;

        default:
            SWC_UNREACHABLE();
    }
}

TypeInfo& TypeInfo::operator=(const TypeInfo& other)
{
    if (this == &other)
        return *this;

    this->~TypeInfo();
    new (this) TypeInfo(other);
    return *this;
}

TypeInfo& TypeInfo::operator=(TypeInfo&& other) noexcept
{
    if (this == &other)
        return *this;

    this->~TypeInfo();
    new (this) TypeInfo(std::move(other));
    return *this;
}

TypeInfo::~TypeInfo()
{
    switch (kind_)
    {
        case TypeInfoKind::Array:
            std::destroy_at(&payloadArray_.dims);
            std::destroy_at(&payloadArray_.indexTypeRefs);
            break;

        case TypeInfoKind::AggregateStruct:
        case TypeInfoKind::AggregateArray:
            std::destroy_at(&payloadAggregate_.types);
            std::destroy_at(&payloadAggregate_.names);
            break;

        default:
            break;
    }
}

bool TypeInfo::operator==(const TypeInfo& other) const noexcept
{
    if (kind_ != other.kind_)
        return false;
    if (flags_ != other.flags_)
        return false;

    switch (kind_)
    {
        case TypeInfoKind::Bool:
        case TypeInfoKind::Char:
        case TypeInfoKind::String:
        case TypeInfoKind::Void:
        case TypeInfoKind::Null:
        case TypeInfoKind::Any:
        case TypeInfoKind::Rune:
        case TypeInfoKind::CString:
        case TypeInfoKind::Variadic:
        case TypeInfoKind::TypeInfo:
            return true;

        case TypeInfoKind::Int:
            return payloadInt_.bits == other.payloadInt_.bits && payloadInt_.sign == other.payloadInt_.sign;
        case TypeInfoKind::Float:
            return payloadFloat_.bits == other.payloadFloat_.bits;

        case TypeInfoKind::ValuePointer:
        case TypeInfoKind::BlockPointer:
        case TypeInfoKind::MoveReference:
        case TypeInfoKind::Slice:
        case TypeInfoKind::TypeValue:
        case TypeInfoKind::TypedVariadic:
        case TypeInfoKind::CodeBlock:
            return payloadTypeRef_.typeRef == other.payloadTypeRef_.typeRef;

        case TypeInfoKind::AggregateStruct:
            if (payloadAggregate_.types.size() != other.payloadAggregate_.types.size())
                return false;
            if (payloadAggregate_.names.size() != other.payloadAggregate_.names.size())
                return false;

            for (uint32_t i = 0; i < payloadAggregate_.types.size(); ++i)
                if (payloadAggregate_.types[i] != other.payloadAggregate_.types[i] ||
                    payloadAggregate_.names[i] != other.payloadAggregate_.names[i])
                    return false;

            return true;

        case TypeInfoKind::AggregateArray:
            if (payloadAggregate_.types.size() != other.payloadAggregate_.types.size())
                return false;

            for (uint32_t i = 0; i < payloadAggregate_.types.size(); ++i)
                if (payloadAggregate_.types[i] != other.payloadAggregate_.types[i])
                    return false;

            return true;

        case TypeInfoKind::Enum:
            return payloadEnum_.sym == other.payloadEnum_.sym;
        case TypeInfoKind::Struct:
            return payloadStruct_.sym == other.payloadStruct_.sym;
        case TypeInfoKind::Interface:
            return payloadInterface_.sym == other.payloadInterface_.sym;
        case TypeInfoKind::Alias:
            return payloadAlias_.sym == other.payloadAlias_.sym;
        case TypeInfoKind::Function:
            return sameFunctionTypeInfoSignature(*payloadFunction_.sym, *other.payloadFunction_.sym);

        case TypeInfoKind::Array:
            if (payloadArray_.dims.size() != other.payloadArray_.dims.size())
                return false;
            if (payloadArray_.indexTypeRefs != other.payloadArray_.indexTypeRefs)
                return false;
            if (payloadArray_.typeRef != other.payloadArray_.typeRef)
                return false;

            for (uint32_t i = 0; i < payloadArray_.dims.size(); ++i)
                if (payloadArray_.dims[i] != other.payloadArray_.dims[i])
                    return false;

            return true;

        case TypeInfoKind::Simd:
            return payloadSimd_.laneTypeRef == other.payloadSimd_.laneTypeRef && payloadSimd_.laneCount == other.payloadSimd_.laneCount;

        default:
            SWC_UNREACHABLE();
    }
}

TypeRef TypeInfo::payloadTypeRef() const noexcept
{
    SWC_ASSERT(hasDirectPayloadTypeRef() || isAlias());
    if (isAlias())
        return payloadAlias_.sym->underlyingTypeRef();

    return payloadTypeRef_.typeRef;
}

bool TypeInfo::tryGetAggregateMemberIndexByName(size_t& outIndex, const TaskContext& ctx, const IdentifierRef name) const noexcept
{
    if (!isAggregateStruct())
        return false;

    const auto& names = payloadAggregate_.names;
    for (size_t index = 0; index < names.size(); ++index)
    {
        if (names[index].isValid() && names[index] == name)
        {
            outIndex = index;
            return true;
        }
    }

    const std::string_view nameText      = ctx.idMgr().get(name).name;
    size_t                 implicitIndex = 0;
    if (parseImplicitAggregateItemIndex(implicitIndex, nameText) && implicitIndex < names.size() && !names[implicitIndex].isValid())
    {
        outIndex = implicitIndex;
        return true;
    }

    return false;
}

TypeRef TypeInfo::unwrapAliasEnum(const TaskContext& ctx, TypeRef defaultTypeRef) const noexcept
{
    const TypeInfo* type = unwrapAliasEnumType(ctx);
    return type ? type->typeRef() : defaultTypeRef;
}

template<bool IncludeEnum>
const TypeInfo* TypeInfo::resolveAliasType(const TaskContext& ctx) const noexcept
{
    TypeRef         result = typeRef_;
    const TypeInfo* type   = this;
    while (true)
    {
        TypeRef sub = TypeRef::invalid();
        if (type->isAlias())
            sub = type->payloadAlias_.sym->underlyingTypeRef();
        else if constexpr (IncludeEnum)
        {
            if (type->isEnum())
                sub = type->payloadEnum_.sym->underlyingTypeRef();
        }

        if (sub.isInvalid())
            break;

        result = sub;
        type   = &ctx.typeMgr().get(sub);
    }

    return result == typeRef_ ? nullptr : type;
}

template const TypeInfo* TypeInfo::resolveAliasType<false>(const TaskContext& ctx) const noexcept;
template const TypeInfo* TypeInfo::resolveAliasType<true>(const TaskContext& ctx) const noexcept;

uint32_t TypeInfo::hashHeader(const TypeInfoKind kind, const TypeInfoFlags flags)
{
    const uint32_t h = Math::hash(static_cast<uint32_t>(kind));
    return Math::hashCombine(h, static_cast<uint32_t>(flags.get()));
}

uint32_t TypeInfo::hashArrayPayload(uint32_t h, const std::span<const uint64_t> dims, const TypeRef elementTypeRef, const std::span<const TypeRef> indexTypeRefs)
{
    h = Math::hashCombine(h, elementTypeRef.get());

    for (size_t i = 0; i < dims.size(); ++i)
    {
        h = Math::hashCombine(h, static_cast<uint32_t>(dims[i]));
        if (!indexTypeRefs.empty())
            h = Math::hashCombine(h, indexTypeRefs[i].get());
    }

    return h;
}

uint32_t TypeInfo::hashAggregatePayload(uint32_t h, const TypeInfoKind kind, const std::span<const TypeRef> types, const std::span<const IdentifierRef> names)
{
    if (kind == TypeInfoKind::AggregateStruct)
    {
        h = Math::hashCombine(h, static_cast<uint32_t>(types.size()));
        h = Math::hashCombine(h, static_cast<uint32_t>(names.size()));

        for (size_t i = 0; i < types.size(); ++i)
        {
            h = Math::hashCombine(h, types[i].get());
            h = Math::hashCombine(h, names[i].get());
        }

        return h;
    }

    SWC_ASSERT(kind == TypeInfoKind::AggregateArray);
    h = Math::hashCombine(h, static_cast<uint32_t>(types.size()));
    for (const TypeRef typeRef : types)
        h = Math::hashCombine(h, typeRef.get());

    return h;
}

uint32_t TypeInfo::hash() const
{
    uint32_t h = hashHeader(kind_, flags_);

    switch (kind_)
    {
        case TypeInfoKind::Bool:
        case TypeInfoKind::Char:
        case TypeInfoKind::String:
        case TypeInfoKind::Void:
        case TypeInfoKind::Any:
        case TypeInfoKind::Rune:
        case TypeInfoKind::CString:
        case TypeInfoKind::Null:
        case TypeInfoKind::Variadic:
        case TypeInfoKind::TypeInfo:
            return h;

        case TypeInfoKind::Int:
            h = Math::hashCombine(h, payloadInt_.bits);
            h = Math::hashCombine(h, static_cast<uint32_t>(payloadInt_.sign));
            return h;

        case TypeInfoKind::Float:
            h = Math::hashCombine(h, payloadFloat_.bits);
            return h;

        case TypeInfoKind::ValuePointer:
        case TypeInfoKind::BlockPointer:
        case TypeInfoKind::MoveReference:
        case TypeInfoKind::Slice:
        case TypeInfoKind::TypeValue:
        case TypeInfoKind::TypedVariadic:
        case TypeInfoKind::CodeBlock:
            h = Math::hashCombine(h, payloadTypeRef_.typeRef.get());
            return h;

        case TypeInfoKind::AggregateStruct:
        case TypeInfoKind::AggregateArray:
            return hashAggregatePayload(h, kind_, payloadAggregate_.types, payloadAggregate_.names);

        case TypeInfoKind::Enum:
            h = Math::hashCombine(h, reinterpret_cast<uintptr_t>(payloadEnum_.sym));
            return h;

        case TypeInfoKind::Struct:
            h = Math::hashCombine(h, reinterpret_cast<uintptr_t>(payloadStruct_.sym));
            return h;

        case TypeInfoKind::Interface:
            h = Math::hashCombine(h, reinterpret_cast<uintptr_t>(payloadInterface_.sym));
            return h;

        case TypeInfoKind::Alias:
            h = Math::hashCombine(h, reinterpret_cast<uintptr_t>(payloadAlias_.sym));
            return h;

        case TypeInfoKind::Function:
            h = Math::hashCombine(h, payloadFunction_.sym->typeSignatureHash());
            return h;

        case TypeInfoKind::Array:
            return hashArrayPayload(h, payloadArray_.dims, payloadArray_.typeRef, payloadArray_.indexTypeRefs);

        case TypeInfoKind::Simd:
            h = Math::hashCombine(h, payloadSimd_.laneTypeRef.get());
            h = Math::hashCombine(h, payloadSimd_.laneCount);
            return h;

        default:
            SWC_UNREACHABLE();
    }
}

namespace
{
    void appendTypeName(const TaskContext& ctx, Utf8& out, const TypeInfo& typeInfo, TypeNameMode mode);

    // Types written as a prefix constructor over an operand: '*T', '[*] T', '#move T', '[..] T', '[N] T'.
    // On these, 'const' is carried by the constructor and read-only applies to its operand.
    bool isOperandConstructor(const TypeInfo& typeInfo)
    {
        switch (typeInfo.kind())
        {
            case TypeInfoKind::ValuePointer:
            case TypeInfoKind::BlockPointer:
            case TypeInfoKind::MoveReference:
            case TypeInfoKind::Slice:
            case TypeInfoKind::Array:
                return true;

            default:
                return false;
        }
    }

    // The operand of a prefix constructor. A read-only constructor writes 'const' in front of its
    // operand, and parenthesizes an operand that is itself a constructor, because 'const' directly
    // before '*' or '[' is not part of the type grammar.
    void appendOperandName(const TaskContext& ctx, Utf8& out, const TypeInfo& constructor, const TypeInfo& operand, const TypeNameMode mode)
    {
        if (!constructor.isConst())
        {
            appendTypeName(ctx, out, operand, mode);
            return;
        }

        out += "const ";
        const bool parenthesize = isOperandConstructor(operand) && !operand.isNullable();
        if (parenthesize)
            out += "(";
        appendTypeName(ctx, out, operand, mode);
        if (parenthesize)
            out += ")";
    }

    void appendTypeName(const TaskContext& ctx, Utf8& out, const TypeInfo& typeInfo, const TypeNameMode mode)
    {
        // Type values and literals can replace their own prefix, while the
        // enclosing type's spelling stays in the shared buffer.
        const size_t start = out.size();

        if (typeInfo.isNullable())
            out += "maybe ";

        if (typeInfo.isConst() && !isOperandConstructor(typeInfo))
            out += "const ";

        switch (typeInfo.kind())
        {
            case TypeInfoKind::Bool:
                out += "bool";
                break;
            case TypeInfoKind::Char:
                out += "character";
                break;
            case TypeInfoKind::String:
                out += "string";
                break;
            case TypeInfoKind::Void:
                out += "void";
                break;
            case TypeInfoKind::Null:
                out += "null";
                break;
            case TypeInfoKind::Any:
                out += "any";
                break;
            case TypeInfoKind::Rune:
                out += "rune";
                break;
            case TypeInfoKind::CString:
                out += "cstring";
                break;

            case TypeInfoKind::CodeBlock:
            {
                const TypeInfo& type = ctx.typeMgr().get(typeInfo.payloadTypeRef());
                if (type.isVoid())
                    out += "#code";
                else
                {
                    out += "#code->";
                    appendTypeName(ctx, out, type, mode);
                }

                break;
            }

            case TypeInfoKind::TypeInfo:
                out += "typeinfo";
                break;

            case TypeInfoKind::AggregateStruct:
            {
                out.resize(start);
                const bool  positional = typeInfo.isPositionalTuple();
                const auto& aggregate  = typeInfo.payloadAggregate();
                out += positional ? "(" : "{";
                for (size_t i = 0; i < aggregate.types.size(); ++i)
                {
                    if (i)
                        out += ", ";
                    if (!positional && aggregate.names[i].isValid())
                    {
                        out += ctx.idMgr().get(aggregate.names[i]).name;
                        out += ": ";
                    }
                    appendTypeName(ctx, out, ctx.typeMgr().get(aggregate.types[i]), mode);
                }
                if (positional && aggregate.types.size() == 1)
                    out += ",";
                out += positional ? ")" : "}";
                break;
            }
            case TypeInfoKind::AggregateArray:
                out.resize(start);
                out += "array literal";
                break;

            case TypeInfoKind::Enum:
                if (mode == TypeNameMode::Full)
                    out += typeInfo.payloadSymEnum().getFullScopedName(ctx);
                else
                    out += typeInfo.payloadSymEnum().name(ctx);
                break;

            case TypeInfoKind::Struct:
            {
                const SymbolStruct& instance = typeInfo.payloadSymStruct();
                const SymbolStruct* root     = instance.genericRootOrSelf();
                SWC_ASSERT(root != nullptr);
                if (instance.hasExtraFlag(SymbolStructFlagsE::Anonymous))
                {
                    out += "{";
                    for (size_t i = 0; i < instance.fields().size(); ++i)
                    {
                        if (i)
                            out += ", ";
                        const SymbolVariable& field = *instance.fields()[i];
                        out += field.name(ctx);
                        out += ": ";
                        if (field.typeRef().isValid())
                            appendTypeName(ctx, out, ctx.typeMgr().get(field.typeRef()), mode);
                        else
                            out += "unresolved";
                    }
                    out += "}";
                    break;
                }

                if (mode == TypeNameMode::Full)
                    out += root->getFullScopedName(ctx);
                else
                    out += root->name(ctx);

                if (instance.isGenericInstance())
                    appendGenericStructInstanceArgs(out, instance, ctx, mode);

                break;
            }

            case TypeInfoKind::Interface:
                if (mode == TypeNameMode::Full)
                    out += typeInfo.payloadSymInterface().getFullScopedName(ctx);
                else
                    out += typeInfo.payloadSymInterface().name(ctx);
                break;

            case TypeInfoKind::Alias:
                if (mode == TypeNameMode::Full)
                    out += typeInfo.payloadSymAlias().getFullScopedName(ctx);
                else
                    out += typeInfo.payloadSymAlias().name(ctx);
                break;

            case TypeInfoKind::Function:
            {
                const SymbolFunction& function = typeInfo.payloadSymFunction();
                out += function.isMethod() ? "mtd" : "func";
                out += function.isClosure() ? "||" : "";
                out += "(";

                for (size_t i = 0; i < function.parameters().size(); ++i)
                {
                    if (i != 0)
                        out += ", ";

                    const SymbolVariable* param = function.parameters()[i];
                    SWC_ASSERT(param != nullptr);
                    if (param->idRef().isValid() && !param->isUnnamed())
                    {
                        out += param->name(ctx);
                        out += ": ";
                    }

                    const TypeInfo& paramType = ctx.typeMgr().get(param->typeRef());
                    appendTypeName(ctx, out, paramType, mode);
                }

                out += ")";

                if (function.returnTypeRef() != ctx.typeMgr().typeVoid())
                {
                    out += "->";
                    const TypeInfo& returnType = ctx.typeMgr().get(function.returnTypeRef());
                    appendTypeName(ctx, out, returnType, mode);
                }

                out += function.isFallible() ? " fail" : "";
                break;
            }

            case TypeInfoKind::TypeValue:
            {
                const TypeInfo& type = ctx.typeMgr().get(typeInfo.payloadTypeRef());
                if (mode == TypeNameMode::Full)
                {
                    out.resize(start);
                    appendTypeName(ctx, out, type, mode);
                    return;
                }

                out += "typeinfo(";
                appendTypeName(ctx, out, type, mode);
                out += ")";
                break;
            }

            case TypeInfoKind::ValuePointer:
            {
                const TypeInfo& type = ctx.typeMgr().get(typeInfo.payloadTypeRef());
                out += "*";
                appendOperandName(ctx, out, typeInfo, type, mode);
                break;
            }

            case TypeInfoKind::BlockPointer:
            {
                const TypeInfo& type = ctx.typeMgr().get(typeInfo.payloadTypeRef());
                out += "[*] ";
                appendOperandName(ctx, out, typeInfo, type, mode);
                break;
            }

            case TypeInfoKind::MoveReference:
            {
                const TypeInfo& type = ctx.typeMgr().get(typeInfo.payloadTypeRef());
                out += "#move ";
                appendOperandName(ctx, out, typeInfo, type, mode);
                break;
            }

            case TypeInfoKind::Int:
                if (typeInfo.payloadIntBits() == 0)
                {
                    if (typeInfo.payloadIntSign() == TypeInfo::Sign::Unsigned)
                        out += "unsigned integer";
                    else if (typeInfo.payloadIntSign() == TypeInfo::Sign::Signed)
                        out += "signed integer";
                    else
                        out += "integer";
                }
                else
                {
                    SWC_ASSERT(typeInfo.payloadIntSign() != TypeInfo::Sign::Unknown);
                    out += typeInfo.payloadIntSign() == TypeInfo::Sign::Unsigned ? "u" : "s";
                    out += std::to_string(typeInfo.payloadIntBits());
                }
                break;

            case TypeInfoKind::Float:
                if (typeInfo.payloadFloatBits() == 0)
                    out += "float";
                else
                {
                    out += "f";
                    out += std::to_string(typeInfo.payloadFloatBits());
                }
                break;

            case TypeInfoKind::Slice:
            {
                const TypeInfo& type = ctx.typeMgr().get(typeInfo.payloadTypeRef());
                out += "[..] ";
                appendOperandName(ctx, out, typeInfo, type, mode);
                break;
            }

            case TypeInfoKind::Array:
            {
                if (typeInfo.payloadArrayDims().empty())
                    out += "[?]";
                else
                {
                    out += "[";

                    for (size_t i = 0; i < typeInfo.payloadArrayDims().size(); ++i)
                    {
                        if (i != 0)
                            out += ", ";

                        const TypeRef indexTypeRef = typeInfo.payloadArrayIndexTypeRef(i);
                        if (indexTypeRef.isValid())
                            appendTypeName(ctx, out, ctx.typeMgr().get(indexTypeRef), mode);
                        else
                            out += std::to_string(typeInfo.payloadArrayDims()[i]);
                    }

                    out += "]";
                }

                const TypeInfo& elemType = ctx.typeMgr().get(typeInfo.payloadArrayElemTypeRef());
                if (!elemType.isArray() || elemType.isNullable() || typeInfo.isConst())
                    out += " ";

                appendOperandName(ctx, out, typeInfo, elemType, mode);
                break;
            }

            case TypeInfoKind::Variadic:
                out += "...";
                break;

            case TypeInfoKind::TypedVariadic:
            {
                const TypeInfo& type = ctx.typeMgr().get(typeInfo.payloadTypeRef());
                appendTypeName(ctx, out, type, mode);
                out += "...";
                break;
            }

            // The rendered name is also the cross-module export spelling, so it
            // must parse back as the same type.
            case TypeInfoKind::Simd:
            {
                const TypeInfo& laneType = ctx.typeMgr().get(typeInfo.payloadSimdLaneTypeRef());
                out += std::format("#simd [{}] ", typeInfo.payloadSimdLaneCount());
                appendTypeName(ctx, out, laneType, mode);
                break;
            }

            default:
                SWC_UNREACHABLE();
        }

    }
}

Utf8 TypeInfo::toName(const TaskContext& ctx) const
{
    Utf8 out;
    appendTypeName(ctx, out, *this, TypeNameMode::Short);
    return out;
}

Utf8 TypeInfo::toFullName(const TaskContext& ctx) const
{
    Utf8 out;
    appendTypeName(ctx, out, *this, TypeNameMode::Full);
    return out;
}

Utf8 TypeInfo::toFamily(const TaskContext& ctx) const
{
    SWC_UNUSED(ctx);

    switch (kind_)
    {
        case TypeInfoKind::Bool:
            return "bool";
        case TypeInfoKind::Char:
            return "character";
        case TypeInfoKind::String:
            return "string";
        case TypeInfoKind::Void:
            return "void";
        case TypeInfoKind::Null:
            return "null";
        case TypeInfoKind::Any:
            return "any";
        case TypeInfoKind::Rune:
            return "rune";
        case TypeInfoKind::CString:
            return "cstring";

        case TypeInfoKind::Enum:
            return "enum";
        case TypeInfoKind::Struct:
            return "struct";
        case TypeInfoKind::Interface:
            return "interface";
        case TypeInfoKind::Alias:
            return "alias";
        case TypeInfoKind::Function:
            return "function";
        case TypeInfoKind::CodeBlock:
            return "code";
        case TypeInfoKind::TypeInfo:
        case TypeInfoKind::TypeValue:
            return "typeinfo";

        case TypeInfoKind::ValuePointer:
        case TypeInfoKind::BlockPointer:
            return "pointer";
        case TypeInfoKind::MoveReference:
            return "move reference";

        case TypeInfoKind::Int:
            return "integer";
        case TypeInfoKind::Float:
            return "float";

        case TypeInfoKind::Slice:
            return "slice";
        case TypeInfoKind::Array:
            return "array";

        case TypeInfoKind::AggregateStruct:
        case TypeInfoKind::AggregateArray:
            return "aggregate";

        case TypeInfoKind::Variadic:
        case TypeInfoKind::TypedVariadic:
            return "variadic";
        case TypeInfoKind::Simd:
            return "simd vector";

        default:
            SWC_UNREACHABLE();
    }
}

Utf8 TypeInfo::toArticleFamily(const TaskContext& ctx) const
{
    return Utf8Helper::addArticleAAn(toFamily(ctx));
}

TypeInfo TypeInfo::makeBool()
{
    return TypeInfo{TypeInfoKind::Bool};
}

TypeInfo TypeInfo::makeChar()
{
    return TypeInfo{TypeInfoKind::Char};
}

TypeInfo TypeInfo::makeString(TypeInfoFlags flags)
{
    return TypeInfo{TypeInfoKind::String, flags};
}

TypeInfo TypeInfo::makeInt(uint32_t bits, Sign sign)
{
    TypeInfo ti{TypeInfoKind::Int};
    ti.payloadInt_ = {.bits = bits, .sign = sign};
    // ReSharper disable once CppSomeObjectMembersMightNotBeInitialized
    return ti;
}

TypeInfo TypeInfo::makeFloat(uint32_t bits)
{
    TypeInfo ti{TypeInfoKind::Float};
    ti.payloadFloat_ = {.bits = bits};
    // ReSharper disable once CppSomeObjectMembersMightNotBeInitialized
    return ti;
}

TypeInfo TypeInfo::makeTypeValue(TypeRef typeRef)
{
    TypeInfo ti{TypeInfoKind::TypeValue};
    ti.payloadTypeRef_ = {.typeRef = typeRef};
    // ReSharper disable once CppSomeObjectMembersMightNotBeInitialized
    return ti;
}

TypeInfo TypeInfo::makeRune()
{
    return TypeInfo{TypeInfoKind::Rune};
}

TypeInfo TypeInfo::makeAny(TypeInfoFlags flags)
{
    return TypeInfo{TypeInfoKind::Any, flags};
}

TypeInfo TypeInfo::makeVoid()
{
    return TypeInfo{TypeInfoKind::Void};
}

TypeInfo TypeInfo::makeNull()
{
    return TypeInfo{TypeInfoKind::Null};
}

TypeInfo TypeInfo::makeCString(TypeInfoFlags flags)
{
    return TypeInfo{TypeInfoKind::CString, flags};
}

TypeInfo TypeInfo::makeTypeInfo(TypeInfoFlags flags)
{
    return TypeInfo{TypeInfoKind::TypeInfo, flags};
}

TypeInfo TypeInfo::makeEnum(SymbolEnum* sym)
{
    TypeInfo ti{TypeInfoKind::Enum};
    ti.payloadEnum_.sym = sym;
    // ReSharper disable once CppSomeObjectMembersMightNotBeInitialized
    return ti;
}

TypeInfo TypeInfo::makeStruct(SymbolStruct* sym)
{
    TypeInfo ti{TypeInfoKind::Struct};
    ti.payloadStruct_.sym = sym;
    // ReSharper disable once CppSomeObjectMembersMightNotBeInitialized
    return ti;
}

TypeInfo TypeInfo::makeInterface(SymbolInterface* sym, TypeInfoFlags flags)
{
    TypeInfo ti{TypeInfoKind::Interface, flags};
    ti.payloadInterface_.sym = sym;
    // ReSharper disable once CppSomeObjectMembersMightNotBeInitialized
    return ti;
}

TypeInfo TypeInfo::makeAlias(SymbolAlias* sym)
{
    TypeInfo ti{TypeInfoKind::Alias};
    ti.payloadAlias_.sym = sym;
    // ReSharper disable once CppSomeObjectMembersMightNotBeInitialized
    return ti;
}

TypeInfo TypeInfo::makeValuePointer(TypeRef pointeeTypeRef, TypeInfoFlags flags)
{
    TypeInfo ti{TypeInfoKind::ValuePointer, flags};
    ti.payloadTypeRef_.typeRef = pointeeTypeRef;
    // ReSharper disable once CppSomeObjectMembersMightNotBeInitialized
    return ti;
}

TypeInfo TypeInfo::makeBlockPointer(TypeRef pointeeTypeRef, TypeInfoFlags flags)
{
    TypeInfo ti{TypeInfoKind::BlockPointer, flags};
    ti.payloadTypeRef_.typeRef = pointeeTypeRef;
    // ReSharper disable once CppSomeObjectMembersMightNotBeInitialized
    return ti;
}

TypeInfo TypeInfo::makeMoveReference(TypeRef pointeeTypeRef, TypeInfoFlags flags)
{
    TypeInfo ti{TypeInfoKind::MoveReference, flags};
    ti.payloadTypeRef_.typeRef = pointeeTypeRef;
    // ReSharper disable once CppSomeObjectMembersMightNotBeInitialized
    return ti;
}

TypeInfo TypeInfo::makeSlice(TypeRef pointeeTypeRef, TypeInfoFlags flags)
{
    TypeInfo ti{TypeInfoKind::Slice, flags};
    ti.payloadTypeRef_.typeRef = pointeeTypeRef;
    // ReSharper disable once CppSomeObjectMembersMightNotBeInitialized
    return ti;
}

TypeInfo TypeInfo::makeArray(const std::span<const uint64_t>& dims, TypeRef elementTypeRef, TypeInfoFlags flags, const std::span<const TypeRef>& indexTypeRefs)
{
    SWC_ASSERT(indexTypeRefs.empty() || indexTypeRefs.size() == dims.size());

    TypeInfo ti{TypeInfoKind::Array, flags};
    std::construct_at(&ti.payloadArray_.dims, dims.begin(), dims.end());

    if (std::ranges::any_of(indexTypeRefs, [](TypeRef typeRef) { return typeRef.isValid(); }))
        std::construct_at(&ti.payloadArray_.indexTypeRefs, indexTypeRefs.begin(), indexTypeRefs.end());
    else
        std::construct_at(&ti.payloadArray_.indexTypeRefs);

    ti.payloadArray_.typeRef = elementTypeRef;

    // ReSharper disable once CppSomeObjectMembersMightNotBeInitialized
    return ti;
}

bool TypeInfo::isPositionalTuple() const noexcept
{
    return isAggregateStruct() && !payloadAggregate_.names.empty() && std::ranges::all_of(payloadAggregate_.names, [](IdentifierRef name) { return name.isInvalid(); });
}

TypeInfo TypeInfo::makeAggregateStruct(const std::span<const IdentifierRef>& names, const std::span<const TypeRef>& types)
{
    SWC_ASSERT(types.size() == names.size());

    TypeInfo ti{TypeInfoKind::AggregateStruct, TypeInfoFlagsE::Zero};
    std::construct_at(&ti.payloadAggregate_.types, types.begin(), types.end());
    std::construct_at(&ti.payloadAggregate_.names, names.begin(), names.end());

    // ReSharper disable once CppSomeObjectMembersMightNotBeInitialized
    return ti;
}

TypeInfo TypeInfo::makeAggregateArray(const std::span<const TypeRef>& types)
{
    TypeInfo ti{TypeInfoKind::AggregateArray, TypeInfoFlagsE::Const};
    std::construct_at(&ti.payloadAggregate_.types, types.begin(), types.end());
    std::construct_at(&ti.payloadAggregate_.names);

    // ReSharper disable once CppSomeObjectMembersMightNotBeInitialized
    return ti;
}

TypeInfo TypeInfo::makeFunction(SymbolFunction* sym, TypeInfoFlags flags)
{
    TypeInfo ti{TypeInfoKind::Function, flags};
    ti.payloadFunction_.sym = sym;
    // ReSharper disable once CppSomeObjectMembersMightNotBeInitialized
    return ti;
}

TypeInfo TypeInfo::makeVariadic()
{
    return TypeInfo{TypeInfoKind::Variadic};
}

TypeInfo TypeInfo::makeTypedVariadic(TypeRef typeRef)
{
    TypeInfo ti{TypeInfoKind::TypedVariadic};
    ti.payloadTypeRef_ = {.typeRef = typeRef};
    // ReSharper disable once CppSomeObjectMembersMightNotBeInitialized
    return ti;
}

TypeInfo TypeInfo::makeCodeBlock(TypeRef typeRef)
{
    TypeInfo ti{TypeInfoKind::CodeBlock};
    ti.payloadTypeRef_ = {.typeRef = typeRef};
    // ReSharper disable once CppSomeObjectMembersMightNotBeInitialized
    return ti;
}

TypeInfo TypeInfo::makeSimd(TypeRef laneTypeRef, uint32_t laneCount, TypeInfoFlags flags)
{
    TypeInfo ti{TypeInfoKind::Simd, flags};
    ti.payloadSimd_ = {.laneTypeRef = laneTypeRef, .laneCount = laneCount};
    // ReSharper disable once CppSomeObjectMembersMightNotBeInitialized
    return ti;
}

uint64_t TypeInfo::arrayTotalElementCount(uint64_t count) const
{
    for (const uint64_t dim : payloadArrayDims())
        count *= dim;

    return count;
}

uint64_t TypeInfo::sliceCountFromArrayCast(TaskContext& ctx, const TypeInfo& dstElementType) const
{
    const uint64_t dstElementSize = dstElementType.sizeOf(ctx);
    if (dstElementSize)
        return sizeOf(ctx) / dstElementSize;

    return arrayTotalElementCount();
}

uint64_t TypeInfo::sizeOf(TaskContext& ctx) const
{
    switch (kind_)
    {
        case TypeInfoKind::Void:
            return 0;

        case TypeInfoKind::Bool:
            return 1;

        case TypeInfoKind::Char:
        case TypeInfoKind::Rune:
            return 4;

        case TypeInfoKind::Int:
            return payloadInt_.bits / 8;
        case TypeInfoKind::Float:
            return payloadFloat_.bits / 8;

        case TypeInfoKind::CString:
        case TypeInfoKind::ValuePointer:
        case TypeInfoKind::BlockPointer:
        case TypeInfoKind::MoveReference:
        case TypeInfoKind::Null:
        case TypeInfoKind::TypeInfo:
        case TypeInfoKind::CodeBlock:
            return 8;

        case TypeInfoKind::Function:
            return isLambdaClosure() ? sizeof(Runtime::ClosureValue) : 8;

        case TypeInfoKind::Slice:
        case TypeInfoKind::String:
        case TypeInfoKind::Interface:
        case TypeInfoKind::Any:
            return 16;

        case TypeInfoKind::Array:
        {
            uint64_t count = ctx.typeMgr().get(payloadArray_.typeRef).sizeOf(ctx);

            for (const uint64_t d : payloadArray_.dims)
                count *= d;

            return count;
        }

        case TypeInfoKind::Simd:
            return ctx.typeMgr().get(payloadSimd_.laneTypeRef).sizeOf(ctx) * payloadSimd_.laneCount;

        case TypeInfoKind::Struct:
            return payloadSymStruct().sizeOf();
        case TypeInfoKind::Enum:
            return payloadSymEnum().sizeOf(ctx);
        case TypeInfoKind::Alias:
            return payloadSymAlias().sizeOf(ctx);

        case TypeInfoKind::Variadic:
        case TypeInfoKind::TypedVariadic:
            return 0;

        case TypeInfoKind::TypeValue:
            return ctx.typeMgr().get(payloadTypeRef_.typeRef).sizeOf(ctx);

        case TypeInfoKind::AggregateStruct:
        case TypeInfoKind::AggregateArray:
        {
            uint64_t size  = 0;
            uint32_t align = 1;

            for (const TypeRef tr : payloadAggregate_.types)
            {
                const TypeInfo& ty = ctx.typeMgr().get(tr);
                const uint64_t  s  = ty.sizeOf(ctx);
                if (!s)
                    continue;

                const uint32_t a = std::max<uint32_t>(ty.alignOf(ctx), 1);

                align = std::max(align, a);
                size  = ((size + static_cast<uint64_t>(a) - 1) / static_cast<uint64_t>(a)) * static_cast<uint64_t>(a);
                size += s;
            }

            size = ((size + static_cast<uint64_t>(align) - 1) / static_cast<uint64_t>(align)) * static_cast<uint64_t>(align);
            return size;
        }

        default:
            SWC_UNREACHABLE();
    }
}

uint32_t TypeInfo::alignOf(TaskContext& ctx) const
{
    switch (kind_)
    {
        case TypeInfoKind::Void:
            return 0;

        case TypeInfoKind::Bool:
            return 1;

        case TypeInfoKind::Char:
        case TypeInfoKind::Rune:
            return 4;

        case TypeInfoKind::Int:
        case TypeInfoKind::Float:
            return static_cast<uint32_t>(sizeOf(ctx));

        case TypeInfoKind::CString:
        case TypeInfoKind::ValuePointer:
        case TypeInfoKind::BlockPointer:
        case TypeInfoKind::MoveReference:
        case TypeInfoKind::Slice:
        case TypeInfoKind::String:
        case TypeInfoKind::Interface:
        case TypeInfoKind::Any:
        case TypeInfoKind::Null:
        case TypeInfoKind::Variadic:
        case TypeInfoKind::TypedVariadic:
        case TypeInfoKind::TypeInfo:
        case TypeInfoKind::CodeBlock:
            return 8;

        case TypeInfoKind::Function:
            return isLambdaClosure() ? alignof(Runtime::ClosureValue) : 8;

        case TypeInfoKind::AggregateStruct:
        case TypeInfoKind::AggregateArray:
        {
            uint32_t align = 1;
            for (const TypeRef tr : payloadAggregate_.types)
                align = std::max(align, ctx.typeMgr().get(tr).alignOf(ctx));

            return align;
        }

        case TypeInfoKind::Array:
            return ctx.typeMgr().get(payloadArray_.typeRef).alignOf(ctx);

        case TypeInfoKind::Simd:
            return 16;

        case TypeInfoKind::Struct:
            return payloadSymStruct().alignment();
        case TypeInfoKind::Enum:
            return payloadSymEnum().underlyingType(ctx).alignOf(ctx);
        case TypeInfoKind::Alias:
            return payloadSymAlias().alignOf(ctx);

        case TypeInfoKind::TypeValue:
            return ctx.typeMgr().get(payloadTypeRef_.typeRef).alignOf(ctx);

        default:
            SWC_UNREACHABLE();
    }
}

bool TypeInfo::isCompleted(TaskContext& ctx) const
{
    switch (kind_)
    {
        case TypeInfoKind::Struct:
            return payloadSymStruct().isSemaCompleted() && payloadSymStruct().hasConcreteLayout();
        case TypeInfoKind::Enum:
            return payloadSymEnum().isSemaCompleted();
        case TypeInfoKind::Interface:
            return payloadSymInterface().isSemaCompleted();
        case TypeInfoKind::Alias:
            return payloadSymAlias().isSemaCompleted();

        case TypeInfoKind::Array:
            return ctx.typeMgr().get(payloadArray_.typeRef).isCompleted(ctx);

        case TypeInfoKind::Function:
        {
            if (payloadFunction_.sym->returnTypeRef().isValid() && !ctx.typeMgr().get(payloadFunction_.sym->returnTypeRef()).isCompleted(ctx))
                return false;

            for (const auto& param : payloadFunction_.sym->parameters())
                if (!ctx.typeMgr().get(param->typeRef()).isCompleted(ctx))
                    return false;

            return true;
        }

        case TypeInfoKind::TypeValue:
            return ctx.typeMgr().get(payloadTypeRef_.typeRef).isCompleted(ctx);
        case TypeInfoKind::TypedVariadic:
            return ctx.typeMgr().get(payloadTypeRef_.typeRef).isCompleted(ctx);
        case TypeInfoKind::CodeBlock:
            return ctx.typeMgr().get(payloadTypeRef_.typeRef).isCompleted(ctx);

        case TypeInfoKind::AggregateStruct:
        case TypeInfoKind::AggregateArray:
            for (const TypeRef tr : payloadAggregate_.types)
                if (!ctx.typeMgr().get(tr).isCompleted(ctx))
                    return false;

            return true;

        default:
            break;
    }

    return true;
}

Symbol* TypeInfo::getSymbol() const
{
    switch (kind_)
    {
        case TypeInfoKind::Struct:
            return &payloadSymStruct();
        case TypeInfoKind::Enum:
            return &payloadSymEnum();
        case TypeInfoKind::Interface:
            return &payloadSymInterface();
        case TypeInfoKind::Alias:
            return &payloadSymAlias();
        case TypeInfoKind::Function:
            return &payloadSymFunction();
        default:
            break;
    }

    return nullptr;
}

Symbol* TypeInfo::getNotCompletedSymbol(TaskContext& ctx) const
{
    switch (kind_)
    {
        case TypeInfoKind::Struct:
        {
            auto& symStruct = payloadSymStruct();
            if (symStruct.isSemaCompleted() && symStruct.hasConcreteLayout())
                return nullptr;

            return &symStruct;
        }

        case TypeInfoKind::Enum:
            return directBlockingSymbol(&payloadSymEnum());
        case TypeInfoKind::Interface:
            return directBlockingSymbol(&payloadSymInterface());
        case TypeInfoKind::Alias:
            return directBlockingSymbol(&payloadSymAlias());

        case TypeInfoKind::Function:
        {
            if (Symbol* sym = typeBlockingSymbol(ctx, payloadFunction_.sym->returnTypeRef()))
                return sym;

            for (const auto& param : payloadFunction_.sym->parameters())
            {
                if (Symbol* sym = typeBlockingSymbol(ctx, param->typeRef()))
                    return sym;
            }

            // Function-type completeness depends only on the signature. A callable descriptor
            // may have no declaration or body, so waiting on its symbol invents dependencies.
            return nullptr;
        }

        case TypeInfoKind::Array:
            return typeBlockingSymbol(ctx, payloadArray_.typeRef);

        case TypeInfoKind::TypeValue:
        case TypeInfoKind::TypedVariadic:
        case TypeInfoKind::CodeBlock:
            return typeBlockingSymbol(ctx, payloadTypeRef_.typeRef);

        case TypeInfoKind::AggregateStruct:
        case TypeInfoKind::AggregateArray:
            for (const TypeRef tr : payloadAggregate_.types)
                if (Symbol* sym = typeBlockingSymbol(ctx, tr))
                    return sym;

            return nullptr;

        default:
            break;
    }

    return nullptr;
}

bool TypeInfo::isSupportsNullableQualifier() const noexcept
{
    switch (kind_)
    {
        case TypeInfoKind::ValuePointer:
        case TypeInfoKind::BlockPointer:
        case TypeInfoKind::Slice:
        case TypeInfoKind::String:
        case TypeInfoKind::CString:
        case TypeInfoKind::Any:
        case TypeInfoKind::TypeInfo:
        case TypeInfoKind::Function:
        case TypeInfoKind::Interface:
            return true;

        default:
            return false;
    }
}

bool TypeInfo::isEnumFlags() const noexcept
{
    return isEnum() && payloadEnum_.sym->isEnumFlags();
}

bool TypeInfo::isLambdaClosure() const noexcept
{
    return isFunction() && payloadFunction_.sym->hasExtraFlag(SymbolFunctionFlagsE::Closure);
}

bool TypeInfo::isLambdaMethod() const noexcept
{
    return isFunction() && payloadFunction_.sym->hasExtraFlag(SymbolFunctionFlagsE::Method);
}

bool TypeInfo::isAnyTypeInfo(const TaskContext& ctx) const noexcept
{
    if (isTypeInfo())
        return true;

    if (isAlias())
        return ctx.typeMgr().get(payloadSymAlias().underlyingTypeRef()).isAnyTypeInfo(ctx);

    if (!isConst())
        return false;
    if (!isValuePointer())
        return false;

    const TypeInfo& type = ctx.typeMgr().get(payloadTypeRef_.typeRef);
    if (!type.isStruct())
        return false;

    return type.payloadSymStruct().hasExtraFlag(SymbolStructFlagsE::TypeInfo);
}

bool TypeInfo::isPointerLikeAliasAware(const TaskContext& ctx) const noexcept
{
    if (isPointerLike())
        return true;

    if (!isAlias())
        return false;

    return ctx.typeMgr().get(payloadSymAlias().underlyingTypeRef()).isPointerLikeAliasAware(ctx);
}

bool TypeInfo::isConvertibleToBoolAliasAware(const TaskContext& ctx) const noexcept
{
    if (isConvertibleToBool())
        return true;

    if (!isAlias())
        return false;

    return ctx.typeMgr().get(payloadSymAlias().underlyingTypeRef()).isConvertibleToBoolAliasAware(ctx);
}

TypeRef TypeInfo::unwrap(const TaskContext& ctx, TypeRef defaultTypeRef, TypeExpand expandFlags) const noexcept
{
    SWC_ASSERT(typeRef_.isValid());

    TypeRef         result = typeRef_;
    const TypeInfo* type   = this;

    while (true)
    {
        const TypeInfo& ty  = *type;
        TypeRef         sub = TypeRef::invalid();

        if (expandFlags.has(TypeExpandE::Alias) && ty.isAlias())
            sub = ty.payloadAlias_.sym->underlyingTypeRef();
        else if (expandFlags.has(TypeExpandE::Enum) && ty.isEnum())
            sub = ty.payloadEnum_.sym->underlyingTypeRef();
        else if (expandFlags.has(TypeExpandE::Pointer) && ty.isAnyPointer())
            sub = ty.payloadTypeRef_.typeRef;
        else if (expandFlags.has(TypeExpandE::Array) && ty.isArray())
            sub = ty.payloadArray_.typeRef;
        else if (expandFlags.has(TypeExpandE::Slice) && ty.isSlice())
            sub = ty.payloadTypeRef_.typeRef;
        else if (expandFlags.has(TypeExpandE::Variadic) && ty.isTypedVariadic())
            sub = ty.payloadTypeRef_.typeRef;
        else if (expandFlags.has(TypeExpandE::Function) && ty.isFunction())
            sub = ty.payloadFunction_.sym->returnTypeRef();

        if (sub.isInvalid())
            break;

        result = sub;
        type   = &ctx.typeMgr().get(sub);
    }

    if (result == typeRef_)
        return defaultTypeRef;

    return result;
}

TypeRef TypeInfo::dereferenceTypeRef(const TaskContext& ctx) const
{
    SWC_UNUSED(ctx);
    SWC_ASSERT(isPointerOrReference());
    return payloadTypeRef();
}

// ReSharper disable once CppPossiblyUninitializedMember
TypeInfo::TypeInfo(TypeInfoKind kind, TypeInfoFlags flags) :
    kind_(kind),
    flags_(flags)
{
}

SWC_END_NAMESPACE();
