// NetRunner Key Service on Android: the vault from :contracts, sealed by the Android Keystore.
//
// One AES-256-GCM key lives in the Android Keystore and never leaves it: StrongBox (a separate
// secure element) where the device has one, otherwise the TEE. Each sealed value is bound to
// its slot by GCM associated data, so a sealed record moved to another slot fails to open.
// Sealed records sit in noBackupFilesDir, which is never backed up or transferred, and the app
// already disables backup. Values are never logged, shown or handed to a model.
package io.github.coinclubquincy.netrunner

import android.content.Context
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyInfo
import android.security.keystore.KeyProperties
import android.security.keystore.StrongBoxUnavailableException
import io.github.coinclubquincy.netrunner.contracts.KeySealer
import io.github.coinclubquincy.netrunner.contracts.KeyVault
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec

class AndroidKeystoreSealer(private val alias: String = ALIAS) : KeySealer {
    companion object {
        const val ALIAS = "netrunner.keyservice.v1"
        private const val STORE = "AndroidKeyStore"
        private const val TRANSFORM = "AES/GCM/NoPadding"
    }

    private val key: SecretKey by lazy { existing() ?: generate() }

    private fun existing(): SecretKey? =
        (KeyStore.getInstance(STORE).apply { load(null) }.getEntry(alias, null) as? KeyStore.SecretKeyEntry)?.secretKey

    private fun spec(strongBox: Boolean) = KeyGenParameterSpec.Builder(
        alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
    ).setBlockModes(KeyProperties.BLOCK_MODE_GCM)
        .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
        .setKeySize(256)
        .setRandomizedEncryptionRequired(true)
        .setIsStrongBoxBacked(strongBox)
        .build()

    private fun generate(): SecretKey {
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, STORE)
        return try {
            generator.init(spec(strongBox = true)); generator.generateKey()
        } catch (_: StrongBoxUnavailableException) {
            generator.init(spec(strongBox = false)); generator.generateKey()
        }
    }

    override val protection: String
        get() {
            val info = SecretKeyFactory.getInstance(key.algorithm, STORE).getKeySpec(key, KeyInfo::class.java) as KeyInfo
            val level = if (Build.VERSION.SDK_INT >= 31) when (info.securityLevel) {
                KeyProperties.SECURITY_LEVEL_STRONGBOX -> "StrongBox"
                KeyProperties.SECURITY_LEVEL_TRUSTED_ENVIRONMENT -> "TEE"
                else -> "software"
            } else if (@Suppress("DEPRECATION") info.isInsideSecureHardware) "secure hardware" else "software"
            return "Android Keystore ($level)"
        }

    override fun seal(slot: String, value: ByteArray): ByteArray {
        val cipher = Cipher.getInstance(TRANSFORM)
        cipher.init(Cipher.ENCRYPT_MODE, key) // the Keystore chooses a fresh IV
        cipher.updateAAD(slot.toByteArray())
        val iv = cipher.iv
        require(iv.size == 12)
        return iv + cipher.doFinal(value)
    }

    override fun open(slot: String, sealed: ByteArray): ByteArray {
        val cipher = Cipher.getInstance(TRANSFORM)
        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, sealed.copyOfRange(0, 12)))
        cipher.updateAAD(slot.toByteArray())
        return cipher.doFinal(sealed, 12, sealed.size - 12)
    }
}

/** The app's key service. Gateway pairing tokens and provider keys belong here and nowhere else. */
object NetRunnerKeys {
    @Volatile private var vault: KeyVault? = null

    fun vault(context: Context): KeyVault = vault ?: synchronized(this) {
        vault ?: KeyVault(File(context.noBackupFilesDir, "keyservice"), AndroidKeystoreSealer()).also { vault = it }
    }
}
