#global internal
#global namespace Viewers.Archive

using Core, Gui, Swagscope.Viewers.Binary

struct ZipVerification
{
    using operation: Viewer.BackgroundOperation
    fileName:        String
    request:         VerificationRequest
    report:          VerificationReport
    error:           String
}

impl ZipVerification
{
    mtd start(fileName: string, archive: *const Zip, pool: *PreviewPool, owner: *Wnd)
        where .owner keeps owner
        where .task keeps owner
        where .task keeps pool
    {
        .fileName = fileName
        .request  = archive.verificationRequest()
        .report   = {}
        .error.clear()
        .submit(func|work = me, pool|()
        {
            catch
            {
                work.report = try Zip.verifyRequest(ref work.request, work.fileName, pool)
            } as failure
            {
                work.error = previewFailureText(failure)
            }
        },
                owner)
    }
}

func verificationText(state: VerificationState)->string
{
    let strings = texts()
    switch state
    {
    case .Verified:    return strings.ui_VerifySuccess
    case .Damaged:     return strings.ui_VerifyDamaged
    case .Unsupported: return strings.ui_VerifyUnsupported
    case .Unreadable:  return strings.ui_VerifyUnreadable
    case .Limit:       return strings.ui_VerifyLimit
    default:           return ""
    }
}
