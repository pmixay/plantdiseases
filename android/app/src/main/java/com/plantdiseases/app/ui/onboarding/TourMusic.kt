package com.plantdiseases.app.ui.onboarding

import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaPlayer
import android.widget.ImageButton
import com.plantdiseases.app.R

/** The tour owns this player. No shared settings, streaming or background playback. */
internal class TourMusic(private val toggle: ImageButton, initiallyMuted: Boolean) {
    private val context = toggle.context
    private val audio = context.getSystemService(AudioManager::class.java)
    private val attrs = AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
        .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build()
    private var player: MediaPlayer? = null
    private var ready = false
    private var active = false
    private var focused = false
    private var released = false
    var muted = initiallyMuted
        private set
    private val focus = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK)
        .setAudioAttributes(attrs)
        .setOnAudioFocusChangeListener { change -> focusChanged(change) }
        .build()

    init {
        render()
        toggle.setOnClickListener {
            if (muted) {
                muted = false
                if (active) prepare()
            } else {
                silence()
            }
            render()
        }
    }

    private fun render() {
        toggle.setImageResource(if (muted) R.drawable.tour_sound_off else R.drawable.tour_sound_on)
        toggle.contentDescription = context.getString(if (muted) R.string.tour_sound_on else R.string.tour_sound_off)
    }

    private fun focusChanged(change: Int) {
        if (!active || muted || released) return
        when (change) {
            AudioManager.AUDIOFOCUS_GAIN -> if (ready) player?.start()
            AudioManager.AUDIOFOCUS_LOSS -> silence()
            else -> if (ready) player?.pause()
        }
    }

    private fun silence() {
        muted = true
        stopPlayback()
        render()
    }

    private fun stopPlayback() {
        if (ready) player?.pause()
        if (focused) audio.abandonAudioFocusRequest(focus)
        focused = false
    }

    fun resume() {
        if (released || active) return
        active = true
        if (muted) return
        if (audio.isMusicActive) silence() else prepare()
    }

    private fun start() {
        if (!active || muted || released || !ready) return
        focused = audio.requestAudioFocus(focus) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        if (focused) player?.start() else silence()
    }

    private fun prepare() {
        if (player != null) {
            start()
            return
        }
        try {
            val p = MediaPlayer()
            player = p
            p.setAudioAttributes(attrs)
            context.resources.openRawResourceFd(R.raw.tour_morning).use { fd ->
                p.setDataSource(fd.fileDescriptor, fd.startOffset, fd.length)
            }
            p.setVolume(.45f, .45f)
            p.isLooping = true
            p.setOnErrorListener { _, _, _ ->
                failed()
                true
            }
            p.setOnPreparedListener {
                if (it === player && !released) {
                    ready = true
                    start()
                }
            }
            p.prepareAsync()
        } catch (_: java.io.IOException) {
            failed()
        } catch (_: RuntimeException) {
            failed()
        }
    }

    private fun failed() {
        ready = false
        player?.release()
        player = null
        silence()
    }

    fun pause() {
        active = false
        stopPlayback()
    }

    fun release() {
        if (released) return
        released = true
        pause()
        ready = false
        player?.release()
        player = null
    }
}
