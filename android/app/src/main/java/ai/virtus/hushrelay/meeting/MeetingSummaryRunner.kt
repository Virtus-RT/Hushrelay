package ai.virtus.hushrelay.meeting

/** Writes the summaries of the meetings that wait for one, with the on-device model, **only while Hushrelay is the app in
 * front** (the caller runs it from a resumed screen): AICore answers nothing else, and the recorder service is never that
 * app. A refusal ends the run and leaves the meeting waiting, with the reason; nothing retries in a loop. A meeting whose
 * language or phone the model can't serve keeps its transcript and no summary (`summarizer` `none`). No other model, and
 * no network, ever stands in for it. */
internal class MeetingSummaryRunner(private val store: MeetingStore, private val model: SummaryModel,
                                    now: () -> Long = System::currentTimeMillis) {
    private val summarizer = OnDeviceSummarizer(model, now)

    /** Tries one meeting. [download] lets it fetch the model through the system when it isn't on the phone yet (the person asked). */
    suspend fun run(id: String, download: Boolean): SummaryOutcome? {
        val state = store.state(id) ?: return null
        if (!state.finished || state.summary != SummaryState.Pending) return null
        val meeting = store.load(id) ?: return null
        val outcome = summarizer.summarize(meeting.segments, state.language, download)
        when (outcome) {
            is SummaryOutcome.Done -> store.saveSummary(id, outcome.summary, MeetingSummarizer(ENGINE), SummaryState.Done, null)
            is SummaryOutcome.Skipped -> store.saveSummary(id, null, MeetingSummarizer("none"), SummaryState.Skipped, outcome.reason)
            is SummaryOutcome.Later -> store.saveSummary(id, null, MeetingSummarizer("none"), SummaryState.Pending, outcome.reason)
        }
        return outcome
    }

    /** Every waiting meeting, newest first, until the model says not now. A meeting file added without a summary is only offered
     * one: it waits for the person's Summarize, unless this phone can't write one for it. */
    suspend fun runPending(download: Boolean = false) {
        for (state in store.list()) {
            if (!state.finished || state.summary != SummaryState.Pending) continue
            if (state.summaryReason == SummaryReason.OFFERED) { offer(state); continue }
            if (run(state.id, download) is SummaryOutcome.Later) return
        }
    }

    /** Keeps the offer for a meeting file added without a summary when the phone's model can serve its language; otherwise marks it
     * as keeping its transcript only. Asking the model's status works from the background and writes nothing. */
    suspend fun offer(state: MeetingState) {
        if (state.summaryReason != SummaryReason.OFFERED) return
        val serves = state.language in OnDeviceSummarizer.LANGUAGES && model.status() != ModelStatus.Unavailable
        if (!serves) store.saveSummary(state.id, null, MeetingSummarizer("none"), SummaryState.Skipped, SummaryReason.TRANSCRIPT_ONLY)
    }

    companion object {
        const val ENGINE = "geminiNano"
    }
}
