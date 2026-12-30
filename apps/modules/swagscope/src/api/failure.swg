#global #[Swag.StrictSafety]
#global public
#global namespace Viewer

using Core

// Classifies why a viewer could not show its input.
enum FailureKind
{
    None               // The operation succeeded.
    Missing            // The input file could not be found.
    Unsupported        // The reader lacks support for a format, version or feature.
    InvalidContent     // The input content could not be decoded as specified.
    Limit              // The operation reached a supported resource or size limit.
    Unreadable         // Another system or decoder failure stopped the read.
    Rendering          // The graphics backend could not render the scene.
}

// Owns a viewer failure category and the detail supplied by the reader or operating system.
struct FailureDiagnostic
{
    public readonly
    {
        kind:   FailureKind     // The stable category, independent of the display language.
        detail: String          // The underlying explanation, empty when the cause supplied none.
    }
}

impl FailureDiagnostic
{
    // Copies the useful detail from `err` and classifies its dynamic type.
    //
    // The result outlives the source error. An absent error yields [[Viewer.FailureKind.None]].
    func fromError(err: maybe any)->FailureDiagnostic
    {
        var result: #returntype
        if err == null
        {
            return result
        }

        switch err
        {
        case Errors.FileNotFoundError: result.kind = .Missing
        case Errors.UnsupportedFormatError, Errors.InvalidVersion: result.kind = .Unsupported

        case Errors.InvalidFormatError, Errors.SerializationError,
             Errors.SyntaxError, Errors.ParseIncompleteError:
            result.kind = .InvalidContent

        case Errors.OverflowError: result.kind = .Limit
        default: result.kind = .Unreadable
        }

        let detail = Errors.message(err)
        if detail.count and detail != (Swag.kindOf(err).name orelse "")
        {
            result.detail = detail
        }

        return result
    }

    internal func fromRenderFailure(reason: string)->FailureDiagnostic
    {
        return {kind: .Rendering, detail: String.from(reason)}
    }

    // Formats the failure for the current display language.
    //
    // The localized statement precedes the original detail in a separate paragraph. A successful
    // diagnostic yields an empty string.
    mtd const text()->String
    {
        var result: #returntype
        switch #complete .kind
        {
        case .None:           return result
        case .Missing:        result = appStrings().ui_FailureNotFound
        case .Unsupported:    result = appStrings().ui_FailureUnsupported
        case .InvalidContent: result = appStrings().ui_FailureFormat
        case .Limit:          result = appStrings().ui_FailureLimit
        case .Unreadable:     result = appStrings().ui_FailureUnreadable
        case .Rendering:      result = appStrings().ui_ViewerRenderError
        }

        if not .detail.isEmpty()
        {
            result += "\n\n"
            result += .detail
        }

        return result
    }
}

// Formats a decoder or system error for the current display language.
//
// An absent error yields an empty string. See [[Viewer.FailureDiagnostic.fromError]] for the
// category and original detail before presentation.
func failureText(err: maybe any)->String => FailureDiagnostic.fromError(err).text()
