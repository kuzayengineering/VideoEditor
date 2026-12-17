package com.kuzayengineering.video_editor

import java.io.EOFException
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.security.SecureRandom
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.PBEKeySpec
import javax.crypto.spec.SecretKeySpec

/**
 * Encryption for secure projects (plain Java crypto only, so it can be
 * tested off the phone).
 *
 * - The passcode is turned into a key with PBKDF2 (SHA-256, many rounds).
 *   That key only unlocks the vault's real key (random, 256 bits).
 * - Small things (the list of items, projects, pictures) are sealed with
 *   AES-256-GCM: 12-byte random nonce, then the encrypted bytes and tag.
 * - Media files are encrypted in 1 MiB pieces, each with AES-256-GCM, so
 *   any change, swap or cut-off is detected when they're read back:
 *   "VEV1", an 8-byte random file id, then the pieces (each 16 bytes
 *   longer than its plain bytes). A piece's nonce is the file id and its
 *   number; whether it is the last piece is checked too.
 */
object Vault {
    const val CHUNK = 1 shl 20
    private const val TAG = 16
    private val MAGIC = byteArrayOf('V'.code.toByte(), 'E'.code.toByte(), 'V'.code.toByte(), '1'.code.toByte())
    private val random = SecureRandom()

    /** Share of the current file done (0 … 1), for the progress bar. */
    @Volatile
    var progress = 0.0

    fun randomBytes(n: Int) = ByteArray(n).also { random.nextBytes(it) }

    fun deriveKey(passcode: String, salt: ByteArray, rounds: Int): ByteArray {
        val spec = PBEKeySpec(passcode.toCharArray(), salt, rounds, 256)
        try {
            return SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(spec).encoded
        } finally {
            spec.clearPassword()
        }
    }

    private fun cipher(mode: Int, key: ByteArray, nonce: ByteArray, aad: ByteArray?): Cipher {
        require(key.size == 32) { "wrong key size" }
        return Cipher.getInstance("AES/GCM/NoPadding").apply {
            init(mode, SecretKeySpec(key, "AES"), GCMParameterSpec(TAG * 8, nonce))
            if (aad != null) updateAAD(aad)
        }
    }

    fun seal(key: ByteArray, plain: ByteArray): ByteArray {
        val nonce = randomBytes(12)
        return nonce + cipher(Cipher.ENCRYPT_MODE, key, nonce, null).doFinal(plain)
    }

    /** Throws [WrongKey] when the key is wrong or the data was changed. */
    fun open(key: ByteArray, sealed: ByteArray): ByteArray {
        if (sealed.size < 12 + TAG) throw WrongKey()
        try {
            return cipher(Cipher.DECRYPT_MODE, key, sealed.copyOfRange(0, 12), null)
                .doFinal(sealed, 12, sealed.size - 12)
        } catch (_: AEADBadTagException) {
            throw WrongKey()
        }
    }

    class WrongKey : IOException("Wrong passcode, or the data is damaged")

    private fun nonce(fileId: ByteArray, index: Int) = ByteArray(12).also {
        System.arraycopy(fileId, 0, it, 0, 8)
        it[8] = (index ushr 24).toByte()
        it[9] = (index ushr 16).toByte()
        it[10] = (index ushr 8).toByte()
        it[11] = index.toByte()
    }

    private fun aad(last: Boolean) = byteArrayOf(if (last) 1 else 0)

    /** Reads until [buf] is full or the input ends; returns how many. */
    private fun readFully(input: InputStream, buf: ByteArray, size: Int): Int {
        var n = 0
        while (n < size) {
            val r = input.read(buf, n, size - n)
            if (r < 0) break
            n += r
        }
        return n
    }

    /** Encrypts all of [input] into [output]. [total]: its size if known. */
    fun encrypt(key: ByteArray, input: InputStream, output: OutputStream, total: Long = -1) {
        progress = 0.0
        val fileId = randomBytes(8)
        output.write(MAGIC)
        output.write(fileId)
        var cur = ByteArray(CHUNK)
        var next = ByteArray(CHUNK)
        var curLen = readFully(input, cur, CHUNK)
        var index = 0
        var done = 0L
        while (true) {
            // Is this the last piece? Only if nothing follows it.
            val nextLen = if (curLen < CHUNK) 0 else readFully(input, next, CHUNK)
            val last = nextLen == 0
            output.write(cipher(Cipher.ENCRYPT_MODE, key, nonce(fileId, index), aad(last)).doFinal(cur, 0, curLen))
            done += curLen
            if (total > 0) progress = (done.toDouble() / total).coerceAtMost(1.0)
            if (last) break
            if (index == Int.MAX_VALUE) throw IOException("File too large")
            index++
            val t = cur
            cur = next
            next = t
            curLen = nextLen
        }
        output.flush()
        progress = 1.0
    }

    /** Decrypts [input] (made by [encrypt]) into [output]. [total]: its size if known. */
    fun decrypt(key: ByteArray, input: InputStream, output: OutputStream, total: Long = -1) {
        progress = 0.0
        val head = ByteArray(12)
        if (readFully(input, head, 12) < 12 || !head.copyOfRange(0, 4).contentEquals(MAGIC)) {
            throw IOException("Not an encrypted file")
        }
        val fileId = head.copyOfRange(4, 12)
        val size = CHUNK + TAG
        var cur = ByteArray(size)
        var next = ByteArray(size)
        var curLen = readFully(input, cur, size)
        var index = 0
        var done = 12L
        while (true) {
            if (curLen < TAG) throw EOFException("The encrypted file is cut short")
            val nextLen = if (curLen < size) 0 else readFully(input, next, size)
            val last = nextLen == 0
            val plain = try {
                cipher(Cipher.DECRYPT_MODE, key, nonce(fileId, index), aad(last)).doFinal(cur, 0, curLen)
            } catch (_: AEADBadTagException) {
                throw WrongKey()
            }
            output.write(plain)
            done += curLen
            if (total > 0) progress = (done.toDouble() / total).coerceAtMost(1.0)
            if (last) break
            index++
            val t = cur
            cur = next
            next = t
            curLen = nextLen
        }
        output.flush()
        progress = 1.0
    }
}
