package com.plantdiseases.app.ui.onboarding

import android.content.Context
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Shader
import android.util.AttributeSet
import android.view.View
import com.plantdiseases.app.R
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin

/** A single locally drawn shot. The focus stays on the same spot as the photo moves. */
internal class OnboardingIntroArtwork(context: Context, attrs: AttributeSet?) : View(context, attrs) {
    private val photo = BitmapFactory.decodeResource(resources, R.drawable.onboarding_intro_leaf)
    private val photoPaint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
    private val ink = Paint(Paint.ANTI_ALIAS_FLAG)
    private val photoBounds = RectF()
    private val frame = RectF()
    private val thumbnail = RectF()
    private val corners = Path()
    private val accent = context.getColor(R.color.intro_accent)
    private val panel = context.getColor(R.color.intro_panel)
    private var shade: Shader? = null
    private var focusX = 0f
    private var focusY = 0f
    private var unit = 0f
    private var cropScale = 1f

    var position = 0L
        set(value) {
            if (field != value) {
                field = value
                invalidate()
            }
        }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        if (w == 0 || h == 0) return
        unit = min(w, h) / 240f
        cropScale = max(w.toFloat() / photo.width, h.toFloat() / photo.height)
        focusX = w / 2f + (0.69f - 0.5f) * photo.width * cropScale
        focusY = h / 2f + (0.46f - 0.5f) * photo.height * cropScale
        frame.set(w * 0.12f, h * 0.23f, w * 0.88f, h * 0.84f)
        shade = LinearGradient(
            0f,
            0f,
            0f,
            h.toFloat(),
            intArrayOf(0x78101C13, 0x08101C13, 0x65101C13),
            null,
            Shader.TileMode.CLAMP,
        )
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        drawPhoto(canvas)
        val finding = phase(OnboardingIntro.FINDING_MS - 300, OnboardingIntro.FINDING_MS + 450)
        drawScan(canvas, 1f - finding)
        drawFocus(canvas, finding)
        drawGardenEntry(canvas, phase(OnboardingIntro.GARDEN_MS - 180, OnboardingIntro.GARDEN_MS + 700))
    }

    private fun drawPhoto(canvas: Canvas) {
        val scale = cropScale * (1f + 0.15f * phase(0, OnboardingIntro.GARDEN_MS))
        val left = focusX - photo.width * 0.69f * scale
        val top = focusY - photo.height * 0.46f * scale
        photoBounds.set(left, top, left + photo.width * scale, top + photo.height * scale)
        canvas.drawBitmap(photo, null, photoBounds, photoPaint)
        ink.style = Paint.Style.FILL
        ink.alpha = 255
        ink.shader = shade
        canvas.drawRect(0f, 0f, width.toFloat(), height.toFloat(), ink)
        ink.shader = null
    }

    private fun drawScan(canvas: Canvas, opacity: Float) {
        if (opacity == 0f) return
        val arm = 14 * unit
        corners.rewind()
        corners.moveTo(frame.left, frame.top + arm)
        corners.lineTo(frame.left, frame.top)
        corners.lineTo(frame.left + arm, frame.top)
        corners.moveTo(frame.right - arm, frame.top)
        corners.lineTo(frame.right, frame.top)
        corners.lineTo(frame.right, frame.top + arm)
        corners.moveTo(frame.right, frame.bottom - arm)
        corners.lineTo(frame.right, frame.bottom)
        corners.lineTo(frame.right - arm, frame.bottom)
        corners.moveTo(frame.left + arm, frame.bottom)
        corners.lineTo(frame.left, frame.bottom)
        corners.lineTo(frame.left, frame.bottom - arm)
        ink.style = Paint.Style.STROKE
        ink.strokeWidth = 2 * unit
        ink.strokeCap = Paint.Cap.ROUND
        ink.strokeJoin = Paint.Join.ROUND
        ink.color = accent
        ink.alpha = (240 * opacity).toInt()
        canvas.drawPath(corners, ink)

        val scan = phase(280, OnboardingIntro.FINDING_MS - 100)
        val y = frame.top + frame.height() * scan
        ink.alpha = (240 * sin(scan * Math.PI).toFloat() * opacity).toInt()
        canvas.drawLine(frame.left + 4 * unit, y, frame.right - 4 * unit, y, ink)
    }

    private fun drawFocus(canvas: Canvas, opacity: Float) {
        if (opacity == 0f) return
        val radius = (34f - 12f * opacity) * unit
        ink.style = Paint.Style.FILL
        ink.color = accent
        ink.alpha = (42 * opacity).toInt()
        canvas.drawCircle(focusX, focusY, radius, ink)
        ink.style = Paint.Style.STROKE
        ink.strokeWidth = 2 * unit
        ink.alpha = (255 * opacity).toInt()
        canvas.drawCircle(focusX, focusY, radius, ink)
        ink.strokeWidth = unit
        ink.alpha = (126 * opacity).toInt()
        canvas.drawCircle(focusX, focusY, radius + 5 * unit, ink)
    }

    private fun drawGardenEntry(canvas: Canvas, appearance: Float) {
        if (appearance == 0f) return
        val save = canvas.save()
        canvas.translate(18 * unit, height - (76 - 12 * (1 - appearance)) * unit)
        canvas.scale(unit, unit)
        ink.style = Paint.Style.FILL
        ink.color = panel
        ink.alpha = (245 * appearance).toInt()
        canvas.drawRoundRect(0f, 0f, 96f, 58f, 14f, 14f, ink)

        thumbnail.set(7f, 7f, 51f, 51f)
        photoPaint.alpha = (255 * appearance).toInt()
        canvas.drawBitmap(photo, null, thumbnail, photoPaint)
        photoPaint.alpha = 255

        ink.color = accent
        ink.alpha = (255 * appearance).toInt()
        canvas.drawCircle(73f, 29f, 13f, ink)
        ink.color = panel
        ink.alpha = (255 * appearance).toInt()
        ink.strokeWidth = 2f
        ink.strokeCap = Paint.Cap.ROUND
        canvas.drawLine(67f, 29f, 71f, 33f, ink)
        canvas.drawLine(71f, 33f, 79f, 25f, ink)
        canvas.restoreToCount(save)
    }

    private fun phase(start: Long, end: Long): Float {
        val t = ((position - start).toFloat() / (end - start)).coerceIn(0f, 1f)
        return t * t * (3f - 2f * t)
    }
}
