#include "pch.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Parser/Ast/AstNodes.h"
#include "Compiler/Sema/Cast/Cast.h"
#include "Compiler/Sema/Constant/ConstantIntrinsic.h"
#include "Compiler/Sema/Core/SemaNodeView.h"
#include "Compiler/Sema/Helpers/SemaCheck.h"
#include "Compiler/Sema/Helpers/SemaEscape.h"
#include "Compiler/Sema/Helpers/SemaError.h"
#include "Compiler/Sema/Helpers/SemaHelpers.h"
#include "Compiler/Sema/Helpers/SemaSpecOp.h"
#include "Compiler/Sema/Helpers/SemaTagged.h"
#include "Compiler/Sema/Symbol/Symbol.Enum.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/Sema/Symbol/Symbol.Struct.h"
#include "Compiler/Sema/Symbol/Symbol.Variable.h"
#include "Compiler/Sema/Type/IntrinsicInitType.h"
#include "Compiler/Sema/Type/TypeGen.h"
#include "Compiler/Sema/Type/TypeInfo.h"
#include "Main/CompilerInstance.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    TypeRef intrinsicLifecycleTargetTypeRef(Sema& sema, TypeRef whatTypeRef, const bool flattenArrays)
    {
        whatTypeRef = IntrinsicInitType::normalizeTypeRef(sema.ctx(), whatTypeRef);
        if (!whatTypeRef.isValid())
            return TypeRef::invalid();

        const TypeInfo& whatType = sema.typeMgr().get(whatTypeRef);
        if (whatType.isPointerOrReference())
            whatTypeRef = IntrinsicInitType::normalizeTypeRef(sema.ctx(), whatType.payloadTypeRef());

        if (!flattenArrays)
            return whatTypeRef;

        while (whatTypeRef.isValid())
        {
            const TypeInfo& currentType = sema.typeMgr().get(whatTypeRef);
            if (!currentType.isArray())
                break;

            whatTypeRef = IntrinsicInitType::normalizeTypeRef(sema.ctx(), currentType.payloadArrayElemTypeRef());
        }

        return whatTypeRef;
    }

    Result failIntrinsicInitRequiresValue(Sema& sema, AstNodeRef whatRef, TypeRef fillTypeRef)
    {
        return SemaError::raiseTypeArgumentError(sema, DiagnosticId::sema_err_type_requires_init, sema.node(whatRef).codeRef(), fillTypeRef);
    }

    Result failIntrinsicInitArgumentCount(Sema& sema, std::span<AstNodeRef> args, size_t expectedCount)
    {
        SWC_ASSERT(args.size() > expectedCount);
        Diagnostic diag = SemaError::report(sema, DiagnosticId::sema_err_too_many_arguments, args[expectedCount]);
        diag.addArgument(Diagnostic::ARG_SYM, Token::toName(TokenId::IntrinsicInit));
        diag.addArgument(Diagnostic::ARG_COUNT, expectedCount);
        diag.addArgument(Diagnostic::ARG_WHAT, std::format("{} argument{}", expectedCount, expectedCount == 1 ? "" : "s"));
        diag.addArgument(Diagnostic::ARG_VALUE, args.size());
        diag.report(sema.ctx());

        return Result::Error;
    }

    Result semaIntrinsicLifecycleStmt(Sema& sema, AstNodeRef whatRef, AstNodeRef countRef)
    {
        const SemaNodeView whatView = sema.viewNodeTypeSymbol(whatRef);
        SWC_RESULT(SemaCheck::isValue(sema, whatView.nodeRef()));

        const TypeInfo* whatType = whatView.type();
        if (whatType)
            whatType = &whatType->unwrapAliasEnumTypeOrSelf(sema.ctx());
        if (countRef.isValid())
        {
            SemaNodeView countView = sema.viewNodeTypeConstant(countRef);
            SWC_RESULT(SemaCheck::isValue(sema, countView.nodeRef()));
            SWC_RESULT(Cast::cast(sema, countView, sema.typeMgr().typeU64(), CastKind::Implicit));

            if (!whatType || !whatType->isPointerOrReference())
                return SemaError::raiseRequestedTypeFam(sema, whatView.nodeRef(), whatView.typeRef(), sema.typeMgr().typeBlockPtrVoid());

            return Result::Continue;
        }

        if (whatType && whatType->isPointerOrReference())
            return Result::Continue;

        SWC_ASSERT(whatView.node() != nullptr);
        if (!sema.isLValue(*whatView.node()))
            return SemaError::raise(sema, DiagnosticId::sema_err_take_address_not_lvalue, whatView.nodeRef());

        if (whatView.sym() && whatView.sym()->isVariable() && whatType)
        {
            auto& symVar = whatView.sym()->cast<SymbolVariable>();
            symVar.markAddressableIfLocalOrParameter();
        }

        return Result::Continue;
    }
}

Result AstIntrinsicInit::semaPostNode(Sema& sema) const
{
    SWC_RESULT(semaIntrinsicLifecycleStmt(sema, nodeWhatRef, nodeCountRef));

    const TypeRef fillTypeRef = intrinsicLifecycleTargetTypeRef(sema, sema.viewType(nodeWhatRef).typeRef(), true);
    SWC_ASSERT(fillTypeRef.isValid());
    if (fillTypeRef.isInvalid())
        return Result::Error;

    SWC_RESULT(SymbolStruct::waitTypeImplicitDefaultReady(sema, fillTypeRef, nodeWhatRef));

    SmallVector<AstNodeRef> args;
    sema.ast().appendNodes(args, spanArgsRef);
    if (args.empty())
    {
        if (SymbolStruct::typeRequiresExplicitInitialization(sema, fillTypeRef))
            return failIntrinsicInitRequiresValue(sema, nodeWhatRef, fillTypeRef);

        return SemaSpecOp::addDefaultInitCallDependencies(sema, fillTypeRef);
    }

    if (SemaHelpers::intrinsicInitTreatsArgsAsStructTuple(sema, fillTypeRef, args))
    {
        const TypeInfo& fillType = sema.typeMgr().get(fillTypeRef);
        SWC_ASSERT(fillType.isStruct());
        SWC_RESULT(sema.waitSemaCompleted(&fillType, nodeWhatRef));

        const auto& fields = fillType.payloadSymStruct().fields();
        if (args.size() > fields.size())
            return failIntrinsicInitArgumentCount(sema, args.span(), fields.size());

        for (size_t i = 0; i < args.size(); ++i)
        {
            SWC_ASSERT(fields[i] != nullptr);
            SemaNodeView argView = sema.viewNodeTypeConstant(args[i]);
            SWC_RESULT(Cast::cast(sema, argView, fields[i]->typeRef(), CastKind::Initialization));
        }

        if (!fillType.payloadSymStruct().isUnion())
        {
            for (size_t i = args.size(); i < fields.size(); ++i)
            {
                if (fields[i] && SymbolStruct::fieldRequiresExplicitInitialization(sema, *fields[i]))
                    return failIntrinsicInitRequiresValue(sema, nodeWhatRef, fillTypeRef);
            }
        }

        if (sema.isCurrentFunction())
            SWC_RESULT(SemaHelpers::attachRuntimeStorageIfNeeded(sema, *this, fillTypeRef, "__intrinsic_runtime_storage"));

        return SemaSpecOp::addDefaultInitCallDependencies(sema, fillTypeRef);
    }

    if (args.size() != 1)
        return failIntrinsicInitArgumentCount(sema, args.span(), 1);

    SemaNodeView argView = sema.viewNodeTypeConstant(args.front());
    return Cast::cast(sema, argView, fillTypeRef, CastKind::Initialization);
}

Result AstIntrinsicDrop::semaPostNode(Sema& sema) const
{
    SWC_RESULT(semaIntrinsicLifecycleStmt(sema, nodeWhatRef, nodeCountRef));

    const TypeRef droppedTypeRef = intrinsicLifecycleTargetTypeRef(sema, sema.viewType(nodeWhatRef).typeRef(), nodeCountRef.isValid());
    SWC_RESULT(SemaSpecOp::addLifecycleCallDependencies(sema, droppedTypeRef, SpecOpKind::OpDrop));
    if (droppedTypeRef.isValid() && TypeGen::lifecycleFlagsOfTypeRef(sema.ctx(), droppedTypeRef).hasDrop)
        SemaEscape::notePayloadDrop(sema, nodeWhatRef);

    return Result::Continue;
}

Result AstIntrinsicPostCopy::semaPostNode(Sema& sema) const
{
    SWC_RESULT(semaIntrinsicLifecycleStmt(sema, nodeWhatRef, nodeCountRef));

    return SemaSpecOp::addLifecycleCallDependencies(sema, intrinsicLifecycleTargetTypeRef(sema, sema.viewType(nodeWhatRef).typeRef(), nodeCountRef.isValid()), SpecOpKind::OpPostCopy);
}

Result AstIntrinsicPostMove::semaPostNode(Sema& sema) const
{
    SWC_RESULT(semaIntrinsicLifecycleStmt(sema, nodeWhatRef, nodeCountRef));

    return SemaSpecOp::addLifecycleCallDependencies(sema, intrinsicLifecycleTargetTypeRef(sema, sema.viewType(nodeWhatRef).typeRef(), nodeCountRef.isValid()), SpecOpKind::OpPostMove);
}

namespace
{
    Result semaIntrinsicDataOf(Sema& sema, AstIntrinsicCall& node, const SmallVector<AstNodeRef>& children)
    {
        bool            handledSpecOp = false;
        SymbolFunction* calledFn      = nullptr;
        SWC_RESULT(SemaSpecOp::tryResolveDataOf(sema, children[0], calledFn, handledSpecOp));
        if (handledSpecOp)
        {
            if (calledFn != nullptr)
            {
                auto& payload = sema.ensureSemaPayload<DataOfSpecOpPayload>(sema.curNodeRef());

                payload.calledFn = calledFn;
            }

            sema.setIsValue(node);
            return Result::Continue;
        }

        SemaNodeView view = sema.viewNodeTypeConstantSymbol(children[0]);
        if (view.sym() && view.sym()->isConstant() && view.cstRef().isInvalid())
        {
            SWC_RESULT(sema.waitSemaCompleted(view.sym(), sema.node(view.nodeRef()).codeRef()));
            view.compute(sema, children[0], SemaNodeViewPartE::Node | SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant | SemaNodeViewPartE::Symbol);
        }

        SWC_RESULT(SemaCheck::isValue(sema, view.nodeRef()));

        TypeRef dataTypeRef = SemaHelpers::unwrapAliasRefType(sema.ctx(), view.typeRef());
        if (view.cstRef().isValid())
            dataTypeRef = SemaHelpers::deduceConcretizedAggregateLiteralType(sema, dataTypeRef, view.cstRef());

        const TypeInfo* type  = &sema.typeMgr().get(dataTypeRef);
        TypeInfoFlags   flags = type->flags();
        flags.add(view.type()->flags());

        // The inline parameter freezes its descriptor, not the slice's elements.
        const bool inlineSliceParameter = type->isSlice() && sema.constAssignSourceParameter(SemaHelpers::resolveTransparentConditionExprSourceRef(sema, view.nodeRef()));
        if (!inlineSliceParameter && SemaCheck::isConstAssignmentTarget(sema, view.nodeRef(), view))
            flags.add(TypeInfoFlagsE::Const);

        TypeInfoFlags bindingFlags = flags;
        if (!inlineSliceParameter && view.sym() && (view.sym()->isLetVariable() || view.sym()->isConstant()))
            bindingFlags.add(TypeInfoFlagsE::Const);

        TypeRef resultTypeRef = TypeRef::invalid();
        if (type->isAnyString())
        {
            // A 'nullable' text carries no buffer, so the pointer it hands back carries that
            // absence too: answering with the plain block pointer would lose it silently.
            if (!flags.has(TypeInfoFlagsE::Nullable))
                resultTypeRef = sema.typeMgr().typeConstBlockPtrU8();
            else
            {
                const TypeInfo ty = TypeInfo::makeBlockPointer(sema.typeMgr().typeU8(), TypeInfoFlagsE::Const | TypeInfoFlagsE::Nullable);
                resultTypeRef     = sema.typeMgr().addType(ty);
            }
        }
        else if (type->isSlice())
        {
            const TypeInfo ty = TypeInfo::makeBlockPointer(type->payloadTypeRef(), bindingFlags);
            resultTypeRef     = sema.typeMgr().addType(ty);
        }
        else if (type->isArray())
        {
            const TypeInfo ty = TypeInfo::makeBlockPointer(type->payloadArrayElemTypeRef(), bindingFlags);
            resultTypeRef     = sema.typeMgr().addType(ty);
        }
        else if (type->isAny())
        {
            const TypeInfo ty = TypeInfo::makeBlockPointer(sema.typeMgr().typeVoid(), flags);
            resultTypeRef     = sema.typeMgr().addType(ty);
        }
        else if (type->isInterface())
        {
            const TypeInfo ty = TypeInfo::makeBlockPointer(sema.typeMgr().typeVoid(), flags);
            resultTypeRef     = sema.typeMgr().addType(ty);
        }
        else if (type->isAnyPointer())
        {
            resultTypeRef = dataTypeRef;
        }

        if (!resultTypeRef.isValid())
            return SemaError::raiseInvalidType(sema, view.nodeRef(), view.typeRef(), sema.typeMgr().typeBlockPtrVoid());

        const TypeRef sourceRuntimeStorageTypeRef = SemaHelpers::smallByValueArrayRuntimeStorageTypeRef(sema, view.nodeRef(), dataTypeRef, view.cstRef());
        if (sourceRuntimeStorageTypeRef.isValid() && sema.isCurrentFunction())
            SWC_RESULT(SemaHelpers::attachRuntimeStorageIfNeeded(sema, view.nodeRef(), sema.node(view.nodeRef()), sourceRuntimeStorageTypeRef, "__dataof_source_runtime_storage"));

        sema.setType(sema.curNodeRef(), resultTypeRef);
        ConstantIntrinsic::tryConstantFoldDataOf(sema, resultTypeRef, view);
        sema.setIsValue(node);

        return Result::Continue;
    }

    Result semaIntrinsicKindOf(Sema& sema, AstIntrinsicCall& node, const SmallVector<AstNodeRef>& children)
    {
        const SemaNodeView view = sema.viewType(children[0]);

        SWC_RESULT(SemaCheck::isValue(sema, view.nodeRef()));

        if (!view.type())
            return SemaError::raiseRequestedTypeFam(sema, view.nodeRef(), view.typeRef(), sema.typeMgr().typeAny());

        // On a tagged union, or a pointer to one, the kind is the case: the tag stored first.
        if (const SymbolStruct* tagged = SemaTagged::unionOfPointee(sema.ctx(), view.typeRef()))
        {
            SWC_RESULT(SemaTagged::waitUnion(sema, *tagged));

            const SemaNodeView cstView = sema.viewTypeConstant(view.nodeRef());
            if (cstView.hasConstant() && SemaTagged::unionOf(sema.ctx(), cstView.typeRef()) == tagged)
            {
                const ConstantRef caseRef = SemaTagged::readConstantCase(sema, *tagged, cstView.cstRef());
                if (caseRef.isValid())
                {
                    sema.setConstant(sema.curNodeRef(), caseRef);
                    return Result::Continue;
                }
            }

            sema.setType(sema.curNodeRef(), tagged->taggedTypeRef());
            sema.setIsValue(node);
            return Result::Continue;
        }

        const TypeRef   kindTypeRef = SemaHelpers::unwrapAliasRefType(sema.ctx(), view.typeRef());
        const TypeInfo& kindType    = sema.typeMgr().get(kindTypeRef);
        if (!kindType.isAny() && !kindType.isInterface())
            return SemaError::raiseRequestedTypeFam(sema, view.nodeRef(), view.typeRef(), sema.typeMgr().typeAny());

        sema.setType(sema.curNodeRef(), sema.typeMgr().typeTypeInfo());
        sema.setIsValue(node);

        return Result::Continue;
    }

    Result semaIntrinsicCountOf(Sema& sema, const AstIntrinsicCall& node, const SmallVector<AstNodeRef>& children)
    {
        SWC_UNUSED(node);
        return SemaHelpers::intrinsicCountOf(sema, sema.curNodeRef(), children[0]);
    }

    bool isTypeInfoOperand(Sema& sema, const SemaNodeView& view)
    {
        if (view.type() && (view.type()->isAnyTypeInfo(sema.ctx()) || view.type()->isTypeValue()))
            return true;

        return SemaHelpers::resolveRepresentedTypeRef(sema, view).isValid();
    }

    Result semaIntrinsicMakeAny(Sema& sema, AstIntrinsicCall& node, const SmallVector<AstNodeRef>& children)
    {
        const SemaNodeView nodeViewPtr = sema.viewType(children[0]);
        SemaNodeView       viewType    = sema.viewTypeConstant(children[1]);

        SWC_RESULT(SemaCheck::isValue(sema, nodeViewPtr.nodeRef()));
        SWC_RESULT(SemaCheck::isValueOrTypeInfo(sema, viewType));

        const TypeRef   ptrTypeRef = SemaHelpers::unwrapAliasRefType(sema.ctx(), nodeViewPtr.typeRef());
        const TypeInfo& ptrType    = sema.typeMgr().get(ptrTypeRef);
        if (!ptrType.isAnyPointer())
            return SemaError::raiseRequestedTypeFam(sema, nodeViewPtr.nodeRef(), nodeViewPtr.typeRef(), sema.typeMgr().typeValuePtrVoid());
        if (!isTypeInfoOperand(sema, viewType))
            return SemaError::raiseRequestedTypeFam(sema, viewType.nodeRef(), viewType.typeRef(), sema.typeMgr().typeTypeInfo());

        // A void pointer may describe any type; a concrete pointee must match.
        const TypeRef typeRefPointee  = ptrType.payloadTypeRef();
        const TypeRef typeRefTypeInfo = SemaHelpers::resolveRepresentedTypeRef(sema, viewType);
        if (!sema.typeMgr().get(typeRefPointee).isVoid() && typeRefTypeInfo.isValid())
        {
            if (typeRefPointee != typeRefTypeInfo)
            {
                auto diag = SemaError::report(sema, DiagnosticId::sema_err_invalid_mkany_ptr, nodeViewPtr.nodeRef());
                diag.addArgument(Diagnostic::ARG_TYPE, nodeViewPtr.typeRef());
                diag.addArgument(Diagnostic::ARG_REQUESTED_TYPE, typeRefTypeInfo);
                diag.report(sema.ctx());

                return Result::Error;
            }
        }

        TypeInfoFlags flags = TypeInfoFlagsE::Zero;
        if (ptrType.isConst())
            flags.add(TypeInfoFlagsE::Const);

        const TypeRef typeRef = sema.typeMgr().addType(TypeInfo::makeAny(flags));
        sema.setType(sema.curNodeRef(), typeRef);
        sema.setIsValue(node);

        if (sema.isCurrentFunction())
            SWC_RESULT(SemaHelpers::attachRuntimeStorageIfNeeded(sema, node, typeRef, "__intrinsic_runtime_storage"));

        return Result::Continue;
    }

    Result semaIntrinsicMakeSlice(Sema& sema, AstIntrinsicCall& node, const SmallVector<AstNodeRef>& children, bool forString)
    {
        const SemaNodeView nodeViewPtr  = sema.viewType(children[0]);
        SemaNodeView       nodeViewSize = sema.viewNodeTypeConstant(children[1]);

        SWC_RESULT(SemaCheck::isValue(sema, nodeViewPtr.nodeRef()));
        SWC_RESULT(SemaCheck::isValue(sema, nodeViewSize.nodeRef()));

        const TypeRef   ptrTypeRef   = SemaHelpers::unwrapAliasRefType(sema.ctx(), nodeViewPtr.typeRef());
        const TypeInfo& ptrType      = sema.typeMgr().get(ptrTypeRef);
        const bool      ptrIsCString = ptrType.isCString();
        if (!ptrType.isAnyPointer() && !ptrIsCString)
            return SemaError::raiseRequestedTypeFam(sema, nodeViewPtr.nodeRef(), nodeViewPtr.typeRef(), sema.typeMgr().typeBlockPtrVoid());

        SWC_RESULT(Cast::cast(sema, nodeViewSize, sema.typeMgr().typeU64(), CastKind::Implicit));

        TypeRef typeRef;
        if (forString)
        {
            const TypeInfo ty = TypeInfo::makeString();
            typeRef           = sema.typeMgr().addType(ty);
        }
        else
        {
            const TypeRef elementTypeRef = ptrIsCString ? sema.typeMgr().typeU8() : ptrType.payloadTypeRef();
            TypeInfo      ty             = TypeInfo::makeSlice(elementTypeRef);
            if (ptrType.isConst() || ptrIsCString)
                ty.addFlag(TypeInfoFlagsE::Const);

            typeRef = sema.typeMgr().addType(ty);
        }

        sema.setType(sema.curNodeRef(), typeRef);
        sema.setIsValue(node);

        if (sema.isCurrentFunction())
            SWC_RESULT(SemaHelpers::attachRuntimeStorageIfNeeded(sema, node, typeRef, "__intrinsic_runtime_storage"));

        return Result::Continue;
    }

    TypeRef intrinsicMakeInterfaceRuntimeStorageTypeRef(Sema& sema, const TypeInfo* objectType)
    {
        uint64_t objectStorageSize = 0;
        if (objectType)
        {
            if (!objectType->isNull() && !objectType->isPointerLikeAliasAware(sema.ctx()) && !objectType->isReference())
                objectStorageSize = objectType->sizeOf(sema.ctx());
        }

        constexpr uint64_t interfaceStorageSize = sizeof(Runtime::Interface);

        const std::array dims = {interfaceStorageSize + objectStorageSize};

        return sema.typeMgr().addArrayType(dims, sema.typeMgr().typeU8());
    }

    bool makeInterfaceObjectIsConst(Sema& sema, const SemaNodeView& objectView)
    {
        if (!objectView.type())
            return false;

        if (objectView.type()->isConst())
            return true;

        const TypeRef objectDataTypeRef = SemaHelpers::unwrapAliasRefType(sema.ctx(), objectView.typeRef());
        if (objectDataTypeRef.isValid() && sema.typeMgr().get(objectDataTypeRef).isConst())
            return true;

        return SemaCheck::isConstAssignmentTarget(sema, objectView.nodeRef(), objectView);
    }

    Result semaIntrinsicMakeInterface(Sema& sema, AstIntrinsicCall& node, const SmallVector<AstNodeRef>& children)
    {
        const SemaNodeView objectView = sema.viewType(children[0]);
        SemaNodeView       typeView   = sema.viewTypeConstant(children[1]);
        SemaNodeView       itfView    = sema.viewTypeConstant(children[2]);

        SWC_RESULT(SemaCheck::isValue(sema, objectView.nodeRef()));
        SWC_RESULT(SemaCheck::isValueOrTypeInfo(sema, typeView));
        SWC_RESULT(SemaCheck::isValueOrTypeInfo(sema, itfView));

        if (!isTypeInfoOperand(sema, typeView))
            return SemaError::raiseRequestedTypeFam(sema, typeView.nodeRef(), typeView.typeRef(), sema.typeMgr().typeTypeInfo());
        if (!isTypeInfoOperand(sema, itfView))
            return SemaError::raiseRequestedTypeFam(sema, itfView.nodeRef(), itfView.typeRef(), sema.typeMgr().typeTypeInfo());

        const TypeRef   interfaceTypeValueRef = SemaHelpers::resolveRepresentedTypeRef(sema, itfView);
        const TypeRef   interfaceTypeRef      = interfaceTypeValueRef.isValid() ? sema.typeMgr().unwrapAliasEnum(sema.ctx(), interfaceTypeValueRef) : TypeRef::invalid();
        const TypeInfo* interfaceType         = interfaceTypeRef.isValid() ? &sema.typeMgr().get(interfaceTypeRef) : nullptr;
        if (!interfaceType || !interfaceType->isInterface())
            return SemaError::raise(sema, DiagnosticId::sema_err_not_type, itfView.nodeRef());

        const TypeRef   objectTypeValueRef = SemaHelpers::resolveRepresentedTypeRef(sema, typeView);
        const TypeRef   objectTypeRef      = objectTypeValueRef.isValid() ? sema.typeMgr().unwrapAliasEnum(sema.ctx(), objectTypeValueRef) : TypeRef::invalid();
        const TypeInfo* objectType         = objectTypeRef.isValid() ? &sema.typeMgr().get(objectTypeRef) : nullptr;
        const bool      objectIsStruct     = objectType && objectType->isStruct();
        if (objectIsStruct)
        {
            SWC_RESULT(sema.waitSemaCompleted(objectType, typeView.nodeRef()));
            SWC_RESULT(sema.waitSemaCompleted(interfaceType, itfView.nodeRef()));
            if (!objectType->payloadSymStruct().implementsInterfaceOrUsingFields(sema, interfaceType->payloadSymInterface()))
            {
                auto diag = SemaError::report(sema, DiagnosticId::sema_err_cannot_cast_to_interface, typeView.nodeRef());
                diag.addArgument(Diagnostic::ARG_TYPE, objectTypeRef);
                diag.addArgument(Diagnostic::ARG_REQUESTED_TYPE, interfaceTypeRef);
                diag.report(sema.ctx());

                return Result::Error;
            }
        }

        // Static struct operands have a checked interface table. Dynamic typeinfo
        // lookup can return no table, so those results must be nullable.
        TypeInfoFlags resultFlags = TypeInfoFlagsE::Zero;
        if (makeInterfaceObjectIsConst(sema, objectView))
            resultFlags.add(TypeInfoFlagsE::Const);
        if (!objectIsStruct)
            resultFlags.add(TypeInfoFlagsE::Nullable);

        TypeRef resultTypeRef = interfaceTypeRef;
        if (resultFlags != TypeInfoFlagsE::Zero)
        {
            auto* interfaceSym = &interfaceType->payloadSymInterface();
            resultTypeRef      = sema.typeMgr().addType(TypeInfo::makeInterface(interfaceSym, resultFlags));
        }

        sema.setType(sema.curNodeRef(), resultTypeRef);
        sema.setIsValue(node);

        if (sema.isCurrentFunction())
        {
            const TypeRef storageTypeRef = intrinsicMakeInterfaceRuntimeStorageTypeRef(sema, objectView.type());
            SWC_RESULT(SemaHelpers::attachRuntimeStorageIfNeeded(sema, node, storageTypeRef, "__intrinsic_runtime_storage"));
        }

        return Result::Continue;
    }

    Result semaIntrinsicTableOf(Sema& sema, AstIntrinsicCall& node, const SmallVector<AstNodeRef>& children)
    {
        SemaNodeView objectTypeView    = sema.viewTypeConstant(children[0]);
        SemaNodeView interfaceTypeView = sema.viewTypeConstant(children[1]);

        SWC_RESULT(SemaCheck::isValueOrTypeInfo(sema, objectTypeView));
        SWC_RESULT(SemaCheck::isValueOrTypeInfo(sema, interfaceTypeView));

        if (!isTypeInfoOperand(sema, objectTypeView))
            return SemaError::raiseRequestedTypeFam(sema, objectTypeView.nodeRef(), objectTypeView.typeRef(), sema.typeMgr().typeTypeInfo());
        if (!isTypeInfoOperand(sema, interfaceTypeView))
            return SemaError::raiseRequestedTypeFam(sema, interfaceTypeView.nodeRef(), interfaceTypeView.typeRef(), sema.typeMgr().typeTypeInfo());

        sema.setType(sema.curNodeRef(), sema.typeMgr().typeValuePtrVoid());
        sema.setIsValue(node);

        return Result::Continue;
    }
}

Result AstIntrinsicCall::semaPostNode(Sema& sema)
{
    SmallVector<AstNodeRef> children;
    sema.ast().appendNodes(children, spanChildrenRef);

    switch (intrinsicId)
    {
        case TokenId::IntrinsicDataOf:
            return semaIntrinsicDataOf(sema, *this, children);
        case TokenId::IntrinsicKindOf:
            return semaIntrinsicKindOf(sema, *this, children);
        case TokenId::IntrinsicCountOf:
            return semaIntrinsicCountOf(sema, *this, children);

        case TokenId::IntrinsicMakeAny:
            return semaIntrinsicMakeAny(sema, *this, children);
        case TokenId::IntrinsicMakeSlice:
            return semaIntrinsicMakeSlice(sema, *this, children, false);
        case TokenId::IntrinsicMakeString:
            return semaIntrinsicMakeSlice(sema, *this, children, true);

        case TokenId::IntrinsicMakeInterface:
            return semaIntrinsicMakeInterface(sema, *this, children);
        case TokenId::IntrinsicTableOf:
            return semaIntrinsicTableOf(sema, *this, children);

        default:
            SWC_INTERNAL_ERROR();
    }
}

Result AstCountOfExpr::semaPostNode(Sema& sema) const
{
    return SemaHelpers::intrinsicCountOf(sema, sema.curNodeRef(), nodeExprRef);
}

SWC_END_NAMESPACE();
