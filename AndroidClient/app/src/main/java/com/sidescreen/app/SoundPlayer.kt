package com.sidescreen.app

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.media.MediaCodec
import android.media.MediaFormat
import java.nio.ByteBuffer
import kotlin.concurrent.thread

/** Plays the Mac's sound through whatever the tablet plays on: its speakers, or its own earphones. */
class SoundPlayer {
    private val buffer = SoundBuffer()

    init {
        thread(name = "MacSound", priority = Thread.MAX_PRIORITY) {
            android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_AUDIO)
            try {
                run()
            } catch (e: Exception) {
                diagLog("Sound stopped: ${e.javaClass.simpleName}: ${e.message}")
            }
        }
    }

    fun play(packet: ByteArray) = buffer.put(packet)

    fun clear() = buffer.clear()

    fun release() = buffer.close()

    private fun run() {
        val decoder = MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_AUDIO_OPUS)
        var track: AudioTrack? = null
        try {
            val format =
                MediaFormat.createAudioFormat(
                    MediaFormat.MIMETYPE_AUDIO_OPUS,
                    SoundWire.SAMPLE_RATE,
                    SoundWire.CHANNELS,
                )
            SoundWire.decoderSetup().forEachIndexed { index, data ->
                format.setByteBuffer("csd-$index", ByteBuffer.wrap(data))
            }
            decoder.configure(format, null, null, 0)
            decoder.start()
            track = createTrack()
            track.play()
            diagLog("Playing the Mac's sound")
            decode(decoder, track)
        } finally {
            decoder.release()
            track?.release()
        }
    }

    private fun decode(
        decoder: MediaCodec,
        track: AudioTrack,
    ) {
        val info = MediaCodec.BufferInfo()
        var time = 0L
        while (true) {
            val packet = buffer.take() ?: return
            val index = decoder.dequeueInputBuffer(WAIT_US)
            if (index >= 0) {
                decoder.getInputBuffer(index)?.put(packet)
                decoder.queueInputBuffer(index, 0, packet.size, time, 0)
                time += PACKET_US
            }
            var output = decoder.dequeueOutputBuffer(info, WAIT_US)
            while (output >= 0 || output == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                if (output >= 0) {
                    decoder.getOutputBuffer(output)?.let { pcm ->
                        pcm.position(info.offset)
                        pcm.limit(info.offset + info.size)
                        // Waits until there is room, which sets the pace.
                        track.write(pcm, info.size, AudioTrack.WRITE_BLOCKING)
                    }
                    decoder.releaseOutputBuffer(output, false)
                }
                output = decoder.dequeueOutputBuffer(info, 0)
            }
        }
    }

    private fun createTrack(): AudioTrack {
        val channels = AudioFormat.CHANNEL_OUT_STEREO
        val encoding = AudioFormat.ENCODING_PCM_16BIT
        val least = AudioTrack.getMinBufferSize(SoundWire.SAMPLE_RATE, channels, encoding)
        return AudioTrack
            .Builder()
            .setAudioAttributes(
                AudioAttributes
                    .Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                    .build(),
            ).setAudioFormat(
                AudioFormat
                    .Builder()
                    .setSampleRate(SoundWire.SAMPLE_RATE)
                    .setChannelMask(channels)
                    .setEncoding(encoding)
                    .build(),
            ).setPerformanceMode(AudioTrack.PERFORMANCE_MODE_LOW_LATENCY)
            .setBufferSizeInBytes(maxOf(least, 2 * PACKET_BYTES))
            .build()
    }

    private fun diagLog(msg: String) = DiagLog.log("SND", msg)

    private companion object {
        const val WAIT_US = 10_000L
        const val PACKET_US = 20_000L

        /** 20 ms of two channels with 16 bits. */
        const val PACKET_BYTES = 960 * 2 * 2
    }
}
