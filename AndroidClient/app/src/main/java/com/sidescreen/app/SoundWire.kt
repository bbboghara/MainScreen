package com.sidescreen.app

import java.nio.ByteBuffer
import java.nio.ByteOrder

/** The Mac's sound: 48 kHz stereo in Opus packets of 20 ms. See TabletSound in the Mac app. */
object SoundWire {
    /** To the Mac: "I play sound." Macs that predate this skip the byte. */
    const val MESSAGE_SUPPORT = 34

    /** From the Mac: two bytes of length, then the packet. */
    const val MESSAGE_SOUND = 35

    /** To the Mac: the speaker button. From the Mac: where its sound goes. 1 is the tablet, 0 the Mac. */
    const val MESSAGE_OUTPUT = 36

    const val SAMPLE_RATE = 48_000
    const val CHANNELS = 2

    /** What macOS puts before the first sample. */
    private const val PRE_SKIP = 312
    private const val SEEK_PRE_ROLL_NS = 80_000_000L

    fun output(onTablet: Boolean): ByteArray = byteArrayOf(MESSAGE_OUTPUT.toByte(), if (onTablet) 1 else 0)

    /** What Android's decoder wants to know first: the header of an Opus file, and two times in ns. */
    fun decoderSetup(): List<ByteArray> {
        val head =
            ByteBuffer
                .allocate(19)
                .order(ByteOrder.LITTLE_ENDIAN)
                .put("OpusHead".toByteArray(Charsets.US_ASCII))
                .put(1.toByte())
                .put(CHANNELS.toByte())
                .putShort(PRE_SKIP.toShort())
                .putInt(SAMPLE_RATE)
                .putShort(0)
                .put(0.toByte())
                .array()
        return listOf(head, nanos(PRE_SKIP * 1_000_000_000L / SAMPLE_RATE), nanos(SEEK_PRE_ROLL_NS))
    }

    private fun nanos(value: Long): ByteArray =
        ByteBuffer
            .allocate(8)
            .order(ByteOrder.nativeOrder())
            .putLong(value)
            .array()
}
