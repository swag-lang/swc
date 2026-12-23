#include "pch.h"
#include "Compiler/Sema/Helpers/SemaHelpers.h"
#include "Compiler/Parser/Ast/AstNodes.h"
#include "Compiler/Sema/Constant/ConstantHelpers.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Compiler/Sema/Constant/ConstantValue.h"
#include "Compiler/Sema/Core/CodeGenLoweringPayload.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Sema/Helpers/SemaCheck.h"
#include "Compiler/Sema/Helpers/SemaError.h"
#include "Compiler/Sema/Helpers/SemaRuntime.h"
#include "Compiler/Sema/Match/Match.h"
#include "Compiler/Sema/Match/MatchContext.h"
#include "Compiler/Sema/Symbol/Symbol.Struct.h"
#include "Compiler/Sema/Symbol/Symbol.h"
#include "Compiler/Sema/Type/TypeManager.h"
#include "Support/Math/Helpers.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    bool isTypeSyntaxNode(const AstNode& node)
    {
        switch (node.id())
        {
            case AstNodeId::BuiltinType:
            case AstNodeId::NamedType:
            case AstNodeId::QualifiedType:
            case AstNodeId::ArrayType:
            case AstNodeId::TupleType:
            case AstNodeId::SliceType:
            case AstNodeId::MoveRefType:
            case AstNodeId::ValuePointerType:
            case AstNodeId::BlockPointerType:
            case AstNodeId::VariadicType:
            case AstNodeId::TypedVariadicType:
            case AstNodeId::CodeType:
            case AstNodeId::CurrentReturnType:
            case AstNodeId::LambdaType:
            case AstNodeId::CompilerTypeExpr:
                return true;

            default:
                return false;
        }
    }

    bool intLikeConstantFitsType(const ConstantValue& cst, const TypeInfo& targetType)
    {
        SWC_ASSERT(targetType.isIntLike());

        ApsInt         value      = cst.getIntLike();
        const uint32_t targetBits = targetType.payloadIntLikeBits();
        const uint32_t valueBits  = value.bitWidth();
        const uint32_t checkBits  = (valueBits > targetBits + 1) ? valueBits : (targetBits + 1);
        const bool     isUnsigned = targetType.isIntLikeUnsigned();

        if (isUnsigned)
        {
            if (!value.isUnsigned() && value.isNegative())
                return false;

            if (!value.isUnsigned())
                value.setUnsigned(true);
            value.resize(checkBits);

            ApsInt maxCheck = ApsInt::maxValue(targetBits, true);
            maxCheck.resize(checkBits);

            return !value.gt(maxCheck);
        }

        if (!value.isUnsigned())
        {
            value.resize(checkBits);

            ApsInt minCheck = ApsInt::minValue(targetBits, false);
            ApsInt maxCheck = ApsInt::maxValue(targetBits, false);
            minCheck.resize(checkBits);
            maxCheck.resize(checkBits);

            return !value.lt(minCheck) && !value.gt(maxCheck);
        }

        value.resize(checkBits);

        ApsInt maxBits = ApsInt::maxValue(targetBits, true);
        maxBits.resize(checkBits);
        if (value.gt(maxBits))
            return false;

        ApsInt maxSignedU = ApsInt::maxValue(targetBits, false);
        if (!maxSignedU.isUnsigned())
            maxSignedU.setUnsigned(true);
        maxSignedU.resize(checkBits);

        return !value.gt(maxSignedU);
    }

    TypeRef deduceConcretizedAggregateArrayElementType(Sema& sema, std::span<const TypeRef> elemTypes, std::span<const ConstantRef> values);
    TypeRef deduceConcretizedAggregateStructType(Sema& sema, TypeRef typeRef, const TypeInfo& typeInfo, ConstantRef cstRef);

    bool isAggregateTypeLikeElement(Sema& sema, TypeRef typeRef)
    {
        return SemaHelpers::isTypeLikeTypeRef(sema.ctx(), typeRef);
    }

    TypeRef normalizeAggregateTypeLikeElementType(Sema& sema, TypeRef typeRef, ConstantRef cstRef)
    {
        if (!isAggregateTypeLikeElement(sema, typeRef))
            return typeRef;

        return SemaHelpers::normalizeTypeLikeValueTypeRef(sema, typeRef, cstRef, sema.ctx().state().nodeRef);
    }

    Result normalizeDefaultValueView(Sema& sema, SemaNodeView& defaultView, TypeRef targetTypeRef, TypeRef* outResolvedTypeRef = nullptr)
    {
        if (defaultView.cstRef().isInvalid() && defaultView.typeRef().isValid())
        {
            SWC_RESULT(SemaHelpers::tryMaterializeAggregateLiteralConstant(sema, defaultView.nodeRef(), defaultView.typeRef()));
            if (sema.viewConstant(defaultView.nodeRef()).hasConstant())
                defaultView.recompute(sema, SemaNodeViewPartE::Node | SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant);
        }

        if (defaultView.typeRef().isInvalid() && defaultView.cstRef().isValid())
        {
            ConstantRef newCstRef;
            SWC_RESULT(Cast::concretizeConstant(sema, newCstRef, defaultView.nodeRef(), defaultView.cstRef(), TypeInfo::Sign::Unknown));
            sema.setConstant(defaultView.nodeRef(), newCstRef);
            defaultView.recompute(sema, SemaNodeViewPartE::Node | SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant);
        }

        TypeRef resolvedTypeRef = defaultView.typeRef();
        if (targetTypeRef.isValid())
        {
            if (defaultView.typeRef().isValid())
            {
                SWC_RESULT(Cast::cast(sema, defaultView, targetTypeRef, CastKind::Initialization));
                defaultView.recompute(sema, SemaNodeViewPartE::Node | SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant);
            }

            resolvedTypeRef = targetTypeRef;
            if (outResolvedTypeRef)
                *outResolvedTypeRef = resolvedTypeRef;

            return Result::Continue;
        }

        const TypeRef concretizedTypeRef = SemaHelpers::deduceConcretizedAggregateLiteralType(sema, defaultView.typeRef(), defaultView.cstRef());
        if (concretizedTypeRef.isValid() && concretizedTypeRef != defaultView.typeRef())
        {
            SWC_RESULT(Cast::cast(sema, defaultView, concretizedTypeRef, CastKind::Initialization));
            defaultView.recompute(sema, SemaNodeViewPartE::Node | SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant);
            resolvedTypeRef = concretizedTypeRef;
        }

        if (resolvedTypeRef.isValid() && sema.typeMgr().get(resolvedTypeRef).isInt())
        {
            const TypeRef promotedTypeRef = sema.typeMgr().promote(resolvedTypeRef, resolvedTypeRef, false);
            SWC_RESULT(Cast::cast(sema, defaultView, promotedTypeRef, CastKind::Implicit));
            defaultView.recompute(sema, SemaNodeViewPartE::Node | SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant);
            resolvedTypeRef = promotedTypeRef;
        }

        if (resolvedTypeRef.isValid() && isAggregateTypeLikeElement(sema, resolvedTypeRef))
            resolvedTypeRef = SemaHelpers::normalizeTypeLikeValueTypeRef(sema, resolvedTypeRef, defaultView.cstRef(), sema.ctx().state().nodeRef);

        if (outResolvedTypeRef)
            *outResolvedTypeRef = resolvedTypeRef;

        return Result::Continue;
    }

    TypeRef runtimeTypeRefOrDeclaredSymbolTypeRef(Sema& sema, IdentifierManager::PredefinedName name)
    {
        const TypeRef typeRef = sema.typeMgr().runtimeType(name);
        if (typeRef.isValid())
            return typeRef;

        const Symbol* candidate = SemaHelpers::findPredefinedRuntimeSymbol(sema, name);
        if (candidate && candidate->typeRef().isValid())
            return candidate->typeRef();

        return TypeRef::invalid();
    }

    TypeRef specializedTypeInfoStructTypeRef(Sema& sema, TypeRef representedTypeRef)
    {
        using Pn                   = IdentifierManager::PredefinedName;
        const TypeManager& typeMgr = sema.typeMgr();
        if (!representedTypeRef.isValid())
            return runtimeTypeRefOrDeclaredSymbolTypeRef(sema, Pn::TypeInfo);

        const TypeInfo& representedType = typeMgr.get(representedTypeRef);
        if (representedType.isArrayOrAggregateArray())
            return runtimeTypeRefOrDeclaredSymbolTypeRef(sema, Pn::TypeInfoArray);
        if (representedType.isStructOrAggregateStruct())
            return runtimeTypeRefOrDeclaredSymbolTypeRef(sema, Pn::TypeInfoStruct);
        if (representedType.isEnum())
            return runtimeTypeRefOrDeclaredSymbolTypeRef(sema, Pn::TypeInfoEnum);
        if (representedType.isFunction())
            return runtimeTypeRefOrDeclaredSymbolTypeRef(sema, Pn::TypeInfoFunc);
        if (representedType.isSlice())
            return runtimeTypeRefOrDeclaredSymbolTypeRef(sema, Pn::TypeInfoSlice);
        if (representedType.isAnyPointer())
            return runtimeTypeRefOrDeclaredSymbolTypeRef(sema, Pn::TypeInfoPointer);
        if (representedType.isAlias())
            return runtimeTypeRefOrDeclaredSymbolTypeRef(sema, Pn::TypeInfoAlias);
        if (representedType.isAnyVariadic())
            return runtimeTypeRefOrDeclaredSymbolTypeRef(sema, Pn::TypeInfoVariadic);
        if (representedType.isCodeBlock())
            return runtimeTypeRefOrDeclaredSymbolTypeRef(sema, Pn::TypeInfoCodeBlock);

        return runtimeTypeRefOrDeclaredSymbolTypeRef(sema, Pn::TypeInfo);
    }

    TypeRef specializedTypeInfoPointerTypeRef(Sema& sema, TypeRef representedTypeRef)
    {
        const TypeRef structTypeRef = specializedTypeInfoStructTypeRef(sema, representedTypeRef);
        if (!structTypeRef.isValid())
            return TypeRef::invalid();

        return sema.typeMgr().addType(TypeInfo::makeValuePointer(structTypeRef, TypeInfoFlagsE::Const));
    }

    TypeRef deduceConcretizedAggregateLiteralTypeImpl(Sema& sema, TypeRef typeRef, ConstantRef cstRef)
    {
        if (!typeRef.isValid())
            return TypeRef::invalid();

        const TypeInfo& typeInfo = sema.typeMgr().get(typeRef);
        if (typeInfo.isAggregateArray())
            return SemaHelpers::deduceConcretizedAggregateArrayType(sema, typeRef, cstRef);
        if (typeInfo.isAggregateStruct())
            return deduceConcretizedAggregateStructType(sema, typeRef, typeInfo, cstRef);

        if (cstRef.isValid())
        {
            const ConstantValue& cst     = sema.cstMgr().get(cstRef);
            const TypeInfo&      cstType = sema.typeMgr().get(cst.typeRef());
            if (typeInfo.isIntUnsized() || cstType.isIntUnsized())
            {
                TypeInfo::Sign sign = typeInfo.isIntUnsized() ? typeInfo.payloadIntSign() : cstType.payloadIntSign();
                if (sign == TypeInfo::Sign::Unknown)
                {
                    ApsInt signedValue = cst.getIntLike();
                    signedValue.setSigned(true);
                    bool overflow = false;
                    TypeManager::chooseConcreteScalarWidth(signedValue.minBits(), overflow);
                    sign = overflow ? TypeInfo::Sign::Unsigned : TypeInfo::Sign::Signed;
                }

                bool           overflow = false;
                const uint32_t destBits = TypeManager::chooseConcreteScalarWidth(cst.getIntLike().minBits(), overflow);
                if (!overflow)
                    return sema.typeMgr().typeInt(destBits, sign);
            }
            else if (typeInfo.isFloatUnsized() || cstType.isFloatUnsized())
            {
                bool           overflow = false;
                const uint32_t destBits = TypeManager::chooseConcreteScalarWidth(cst.getFloat().minBits(), overflow);
                if (!overflow)
                    return sema.typeMgr().typeFloat(destBits);
            }
        }

        if (typeInfo.isIntUnsized())
        {
            TypeInfo::Sign sign = typeInfo.payloadIntSign();
            if (sign == TypeInfo::Sign::Unknown)
                sign = TypeInfo::Sign::Signed;

            return sema.typeMgr().typeInt(32, sign);
        }

        if (typeInfo.isFloatUnsized())
            return sema.typeMgr().typeF64();

        return typeRef;
    }

    TypeRef deduceConcretizedAggregateStructType(Sema& sema, TypeRef typeRef, const TypeInfo& typeInfo, ConstantRef cstRef)
    {
        TypeManager& typeMgr    = sema.typeMgr();
        const auto&  aggregate  = typeInfo.payloadAggregate();
        const auto&  fieldTypes = aggregate.types;
        const auto*  values     = static_cast<const std::vector<ConstantRef>*>(nullptr);

        if (cstRef.isValid())
        {
            const ConstantValue& cst = sema.cstMgr().get(cstRef);
            if (cst.isAggregateStruct())
                values = &cst.getAggregateStruct();
        }

        bool                 changed = false;
        SmallVector<TypeRef> concreteFieldTypes;
        concreteFieldTypes.reserve(fieldTypes.size());

        for (size_t i = 0; i < fieldTypes.size(); ++i)
        {
            const ConstantRef fieldCstRef  = values && i < values->size() ? (*values)[i] : ConstantRef::invalid();
            const TypeRef     fieldTypeRef = normalizeAggregateTypeLikeElementType(sema, deduceConcretizedAggregateLiteralTypeImpl(sema, fieldTypes[i], fieldCstRef), fieldCstRef);
            concreteFieldTypes.push_back(fieldTypeRef);
            changed = changed || fieldTypeRef != fieldTypes[i];
        }

        if (!changed)
            return typeRef;

        return typeMgr.addAggregateStructType(aggregate.names, concreteFieldTypes);
    }

    bool constantFitsArrayTarget(Sema& sema, ConstantRef cstRef, std::span<const uint64_t> dims, TypeRef elementTypeRef);

    bool constantFitsTargetType(Sema& sema, ConstantRef cstRef, TypeRef targetTypeRef)
    {
        if (!cstRef.isValid() || !targetTypeRef.isValid())
            return false;

        const ConstantValue& cst = sema.cstMgr().get(cstRef);
        if (targetTypeRef == cst.typeRef())
            return true;

        const TypeManager& typeMgr    = sema.typeMgr();
        const TypeInfo&    targetType = typeMgr.get(targetTypeRef);
        if (targetType.isArray())
            return constantFitsArrayTarget(sema, cstRef, targetType.payloadArrayDims(), targetType.payloadArrayElemTypeRef());

        const TypeInfo& cstType = typeMgr.get(cst.typeRef());
        if (targetType.isIntLike() && cstType.isIntLike())
            return intLikeConstantFitsType(cst, targetType);

        if (targetType.isFloat() && cstType.isScalarNumeric())
        {
            const TypeRef concreteTypeRef = deduceConcretizedAggregateLiteralTypeImpl(sema, cst.typeRef(), cstRef);
            return typeMgr.promote(targetTypeRef, concreteTypeRef, false) == targetTypeRef;
        }

        return false;
    }

    bool constantFitsArrayTarget(Sema& sema, ConstantRef cstRef, std::span<const uint64_t> dims, TypeRef elementTypeRef)
    {
        if (!cstRef.isValid() || dims.empty())
            return false;

        const ConstantValue& cst = sema.cstMgr().get(cstRef);
        if (!cst.isAggregateArray() || cst.getAggregateArray().size() != dims[0])
            return false;

        for (const ConstantRef valueRef : cst.getAggregateArray())
        {
            if (dims.size() == 1)
            {
                if (!constantFitsTargetType(sema, valueRef, elementTypeRef))
                    return false;

                continue;
            }

            if (!constantFitsArrayTarget(sema, valueRef, dims.subspan(1), elementTypeRef))
                return false;
        }

        return true;
    }

    TypeRef deduceConcretizedAggregateStructArrayElementType(Sema& sema, std::span<const TypeRef> elemTypes, std::span<const ConstantRef> values)
    {
        if (elemTypes.empty())
            return TypeRef::invalid();

        TypeManager&    typeMgr         = sema.typeMgr();
        const TypeInfo& firstStructType = typeMgr.get(elemTypes.front());
        if (!firstStructType.isAggregateStruct())
            return TypeRef::invalid();

        const auto&                firstAggregate = firstStructType.payloadAggregate();
        SmallVector<IdentifierRef> mergedFieldNames;
        mergedFieldNames.reserve(firstAggregate.names.size());

        for (const IdentifierRef fieldName : firstAggregate.names)
            mergedFieldNames.push_back(fieldName);

        bool namesChanged = false;
        for (size_t i = 1; i < elemTypes.size(); ++i)
        {
            const TypeInfo& structType = typeMgr.get(elemTypes[i]);
            if (!structType.isAggregateStruct())
                return TypeRef::invalid();

            const auto& aggregate = structType.payloadAggregate();
            if (aggregate.names.size() != firstAggregate.names.size() || aggregate.types.size() != firstAggregate.types.size())
                return TypeRef::invalid();

            for (size_t fieldIndex = 0; fieldIndex < aggregate.names.size(); ++fieldIndex)
            {
                const IdentifierRef incomingName = aggregate.names[fieldIndex];
                const IdentifierRef mergedName   = mergedFieldNames[fieldIndex];
                if (mergedName.isValid() && incomingName.isValid() && incomingName != mergedName)
                    return TypeRef::invalid();
                if (!mergedName.isValid() && incomingName.isValid())
                {
                    mergedFieldNames[fieldIndex] = incomingName;
                    namesChanged                 = true;
                }
            }
        }

        SmallVector<TypeRef> mergedFieldTypes;
        mergedFieldTypes.reserve(firstAggregate.types.size());
        bool changed = false;

        SmallVector<TypeRef>     fieldTypes;
        SmallVector<ConstantRef> fieldValues;

        for (size_t fieldIndex = 0; fieldIndex < firstAggregate.types.size(); ++fieldIndex)
        {
            fieldTypes.clear();
            fieldTypes.reserve(elemTypes.size());

            fieldValues.clear();
            bool hasFieldValues = !values.empty();
            if (!values.empty())
                fieldValues.reserve(elemTypes.size());

            for (size_t elemIndex = 0; elemIndex < elemTypes.size(); ++elemIndex)
            {
                const TypeInfo& aggregateType = typeMgr.get(elemTypes[elemIndex]);
                fieldTypes.push_back(aggregateType.payloadAggregate().types[fieldIndex]);

                if (values.empty())
                    continue;

                const ConstantRef elemCstRef = elemIndex < values.size() ? values[elemIndex] : ConstantRef::invalid();
                if (!elemCstRef.isValid())
                {
                    hasFieldValues = false;
                    continue;
                }

                const ConstantValue& elemCst = sema.cstMgr().get(elemCstRef);
                if (!elemCst.isAggregateStruct() || fieldIndex >= elemCst.getAggregateStruct().size())
                {
                    hasFieldValues = false;
                    continue;
                }

                fieldValues.push_back(elemCst.getAggregateStruct()[fieldIndex]);
            }

            const std::span<const ConstantRef> fieldConstants     = hasFieldValues && fieldValues.size() == elemTypes.size() ? fieldValues.span() : std::span<const ConstantRef>{};
            const TypeRef                      mergedFieldTypeRef = deduceConcretizedAggregateArrayElementType(sema, fieldTypes.span(), fieldConstants);
            if (!mergedFieldTypeRef.isValid())
                return TypeRef::invalid();

            mergedFieldTypes.push_back(mergedFieldTypeRef);
            changed = changed || mergedFieldTypeRef != firstAggregate.types[fieldIndex];
        }

        if (!changed && !namesChanged)
            return elemTypes.front();

        return typeMgr.addAggregateStructType(mergedFieldNames, mergedFieldTypes);
    }

    bool sameArrayDimensions(std::span<const uint64_t> leftDims, std::span<const uint64_t> rightDims)
    {
        if (leftDims.size() != rightDims.size())
            return false;

        for (size_t i = 0; i < leftDims.size(); ++i)
        {
            if (leftDims[i] != rightDims[i])
                return false;
        }

        return true;
    }

    TypeRef mergeConcretizedArrayTypes(Sema& sema, TypeRef leftTypeRef, TypeRef rightTypeRef)
    {
        if (!leftTypeRef.isValid() || !rightTypeRef.isValid())
            return TypeRef::invalid();

        TypeManager&    typeMgr   = sema.typeMgr();
        const TypeInfo& leftType  = typeMgr.get(leftTypeRef);
        const TypeInfo& rightType = typeMgr.get(rightTypeRef);
        if (!leftType.isArray() || !rightType.isArray())
            return TypeRef::invalid();
        if (!sameArrayDimensions(leftType.payloadArrayDims(), rightType.payloadArrayDims()))
            return TypeRef::invalid();
        if (leftType.payloadArrayIndexTypeRefs() != rightType.payloadArrayIndexTypeRefs())
            return TypeRef::invalid();

        const std::array elementTypes      = {leftType.payloadArrayElemTypeRef(), rightType.payloadArrayElemTypeRef()};
        const TypeRef    mergedElemTypeRef = deduceConcretizedAggregateArrayElementType(sema, elementTypes, {});
        if (!mergedElemTypeRef.isValid())
            return TypeRef::invalid();

        return typeMgr.addArrayType(leftType.payloadArrayDims(), mergedElemTypeRef, TypeInfoFlagsE::Zero, leftType.payloadArrayIndexTypeRefs());
    }

    TypeRef deduceConcretizedAggregateArrayElementType(Sema& sema, std::span<const TypeRef> elemTypes, std::span<const ConstantRef> values)
    {
        const TypeManager&   typeMgr = sema.typeMgr();
        SmallVector<TypeRef> concreteElemTypes;
        concreteElemTypes.reserve(elemTypes.size());

        // Prefer concrete numeric siblings before considering unsized elements.
        TypeRef resultTypeRef = TypeRef::invalid();

        for (size_t i = 0; i < elemTypes.size(); ++i)
        {
            const ConstantRef elemCstRef  = i < values.size() ? values[i] : ConstantRef::invalid();
            const TypeRef     elemTypeRef = normalizeAggregateTypeLikeElementType(sema, deduceConcretizedAggregateLiteralTypeImpl(sema, elemTypes[i], elemCstRef), elemCstRef);
            concreteElemTypes.push_back(elemTypeRef);

            const TypeInfo& originalType = typeMgr.get(elemTypes[i]);
            if (!originalType.isScalarNumeric() || originalType.isScalarUnsized())
                continue;

            if (!resultTypeRef.isValid())
            {
                resultTypeRef = elemTypeRef;
                continue;
            }

            resultTypeRef = typeMgr.promote(resultTypeRef, elemTypeRef, false);
        }

        // As in a binary operation, an unsuffixed float literal takes the type of a typed float beside
        // it, whether or not that type holds its value exactly.
        const bool hasTypedFloat = resultTypeRef.isValid() && typeMgr.get(resultTypeRef).isFloat();

        if (!resultTypeRef.isValid() && !concreteElemTypes.empty())
            resultTypeRef = concreteElemTypes[0];

        const TypeRef mergedAggregateStructTypeRef = deduceConcretizedAggregateStructArrayElementType(sema, concreteElemTypes.span(), values);
        if (mergedAggregateStructTypeRef.isValid())
            return mergedAggregateStructTypeRef;

        for (size_t i = 0; i < elemTypes.size(); ++i)
        {
            const ConstantRef elemCstRef  = i < values.size() ? values[i] : ConstantRef::invalid();
            const TypeRef     elemTypeRef = concreteElemTypes[i];
            if (!resultTypeRef.isValid())
            {
                resultTypeRef = elemTypeRef;
                continue;
            }

            if (elemTypeRef == resultTypeRef)
                continue;
            if (hasTypedFloat && typeMgr.get(elemTypes[i]).isFloatUnsized())
                continue;

            const TypeInfo& resultType = typeMgr.get(resultTypeRef);
            const TypeInfo& elemType   = typeMgr.get(elemTypeRef);
            if (isAggregateTypeLikeElement(sema, resultTypeRef) && isAggregateTypeLikeElement(sema, elemTypeRef))
            {
                if (resultType.isAnyTypeInfo(sema.ctx()))
                    continue;

                if (elemType.isAnyTypeInfo(sema.ctx()))
                {
                    resultTypeRef = elemTypeRef;
                    continue;
                }

                resultTypeRef = typeMgr.typeTypeInfo();
                continue;
            }

            if (!resultType.isScalarNumeric() || !elemType.isScalarNumeric())
            {
                if (constantFitsTargetType(sema, elemCstRef, resultTypeRef))
                    continue;

                const TypeRef mergedArrayTypeRef = mergeConcretizedArrayTypes(sema, resultTypeRef, elemTypeRef);
                if (mergedArrayTypeRef.isValid())
                {
                    resultTypeRef = mergedArrayTypeRef;
                    continue;
                }

                return TypeRef::invalid();
            }

            if (constantFitsTargetType(sema, elemCstRef, resultTypeRef))
                continue;

            resultTypeRef = typeMgr.promote(resultTypeRef, elemTypeRef, false);
        }

        return resultTypeRef;
    }

    std::span<const ConstantRef> aggregateArrayValues(Sema& sema, ConstantRef cstRef)
    {
        if (!cstRef.isValid())
            return {};

        const ConstantValue& cst = sema.cstMgr().get(cstRef);
        return cst.isAggregateArray() ? std::span<const ConstantRef>{cst.getAggregateArray()} : std::span<const ConstantRef>{};
    }
}

TypeRef SemaHelpers::deduceConcretizedAggregateLiteralType(Sema& sema, TypeRef typeRef, ConstantRef cstRef)
{
    return deduceConcretizedAggregateLiteralTypeImpl(sema, typeRef, cstRef);
}

TypeRef SemaHelpers::deduceConcretizedAggregateArrayType(Sema& sema, TypeRef typeRef, ConstantRef cstRef)
{
    TypeManager& typeMgr = sema.typeMgr();
    SWC_ASSERT(typeRef.isValid());
    SWC_ASSERT(typeMgr.get(typeRef).isAggregateArray());

    const auto& elemTypes = typeMgr.get(typeRef).payloadAggregate().types;
    if (elemTypes.empty())
        return typeRef;

    const TypeRef elemTypeRef = deduceConcretizedAggregateArrayElementType(sema, elemTypes, aggregateArrayValues(sema, cstRef));
    if (elemTypeRef.isInvalid())
        return typeRef;

    if (typeMgr.get(elemTypeRef).isAggregateArray())
        return typeRef;

    const std::array<uint64_t, 1> outerDim = {elemTypes.size()};
    return typeMgr.addArrayType(outerDim, elemTypeRef);
}

// Returns the type two array literals share when only one of them is selected at runtime.
// Their elements are deduced together, as those of a single literal: once joined, no constant is
// left to say how wide an untyped element is. An invalid ref means they share none.
TypeRef SemaHelpers::deduceJoinedAggregateArrayType(Sema& sema, const SemaNodeView& leftView, const SemaNodeView& rightView)
{
    if (!leftView.type() || !rightView.type() || !leftView.type()->isAggregateArray() || !rightView.type()->isAggregateArray())
        return TypeRef::invalid();

    const auto&  leftTypes  = leftView.type()->payloadAggregate().types;
    const auto&  rightTypes = rightView.type()->payloadAggregate().types;
    const size_t count      = leftTypes.size();
    if (!count || count != rightTypes.size())
        return TypeRef::invalid();

    const std::span<const ConstantRef> leftValues  = aggregateArrayValues(sema, leftView.cstRef());
    const std::span<const ConstantRef> rightValues = aggregateArrayValues(sema, rightView.cstRef());

    SmallVector<TypeRef>     elemTypes;
    SmallVector<ConstantRef> values;
    elemTypes.reserve(count * 2);
    values.reserve(count * 2);
    for (size_t i = 0; i < count; ++i)
    {
        elemTypes.push_back(leftTypes[i]);
        values.push_back(i < leftValues.size() ? leftValues[i] : ConstantRef::invalid());
    }
    for (size_t i = 0; i < count; ++i)
    {
        elemTypes.push_back(rightTypes[i]);
        values.push_back(i < rightValues.size() ? rightValues[i] : ConstantRef::invalid());
    }

    const TypeRef elemTypeRef = deduceConcretizedAggregateArrayElementType(sema, elemTypes.span(), values.span());
    if (elemTypeRef.isInvalid() || sema.typeMgr().get(elemTypeRef).isAggregate())
        return TypeRef::invalid();

    const std::array<uint64_t, 1> outerDim      = {count};
    const TypeRef                 joinedTypeRef = sema.typeMgr().addArrayType(outerDim, elemTypeRef);

    // A shared literal type that leads there without its constants stays open to a later context,
    // such as a slice parameter of narrower elements.
    if (leftView.typeRef() == rightView.typeRef() && deduceConcretizedAggregateArrayType(sema, leftView.typeRef(), ConstantRef::invalid()) == joinedTypeRef)
        return leftView.typeRef();

    return joinedTypeRef;
}

bool SemaHelpers::isTypeLikeTypeRef(const TaskContext& ctx, TypeRef typeRef)
{
    if (!typeRef.isValid())
        return false;

    const TypeInfo& typeInfo = ctx.typeMgr().get(typeRef);
    return typeInfo.isTypeValue() || typeInfo.isAnyTypeInfo(ctx) || ctx.typeMgr().isRuntimeTypeInfoPointer(ctx, typeRef);
}

TypeRef SemaHelpers::resolveRepresentedTypeRef(Sema& sema, const SemaNodeView& view)
{
    if (view.type() && view.type()->isTypeValue())
        return view.type()->payloadTypeRef();
    if (!view.cstRef().isValid())
        return TypeRef::invalid();

    return sema.cstMgr().makeTypeValue(sema, view.cstRef());
}

void SemaHelpers::normalizeTypeOperandToConstant(Sema& sema, SemaNodeView& view)
{
    if (!view.typeRef().isValid() || view.cstRef().isValid())
        return;

    const AstNodeRef targetRef = view.nodeRef();
    if (targetRef.isInvalid())
        return;

    const AstNode& targetNode = sema.node(targetRef);
    bool           isTypeExpr = isTypeSyntaxNode(targetNode);
    if (!isTypeExpr)
    {
        if (const auto* ident = targetNode.safeCast<AstIdentifier>())
            if (ident->hasFlag(AstIdentifierFlagsE::GenericTypeBinding))
                isTypeExpr = true;

        if (!isTypeExpr)
        {
            const SemaNodeView symbolView = sema.viewNodeTypeSymbol(targetRef);
            isTypeExpr                    = symbolView.sym() && symbolView.sym()->isType();
        }
    }

    if (!isTypeExpr)
        return;

    TypeRef typeValueRef = view.typeRef();
    if (view.type() && view.type()->isTypeValue())
        typeValueRef = view.type()->payloadTypeRef();

    const ConstantRef cstRef = sema.cstMgr().addConstant(sema.ctx(), ConstantValue::makeTypeValue(sema.ctx(), typeValueRef));
    sema.setConstant(targetRef, cstRef);
    view.recompute(sema, SemaNodeViewPartE::Node | SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant);
}

TypeRef SemaHelpers::normalizeTypeLikeValueTypeRef(Sema& sema, TypeRef typeRef, ConstantRef cstRef, AstNodeRef ownerNodeRef)
{
    if (!isTypeLikeTypeRef(sema.ctx(), typeRef))
        return typeRef;

    if (cstRef.isValid())
    {
        const ConstantValue& cst = sema.cstMgr().get(cstRef);
        if (sema.typeMgr().isRuntimeTypeInfoPointer(sema.ctx(), cst.typeRef()))
            return cst.typeRef();

        TypeRef representedTypeRef = TypeRef::invalid();
        if (cst.isTypeValue())
            representedTypeRef = cst.getTypeValue();
        else
            representedTypeRef = sema.cstMgr().makeTypeValue(sema, cstRef);

        if (representedTypeRef.isValid())
        {
            const TypeRef specializedTypeRef = specializedTypeInfoPointerTypeRef(sema, representedTypeRef);
            if (specializedTypeRef.isValid())
                return specializedTypeRef;
        }

        ConstantRef normalizedCstRef = cstRef;
        if (normalizeTypeInfoConstantRef(sema, normalizedCstRef, ownerNodeRef) == Result::Continue && normalizedCstRef.isValid())
            return sema.cstMgr().get(normalizedCstRef).typeRef();
    }

    if (sema.typeMgr().isRuntimeTypeInfoPointer(sema.ctx(), typeRef))
        return typeRef;

    const TypeInfo& typeInfo = sema.typeMgr().get(typeRef);
    if (typeInfo.isTypeValue())
    {
        const TypeRef specializedTypeRef = specializedTypeInfoPointerTypeRef(sema, typeInfo.payloadTypeRef());
        if (specializedTypeRef.isValid())
            return specializedTypeRef;
    }

    return typeInfo.isAnyTypeInfo(sema.ctx()) ? typeRef : sema.typeMgr().typeTypeInfo();
}

TypeRef SemaHelpers::preciseAnyBoxedValueTypeRef(Sema& sema, TypeRef valueTypeRef, ConstantRef valueCstRef, AstNodeRef ownerNodeRef)
{
    if (!valueTypeRef.isValid())
        return TypeRef::invalid();

    const TaskContext& ctx                 = sema.ctx();
    const auto         readonlyPayloadType = [&](TypeRef typeRef) {
        if (!valueCstRef.isValid() || sema.cstMgr().get(valueCstRef).isNull())
            return typeRef;

        // Constant Any payloads are materialized in static storage; carry that fact
        // separately so runtime type identity retains the logical value type.
        const TypeInfo& type = sema.typeMgr().get(typeRef);
        if (type.isConst() || type.hasFlag(TypeInfoFlagsE::ReadOnlyStorage))
            return typeRef;

        TypeInfo storageType = type;
        storageType.addFlag(TypeInfoFlagsE::ReadOnlyStorage);
        return sema.typeMgr().addType(storageType);
    };
    if (ownerNodeRef.isValid())
    {
        const SemaNodeView ownerView = sema.viewTypeConstant(ownerNodeRef);
        if (ownerView.typeRef().isValid() && sema.typeMgr().isRuntimeTypeInfoPointer(ctx, ownerView.typeRef()))
            return readonlyPayloadType(ownerView.typeRef());

        if (isTypeLikeTypeRef(ctx, ownerView.typeRef()))
        {
            const TypeRef representedTypeRef = resolveRepresentedTypeRef(sema, ownerView);
            if (representedTypeRef.isValid())
            {
                ConstantRef typeInfoCstRef = ConstantRef::invalid();
                if (sema.cstMgr().makeTypeInfo(sema, typeInfoCstRef, representedTypeRef, ownerNodeRef) == Result::Continue && typeInfoCstRef.isValid())
                    return readonlyPayloadType(sema.cstMgr().get(typeInfoCstRef).typeRef());
            }
        }
    }

    if (valueCstRef.isValid() && isTypeLikeTypeRef(ctx, valueTypeRef))
    {
        ConstantRef normalizedCstRef = valueCstRef;
        if (normalizeTypeInfoConstantRef(sema, normalizedCstRef, ownerNodeRef) == Result::Continue && normalizedCstRef.isValid())
            return readonlyPayloadType(sema.cstMgr().get(normalizedCstRef).typeRef());
    }

    return readonlyPayloadType(valueTypeRef);
}

Result SemaHelpers::normalizeTypeInfoConstantRef(Sema& sema, ConstantRef& ioCstRef, AstNodeRef ownerNodeRef)
{
    if (!ioCstRef.isValid())
        return Result::Continue;

    TypeRef valueTypeRef = TypeRef::invalid();
    if (ownerNodeRef.isValid())
        valueTypeRef = resolveRepresentedTypeRef(sema, sema.viewTypeConstant(ownerNodeRef));

    const ConstantValue& cst = sema.cstMgr().get(ioCstRef);
    if (!valueTypeRef.isValid())
        valueTypeRef = cst.isTypeValue() ? cst.getTypeValue() : sema.cstMgr().makeTypeValue(sema, ioCstRef);
    if (!valueTypeRef.isValid())
        return Result::Continue;

    ConstantRef typeInfoCstRef = ConstantRef::invalid();
    SWC_RESULT(sema.cstMgr().makeTypeInfo(sema, typeInfoCstRef, valueTypeRef, ownerNodeRef));
    SWC_ASSERT(typeInfoCstRef.isValid());
    ioCstRef = typeInfoCstRef;

    return Result::Continue;
}

Result SemaHelpers::deduceDefaultValueType(Sema& sema, AstNodeRef defaultValueRef, TypeRef& outTypeRef)
{
    outTypeRef = TypeRef::invalid();
    if (defaultValueRef.isInvalid())
        return Result::Continue;

    SemaNodeView defaultView = sema.viewNodeTypeConstant(defaultValueRef);
    SWC_RESULT(SemaCheck::isValueOrTypeInfo(sema, defaultView));
    SWC_RESULT(normalizeDefaultValueView(sema, defaultView, TypeRef::invalid(), &outTypeRef));

    return Result::Continue;
}

Result SemaHelpers::tryMaterializeAggregateLiteralConstant(Sema& sema, const AstNodeRef exprRef, const TypeRef typeRef)
{
    if (sema.viewConstant(exprRef).hasConstant())
        return Result::Continue;

    const TypeInfo& typeInfo = sema.typeMgr().get(typeRef);
    if (!typeInfo.isAggregateArray() && !typeInfo.isAggregateStruct())
        return Result::Continue;

    SmallVector<AstNodeRef> children;
    sema.node(exprRef).collectChildrenFromAst(children, sema.ast());
    if (children.empty())
        return Result::Continue;

    SmallVector<ConstantRef> values;
    values.reserve(children.size());

    for (const AstNodeRef childRef : children)
    {
        if (childRef.isInvalid())
            return Result::Continue;

        const SemaNodeView childView = sema.viewTypeConstant(childRef);
        if (childView.cstRef().isInvalid())
            return Result::Continue;

        values.push_back(childView.cstRef());
    }

    const ConstantValue cst = typeInfo.isAggregateArray() ? ConstantValue::makeAggregateArray(sema.ctx(), values) : ConstantValue::makeAggregateStruct(sema.ctx(), typeInfo.payloadAggregate().names, values);
    sema.setConstant(exprRef, sema.cstMgr().addConstant(sema.ctx(), cst));

    return Result::Continue;
}

Result SemaHelpers::finalizeDefaultValue(Sema& sema, AstNodeRef defaultValueRef, SymbolVariable& symVar)
{
    if (defaultValueRef.isInvalid())
        return Result::Continue;

    SemaNodeView defaultView = sema.viewNodeTypeConstant(defaultValueRef);
    SWC_RESULT(SemaCheck::isValueOrTypeInfo(sema, defaultView));

    const TypeInfo& paramType = sema.typeMgr().get(symVar.typeRef());
    if (!paramType.isCodeBlock())
        SWC_RESULT(normalizeDefaultValueView(sema, defaultView, symVar.typeRef()));

    const bool isCallerLocation = isCallerLocationDefaultInitializer(sema, defaultValueRef);
    if (!paramType.isCodeBlock() && !isCallerLocation && defaultView.cstRef().isInvalid())
        return SemaError::raiseExprNotConst(sema, defaultView.nodeRef());

    if (defaultView.cstRef().isValid())
        symVar.setDefaultValueRef(defaultView.cstRef());
    if (isCallerLocation)
        symVar.addExtraFlag(SymbolVariableFlagsE::CallerLocationDefault);

    symVar.addExtraFlag(SymbolVariableFlagsE::Initialized);

    return Result::Continue;
}

namespace
{
    IdentifierRef namedArgumentIdentifier(Sema& sema, AstNodeRef childRef)
    {
        const AstNode& childNode = sema.node(childRef);
        if (childNode.isNot(AstNodeId::NamedArgument))
            return IdentifierRef::invalid();

        return sema.idMgr().addIdentifier(sema.ctx(), childNode.codeRef());
    }

    bool resolveNamedMemberIndex(Sema& sema, const TypeInfo& targetType, IdentifierRef idRef, size_t& outIndex)
    {
        if (targetType.isStruct())
            return targetType.payloadSymStruct().tryGetFieldIndexByName(outIndex, idRef);

        return targetType.tryGetAggregateMemberIndexByName(outIndex, sema.ctx(), idRef);
    }

    bool resolveAggregateMemberSlot(SemaHelpers::AggregateChildSlot& outSlot, const TypeInfo& targetType, size_t index)
    {
        if (targetType.isAggregateStruct())
        {
            const auto& types = targetType.payloadAggregate().types;
            if (index >= types.size())
                return false;

            outSlot.index   = index;
            outSlot.typeRef = types[index];

            return true;
        }

        SWC_ASSERT(targetType.isStruct());

        const auto& fields = targetType.payloadSymStruct().fields();
        if (index >= fields.size() || !fields[index])
            return false;

        outSlot.field   = fields[index];
        outSlot.index   = index;
        outSlot.typeRef = fields[index]->typeRef();

        return true;
    }

    // Walks the literal's children in order, assigning each one its slot: a named argument
    // takes the member it names, a positional one takes the next slot no name has claimed.
    bool resolveAggregateChildIndex(Sema& sema, const TypeInfo& targetType, std::span<const AstNodeRef> children, AstNodeRef childRef, size_t memberCount, size_t& outIndex)
    {
        outIndex = 0;
        if (!memberCount)
            return false;

        std::vector<uint8_t> assigned(memberCount, 0);
        size_t               nextPos = 0;

        for (const AstNodeRef currentChildRef : children)
        {
            // A shorthand that names no member is a positional value; one that does still
            // occupies its own position, as in the aggregate-to-struct conversion.
            const IdentifierRef namedIdRef = namedArgumentIdentifier(sema, currentChildRef);
            const bool          shorthand  = SemaHelpers::fieldShorthandIdentifier(sema.ast(), currentChildRef).isValid();
            size_t              namedIndex = 0;
            const bool          resolved   = namedIdRef.isValid() && resolveNamedMemberIndex(sema, targetType, namedIdRef, namedIndex) && namedIndex < memberCount;
            if (namedIdRef.isValid() && (resolved || !shorthand))
            {
                if (!resolved)
                {
                    if (currentChildRef == childRef)
                        return false;

                    continue;
                }

                if (currentChildRef == childRef)
                {
                    outIndex = namedIndex;
                    return true;
                }

                assigned[namedIndex] = 1;
                if (shorthand && nextPos < memberCount)
                    ++nextPos;
                continue;
            }

            // The cursor never revisits a positional slot; only named bindings need marks.
            while (nextPos < memberCount && assigned[nextPos])
                ++nextPos;

            if (currentChildRef == childRef)
            {
                if (nextPos >= memberCount)
                    return false;

                outIndex = nextPos;
                return true;
            }

            if (nextPos < memberCount)
                ++nextPos;
        }

        return false;
    }

    struct RepeatedBraceField
    {
        AstNodeRef ref;
    };

    bool isDirectCallArgument(const Sema& sema)
    {
        for (size_t up = 0;; ++up)
        {
            const AstNode* parent = sema.visit().parentNode(up);
            if (!parent)
                return false;
            if (!parent->is(AstNodeId::NamedArgument) && !parent->is(AstNodeId::ParenExpr))
                return parent->is(AstNodeId::CallExpr) || parent->is(AstNodeId::IntrinsicCallExpr);
        }
    }
}

Result SemaHelpers::finalizeAggregateStruct(Sema& sema, const SmallVector<AstNodeRef>& children, bool autoNameFromIdentifiers)
{
    SmallVector<TypeRef>       memberTypes;
    SmallVector<IdentifierRef> memberNames;
    memberTypes.reserve(children.size());
    memberNames.reserve(children.size());

    bool                     allConstant = true;
    SmallVector<ConstantRef> values;
    values.reserve(children.size());

    // With a positional value the braces initialize a struct, whose field mapping reports
    // duplicates; a repeated bare identifier there is a repeated value.
    bool checkRecordNames = autoNameFromIdentifiers && std::ranges::all_of(children, [&](AstNodeRef child) { return sema.node(child).is(AstNodeId::NamedArgument) || sema.node(child).is(AstNodeId::Identifier); });

    for (const AstNodeRef& child : children)
    {
        const AstNode& childNode = sema.node(child);
        if (childNode.is(AstNodeId::NamedArgument))
            memberNames.push_back(sema.idMgr().addIdentifier(sema.ctx(), childNode.codeRef()));
        else if (autoNameFromIdentifiers && childNode.is(AstNodeId::Identifier))
            memberNames.push_back(sema.idMgr().addIdentifier(sema.ctx(), childNode.codeRef()));
        else
            memberNames.push_back(IdentifierRef::invalid());

        if (checkRecordNames && memberNames.back().isValid())
        {
            const IdentifierRef name = memberNames.back();
            if (std::ranges::find(memberNames.span().first(memberNames.size() - 1), name) != memberNames.span().first(memberNames.size() - 1).end())
            {
                const auto    bindingTypes  = sema.frame().bindingTypes();
                const TypeRef targetTypeRef = sema.frame().hasExpressionBindingTypes() ? unwrapBindingType(sema.ctx(), bindingTypes.back()) : TypeRef::invalid();
                const bool    hasStructType = targetTypeRef.isValid() && sema.typeMgr().get(targetTypeRef).isStruct();
                if (!hasStructType && !isDirectCallArgument(sema))
                {
                    Diagnostic diag = SemaError::report(sema, DiagnosticId::sema_err_record_duplicate_field, child);
                    diag.addArgument(Diagnostic::ARG_VALUE, sema.idMgr().get(name).name);
                    diag.report(sema.ctx());
                    return Result::Error;
                }

                // Overloads and struct conversion decide whether each shorthand names a field.
                sema.ensureSemaPayload<RepeatedBraceField>(sema.curNodeRef()).ref = child;
                checkRecordNames                                                  = false;
            }
        }

        const AstNodeRef valueRef = childNode.is(AstNodeId::NamedArgument) ? childNode.cast<AstNamedArgument>().nodeArgRef : child;
        SemaNodeView     view     = sema.viewTypeConstant(valueRef);

        // Typing from the selected overload reaches only direct arguments.
        // Nested .value children can still lack a type, so report inference
        // failure here instead of assuming the child is already typed.
        if (!view.typeRef().isValid())
            return SemaError::raise(sema, DiagnosticId::sema_err_cannot_infer_aggregate_field_type, child);

        // Type expressions need TypeValue constants before conversion to typeinfo fields.
        SWC_RESULT(SemaCheck::isValueOrType(sema, view));

        SWC_RESULT(SemaHelpers::materializeMovedValue(sema, view));
        if (SemaHelpers::ownsExpressionValue(sema, view.nodeRef()))
            SemaHelpers::ensureCodeGenLoweringPayload(sema, sema.curNodeRef()).ownsValue = true;

        SWC_RESULT(SemaCheck::noCopyOfNonCopyable(sema, view.nodeRef(), view.typeRef(), view.typeRef(), AstModifierFlagsE::Zero, true));

        memberTypes.push_back(view.typeRef());
        allConstant = allConstant && view.cstRef().isValid();
        values.push_back(view.cstRef());
    }

    if (allConstant)
    {
        const auto val = ConstantValue::makeAggregateStruct(sema.ctx(), memberNames, values);
        sema.setConstant(sema.curNodeRef(), sema.cstMgr().addConstant(sema.ctx(), val));
    }
    else
    {
        const TypeRef typeRef = sema.typeMgr().addAggregateStructType(memberNames, memberTypes);
        sema.setType(sema.curNodeRef(), typeRef);
    }

    sema.setIsValue(sema.curNodeRef());

    return Result::Continue;
}

AstNodeRef SemaHelpers::fieldShorthandIdentifier(const Ast& ast, AstNodeRef nodeRef)
{
    const AstNode& node = ast.node(nodeRef);
    if (node.is(AstNodeId::Identifier))
        return nodeRef;
    if (node.isNot(AstNodeId::NamedArgument))
        return AstNodeRef::invalid();

    // The parser spells a bare 'x' in braces as 'x: x' on the identifier's own token. An
    // inlined body may have replaced that identifier with the bound argument; the flag keeps
    // the shorthand, and the field name stays on the named argument's own token.
    const auto&      named  = node.cast<AstNamedArgument>();
    const AstNodeRef argRef = named.nodeArgRef;
    if (named.hasFlag(AstNamedArgumentFlagsE::Shorthand))
        return argRef;
    const AstNode& arg = ast.node(argRef);
    if (arg.is(AstNodeId::Identifier) && arg.codeRef() == node.codeRef())
        return argRef;

    return AstNodeRef::invalid();
}

namespace
{
    AstNodeRef braceLiteralRef(const Sema& sema, AstNodeRef nodeRef)
    {
        while (nodeRef.isValid() && sema.ast().hasNode(nodeRef))
        {
            const AstNode& node = sema.node(nodeRef);
            if (const auto* named = node.safeCast<AstNamedArgument>())
                nodeRef = named->nodeArgRef;
            else if (const auto* init = node.safeCast<AstInitializerExpr>())
                nodeRef = init->nodeExprRef;
            else if (const auto* paren = node.safeCast<AstParenExpr>())
                nodeRef = paren->nodeExprRef;
            else if (node.is(AstNodeId::StructLiteral) && sema.token(node.codeRef()).is(TokenId::SymLeftCurly))
                return nodeRef;
            else
                break;
        }

        return AstNodeRef::invalid();
    }
}

AstNodeRef SemaHelpers::repeatedBraceField(const Sema& sema, AstNodeRef nodeRef)
{
    const AstNodeRef literalRef = braceLiteralRef(sema, nodeRef);
    if (literalRef.isInvalid())
        return AstNodeRef::invalid();

    const auto* repeated = sema.semaPayload<RepeatedBraceField>(literalRef);
    return repeated ? repeated->ref : AstNodeRef::invalid();
}

// A brace literal holding a value that is neither 'field: value' nor a bare identifier takes
// its fields from the struct it initializes, by position.
AstNodeRef SemaHelpers::bracePositionalElement(const Sema& sema, AstNodeRef nodeRef)
{
    const AstNodeRef literalRef = braceLiteralRef(sema, nodeRef);
    if (literalRef.isInvalid())
        return AstNodeRef::invalid();

    SmallVector<AstNodeRef> children;
    AstNode::collectChildren(children, sema.ast(), sema.node(literalRef).cast<AstStructLiteral>().spanChildrenRef);
    for (const AstNodeRef childRef : children)
    {
        const AstNode& child = sema.node(childRef);
        if (child.isNot(AstNodeId::NamedArgument) && child.isNot(AstNodeId::Identifier))
            return childRef;
    }

    return AstNodeRef::invalid();
}

namespace
{
    struct DestructuringSource
    {
        TypeRef     typeRef;
        ConstantRef constantRef;
        uint64_t    offset;
    };

    Result resolvePatternFields(Sema& sema, SmallVector<SemaHelpers::DestructuringField>& out, AstNodeRef patternRef, DestructuringSource source)
    {
        source.typeRef = sema.typeMgr().unwrapAliasEnumOrSelf(sema.ctx(), source.typeRef);
        if (sema.typeMgr().get(source.typeRef).isReference())
            source.typeRef = sema.typeMgr().get(source.typeRef).payloadTypeRef();
        const TypeInfo& type = sema.typeMgr().get(source.typeRef);
        if (!type.isStructOrAggregateStruct() || (type.isStruct() && type.payloadSymStruct().isUnion()))
        {
            Diagnostic diag = SemaError::report(sema, DiagnosticId::sema_err_decomposition_not_struct, patternRef);
            diag.addArgument(Diagnostic::ARG_TYPE, source.typeRef);
            diag.report(sema.ctx());
            return Result::Error;
        }
        SWC_RESULT(sema.waitSemaCompleted(&type, patternRef));
        const auto& pattern = sema.node(patternRef).cast<AstAssignList>();
        const bool  named   = pattern.hasFlag(AstAssignListFlagsE::NamedDestructuring);
        if (type.isPositionalTuple() == named)
        {
            Diagnostic diag = SemaError::report(sema, DiagnosticId::sema_err_decomposition_kind, patternRef);
            diag.addArgument(Diagnostic::ARG_TYPE, source.typeRef);
            diag.addArgument(Diagnostic::ARG_VALUE, named ? "named" : "positional");
            diag.report(sema.ctx());
            return Result::Error;
        }

        SmallVector<AstNodeRef> children;
        sema.ast().appendNodes(children, pattern.spanChildrenRef);
        const size_t        count = type.isStruct() ? type.payloadSymStruct().fields().size() : type.payloadAggregate().types.size();
        SmallVector<size_t> indices;
        if (named)
        {
            SmallVector<TokenRef> names;
            sema.ast().appendTokens(names, pattern.spanFieldNamesRef);
            SWC_RESULT(SemaHelpers::resolveDestructuringFieldIndices(sema, indices, source.typeRef, pattern.srcViewRef(), names.span()));
        }
        else
        {
            if (children.size() != count)
            {
                const DiagnosticId id   = children.size() > count ? DiagnosticId::sema_err_decomposition_too_many_names : DiagnosticId::sema_err_decomposition_not_enough_names;
                Diagnostic         diag = SemaError::report(sema, id, children.size() > count ? children[count] : patternRef);
                diag.addArgument(Diagnostic::ARG_COUNT, static_cast<uint32_t>(count));
                diag.report(sema.ctx());
                return Result::Error;
            }
            for (size_t i = 0; i < count; ++i)
                indices.push_back(i);
        }

        SmallVector<DestructuringSource> fields;
        fields.reserve(count);
        uint64_t offset = 0;
        for (size_t i = 0; i < count; ++i)
        {
            const TypeRef   fieldTypeRef = type.isStruct() ? type.payloadSymStruct().fields()[i]->typeRef() : type.payloadAggregate().types[i];
            const TypeInfo& fieldType    = sema.typeMgr().get(fieldTypeRef);
            if (type.isStruct())
                offset = type.payloadSymStruct().fields()[i]->offset();
            else if (fieldType.sizeOf(sema.ctx()))
                offset = Math::alignUpU64(offset, std::max<uint32_t>(fieldType.alignOf(sema.ctx()), 1));
            ConstantRef constantRef = ConstantRef::invalid();
            if (source.constantRef.isValid())
            {
                const ConstantValue& constant = sema.cstMgr().get(source.constantRef);
                if (constant.isAggregateStruct())
                    constantRef = constant.getAggregateStruct()[i];
                else if (constant.isStruct())
                {
                    const auto     bytes = constant.getStruct();
                    const uint64_t size  = fieldType.sizeOf(sema.ctx());
                    SWC_ASSERT(offset + size <= bytes.size());
                    constantRef = ConstantHelpers::materializeStaticPayloadConstant(sema, fieldTypeRef, bytes.subspan(offset, size));
                }
            }
            fields.push_back({fieldTypeRef, constantRef, source.offset + offset});
            offset += fieldType.sizeOf(sema.ctx());
        }

        SmallVector<bool> selected;
        selected.resize(count, false);
        for (size_t i = 0; i < children.size(); ++i)
        {
            const size_t index   = indices[i];
            selected[index]      = true;
            const AstNode& child = sema.node(children[i]);
            if (child.is(AstNodeId::AssignList))
                SWC_RESULT(resolvePatternFields(sema, out, children[i], fields[index]));
            else
                out.push_back({children[i], fields[index].typeRef, fields[index].constantRef, fields[index].offset, child.is(AstNodeId::AssignIgnore)});
        }
        for (size_t i = 0; i < count; ++i)
        {
            if (!selected[i])
                out.push_back({AstNodeRef::invalid(), fields[i].typeRef, fields[i].constantRef, fields[i].offset, true});
        }
        return Result::Continue;
    }
}

Result SemaHelpers::resolveDestructuringPattern(Sema& sema, SmallVector<DestructuringField>& out, AstNodeRef patternRef, TypeRef sourceTypeRef, ConstantRef sourceConstantRef)
{
    out.clear();
    return resolvePatternFields(sema, out, patternRef, {sourceTypeRef, sourceConstantRef, 0});
}

bool SemaHelpers::collectRecordOrTupleFields(TaskContext& ctx, SmallVector<RecordOrTupleField>& out, TypeRef typeRef)
{
    const TypeInfo& type = ctx.typeMgr().get(typeRef).unwrapAliasTypeOrSelf(ctx);
    if (type.isStruct() && type.payloadSymStruct().hasExtraFlag(SymbolStructFlagsE::Anonymous))
    {
        const auto fields = type.payloadSymStruct().fields();
        out.reserve(out.size() + fields.size());
        for (const SymbolVariable* field : fields)
            out.push_back({field->idRef(), field->typeRef(), field->offset()});
        return true;
    }
    if (!type.isAggregateStruct())
        return false;

    const auto& aggregate = type.payloadAggregate();
    out.reserve(out.size() + aggregate.types.size());
    uint64_t offset = 0;
    for (size_t i = 0; i < aggregate.types.size(); ++i)
    {
        const TypeInfo& field = ctx.typeMgr().get(aggregate.types[i]);
        offset                = Math::alignUpU64(offset, std::max<uint32_t>(field.alignOf(ctx), 1));
        out.push_back({aggregate.names[i], aggregate.types[i], offset});
        offset += field.sizeOf(ctx);
    }
    return true;
}

bool SemaHelpers::sameRecordOrTupleShape(TaskContext& ctx, TypeRef leftTypeRef, TypeRef rightTypeRef)
{
    if (leftTypeRef == rightTypeRef)
        return true;
    SmallVector<RecordOrTupleField> leftFields;
    SmallVector<RecordOrTupleField> rightFields;
    if (!collectRecordOrTupleFields(ctx, leftFields, leftTypeRef) || !collectRecordOrTupleFields(ctx, rightFields, rightTypeRef) || leftFields.size() != rightFields.size())
        return false;
    if (leftFields.size() >= 8 && std::ranges::equal(leftFields, rightFields, {}, &RecordOrTupleField::nameRef, &RecordOrTupleField::nameRef))
    {
        for (size_t i = 0; i < leftFields.size(); ++i)
            if (!sameRecordOrTupleShape(ctx, leftFields[i].typeRef, rightFields[i].typeRef))
                return false;
        return true;
    }
    for (size_t i = 0; i < leftFields.size(); ++i)
    {
        const RecordOrTupleField* rightField = &rightFields[i];
        if (leftFields[i].nameRef.isValid())
        {
            auto match = std::ranges::find(rightFields, leftFields[i].nameRef, &RecordOrTupleField::nameRef);
            if (match == rightFields.end())
                return false;
            rightField = &*match;
        }
        else if (rightField->nameRef.isValid())
            return false;
        if (!sameRecordOrTupleShape(ctx, leftFields[i].typeRef, rightField->typeRef))
            return false;
    }
    return true;
}

Result SemaHelpers::resolveDestructuringFieldIndices(Sema& sema, SmallVector<size_t>& outIndices, TypeRef sourceTypeRef, SourceViewRef patternSrcViewRef, std::span<const TokenRef> fieldNameRefs)
{
    outIndices.clear();
    outIndices.reserve(fieldNameRefs.size());

    const TypeInfo& sourceType = sema.typeMgr().get(sourceTypeRef);
    SWC_ASSERT(sourceType.isStructOrAggregateStruct());
    const size_t sourceFieldCount = sourceType.isStruct() ? sourceType.payloadSymStruct().fields().size() : sourceType.payloadAggregate().types.size();
    const bool   useSeenMask      = sourceFieldCount <= 64;
    uint64_t     seenFields       = 0;

    for (const TokenRef fieldNameRef : fieldNameRefs)
    {
        SWC_ASSERT(fieldNameRef.isValid());

        const SourceCodeRef fieldCodeRef{patternSrcViewRef, fieldNameRef};
        const IdentifierRef fieldIdRef = sema.idMgr().addIdentifier(sema.ctx(), fieldCodeRef);

        size_t     fieldIndex = 0;
        const bool found      = sourceType.isStruct() ? sourceType.payloadSymStruct().tryGetFieldIndexByName(fieldIndex, fieldIdRef) : sourceType.tryGetAggregateMemberIndexByName(fieldIndex, sema.ctx(), fieldIdRef);
        if (!found)
        {
            Diagnostic diag = SemaError::report(sema, DiagnosticId::sema_err_decomposition_unknown_field, fieldCodeRef);
            diag.addArgument(Diagnostic::ARG_TYPE, sourceTypeRef);
            diag.addArgument(Diagnostic::ARG_VALUE, sema.idMgr().get(fieldIdRef).name);
            diag.report(sema.ctx());

            return Result::Error;
        }

        bool duplicate = false;
        if (useSeenMask)
        {
            const uint64_t bit = 1ull << fieldIndex;
            duplicate          = (seenFields & bit) != 0;
            seenFields |= bit;
        }
        else
            duplicate = std::ranges::find(outIndices, fieldIndex) != outIndices.end();

        if (duplicate)
        {
            Diagnostic diag = SemaError::report(sema, DiagnosticId::sema_err_decomposition_duplicate_field, fieldCodeRef);
            diag.addArgument(Diagnostic::ARG_VALUE, sema.idMgr().get(fieldIdRef).name);
            diag.report(sema.ctx());

            return Result::Error;
        }

        outIndices.push_back(fieldIndex);
    }

    return Result::Continue;
}

bool SemaHelpers::intrinsicInitTreatsArgsAsStructTuple(Sema& sema, TypeRef fillTypeRef, const SmallVector<AstNodeRef>& args)
{
    if (args.empty() || !fillTypeRef.isValid())
        return false;

    if (!sema.typeMgr().get(fillTypeRef).isStruct())
        return false;
    if (args.size() != 1)
        return true;

    const SemaNodeView argView = sema.viewType(args.front());
    if (!argView.type())
        return true;
    if (argView.typeRef() == fillTypeRef)
        return false;

    return !argView.type()->isStruct() && !argView.type()->isAggregateStruct();
}

Result SemaHelpers::checkDivideByZeroConstant(Sema& sema, TokenId op, AstNodeRef nodeRef, const SemaNodeView& nodeRightView)
{
    const TokenId canonicalOp = Token::canonicalBinary(op);
    if (canonicalOp != TokenId::SymSlash && canonicalOp != TokenId::SymPercent)
        return Result::Continue;

    // In an inlined body the zero may come from a bound argument. The call it replaces divides
    // at run time, after any check the body makes first, so the body keeps that runtime fault,
    // as constant folding there already declines it.
    if (!sema.isConstExprRequired() && sema.frame().currentInlinePayload() != nullptr)
        return Result::Continue;

    const TypeRef aliasTypeRef = nodeRightView.type()->unwrap(sema.ctx(), nodeRightView.typeRef(), TypeExpandE::Alias);
    SWC_ASSERT(aliasTypeRef.isValid());

    const TypeInfo& type = sema.typeMgr().get(aliasTypeRef);

    if (type.isFloat() && nodeRightView.cst()->getFloat().isZero())
        return SemaError::raiseDivZero(sema, nodeRef, nodeRightView.nodeRef());
    if (type.isIntLike() && nodeRightView.cst()->getIntLike().isZero())
        return SemaError::raiseDivZero(sema, nodeRef, nodeRightView.nodeRef());

    return Result::Continue;
}

bool SemaHelpers::isAliasPreservingNumericIntrinsic(TokenId tokenId)
{
    switch (tokenId)
    {
        case TokenId::IntrinsicAbs:
        case TokenId::IntrinsicMin:
        case TokenId::IntrinsicMax:
        case TokenId::IntrinsicRol:
        case TokenId::IntrinsicRor:
        case TokenId::IntrinsicByteSwap:
        case TokenId::IntrinsicCountOnes:
        case TokenId::IntrinsicTrailingZeros:
        case TokenId::IntrinsicLeadingZeros:
        case TokenId::IntrinsicAtomicAdd:
        case TokenId::IntrinsicAtomicAnd:
        case TokenId::IntrinsicAtomicOr:
        case TokenId::IntrinsicAtomicXor:
        case TokenId::IntrinsicAtomicXchg:
        case TokenId::IntrinsicAtomicCmpXchg:
            return true;

        default:
            return false;
    }
}

bool SemaHelpers::resolveAggregateChildSlot(Sema& sema, AggregateChildSlot& outSlot, const TypeInfo& targetType, std::span<const AstNodeRef> children, AstNodeRef childRef)
{
    outSlot = {};

    const bool isStruct = targetType.isStruct();
    if (!isStruct && !targetType.isAggregateStruct())
        return false;

    const size_t memberCount = isStruct ? targetType.payloadSymStruct().fields().size() : targetType.payloadAggregate().types.size();
    size_t       index       = 0;
    if (!resolveAggregateChildIndex(sema, targetType, children, childRef, memberCount, index) || index >= memberCount)
        return false;

    return resolveAggregateMemberSlot(outSlot, targetType, index);
}

TypeRef SemaHelpers::structuralTypeRefFromTypeNode(Sema& sema, AstNodeRef typeNodeRef)
{
    if (typeNodeRef.isInvalid())
        return TypeRef::invalid();

    // Deduction and overload matching may precede semantic type-node payloads.
    // Reconstruct structural types when the stored view is not ready.
    const TypeRef typeRef = sema.viewType(typeNodeRef).typeRef();
    if (typeRef.isValid())
        return typeRef;

    TypeManager&   typeMgr  = sema.typeMgr();
    const AstNode& typeNode = sema.node(typeNodeRef);

    if (const auto* builtinType = typeNode.safeCast<AstBuiltinType>())
        return typeMgr.builtinType(sema.token(builtinType->codeRef()).id);

    if (const auto* tupleType = typeNode.safeCast<AstTupleType>())
    {
        SmallVector<AstNodeRef> children;
        tupleType->collectChildren(children, sema.ast());
        SmallVector<TypeRef>       types;
        SmallVector<IdentifierRef> names;
        for (const AstNodeRef child : children)
        {
            const TypeRef fieldTypeRef = structuralTypeRefFromTypeNode(sema, child);
            if (fieldTypeRef.isInvalid())
                return TypeRef::invalid();
            types.push_back(fieldTypeRef);
            names.push_back(IdentifierRef::invalid());
        }
        return typeMgr.addAggregateStructType(names.span(), types.span());
    }

    if (const auto* codeType = typeNode.safeCast<AstCodeType>())
    {
        // Bare '#code' and '#code(params)' have no payload type node: void block.
        if (codeType->nodeTypeRef.isInvalid())
            return typeMgr.addType(TypeInfo::makeCodeBlock(typeMgr.typeVoid()));

        const TypeRef payloadTypeRef = structuralTypeRefFromTypeNode(sema, codeType->nodeTypeRef);
        return payloadTypeRef.isValid() ? typeMgr.addType(TypeInfo::makeCodeBlock(payloadTypeRef)) : TypeRef::invalid();
    }

    if (typeNode.is(AstNodeId::VariadicType))
        return typeMgr.typeVariadic();

    if (const auto* typedVariadicType = typeNode.safeCast<AstTypedVariadicType>())
    {
        const TypeRef elementTypeRef = structuralTypeRefFromTypeNode(sema, typedVariadicType->nodeTypeRef);
        return elementTypeRef.isValid() ? typeMgr.addType(TypeInfo::makeTypedVariadic(elementTypeRef)) : TypeRef::invalid();
    }

    if (const auto* moveRefType = typeNode.safeCast<AstMoveRefType>())
    {
        const TypeRef pointeeTypeRef = structuralTypeRefFromTypeNode(sema, moveRefType->nodePointeeTypeRef);
        return pointeeTypeRef.isValid() ? typeMgr.addType(TypeInfo::makeMoveReference(pointeeTypeRef)) : TypeRef::invalid();
    }

    if (const auto* valuePtrType = typeNode.safeCast<AstValuePointerType>())
    {
        const TypeRef pointeeTypeRef = structuralTypeRefFromTypeNode(sema, valuePtrType->nodePointeeTypeRef);
        return pointeeTypeRef.isValid() ? typeMgr.addType(TypeInfo::makeValuePointer(pointeeTypeRef)) : TypeRef::invalid();
    }

    if (const auto* blockPtrType = typeNode.safeCast<AstBlockPointerType>())
    {
        const TypeRef pointeeTypeRef = structuralTypeRefFromTypeNode(sema, blockPtrType->nodePointeeTypeRef);
        return pointeeTypeRef.isValid() ? typeMgr.addType(TypeInfo::makeBlockPointer(pointeeTypeRef)) : TypeRef::invalid();
    }

    if (const auto* sliceType = typeNode.safeCast<AstSliceType>())
    {
        const TypeRef elementTypeRef = structuralTypeRefFromTypeNode(sema, sliceType->nodePointeeTypeRef);
        return elementTypeRef.isValid() ? typeMgr.addType(TypeInfo::makeSlice(elementTypeRef)) : TypeRef::invalid();
    }

    if (const auto* namedType = typeNode.safeCast<AstNamedType>())
    {
        const SemaNodeView identView = sema.viewNodeTypeSymbol(namedType->nodeIdentRef);
        if (identView.typeRef().isValid())
            return identView.typeRef();
        if (identView.sym() && identView.sym()->isType())
            return identView.sym()->typeRef();

        if (const auto* ident = sema.node(namedType->nodeIdentRef).safeCast<AstIdentifier>())
        {
            MatchContext lookUpCxt;
            lookUpCxt.codeRef       = ident->codeRef();
            lookUpCxt.noWaitOnEmpty = true;

            const IdentifierRef idRef = resolveIdentifier(sema, ident->codeRef());
            if (Match::match(sema, lookUpCxt, idRef) == Result::Continue)
            {
                for (const Symbol* sym : lookUpCxt.symbols())
                {
                    if (sym && sym->isType() && sym->typeRef().isValid())
                        return sym->typeRef();
                }
            }
        }
    }

    return TypeRef::invalid();
}

Result SemaHelpers::resolveStructLikeChildBindingType(Sema& sema, std::span<const AstNodeRef> children, AstNodeRef childRef, TypeRef targetTypeRef, TypeRef& outTypeRef)
{
    outTypeRef              = TypeRef::invalid();
    const TypeRef targetRef = unwrapBindingType(sema.ctx(), targetTypeRef);
    if (!targetRef.isValid())
        return Result::Continue;

    const TypeInfo& targetType = sema.typeMgr().get(targetRef);
    if (targetType.isStruct())
        SWC_RESULT(sema.waitSemaCompleted(&targetType, childRef));

    AggregateChildSlot  slot;
    const IdentifierRef namedIdRef = namedArgumentIdentifier(sema, childRef);
    if (namedIdRef.isValid())
    {
        // Named slots do not depend on earlier arguments; positional slots do.
        size_t index = 0;
        if (resolveNamedMemberIndex(sema, targetType, namedIdRef, index) && resolveAggregateMemberSlot(slot, targetType, index))
            outTypeRef = slot.typeRef;

        return Result::Continue;
    }

    if (resolveAggregateChildSlot(sema, slot, targetType, children, childRef))
        outTypeRef = slot.typeRef;

    return Result::Continue;
}

Result SemaHelpers::resolveArrayLikeChildBindingType(Sema& sema, size_t childIndex, TypeRef targetTypeRef, TypeRef& outTypeRef)
{
    outTypeRef              = TypeRef::invalid();
    const TypeRef targetRef = unwrapBindingType(sema.ctx(), targetTypeRef);
    if (!targetRef.isValid())
        return Result::Continue;

    const TypeInfo& targetType = sema.typeMgr().get(targetRef);
    if (targetType.isArray())
    {
        outTypeRef = targetType.payloadArrayElemTypeRef();
        return Result::Continue;
    }

    if (targetType.isSimd())
    {
        outTypeRef = targetType.payloadSimdLaneTypeRef();
        return Result::Continue;
    }

    if (targetType.isSlice() || targetType.isTypedVariadic())
    {
        outTypeRef = targetType.payloadTypeRef();
        return Result::Continue;
    }

    if (!targetType.isAggregateArray())
        return Result::Continue;

    const auto& elementTypes = targetType.payloadAggregate().types;
    if (childIndex >= elementTypes.size())
        return Result::Continue;

    outTypeRef = elementTypes[childIndex];

    return Result::Continue;
}

SWC_END_NAMESPACE();
