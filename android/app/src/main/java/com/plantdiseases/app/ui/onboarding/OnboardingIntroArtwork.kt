package com.plantdiseases.app.ui.onboarding

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.view.View
import kotlin.math.sin

/** Brief exposure on capture. No persistent viewfinder over the leaf. */
internal class OnboardingIntroArtwork(context: Context) : View(context) {
    private val pen = Paint(Paint.ANTI_ALIAS_FLAG).apply { strokeWidth = resources.displayMetrics.density * 2f }
    var lit = false
        set(value) {
            field = value
            invalidate()
        }
    var sweep = 0f
        set(value) {
            field = value
            invalidate()
        }
    override fun onDraw(canvas: Canvas) {
        if (lit) canvas.drawColor(0x32FFF5D4)
        if (sweep <= 0f || sweep >= 1f) return
        val flash = (1 - sweep * 4).coerceAtLeast(0f)
        if (flash > 0) canvas.drawColor(Color.argb((145 * flash * flash).toInt(), 255, 255, 255))
        val t = ((sweep - .10f) / .90f).coerceAtLeast(0f)
        pen.color = Color.argb((sin(Math.PI * t) * 200).toInt(), 150, 255, 182)
        val y = height * (.12f + .72f * t)
        canvas.drawLine(0f, y, width.toFloat(), y, pen)
    }
}
