#global public
#global namespace Viewer

using Core, Gui

// Hands a decoder error discovered after creation back to the host.
alias ReportFailure = func(*Wnd, string)

// Hands a decoder failure and its category back to the host.
//
// The host borrows the diagnostic for the call and copies it if it needs to keep it.
alias ReportFailureDiagnostic = func(*Wnd, *const FailureDiagnostic)

// Hands format statistics that changed after creation back to the host information band.
//
// A summary equal to the one the host already holds changes nothing, so pointer probes and
// timers may repeat it freely. It is not a way to refresh the information sheet; report that
// with [[Viewer.ReportInformationChanged]].
alias ReportDetails = func(*Wnd, string)

// Describes a file in the shared information sheet.
//
// The host completes the viewer's format readings with the same file identity, media enrichment
// and pages in the document and Explorer presentations.
alias DescribeInformation = func||(*InfoSheet)

// Notifies the host that the plugin's [[Viewer.DescribeInformation]] would now write something
// else, such as facts a background reader has just measured or a mark the reader has just made.
//
// The host describes an open information sheet again when it shows this plugin's file, and does
// nothing otherwise. A closed sheet reads the contribution afresh when it opens.
alias ReportInformationChanged = func(*Wnd)

// Requests a re-measure after plugin-owned action or information content changes shape.
alias ReportChromeChanged = func(*Wnd)

// Notifies the host that [[Viewer.LifecycleApi.isLoading]] may now answer differently.
alias ReportLoadingChanged = func(*Wnd)

// Notifies the host that the active document query must be rerun against changed visible content.
alias ReportSearchChanged = func(*Wnd)

// Requests a neighboring file when a plugin assigns meaning to that direction.
alias NavigateFile = func(*Wnd, s32)

// What a plugin does with its file once it has finished presenting it, as the reader's play
// mode decides.
enum Continuation
{
    Stop       // Stays where the file ended.
    Replay     // Presents the file again from its start.
    Next       // Another file of the folder is on its way; the host retires this view once it can be shown.
}

// Reports that the plugin has finished presenting a file that has an end, and answers with what
// to do next.
//
// A player calls it when its stream reaches the end, and a viewer of animated content when the
// animation has run one complete cycle. The answer follows the reader's play mode: a folder mode
// answers `Next` after queuing the file that follows, or `Replay` when the file is alone of its
// kind in its folder. A view answered `Next` reports nothing more and stays as it is until the
// host retires it.
alias ReportFinished = func(*Wnd)->Continuation

// Chooses the side of a viewer's work where its optional panel is placed.
enum SidePanelPlacement
{
    Left      // Places the panel in the left lane.
    Right     // Places the panel in the right lane.
}

// Reports that the plugin is showing content with no end of its own, such as a still picture.
//
// A folder mode keeps such content on screen for the reader's slideshow time before moving on;
// the other modes leave it there. Report it once the content is actually visible.
alias ReportShown = func(*Wnd)

// Callbacks a plugin may retain for asynchronous notifications after creation.
struct HostServices
{
    public
    {
        reportFailure:            maybe ReportFailure                // Reports a decoder failure discovered after creation.
        reportDetails:            maybe ReportDetails                // Replaces the host-owned format summary.
        reportInformationChanged: maybe ReportInformationChanged     // Describes an open information sheet again.
        reportChromeChanged:      maybe ReportChromeChanged          // Requests another contributed-group layout pass.
        reportLoadingChanged:     maybe ReportLoadingChanged         // Notifies the host of changed loading state.
        reportSearchChanged:      maybe ReportSearchChanged          // Refreshes an active search after visible content changes.
        navigateFile:             maybe NavigateFile                 // Requests a neighboring file by signed direction.
        reportFinished:           maybe ReportFinished               // Reports the end of a file that has one, and learns what follows.
        reportShown:              maybe ReportShown                  // Reports content with no end of its own, for a slideshow to time.
        playback:                 PlaybackApi                        // Reads and changes the shared playback policy from viewer-owned controls.
        reportFailureDiagnostic:  maybe ReportFailureDiagnostic      // Receives failures with their original detail and category.
        openRequestedAt:          u64                                // Host monotonic ticks when this file was requested, or zero when unavailable.
    }
}

// Each method forwards to its callback, and does nothing when the host left that callback unset.
impl HostServices
{
    mtd failed(view: *Wnd, reason: string)
    {
        if .reportFailure
        {
            .reportFailure(view, reason)
        }
    }

    // Reports a failure after creation while preserving its category for a host that accepts it.
    //
    // Hosts that only provide [[Viewer.ReportFailure]] receive the usual localized message.
    // Success diagnostics have no effect.
    mtd failed(view: *Wnd, diagnostic: *const FailureDiagnostic)
    {
        if diagnostic.kind == .None
        {
            return
        }

        if .reportFailureDiagnostic
        {
            .reportFailureDiagnostic(view, diagnostic)
        }
        else if .reportFailure
        {
            .reportFailure(view, diagnostic.text())
        }
    }

    mtd showDetails(view: *Wnd, details: string)
    {
        if .reportDetails
        {
            .reportDetails(view, details)
        }
    }

    // Tells the host that `view`'s contribution to the information sheet changed while its
    // summary may not have; an open sheet showing its file is described again.
    mtd informationChanged(view: *Wnd)
    {
        if .reportInformationChanged
        {
            .reportInformationChanged(view)
        }
    }

    mtd loadingChanged(view: *Wnd)
    {
        if .reportLoadingChanged
        {
            .reportLoadingChanged(view)
        }
    }

    // Requests fresh results while keeping the reader's viewport in place.
    mtd searchChanged(view: *Wnd)
    {
        if .reportSearchChanged
        {
            .reportSearchChanged(view)
        }
    }

    mtd chromeChanged(view: *Wnd)
    {
        if .reportChromeChanged
        {
            .reportChromeChanged(view)
        }
    }

    mtd shown(view: *Wnd)
    {
        if .reportShown
        {
            .reportShown(view)
        }
    }

    mtd navigate(view: *Wnd, delta: s32)
    {
        if .navigateFile
        {
            .navigateFile(view, delta)
        }
    }

    // Reports the end of `view`'s file; without a host that listens, the view stays where it ended.
    mtd finished(view: *Wnd)->Continuation => .reportFinished ? .reportFinished(view) : .Stop
}

// Hosts one file through the same viewer registry inside another viewer.
//
// The returned interface borrows a host-owned child window. Its parent owns that window, while
// the caller controls the viewer resources through [[Viewer.Embedded.retire]]. A caller must let
// `retire` return true before destroying the parent or deleting the file currently being shown.
interface Embedded
{
    // Opens `fileName` with the host's normal viewer selection and shows `title` as its identity.
    //
    // The embedded host needs to be empty; call [[Viewer.Embedded.retire]] until it returns true
    // before opening another file. File discovery and viewer creation failures are reported with
    // `fail`, while failures discovered by a progressive viewer appear in its document surface.
    mtd open(fileName, title: string) fail

    // Requests release of every hosted viewer and reports when its source file is no longer used.
    //
    // A false result means progressive work is still retiring. It ends with a [[Gui.TaskEvent]]
    // delivered below the embedded host, which is when the caller asks again, without blocking
    // the GUI thread. Repeated calls after success are harmless.
    mtd retire()->bool

    // Reports whether the selected hosted viewer is still producing visible content.
    mtd isLoading()->bool
}

// One viewer-owned contribution hosted in the application side-panel lane.
//
// The host owns both windows and keeps them valid until the attached viewer is retired. The
// plugin may connect to [[Gui.IconButton.sigCheckedChanged]] to start or stop work when the
// reader opens or closes the panel, but it must not destroy either window.
struct SidePanel
{
    public
    {
        late content: *Wnd     // Parent in which the plugin builds the panel contents.

        late toggle: *IconButton     // Toggle placed by the host at the edge controlled by the panel.
    }
}

// Gives one plugin controlled access to the surface hosting it.
//
// The interface is borrowed only during the synchronous creation callback. A plugin may retain
// the callback values returned by [[Viewer.Host.services]], but never the interface itself or
// a string returned by it. The host owns every group created through this interface and destroys
// it with the attached document view.
interface Host
{
    // Reports an offscreen thumbnail session, which must not play media or change user preferences.
    mtd isThumbnail()->bool

    // Reports a viewer nested inside another document's reading surface.
    mtd isEmbedded()->bool

    // Returns the application that owns the viewer surface.
    mtd application()->*Application

    // Returns the parent under which the plugin creates its document view.
    mtd contentParent()->*Wnd

    // Returns the absolute file name or logical embedded path for this viewer instance.
    //
    // The returned path is borrowed during plugin creation. Copy it into viewer-owned
    // storage to retain it for later calls.
    mtd fileName()->string

    // Borrows the encoded bytes of an embedded item for the duration of viewer creation.
    //
    // A null slice signifies a native file. Copy the bytes before retaining them or passing
    // them to a worker. An empty non-null slice is a valid empty embedded item.
    mtd contentBytes()->maybe [..] const u8

    // Returns the plugin's glyph at the host's action-bar size.
    mtd icon()->Icon

    // Returns callbacks that may be retained for asynchronous host notifications.
    mtd services()->HostServices

    // Creates a child host that can display files through the application's viewer registry.
    //
    // `parent` takes ownership of the child window. The returned interface borrows that child and
    // remains valid until `parent` is destroyed. An optional `readings` group, owned by the same
    // viewer session, places the child's controls on the outer reading line without a second footer.
    mtd createEmbedded(parent: *Wnd, readings: maybe *Wnd = null)->Embedded

    // Creates and registers the plugin's compact action-bar group.
    mtd createActionGroup(width: f32)->*Wnd

    // Creates and registers the plugin's compact information-bar group.
    mtd createInfoGroup(width: f32)->*Wnd

    // Creates a reading in the information group, before its controls, that gives way to the
    // file details, and requires the group created first.
    //
    // The reading is set in the faint fixed-width face of the line. It keeps the room its
    // `preferredSize.x` reserves whether it has words or not, so its words may come and go, as a
    // reading of the point under the pointer does, without moving anything beside it. Where the
    // line has no room for the details whole beside it, it is left out rather than cut. Reserve
    // the room before the summary is reported, so the line is laid out with it.
    mtd createYieldingReading(id: string)->*Label

    // Creates and registers the plugin's full-width lower command group.
    mtd createCommandGroup(width: f32)->*Wnd

    // Creates an optional side panel and its host-positioned toggle.
    //
    // `width` is the content width in logical pixels; the host adds the themed integration
    // gutter. `icon` is displayed at the application toolbar size and `toolTip` is copied.
    // `ground` gives the contents the tinted ground of the information, filling the lane; set it to false for a quiet
    // margin whose controls stand directly on the window ground. `placement` selects the left
    // or right lane beside the document.
    mtd createSidePanel(width: f32, icon: Icon, toolTip: string, ground = true, placement = SidePanelPlacement.Right)->SidePanel

    // Attaches the document view produced by the plugin.
    mtd attachView(view: *Wnd)

    // Sets the short format-specific summary shown by the host.
    mtd setDetails(details: string)

    // Sets the format-specific contribution to the shared information sheet.
    //
    // The callback captures the concrete viewer by value. The host calls it only while that
    // viewer is attached and after it has written the file identity and common readings.
    mtd setInformation(source: DescribeInformation)

    // Rejects the file, discards contributed chrome, and records the exact decoder explanation.
    mtd reject(reason: string)

    // Replaces the search callbacks for the attached view.
    //
    // Callbacks capture their concrete viewer pointer by value. The host copies the callbacks
    // and keeps the attached view alive until retirement; no callback may outlive that view.
    mtd setSearch(api: SearchApi)

    // Replaces the progressive-loading and retirement callbacks for the attached view.
    //
    // Each callback borrows the attached view through its captured concrete pointer.
    mtd setLifecycle(api: LifecycleApi)

    // Provides the viewer's actions for GUI command routing and lens presentation.
    //
    // The callback captures its concrete viewer pointer by value; the host keeps the attached
    // view alive for as long as it may call it.
    mtd setLensSource(source: LensSource)

    // Provides module commands for the attached view while it can accept calls.
    //
    // The host passes the current document label. The source supplies stable target identifiers
    // and may borrow the attached view until the synchronous tool call ends.
    mtd setCommandSource(source: CommandSource)
}

// Registers a viewer's available module command targets using the host's document label.
alias CommandSource = func||(catalog: *Core.Commands.Catalog, label: string) fail
