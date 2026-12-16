package com.sidescreen.app

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.math.BigInteger
import java.security.GeneralSecurityException
import java.security.KeyFactory
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.security.spec.ECPrivateKeySpec

class SecureChannelTest {
    private val token = ByteArray(32) { 7 }

    // Made with a third implementation; the Mac app's tests use the same.
    private val tabletKey =
        hex(
            "040217e617f0b6443928278f96999e69a23a4f2c152bdf6d6cdf66e5b80282d4ed194a7debcb9771" +
                "2d2dda3ca85aa8765a56f45fc758599652f2897c65306e5794",
        )
    private val hello = hex("53535745020217e617f0b6443928278f96999e69a23a4f2c152bdf6d6cdf66e5b80282d4ed")
    private val reply =
        hex(
            "535357460004d65a93977caa3d1b081852ff57a79e465f1660577304baead505dd3a48589cf35018" +
                "5e895372df6221ea3a137557e473fddb6755f05bd507c3c533fce9c91285ab4fe20dc9ae78f875ab" +
                "52cb20aca884abcbd3623f991017f64e972f8f841db4",
        )
    private val fromTablet = hex("00000019cee60af4d73b758ed442416abda10127226032a9b06328a6fe")
    private val fromMac = hex("0000001cb75d9415091ea98bc658706e03d131d33e267e6eb5b16e088ae7fa37")

    private fun hex(text: String) = text.chunked(2).map { it.toInt(16).toByte() }.toByteArray()

    private val params =
        KeyPairGenerator.getInstance("EC").run {
            initialize(ECGenParameterSpec("secp256r1"))
            (generateKeyPair().public as ECPublicKey).params
        }

    private fun handshake(token: ByteArray = this.token): SecureHandshake {
        val secret = ECPrivateKeySpec(BigInteger(1, ByteArray(32) { 0x11 }), params)
        val keys =
            KeyPair(SecureHandshake.publicKey(tabletKey, params), KeyFactory.getInstance("EC").generatePrivate(secret))
        return SecureHandshake(SecureHandshake.CONNECT_MAGIC, token, keys)
    }

    private fun channels(): Pair<SecureChannel, SecureChannel> {
        val a = ByteArray(32) { 1 }
        val b = ByteArray(32) { 2 }
        return SecureChannel(a, b) to SecureChannel(b, a)
    }

    private fun SecureChannel.seal(vararg messages: ByteArray): ByteArray {
        val raw = ByteArrayOutputStream()
        output(raw).let { out -> messages.forEach { out.write(it) } }
        return raw.toByteArray()
    }

    private fun SecureChannel.open(bytes: ByteArray) = input(ByteArrayInputStream(bytes)).readBytes()

    @Test
    fun `both apps agree on the handshake`() {
        val handshake = handshake()
        assertArrayEquals(hello, handshake.hello)
        assertArrayEquals(SecureHandshake.REPLY_MAGIC + byteArrayOf(0), reply.copyOf(5))
        val channel = handshake.finish(reply.copyOfRange(5, reply.size))
        assertNotNull(channel)
        assertArrayEquals(fromTablet, channel!!.seal("hello Mac".toByteArray()))
        assertEquals("hello tablet", String(channel.open(fromMac)))
    }

    @Test
    fun `a Mac without the pairing key is not trusted`() {
        assertNull(handshake(ByteArray(32) { 9 }).finish(reply.copyOfRange(5, reply.size)))
    }

    @Test
    fun `a key that is not on the curve is refused`() {
        val bad = reply.copyOfRange(5, reply.size)
        bad[40] = (bad[40].toInt() xor 1).toByte()
        assertThrows(GeneralSecurityException::class.java) { handshake().finish(bad) }
    }

    @Test
    fun `the greeting always has the length older Macs read`() {
        repeat(300) { assertEquals(37, SecureHandshake(SecureHandshake.PAIR_MAGIC, token).hello.size) }
    }

    @Test
    fun `messages of any size arrive whole and in order`() {
        val (tablet, mac) = channels()
        val large = ByteArray(200_001) { it.toByte() }
        val sealed = mac.seal(byteArrayOf(1), large, ByteArray(0), byteArrayOf(2, 3))
        assertArrayEquals(byteArrayOf(1) + large + byteArrayOf(2, 3), tablet.open(sealed))
    }

    @Test
    fun `a channel encrypts only one stream`() {
        val (tablet, _) = channels()
        tablet.output(ByteArrayOutputStream())
        assertThrows(IllegalStateException::class.java) { tablet.output(ByteArrayOutputStream()) }
    }

    @Test
    fun `damaged, repeated and cut off records are refused`() {
        val (tablet, mac) = channels()
        val sealed = mac.seal("one".toByteArray())
        for (i in sealed.indices) {
            val damaged = sealed.copyOf()
            damaged[i] = (damaged[i].toInt() xor 1).toByte()
            assertThrows(IOException::class.java) { tablet.open(damaged) }
        }
        assertThrows(IOException::class.java) { tablet.open(sealed + sealed) }
        assertThrows(IOException::class.java) { tablet.open(sealed.copyOf(sealed.size - 1)) }
        // Sent back to where it came from.
        assertThrows(IOException::class.java) { mac.open(sealed) }
    }
}
