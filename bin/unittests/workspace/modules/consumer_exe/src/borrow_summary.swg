// Imported borrow summaries ('Swag.BorrowSummary' in the generated API): caller-owned
// data flows through summarized callees without a diagnostic; the error cases (local
// data through the same callees) are covered in bin/unittests/sanity/borrow_escape.swg
// for the intra-module half, and rely on the same judgement path here.
using StaticApi

var gConsumerBorrowInt: s32 = 3

func verifyImportedBorrowSummaries()
{
    let p = depBorrowPassthrough(ref gConsumerBorrowInt)
    Swag.assert(p == ref gConsumerBorrowInt)

    let q = depBorrowWrap(ref gConsumerBorrowInt)
    Swag.assert(q == ref gConsumerBorrowInt)

    depBorrowStash(ref gConsumerBorrowInt)
    Swag.assert(depBorrowStashed() == ref gConsumerBorrowInt)

    var local: s32 = 5
    Swag.assert(depBorrowRead(ref local) == 5)

    let carrier = depBorrowCreateCarrierWrapped(ref local)
    Swag.assert(deref carrier.target == 5)
    depBorrowReleaseCarrier(carrier)
    Swag.assert(local == 5)

    let pair = depBorrowMakePair(ref gConsumerBorrowInt, ref gConsumerBorrowInt)
    Swag.assert(pair.first == ref gConsumerBorrowInt)
    Swag.assert(pair.second == ref gConsumerBorrowInt)

    // Imported pair summary: caller-owned data into a global container is fine.
    gConsumerContainer.add(ref gConsumerBorrowInt)
    Swag.assert(gConsumerContainer.slot == ref gConsumerBorrowInt)
}

var gConsumerContainer: DepBorrowContainer
