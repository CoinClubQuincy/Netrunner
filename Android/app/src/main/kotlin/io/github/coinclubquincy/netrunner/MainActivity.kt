package io.github.coinclubquincy.netrunner

import android.os.Build
import android.os.Bundle
import android.view.WindowManager
import androidx.activity.compose.setContent
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricManager.Authenticators.BIOMETRIC_STRONG
import androidx.biometric.BiometricManager.Authenticators.BIOMETRIC_WEAK
import androidx.biometric.BiometricManager.Authenticators.DEVICE_CREDENTIAL
import androidx.biometric.BiometricPrompt
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.ProcessLifecycleOwner
import io.github.coinclubquincy.netrunner.contracts.PlanRepository
import java.io.File

/**
 * NetRunner starts locked and relocks whenever it leaves the foreground, like the iPhone client.
 * Unlocking needs the device's biometric or screen-lock credential. A device with neither stays
 * locked and says why: NetRunner fails closed rather than opening unprotected.
 */
class MainActivity : FragmentActivity() {
    private var locked by mutableStateOf(true)
    private var lockMessage by mutableStateOf<String?>(null)

    private val relock = object : DefaultLifecycleObserver {
        override fun onStop(owner: LifecycleOwner) {
            locked = true
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Keep NetRunner's contents out of the recent-apps thumbnail.
        if (Build.VERSION.SDK_INT >= 33) setRecentsScreenshotEnabled(false)
        ProcessLifecycleOwner.get().lifecycle.addObserver(relock)
        val plans = PlanRepository(File(filesDir, "plans"))
        setContent {
            NetRunnerTheme {
                if (locked) {
                    LockScreen(message = lockMessage, available = authenticationAvailable(), onUnlock = ::unlock)
                } else {
                    NetRunnerShell(plans = plans, onLock = { locked = true })
                }
            }
        }
    }

    override fun onPause() {
        super.onPause()
        // Before Android 13 there is no per-app recents control; hide content while backgrounded.
        if (Build.VERSION.SDK_INT < 33) window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
    }

    override fun onResume() {
        super.onResume()
        if (Build.VERSION.SDK_INT < 33) window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
    }

    override fun onDestroy() {
        ProcessLifecycleOwner.get().lifecycle.removeObserver(relock)
        super.onDestroy()
    }

    /** Strong biometrics or the screen lock on Android 11+; Android 9-10 cannot combine strong with a credential. */
    private val authenticators: Int
        get() = if (Build.VERSION.SDK_INT >= 30) BIOMETRIC_STRONG or DEVICE_CREDENTIAL else BIOMETRIC_WEAK or DEVICE_CREDENTIAL

    private fun authenticationAvailable(): Boolean =
        BiometricManager.from(this).canAuthenticate(authenticators) == BiometricManager.BIOMETRIC_SUCCESS

    private fun unlock() {
        if (!authenticationAvailable()) {
            lockMessage = "This device has no biometric or screen lock set up, so NetRunner stays locked. Set one up in Android Settings, then return."
            return
        }
        val prompt = BiometricPrompt(this, ContextCompat.getMainExecutor(this), object : BiometricPrompt.AuthenticationCallback() {
            override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                lockMessage = null
                locked = false
            }

            override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                lockMessage = "Not unlocked: $errString"
            }
        })
        prompt.authenticate(
            BiometricPrompt.PromptInfo.Builder()
                .setTitle("Unlock NetRunner")
                .setSubtitle("Your projects, rules and memory stay on this device.")
                .setAllowedAuthenticators(authenticators)
                .build(),
        )
    }
}
