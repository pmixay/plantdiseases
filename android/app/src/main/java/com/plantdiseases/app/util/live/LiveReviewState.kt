package com.plantdiseases.app.util.live

/** Server confirmation states shown for each retained capture. */
enum class CaptureCheckStatus {
    QUEUED,
    CHECKING,
    DONE,
    FAILED,
}

data class CaptureCheck(
    val id: Int,
    val status: CaptureCheckStatus,
)

/** Derives only states represented by the existing confirm request lifecycle. */
fun captureChecks(
    ids: List<Int>,
    requested: Boolean,
    awaiting: Boolean,
    failed: Boolean,
    completedIds: Set<Int>,
): List<CaptureCheck> = ids.map { id ->
    val status = when {
        failed -> CaptureCheckStatus.FAILED
        !requested -> CaptureCheckStatus.QUEUED
        awaiting -> CaptureCheckStatus.CHECKING
        else -> CaptureCheckStatus.DONE
    }
    CaptureCheck(id, if (id in completedIds && !failed) CaptureCheckStatus.DONE else status)
}

fun captureProgress(checks: List<CaptureCheck>): Int =
    if (checks.isEmpty()) 0 else checks.count { it.status == CaptureCheckStatus.DONE }.times(100) / checks.size
