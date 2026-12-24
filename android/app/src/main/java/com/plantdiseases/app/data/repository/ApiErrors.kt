package com.plantdiseases.app.data.repository

// Failures the app-API repositories return. Screens map them to error cards
// and limit dialogs, whichever repository the call went through.

class ServerTimeoutException : Exception("Server is not responding")
class NoNetworkException : Exception("No network connection")
class RateLimitException : Exception("Server is busy, please wait")

/** Which daily allowance a metered request spends. */
enum class MeteredFeature { ANALYSIS, FRONTIER_ANALYSIS, IDENTIFICATION, CHAT, CARE_PLAN, LIVE_SCAN, OTHER }

class ProRequiredException(
    val plan: String?,
    val limit: Int?,
    val remaining: Int?,
    val resetAt: String?,
    val feature: MeteredFeature = MeteredFeature.OTHER,
    val guest: Boolean = false,
) : Exception("PlantDiseases PRO is required")

class QuotaExhaustedException(
    val plan: String,
    val limit: Int,
    val remaining: Int,
    val resetAt: String,
    val feature: MeteredFeature = MeteredFeature.OTHER,
    val guest: Boolean = false,
) : Exception("Daily $plan quota exhausted")

class ServerStartingException : Exception("Server is starting / pipeline unavailable")

/**
 * A live scan request was cut off or turned away for now. The same pass id can
 * be sent again and costs nothing more. [retryAfterMs] is the server's own wait.
 */
class LiveRetryException(
    val retryAfterMs: Long? = null,
    cause: Throwable? = null,
) : Exception("Live scan request can be sent again", cause)

/** The server gave up on a live scan for good. */
class LiveCheckFailedException(detail: String?) : Exception("Live scan failed on the server: $detail")
class ModelUnavailableException(
    val family: String,
    val reason: String?,
    val serverMessage: String?,
) : Exception("Model family $family is unavailable${reason?.let { ": $it" }.orEmpty()}")
class InvalidAnalysisResponseException(
    val violation: String,
) : Exception("Analysis response violated the diagnostic contract: $violation")
class UnsupportedImageException : Exception("Unsupported image format")
class FeedbackReceiptException : Exception("Feedback receipt is unavailable")
class CommunityRequestException(val statusCode: Int) : Exception("Community request failed: $statusCode")
