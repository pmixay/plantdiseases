package com.plantdiseases.app.util

import org.junit.Assert.assertEquals
import org.junit.Test

/** Synthetic boundary cases shared with the iOS test target. */
class HealthParityTest {
    @Test
    fun replayHistories() {
        val histories = checkNotNull(javaClass.getResourceAsStream("/health.csv"))
        histories.bufferedReader().useLines { lines ->
            lines.drop(1).forEach { line ->
                val row = line.split(',')
                val scans = row[1].split('|').map {
                    val (hours, healthy, confidence) = it.split(':')
                    PlantHealth.ScanInput(-hours.toLong() * 3600000L, healthy == "1", confidence.toFloat(), false)
                }
                val verdict = PlantHealth.evaluate(
                    scans,
                    row[2] == "1",
                    PlantHealth.Adherence(row[3].toInt(), row[4].toInt()),
                    0L,
                )
                assertEquals(row[0], row[5], verdict.status.name)
                assertEquals(row[0], row[6].toIntOrNull(), verdict.score)
                assertEquals(row[0], row[7].toIntOrNull(), verdict.weekDelta)
            }
        }
    }
}
