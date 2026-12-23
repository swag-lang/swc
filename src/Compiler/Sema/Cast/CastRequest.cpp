#include "pch.h"
#include "Compiler/Sema/Cast/CastRequest.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Sema/Type/TypeInfo.h"

SWC_BEGIN_NAMESPACE();

CastRequest::CastRequest(CastKind kind) :
    kind(kind)
{
}

Result CastRequest::fail(DiagnosticId d, TypeRef srcRef, TypeRef dstRef, std::string_view value, DiagnosticId note)
{
    failure.set(errorNodeRef, d, srcRef, dstRef, value, note);
    if (errorCodeRef.isValid())
        failure.codeRef = errorCodeRef;

    return Result::Error;
}

Result CastRequest::checkConstKept(bool sourceIsConst, const TypeInfo& dstType, TypeRef srcRef, TypeRef dstRef)
{
    if (sourceIsConst && !dstType.isConst() && !flags.has(CastFlagsE::UnConst))
        return fail(DiagnosticId::sema_err_cannot_cast_const, srcRef, dstRef);
    return Result::Continue;
}

bool CastRequest::readsConstStorage(const TypeInfo& srcType) const
{
    return srcType.isConst() || flags.has(CastFlagsE::ConstSource);
}

void CastRequest::setConstantFoldingSrc(ConstantRef v)
{
    srcConstRef = v;
    outConstRef = v;
}

void CastRequest::setConstantFoldingResult(ConstantRef v)
{
    outConstRef = v;
}

void CastRequest::setConstantFoldingResult(Sema& sema, const ConstantValue& value)
{
    outConstRef = sema.cstMgr().addConstant(sema.ctx(), value);
}

SWC_END_NAMESPACE();
