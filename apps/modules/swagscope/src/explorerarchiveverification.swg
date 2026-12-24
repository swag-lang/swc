#global internal

using Core, Gui, Viewers

impl Explorer
{
    mtd startArchiveVerification()
    {
        if .verification.started or
           .load.started or
           not .listingMatchesRequest or
           not .listing.archive.hasZipDirectory
        {
            return
        }

        .verificationReady = false
        .verification.start(.listing.path, ref .listing.archive, ref .window.archivePreviews, me)
        if not .toast
        {
            .toast = Toast.create(me, "scope.explorer.toast")
        }

        .toast.show(Archive.texts().ui_VerifyRunning)
        .showMediaInfo()
    }

    mtd archiveMemberVerification(index: u64)->Archive.MemberVerification
    {
        if .verificationReady and .matchesVerification() and index < .verification.report.entries.count
        {
            return .verification.report.entries[index]
        }

        return {}
    }

    private mtd matchesVerification()->bool
    {
        return .listing.archive.hasZipDirectory and
               Path.equals(.requested, .verification.fileName) and
               Path.equals(.listing.path, .verification.fileName) and
               .listing.archive.sourceVersion.sameVersion(.verification.request.version)
    }

    private mtd forgetStaleVerification()
    {
        if .matchesVerification()
        {
            return
        }

        .verificationReady = false
        if .verification.started
        {
            .verification.task.cancel()
        }
        else
        {
            .verification.report = {}
        }
    }

    private mtd finishArchiveVerification()
    {
        let cancelled = .verification.task.isCancelled()
        .verification.wait()
        .verification.request.entries.free()
        if not .matchesVerification()
        {
            .verification.report = {}
            return
        }

        if not .toast
        {
            .toast = Toast.create(me, "scope.explorer.toast")
        }

        let strings = Archive.texts()
        if cancelled
        {
            .toast.show(strings.ui_VerifyCancelled)
        }
        else if not .verification.error.isEmpty()
        {
            .toast.show(strings.cmd_TestArchive, .verification.error, .Failure)
        }
        else
        {
            .verificationReady = true
            let report = ref .verification.report
            .toast.show(Format.toString(strings.ui_VerifySummary, report.verified, report.other))
        }

        .showMediaInfo()
    }
}
