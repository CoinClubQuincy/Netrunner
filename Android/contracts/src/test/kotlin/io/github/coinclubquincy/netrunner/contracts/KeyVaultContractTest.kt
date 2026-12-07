package io.github.coinclubquincy.netrunner.contracts

import java.io.File
import java.nio.file.Files
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.spec.GCMParameterSpec
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** Same construction as the app's Keystore sealer, with an ordinary JVM key. */
class SoftwareSealer : KeySealer {
    override val protection = "software (test)"
    private val key = KeyGenerator.getInstance("AES").apply { init(256) }.generateKey()
    override fun seal(slot: String, value: ByteArray): ByteArray {
        val iv = ByteArray(12).also { SecureRandom().nextBytes(it) }
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.ENCRYPT_MODE, key, GCMParameterSpec(128, iv))
        c.updateAAD(slot.toByteArray())
        return iv + c.doFinal(value)
    }
    override fun open(slot: String, sealed: ByteArray): ByteArray {
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, sealed.copyOfRange(0, 12)))
        c.updateAAD(slot.toByteArray())
        return c.doFinal(sealed, 12, sealed.size - 12)
    }
}

class KeyVaultContractTest {
    private val dir: File = Files.createTempDirectory("keyvault").toFile()
    private val vault = KeyVault(dir, SoftwareSealer())

    private fun allBytes(): ByteArray = dir.walkTopDown().filter { it.isFile }.fold(ByteArray(0)) { acc, f -> acc + f.readBytes() }

    private fun ByteArray.contains(needle: ByteArray): Boolean =
        (0..size - needle.size).any { i -> needle.indices.all { this[i + it] == needle[it] } }

    @Test fun valuesNeverReachDiskInClear() {
        val value = "gateway-token-abcdef0123456789".toByteArray()
        vault.put("gateway-token", value, "paired gateway")
        assertContentEquals(value, vault.reveal("gateway-token"))
        assertFalse(allBytes().contains(value))
        assertFalse(allBytes().contains(java.util.Base64.getEncoder().encode(value)))
    }

    @Test fun putRefusesOverwriteAndRotationKeepsOnePrevious() {
        vault.put("t", "one".toByteArray())
        assertFailsWith<KeyVaultException> { vault.put("t", "two".toByteArray()) }
        assertEquals(2, vault.rotate("t", "two".toByteArray()))
        assertEquals(3, vault.rotate("t", "three".toByteArray()))
        assertContentEquals("three".toByteArray(), vault.reveal("t"))
        assertContentEquals("two".toByteArray(), vault.reveal("t", previous = true))
    }

    @Test fun revokeDestroysEveryVersion() {
        vault.put("t", "one".toByteArray())
        vault.rotate("t", "two".toByteArray())
        vault.revoke("t")
        assertNull(vault.reveal("t"))
        assertNull(vault.reveal("t", previous = true))
        assertFalse(vault.contains("t"))
        assertFalse(String(allBytes()).contains("sealed\":\""))
        assertEquals(3, vault.put("t", "fresh".toByteArray()))
    }

    @Test fun sealedBytesAreBoundToTheirSlot() {
        vault.put("a", "value-a".toByteArray())
        File(dir, "secrets/a.json").copyTo(File(dir, "secrets/b.json"))
        val b = File(dir, "secrets/b.json")
        b.writeText(b.readText().replace("\"name\":\"a\"", "\"name\":\"b\""))
        assertFailsWith<KeyVaultException> { vault.reveal("b") }
    }

    @Test fun namesAndSizesAreBounded() {
        for (bad in listOf("../escape", "A", "", "x".repeat(65), "a/b", ".hidden")) {
            assertFailsWith<KeyVaultException>(bad) { vault.put(bad, "v".toByteArray()) }
        }
        assertFailsWith<KeyVaultException> { vault.put("t", ByteArray(0)) }
        assertFailsWith<KeyVaultException> { vault.put("t", ByteArray(KeyVault.MAX_VALUE + 1)) }
    }

    @Test fun auditChainRecordsActionsAndDetectsTampering() {
        vault.put("t", "secret-value-xyz".toByteArray(), actor = "pairing")
        vault.rotate("t", "secret-value-2".toByteArray(), actor = "settings")
        assertEquals(listOf("put", "rotate"), vault.auditEntries().map { it.action })
        assertEquals(true to 2, vault.verifyAudit())
        assertFalse(File(dir, "audit.jsonl").readText().contains("secret-value"))
        val audit = File(dir, "audit.jsonl")
        audit.writeText(audit.readText().replaceFirst("pairing", "someone"))
        assertEquals(false to 2, vault.verifyAudit())
    }

    @Test fun listShowsMetadataOnly() {
        vault.put("t", "value".toByteArray(), "purpose text")
        val row = vault.list().single()
        assertEquals("t", row["name"])
        assertEquals("1", row["version"])
        assertTrue(row.keys.none { it.contains("sealed") })
    }
}
