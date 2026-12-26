package com.plantdiseases.app.ui.onboarding

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Canvas
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.os.SystemClock
import android.view.accessibility.AccessibilityManager
import androidx.appcompat.widget.AppCompatImageView
import com.plantdiseases.app.R
import kotlin.math.PI
import kotlin.math.cos

/** Local details in the original illustration coordinates. The camera stays fixed. */
internal class LivingIllustration(context: Context, private val scene: Int) : AppCompatImageView(context) {
    private val pen = Paint(Paint.ANTI_ALIAS_FLAG).apply { strokeCap = Paint.Cap.ROUND }
    private val path = Path()
    private val start = SystemClock.uptimeMillis()
    private val access = context.getSystemService(AccessibilityManager::class.java)
    private val cat = scene == R.drawable.tour_window

    init {
        id = R.id.tour_art
        scaleType = if (cat) ScaleType.MATRIX else ScaleType.CENTER_CROP
        setImageResource(scene)
    }
    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        if (cat) {
            val scale = maxOf(w / 1320f, h / 660f)
            imageMatrix = Matrix().apply {
                setScale(scale, scale)
                postTranslate((w - 1320 * scale) * .17f, (h - 660 * scale) * .5f)
            }
        }
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        if (!ValueAnimator.areAnimatorsEnabled() || access?.isTouchExplorationEnabled == true) return
        val time = (SystemClock.uptimeMillis() - start) % 6000L
        canvas.save()
        canvas.concat(imageMatrix)
        if (cat) {
            sleeping(canvas, time)
        } else {
            // Follow the leaf, then focus again. Keep the original lids and lashes.
            val glance = when {
                time < 1140 -> 0f
                time < 1450 -> (time - 1140) / 310f
                time < 3160 -> 1f
                time < 3560 -> (3560 - time) / 400f
                else -> 0f
            }
            val shift = glance * glance * (3 - 2 * glance)
            if (scene == R.drawable.tour_worry) {
                canvas.translate(570f, 450f)
                canvas.scale(.5f, .5f)
                path.rewind()
                path.moveTo(150f, 147f)
                path.quadTo(205f, 170f, 246f, 197f)
                path.cubicTo(228f, 221f, 151f, 212f, 150f, 169f)
                path.close()
                iris(canvas, 179f, 177f, 27f, shift)
                path.rewind()
                path.moveTo(384f, 235f)
                path.quadTo(443f, 262f, 492f, 280f)
                path.cubicTo(449f, 325f, 360f, 285f, 384f, 235f)
                path.close()
                iris(canvas, 411f, 264f, 28f, shift)
            } else {
                canvas.translate(665f, 230f)
                canvas.scale(.5f, .5f)
                path.rewind()
                path.moveTo(211f, 160f)
                path.quadTo(261f, 174f, 284f, 199f)
                path.cubicTo(260f, 206f, 208f, 205f, 211f, 160f)
                path.close()
                iris(canvas, 233f, 181f, 20f, shift)
                path.rewind()
                path.moveTo(385f, 222f)
                path.quadTo(430f, 230f, 470f, 246f)
                path.cubicTo(446f, 270f, 374f, 258f, 385f, 222f)
                path.close()
                iris(canvas, 408f, 239f, 21f, shift)
            }
        }
        canvas.restore()
        if (isShown && windowVisibility == VISIBLE) {
            val delay = when {
                cat -> 33L
                time < 1140 -> 1140 - time
                time in 1450..3159 -> 3160 - time
                time >= 3560 -> 7140 - time
                else -> 25L
            }
            postInvalidateDelayed(delay)
        }
    }

    private fun iris(canvas: Canvas, x: Float, y: Float, r: Float, t: Float) {
        canvas.save()
        canvas.clipPath(path)
        canvas.drawColor(0xFFFFE6C2.toInt())
        canvas.translate(x + r * .32f * t, y + r * .11f * t)
        canvas.rotate(-18f)
        pen.color = 0xFF492616.toInt()
        canvas.drawOval(-r, -1.38f * r, r, 1.38f * r, pen)
        pen.color = 0xFF2D190F.toInt()
        canvas.drawCircle(-.09f * r, -.03f * r, .72f * r, pen)
        pen.color = 0xCDFFDEAC.toInt()
        canvas.drawCircle(-.28f * r, -.33f * r, .125f * r, pen)
        canvas.restore()
    }

    // Pivot the ear as one piece. The feathered edge keeps the surrounding
    // fur and cheek stationary as the tip moves against the wall.
    private val earMask by lazy {
        val clamp = android.graphics.Shader.TileMode.CLAMP
        val mask = android.graphics.RadialGradient(
            548f,
            372f,
            30f,
            intArrayOf(0xff000000.toInt(), 0xff000000.toInt(), 0),
            floatArrayOf(0f, .59f, 1f),
            clamp
        )
        Paint(Paint.ANTI_ALIAS_FLAG).apply {
            shader = mask
            xfermode = android.graphics.PorterDuffXfermode(android.graphics.PorterDuff.Mode.DST_IN)
        }
    }

    private fun sleeping(c: Canvas, time: Long) {
        val breath = (.5 - .5 * cos(time * PI / 1500)).toFloat()
        // The contour of the rib cage rises just behind the resting head.
        c.save()
        path.rewind()
        path.moveTo(566f, 389f)
        path.cubicTo(608f, 351f, 714f, 335f, 784f, 435f)
        path.lineTo(773f, 461f)
        path.quadTo(667f, 409f, 566f, 389f)
        path.close()
        c.clipPath(path)
        c.translate(0f, -7f * breath)
        drawable.draw(c)
        c.restore()

        // A single short flick with a slower return, pivoting at the ear root.
        val elapsed = time - 1650
        if (elapsed in 1..649) {
            val t = if (elapsed <= 210) elapsed / 210f else (650 - elapsed) / 440f
            val lift = t * t * (3 - 2 * t)
            c.save()
            c.rotate(7.5f * lift, 546f, 396f)
            c.saveLayer(518f, 342f, 578f, 402f, null)
            c.clipRect(518f, 342f, 578f, 402f)
            drawable.draw(c)
            c.drawRect(518f, 342f, 578f, 402f, earMask)
            c.restore()
            c.restore()
        }
        pen.style = Paint.Style.STROKE
        pen.color = 0xBBFFF1CF.toInt()
        pen.strokeWidth = 1.2f
        for (i in 0..2) {
            path.rewind()
            path.moveTo(578f, 478f + i * 3)
            path.quadTo(613f, 452f + 10 * i, 646f, 448f + 12 * i - 6 * breath)
            c.drawPath(path, pen)
        }
    }
}
