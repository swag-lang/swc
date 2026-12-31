#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Binary

using Core

private const ProjectUri          = "http://schemas.microsoft.com/project"
private const ProjectProbeLimit   = 4096_u64
private const ProjectTaskLimit    = 256_u64
private const ProjectOutlineLimit = 32_u64

private func projectElementName(document: *const XmlTree.Document, index: u64)->string
{
    if document.namespaceName(index) != ProjectUri
    {
        return ""
    }

    let name  = document.name(index)
    let colon = Utf8.indexOf(name, ':')
    return colon == Swag.U64.Max ? name : name[colon + 1 to]
}

private func projectField(document: *const XmlTree.Document, report: *Report, index: u64, label: string)
{
    let element = ref document.elements[index]
    let start   = element.nameStart - 1
    report.field(start, element.end - start, label, element.summary)
}

private func reportProjectPredecessor(document: *const XmlTree.Document, report: *Report, index: u64)
{
    let item  = ref document.elements[index]
    let start = item.nameStart - 1
    report.beginGroup(texts().project_Predecessor, offset: start, length: item.end - start, open: true)
    defer report.endGroup()

    for child in index + 1 until document.elements.count
    {
        let element = ref document.elements[child]
        if element.nameStart >= item.end
        {
            break
        }

        if element.parent == index
        {
            let name = projectElementName(document, child)
            switch name
            {
            case "PredecessorUID", "Type", "CrossProject", "LinkLag", "LagFormat": projectField(document, report, child, name)
            }
        }
    }
}

private func reportProjectTask(document: *const XmlTree.Document, report: *Report, index: u64, openLevels: *u64, ordinal: u64)
{
    let item  = ref document.elements[index]
    var title: String
    var level = 1_u64
    for child in index + 1 until document.elements.count
    {
        let element = ref document.elements[child]
        if element.nameStart >= item.end
        {
            break
        }

        if element.parent == index
        {
            switch projectElementName(document, child)
            {
            case "Name":         title = element.summary
            case "OutlineLevel": level = catch StrConv.toU64(element.summary) orelse 1_u64
            }
        }
    }

    level = Math.clamp(level, 1, Math.min(deref openLevels + 1, ProjectOutlineLimit))
    while deref openLevels >= level
    {
        report.endGroup()
        deref openLevels -= 1
    }

    if title.isEmpty()
    {
        title = Format.toString(texts().project_Task, ordinal)
    }

    let start = item.nameStart - 1
    report.beginGroup(title, offset: start, length: item.end - start, open: true)
    deref openLevels += 1
    for child in index + 1 until document.elements.count
    {
        let element = ref document.elements[child]
        if element.nameStart >= item.end
        {
            break
        }

        if element.parent == index
        {
            let name = projectElementName(document, child)
            switch name
            {
            case "UID", "ID", "Name", "OutlineNumber", "OutlineLevel", "WBS",
                 "Start", "Finish", "Duration", "Milestone", "Summary", "IsNull":
                projectField(document, report, child, name)

            case "PredecessorLink": reportProjectPredecessor(document, report, child)
            }
        }
    }
}

private func reportProjectTasks(document: *const XmlTree.Document, report: *Report, index: u64)
{
    let tasks = ref document.elements[index]
    let start = tasks.nameStart - 1
    report.beginGroup(texts().project_Tasks, offset: start, length: tasks.end - start, open: true)
    defer report.endGroup()

    var openLevels = 0_u64
    var shown      = 0_u64
    var limited    = false
    for child in index + 1 until document.elements.count where not Swag.isCancelled()
    {
        let element = ref document.elements[child]
        if element.nameStart >= tasks.end
        {
            break
        }

        if element.parent != index or projectElementName(document, child) != "Task"
        {
            continue
        }

        if shown == ProjectTaskLimit
        {
            limited = true
            break
        }

        shown += 1
        reportProjectTask(document, report, child, ref openLevels, shown)
    }

    for _ in openLevels
    {
        report.endGroup()
    }

    if limited
    {
        report.note(texts().project_InspectionLimit)
    }
}

// Reads the saved MSPDI structure from the same snapshot as the Binary byte ranges.
func reportProjectXml(image: *BinaryImage, report: *Report)->bool
    where ends report.rows
    where ends report.summary
    where ends report.formatName
{
    let head = image.bytes[until Math.min(image.bytes.count, ProjectProbeLimit)]
    if not Utf8.contains(head, ProjectUri) or image.isBounded()
    {
        return false
    }

    let document = catch XmlTree.Document.fromBytes(image.bytes) { return false }
    if document.elements.isEmpty() or projectElementName(ref document, 0) != "Project"
    {
        return false
    }

    report.formatName = "Microsoft Project XML"
    report.summary    = texts().project_SavedSchedule
    let root  = ref document.elements[0]
    let start = root.nameStart - 1
    report.beginGroup(texts().project_SavedSchedule, offset: start, length: root.end - start, open: true)
    defer report.endGroup()
    for ref element, index in document.elements where element.parent == 0 and not Swag.isCancelled()
    {
        let name = projectElementName(ref document, index)
        switch name
        {
        case "Name", "SaveVersion", "ScheduleFromStart", "StartDate", "FinishDate": projectField(ref document, report, index, name)
        case "Tasks": reportProjectTasks(ref document, report, index)
        }
    }

    return true
}
