#global private

using Core, Pixel, Gui, Viewers

// The filters, the further sort key and the hidden columns in force stand on chips over a table
// that numbers its source rows, with one column frozen beside the ones that scroll.
#[Swag.TestTag("golden")]
#test
{
    let folder = Testing.tempFilePath("scope-table-filtered-", "")
    expect Directory.create(folder)
    defer discard catch Directory.delete(folder, recurse: true)
    let file         = Path.combine(folder, "shipments.csv")
    var text: String = "city,weight,day,status,carrier,reference,comment\n"
    let cities       = ["Paris", "Lyon", "Oslo", "Lima"]
    let states       = ["Ready", "Waiting", "Sent"]
    for index in 24_u64
    {
        text += Format.toString("%,%,2026-01-%{02},%,Carrier %,REF-%{04},Handled by the evening team\n",
                                cities[index % 4],
                                (index * 37) % 120,
                                index + 1,
                                states[index % 3],
                                index % 5,
                                index)
    }

    expect File.writeAllText(file, text)

    var host: Testing.HeadlessHost
    host.setup(900, 560)
    var session = openTestViewer(Table.viewerPlugin(), ref host.root, file, commandParent: ref host.root)
    let view    = assume cast(*Table.Panel, session.view)
    completeViewerBackgroundLoad(ref host, ref view.load)
    view.dockStyle = .Center
    host.root.applyLayout()

    Swag.require(view.addFilter(1, ">=20") and view.addFilter(3, "!=Sent"))
    view.applySort(0, false)
    view.addSort(1, true)
    view.setColumnShown(4, false)
    view.toggleRowNumbers()
    view.freezeColumns(1)
    view.setColumnWidth(6, 420)
    view.goToAddress("3:day", source: false)
    view.list.scrollWnd.setScrollPos(60, 0)

    var image = host.renderSettled(ref host.root)
    assertScopeImageGolden(ref image, "viewer.table.filtered-columns.encre")
}
