package com.sidescreen.app

import java.io.EOFException
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.math.BigInteger
import java.nio.ByteBuffer
import java.security.GeneralSecurityException
import java.security.KeyFactory
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.MessageDigest
import java.security.interfaces.ECPublicKey
import java.security.spec.ECFieldFp
import java.security.spec.ECGenParameterSpec
import java.security.spec.ECParameterSpec
import java.security.spec.ECPoint
import java.security.spec.ECPublicKeySpec
import java.util.concurrent.atomic.AtomicBoolean
import javax.crypto.Cipher
import javax.crypto.KeyAgreement
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * This tablet's part of the encrypted handshake. SecureHandshake in the Mac
 * app describes it; both apps test against the same example.
 *
 * @param token the pairing key, which is mixed into the keys and never sent
 */
class SecureHandshake(
    magic: ByteArray,
    private val token: ByteArray,
    private val keys: KeyPair = newKeys(),
) {
    /** The greeting: as long as what a Mac that predates it reads before it answers. */
    val hello: ByteArray = magic + compress((keys.public as ECPublicKey).w)

    /**
     * @param reply the Mac's one-time key and its confirmation
     * @return null when the Mac does not know the pairing key
     */
    @Throws(GeneralSecurityException::class)
    fun finish(reply: ByteArray): SecureChannel? {
        require(reply.size == REPLY_LENGTH)
        val macKey = reply.copyOf(POINT_LENGTH)
        val agreement = KeyAgreement.getInstance("ECDH")
        agreement.init(keys.private)
        agreement.doPhase(publicKey(macKey, (keys.public as ECPublicKey).params), true)

        val transcript = MessageDigest.getInstance("SHA-256").digest(hello + macKey)
        val okm = hkdf(agreement.generateSecret(), token, LABEL.toByteArray() + transcript, 3)
        val confirmation = okm.copyOfRange(2 * KEY_LENGTH, 3 * KEY_LENGTH)
        if (!MessageDigest.isEqual(confirmation, reply.copyOfRange(POINT_LENGTH, REPLY_LENGTH))) return null
        return SecureChannel(
            sendKey = okm.copyOf(KEY_LENGTH),
            receiveKey = okm.copyOfRange(KEY_LENGTH, 2 * KEY_LENGTH),
        )
    }

    companion object {
        val CONNECT_MAGIC = "SSWE".toByteArray()

        /** Code pairing: no pairing key yet, so it keeps out listeners but not an impostor. */
        val PAIR_MAGIC = "SSPE".toByteArray()
        val NO_TOKEN = ByteArray(32)
        val REPLY_MAGIC = "SSWF".toByteArray()

        private const val LABEL = "sidescreen-secure-1"
        private const val KEY_LENGTH = 32
        private const val COORDINATE_LENGTH = 32
        private const val POINT_LENGTH = 1 + 2 * COORDINATE_LENGTH
        const val REPLY_LENGTH = POINT_LENGTH + KEY_LENGTH

        private fun newKeys(): KeyPair =
            KeyPairGenerator.getInstance("EC").run {
                initialize(ECGenParameterSpec("secp256r1"))
                generateKeyPair()
            }

        private fun compress(point: ECPoint): ByteArray {
            val x = point.affineX.toByteArray().dropWhile { it == 0.toByte() }.toByteArray()
            val sign: Byte = if (point.affineY.testBit(0)) 3 else 2
            return byteArrayOf(sign) + ByteArray(COORDINATE_LENGTH - x.size) + x
        }

        internal fun publicKey(
            bytes: ByteArray,
            params: ECParameterSpec,
        ): ECPublicKey {
            if (bytes.size != POINT_LENGTH || bytes[0] != 4.toByte()) throw GeneralSecurityException("not a point")
            val x = BigInteger(1, bytes.copyOfRange(1, 1 + COORDINATE_LENGTH))
            val y = BigInteger(1, bytes.copyOfRange(1 + COORDINATE_LENGTH, POINT_LENGTH))
            // Not every provider checks that the point is on the curve.
            val p = (params.curve.field as ECFieldFp).p
            val right = x.pow(3).add(params.curve.a.multiply(x)).add(params.curve.b).mod(p)
            if (x >= p || y >= p || y.pow(2).mod(p) != right) throw GeneralSecurityException("not on the curve")
            return KeyFactory.getInstance("EC").generatePublic(ECPublicKeySpec(ECPoint(x, y), params)) as ECPublicKey
        }

        /** HKDF-SHA256 (RFC 5869), [blocks] times 32 bytes. */
        private fun hkdf(
            secret: ByteArray,
            salt: ByteArray,
            info: ByteArray,
            blocks: Int,
        ): ByteArray {
            val prk = hmac(salt, secret)
            var block = ByteArray(0)
            var out = ByteArray(0)
            for (i in 1..blocks) {
                block = hmac(prk, block + info + byteArrayOf(i.toByte()))
                out += block
            }
            return out
        }

        private fun hmac(
            key: ByteArray,
            data: ByteArray,
        ): ByteArray =
            Mac.getInstance("HmacSHA256").run {
                init(SecretKeySpec(key, "HmacSHA256"))
                doFinal(data)
            }
    }
}

/**
 * Both directions of an encrypted connection, as records of
 * [length 4][AES-256-GCM ciphertext and its 16-byte tag].
 *
 * The nonce is a counter that is not sent, so a record that is changed,
 * repeated, dropped or out of order fails to open.
 */
class SecureChannel(
    sendKey: ByteArray,
    receiveKey: ByteArray,
) {
    private val sendKey = SecretKeySpec(sendKey, "AES")
    private val receiveKey = SecretKeySpec(receiveKey, "AES")
    private val hasOutput = AtomicBoolean(false)

    /**
     * Each write leaves as records of its own; safe to use from several threads.
     * Only once per channel: a second one would count from zero again, and
     * using a nonce twice breaks the encryption.
     */
    fun output(raw: OutputStream): OutputStream {
        check(hasOutput.compareAndSet(false, true)) { "this channel already has an output" }
        return object : OutputStream() {
            private val cipher = Cipher.getInstance(TRANSFORMATION)
            private var counter = 0L

            override fun write(b: Int) = write(byteArrayOf(b.toByte()))

            @Synchronized
            override fun write(
                b: ByteArray,
                off: Int,
                len: Int,
            ) {
                var from = off
                var left = len
                while (left > 0) {
                    val size = minOf(left, MAX_PLAINTEXT)
                    val header = ByteBuffer.allocate(HEADER_LENGTH).putInt(size + TAG_LENGTH).array()
                    val record = header.copyOf(HEADER_LENGTH + size + TAG_LENGTH)
                    cipher.init(Cipher.ENCRYPT_MODE, sendKey, nonce(counter++))
                    cipher.updateAAD(header)
                    cipher.doFinal(b, from, size, record, HEADER_LENGTH)
                    raw.write(record)
                    from += size
                    left -= size
                }
            }

            override fun flush() = raw.flush()

            override fun close() = raw.close()
        }
    }

    /** @param raw should be buffered: it is read in small pieces */
    fun input(raw: InputStream): InputStream =
        object : InputStream() {
            private val cipher = Cipher.getInstance(TRANSFORMATION)
            private var counter = 0L
            private val header = ByteArray(HEADER_LENGTH)
            private val sealed = ByteArray(MAX_PLAINTEXT + TAG_LENGTH)
            private val opened = ByteArray(MAX_PLAINTEXT + TAG_LENGTH)
            private var position = 0
            private var end = 0

            override fun read(): Int {
                if (position == end && !nextRecord()) return -1
                return opened[position++].toInt() and 0xFF
            }

            override fun read(
                b: ByteArray,
                off: Int,
                len: Int,
            ): Int {
                if (len == 0) return 0
                if (position == end && !nextRecord()) return -1
                val size = minOf(len, end - position)
                System.arraycopy(opened, position, b, off, size)
                position += size
                return size
            }

            override fun available(): Int = end - position

            override fun close() = raw.close()

            /** False when the connection ended between two records. */
            private fun nextRecord(): Boolean {
                val first = raw.read()
                if (first < 0) return false
                header[0] = first.toByte()
                readFully(header, 1, HEADER_LENGTH - 1)
                val length = ByteBuffer.wrap(header).int
                if (length <= TAG_LENGTH || length > sealed.size) throw IOException("Damaged record")
                readFully(sealed, 0, length)
                try {
                    cipher.init(Cipher.DECRYPT_MODE, receiveKey, nonce(counter++))
                    cipher.updateAAD(header)
                    end = cipher.doFinal(sealed, 0, length, opened, 0)
                } catch (e: GeneralSecurityException) {
                    end = 0
                    throw IOException("Damaged or forged record", e)
                } finally {
                    position = 0
                }
                return true
            }

            private fun readFully(
                into: ByteArray,
                off: Int,
                len: Int,
            ) {
                var done = 0
                while (done < len) {
                    val n = raw.read(into, off + done, len - done)
                    if (n < 0) throw EOFException("The connection ended inside a record")
                    done += n
                }
            }
        }

    private companion object {
        const val TRANSFORMATION = "AES/GCM/NoPadding"
        const val HEADER_LENGTH = 4
        const val TAG_LENGTH = 16
        const val MAX_PLAINTEXT = 65_536

        fun nonce(counter: Long) =
            GCMParameterSpec(8 * TAG_LENGTH, ByteBuffer.allocate(12).putInt(0).putLong(counter).array())
    }
}
