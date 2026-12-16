package com.sidescreen.app

/**
 * Packets between the network, which delivers them unevenly, and the speaker, which takes one
 * every 20 ms. Holds a few back, more of them on a link that is less even, and drops some when
 * too many wait: the sound belongs to a picture.
 */
class SoundBuffer(
    private val now: () -> Long = { System.nanoTime() / 1_000_000 },
) {
    private val lock = Object()
    private val packets = ArrayDeque<ByteArray>()
    private var filling = true
    private var emptySince: Long? = null
    private var closed = false

    private var taken = 0
    private var fewest = Int.MAX_VALUE

    /** Packets that have to wait before the sound starts. */
    var target = MIN_TARGET
        private set

    val size: Int get() = synchronized(lock) { packets.size }

    fun put(packet: ByteArray) {
        synchronized(lock) {
            emptySince?.let { since ->
                // A longer gap is the Mac being silent, and no fault of the link.
                if (now() - since < SILENCE_MS) target = minOf(target + 1, MAX_TARGET)
            }
            emptySince = null
            packets.addLast(packet)
            if (packets.size > target + MAX_EXTRA) {
                while (packets.size > target) packets.removeFirst()
            }
            lock.notifyAll()
        }
    }

    /** The next packet, or null for now while too few wait. */
    fun poll(): ByteArray? =
        synchronized(lock) {
            if (filling && packets.size < target) return null
            filling = false
            val packet = packets.removeFirstOrNull()
            if (packet == null) {
                filling = true
                emptySince = now()
                resetCount()
                return null
            }
            // Two clocks never agree: without this the sound would fall behind over time.
            fewest = minOf(fewest, packets.size)
            if (++taken == COUNT) {
                if (fewest > target) packets.removeFirstOrNull()
                resetCount()
            }
            packet
        }

    /** Waits for the next packet. Null once closed. */
    fun take(): ByteArray? {
        synchronized(lock) {
            while (!closed) {
                poll()?.let { return it }
                lock.wait()
            }
            return null
        }
    }

    /** The sound goes somewhere else now. */
    fun clear() {
        synchronized(lock) {
            packets.clear()
            filling = true
            emptySince = null
            resetCount()
        }
    }

    fun close() {
        synchronized(lock) {
            closed = true
            lock.notifyAll()
        }
    }

    private fun resetCount() {
        taken = 0
        fewest = Int.MAX_VALUE
    }

    companion object {
        const val MIN_TARGET = 3
        const val MAX_TARGET = 12
        const val MAX_EXTRA = 12
        const val SILENCE_MS = 400L

        /** Packets in 5 seconds. */
        const val COUNT = 250
    }
}
