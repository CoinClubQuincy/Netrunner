package io.github.coinclubquincy.netrunner

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import io.github.coinclubquincy.netrunner.contracts.KeyVault
import io.github.coinclubquincy.netrunner.contracts.KeyVaultException
import java.io.File
import java.security.KeyStore
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import org.junit.runner.RunWith

/** The real Android Keystore on the emulator: values sealed by hardware-held keys, never in clear. */
@RunWith(AndroidJUnit4::class)
class KeyServiceTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private val alias = "netrunner.keyservice.test"
    private val dir = File(context.noBackupFilesDir, "keyservice-test")

    @After fun cleanUp() {
        dir.deleteRecursively()
        KeyStore.getInstance("AndroidKeyStore").apply { load(null) }.deleteEntry(alias)
    }

    @Test fun keystoreSealsAndBindsToSlot() {
        val sealer = AndroidKeystoreSealer(alias)
        val vault = KeyVault(dir, sealer)
        val value = "paired-gateway-token-0123456789".toByteArray()
        vault.put("gateway-token", value)
        assertArrayEquals(value, vault.reveal("gateway-token"))
        val onDisk = dir.walkTopDown().filter { it.isFile }.joinToString("") { it.readText() }
        assertFalse(onDisk.contains("paired-gateway-token"))
        assertTrue(sealer.protection.startsWith("Android Keystore"))
        try {
            sealer.open("netrunner.other.v1", sealer.seal("netrunner.gateway-token.v1", value))
            fail("sealed value opened under another slot")
        } catch (_: Exception) {
        }
    }

    @Test fun keyMaterialIsNotExportable() {
        AndroidKeystoreSealer(alias).seal("netrunner.t.v1", "x".toByteArray())
        val entry = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }.getEntry(alias, null) as KeyStore.SecretKeyEntry
        assertTrue(entry.secretKey.encoded == null)
    }

    @Test fun revokedSecretIsGone() {
        val vault = KeyVault(dir, AndroidKeystoreSealer(alias))
        vault.put("t", "one".toByteArray())
        vault.revoke("t")
        assertTrue(vault.reveal("t") == null)
        try { vault.rotate("t", "two".toByteArray()); fail("rotated a revoked secret") } catch (_: KeyVaultException) {}
    }
}
