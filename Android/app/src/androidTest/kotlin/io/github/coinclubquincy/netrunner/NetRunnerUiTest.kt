package io.github.coinclubquincy.netrunner

import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import io.github.coinclubquincy.netrunner.contracts.PlanRepository
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/** The launched app on an emulator: it starts locked, shows the attribution and fails closed. */
@RunWith(AndroidJUnit4::class)
class LaunchTest {
    @get:Rule
    val rule = createAndroidComposeRule<MainActivity>()

    @Test
    fun startsLockedWithAttribution() {
        rule.onNodeWithText("Locked").assertIsDisplayed()
        rule.onNodeWithText(Attribution.PHRASE).assertIsDisplayed()
        rule.onNodeWithTag("lock-status").assertIsDisplayed()
        // The CI emulator has no screen lock, so unlocking must refuse and say why.
        rule.onNodeWithText("Unlock").performClick()
        rule.onNodeWithTag("lock-message").assertIsDisplayed()
        rule.onNodeWithText("Plan Board").assertDoesNotExist()
    }
}

/** The unlocked shell, rendered directly: the Board and the Map share one plan store. */
@RunWith(AndroidJUnit4::class)
class ShellTest {
    @get:Rule
    val rule = createComposeRule()

    private fun repo(): PlanRepository {
        val dir = File(InstrumentationRegistry.getInstrumentation().targetContext.cacheDir, "plans-${System.nanoTime()}")
        return PlanRepository(dir)
    }

    @Test
    fun newPlanAppearsOnBoardAndMapAndPersists() {
        val plans = repo()
        rule.setContent { NetRunnerTheme { NetRunnerShell(plans = plans, onLock = {}) } }
        rule.onNodeWithTag("board-empty").assertIsDisplayed()
        rule.onNodeWithTag("new-plan").performClick()
        rule.onNodeWithTag("card-start").assertIsDisplayed()
        rule.onNodeWithTag("card-end").assertIsDisplayed()
        assertEquals(2, rule.onAllNodesWithTag("card-middle").fetchSemanticsNodes().size)
        rule.onNodeWithText("Map").performClick()
        rule.onNodeWithTag("map-title").assertIsDisplayed()
        rule.onNodeWithText("Plan 1").assertIsDisplayed()
        // Saved through the shared contract, so the iPhone and desktop can read the same file.
        assertEquals(1, plans.list().plans.size)
        assertEquals(4, plans.list().plans.single().nodes.size)
    }

    @Test
    fun stellaAndTerminalStateTheirLimitsHonestly() {
        rule.setContent { NetRunnerTheme { NetRunnerShell(plans = repo(), onLock = {}) } }
        rule.onNodeWithText("Stella").performClick()
        rule.onNodeWithTag("stella-status").assertIsDisplayed()
        rule.onNodeWithText("Terminal").performClick()
        rule.onNodeWithTag("terminal-status").assertIsDisplayed()
    }
}
