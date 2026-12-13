package ai.virtus.hushrelay.meeting

import com.google.mlkit.genai.common.DownloadStatus
import com.google.mlkit.genai.common.FeatureStatus
import com.google.mlkit.genai.common.GenAiException
import com.google.mlkit.genai.prompt.Generation
import com.google.mlkit.genai.prompt.GenerativeModel
import com.google.mlkit.genai.prompt.TextPart
import com.google.mlkit.genai.prompt.generateContentRequest
import kotlinx.coroutines.flow.first

/** Gemini Nano through AICore, with ML Kit's GenAI Prompt API (`com.google.mlkit:genai-prompt`): the model is the system's, shared
 * by the apps on the phone, and a prompt never leaves it. AICore answers only the app in front, so [inForeground] is checked
 * before every call and a call made without it fails as a refusal the summarizer reads as "later", never as a retry. There
 * is no other model behind this one: where AICore is missing or says no, the meeting keeps its transcript. */
internal class GeminiNano(private val inForeground: () -> Boolean) : SummaryModel {
    private val client: GenerativeModel by lazy { Generation.getClient() }

    private suspend fun <T> guarded(call: suspend () -> T): T {
        if (!inForeground()) throw ModelException(ModelProblem.BackgroundBlocked)
        try {
            return call()
        } catch (e: GenAiException) {
            throw ModelException(problem(e.errorCode), e)
        }
    }

    override suspend fun status(): ModelStatus = try {
        // checkStatus() still answers from the background; only inference does not.
        when (client.checkStatus()) {
            FeatureStatus.AVAILABLE -> ModelStatus.Available
            FeatureStatus.DOWNLOADABLE -> ModelStatus.Downloadable
            FeatureStatus.DOWNLOADING -> ModelStatus.Downloading
            else -> ModelStatus.Unavailable
        }
    } catch (_: GenAiException) { ModelStatus.Unavailable }

    override suspend fun download() {
        try {
            val last = client.download().first { it is DownloadStatus.DownloadCompleted || it is DownloadStatus.DownloadFailed }
            if (last is DownloadStatus.DownloadFailed) throw ModelException(problem(last.e.errorCode), last.e)
        } catch (e: GenAiException) {
            throw ModelException(problem(e.errorCode), e)
        }
    }

    override suspend fun tokenLimit(): Int = guarded { client.getTokenLimit() }

    override suspend fun countTokens(prompt: String): Int = guarded { client.countTokens(request(prompt, 1)).totalTokens }

    override suspend fun generate(prompt: String, maxOutputTokens: Int): String = guarded {
        client.generateContent(request(prompt, maxOutputTokens)).candidates.firstOrNull()?.text.orEmpty()
    }

    private fun request(prompt: String, maxOutputTokens: Int) = generateContentRequest(TextPart(prompt)) {
        temperature = 0.2f
        candidateCount = 1
        this.maxOutputTokens = maxOutputTokens
    }

    private fun problem(code: Int) = problemFor(code)
}

/** [GenAiException.ErrorCode]'s values (an annotation type Kotlin can't read the constants of), from the ML Kit reference. */
internal fun problemFor(code: Int) = when (code) {
    30 -> ModelProblem.BackgroundBlocked                          // BACKGROUND_USE_BLOCKED
    9 -> ModelProblem.Busy                                        // BUSY
    27 -> ModelProblem.Quota                                      // PER_APP_BATTERY_USE_QUOTA_EXCEEDED
    8, 16, -101, 606, 604 -> ModelProblem.NotAvailable            // NOT_AVAILABLE, NOT_SUPPORTED, AICORE_INCOMPATIBLE, FEATURE_NOT_FOUND, NEEDS_SYSTEM_UPDATE
    12 -> ModelProblem.TooLarge                                   // REQUEST_TOO_LARGE
    else -> ModelProblem.Other
}
