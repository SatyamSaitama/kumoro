import CoreGraphics
import Foundation
import Testing
@testable import Kumoro

@Suite struct KumoroP1SlicesTests {
    @Test func w41_w49_w50_checkpointPauseCurrencyChangeResumeWithoutDuplicateRowsAndStopQueue() {
        let planned: [KumoroCheckpointStep] = [
            .init(id: "s1", label: "Add Laptop row"),
            .init(id: "s2", label: "Add Mouse row"),
            .init(id: "s3", label: "Add Monitor row"),
            .init(id: "s4", label: "Add Tax column"),
        ]
        var cp = KumoroTaskCheckpoint()
        cp.updateParameter("currency", value: "USD")
        cp.markVerified(planned[0])
        cp.markVerified(planned[1])
        cp.updateParameter("account_token", value: "tok_secret_123", sensitive: true)
        cp.enqueue("Export summary CSV")
        cp.enqueue("Open mail draft with token", sensitive: true)
        cp.enqueue("Archive notes")
        #expect(cp.queued.count == 3)

        // Reorder and remove
        cp.reorderQueued(from: 2, to: 0)
        #expect(cp.queued[0].text == "Archive notes")
        let dropID = cp.queued[0].id
        cp.removeQueued(id: dropID)
        #expect(cp.queued.count == 2)

        // Privacy pause purges sensitive parameters and queued items, demands reselection
        cp.pause(purgeSensitive: true)
        #expect(cp.parameters["account_token"] == nil)
        #expect(cp.parameters["currency"] == "USD")
        #expect(cp.queued.count == 1)
        #expect(cp.requiresReselection)
        #expect(cp.summary(totalPlanned: 4).contains("Paused: Completed 2 of 4 steps"))
        var blockedResume = cp
        #expect(blockedResume.remainingSteps(from: planned) == nil)

        // Acknowledge reselection, change currency to INR, resume WITHOUT duplicating s1/s2
        cp.acknowledgeReselection()
        cp.updateParameter("currency", value: "INR")
        let remaining = cp.remainingSteps(from: planned)
        #expect(remaining?.map(\.id) == ["s3", "s4"])
        #expect(cp.summary(totalPlanned: 4).contains("currency INR"))

        // Stop prevents auto-start of next queued task
        cp.stop()
        #expect(cp.dequeueNextIfAllowed() == nil)
    }

    @Test func browserChoiceHandlesSwitchDuplicatesAndConnectionFailureWithoutRestartingService() {
        #expect(KumoroBrowserChoice.requestedBrowserOverride(in: "Chrome instead") == "com.google.Chrome")
        #expect(KumoroBrowserChoice.requestedBrowserOverride(in: "use Safari") == "com.apple.Safari")

        let pythonTab = KumoroBrowserTab(browserBundleID: "com.apple.Safari", windowID: 1, tabID: "t1",
                                          title: "Python Docs", url: "https://docs.python.org/3/", loaded: true, visibleError: nil)
        let dupTab = KumoroBrowserTab(browserBundleID: "com.apple.Safari", windowID: 2, tabID: "t2",
                                       title: "Python Docs", url: "https://docs.python.org/3/library/", loaded: true, visibleError: nil)
        let chromeErr = KumoroBrowserTab(browserBundleID: "com.google.Chrome", windowID: 3, tabID: "c1",
                                          title: "Error", url: "https://app.test/", loaded: true, visibleError: "ERR_CONNECTION_REFUSED")

        #expect(KumoroBrowserChoice.resolve(browserBundleID: "com.apple.Safari", targetURLPrefix: "https://docs.python.org/3/", tabs: [pythonTab]) == .bound(pythonTab))
        if case .askDuplicateTab(let q, let tabs) = KumoroBrowserChoice.resolve(browserBundleID: "com.apple.Safari", targetURLPrefix: "https://docs.python.org/3", tabs: [pythonTab, dupTab]) {
            #expect(q.contains("2 tabs"))
            #expect(tabs.count == 2)
        } else { Issue.record("Duplicate unresolved tabs must prompt") }

        let errOutcome = KumoroBrowserChoice.resolve(browserBundleID: "com.google.Chrome", targetURLPrefix: "https://app.test/", tabs: [chromeErr])
        #expect(errOutcome == .connectionError(message: "ERR_CONNECTION_REFUSED", canRetry: true, restartService: false))
    }

    @Test func receiptToDraftMarksAmbiguousDatesValidatesTotalsPreservesEditsAndNeverSubmits() {
        #expect(KumoroReceiptDraft.isAmbiguousDate("04/05/2026"))
        #expect(!KumoroReceiptDraft.isAmbiguousDate("25/05/2026"))
        var draft = KumoroReceiptDraft(localeIdentifier: "en_IN", currencyCode: "INR", fields: [
            .init(id: "merchant", sourceRegion: CGRect(x: 0.1, y: 0.05, width: 0.6, height: 0.08), rawText: "Metro Cafe", normalizedValue: "Metro Cafe", confidence: 0.96, ambiguous: false),
            .init(id: "date", sourceRegion: CGRect(x: 0.1, y: 0.15, width: 0.4, height: 0.06), rawText: "04/05/2026", normalizedValue: "04/05/2026", confidence: 0.90, ambiguous: KumoroReceiptDraft.isAmbiguousDate("04/05/2026")),
            .init(id: "subtotal", sourceRegion: CGRect(x: 0.5, y: 0.60, width: 0.3, height: 0.05), rawText: "₹1,000.00", normalizedValue: "1000.00", confidence: 0.97, ambiguous: false),
            .init(id: "tax", sourceRegion: CGRect(x: 0.5, y: 0.66, width: 0.3, height: 0.05), rawText: "₹180.00", normalizedValue: "180.00", confidence: 0.80, ambiguous: false),
            .init(id: "total", sourceRegion: CGRect(x: 0.5, y: 0.72, width: 0.3, height: 0.06), rawText: "₹1,180.00", normalizedValue: "1180.00", confidence: 0.95, ambiguous: false),
        ])
        #expect(draft.totalsValid())
        #expect(Set(draft.uncertainFields.map(\.id)) == ["date", "tax"])
        let f1 = draft.fillField(id: "merchant")
        let f2 = draft.fillField(id: "subtotal")
        draft.skipField(id: "date")
        let f3 = draft.fillField(id: "date") // Skipped field stays untouched
        #expect(f1 && f2 && !f3)
        #expect(draft.missingRequiredFields == ["date", "total"])
        #expect(!draft.submitted)
        #expect(draft.draftSummary().contains("Nothing submitted."))
    }
}
