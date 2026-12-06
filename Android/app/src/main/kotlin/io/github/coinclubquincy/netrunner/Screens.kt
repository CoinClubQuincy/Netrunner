package io.github.coinclubquincy.netrunner

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.NavigationRail
import androidx.compose.material3.NavigationRailItem
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.github.coinclubquincy.netrunner.contracts.GoalGraph
import io.github.coinclubquincy.netrunner.contracts.GraphCondition
import io.github.coinclubquincy.netrunner.contracts.GraphKind
import io.github.coinclubquincy.netrunner.contracts.GraphNode
import io.github.coinclubquincy.netrunner.contracts.GraphState
import io.github.coinclubquincy.netrunner.contracts.PlanRepository
import io.github.coinclubquincy.netrunner.contracts.initialGraph
import io.github.coinclubquincy.netrunner.contracts.layoutColumns

// ---- lock ---------------------------------------------------------------------------------

@Composable
fun LockScreen(message: String?, available: Boolean, onUnlock: () -> Unit) {
    Column(
        Modifier.fillMaxSize().background(Tokens.bg).safeDrawingPadding().padding(28.dp),
        verticalArrangement = Arrangement.SpaceBetween,
    ) {
        Column {
            Text("NETRUNNER_", style = MaterialTheme.typography.labelSmall, color = Tokens.accent)
            Spacer(Modifier.height(10.dp))
            Text("Locked", style = MaterialTheme.typography.headlineSmall, modifier = Modifier.semantics { heading() })
            Spacer(Modifier.height(6.dp))
            Text(
                if (available) "Unlock with your fingerprint, face or screen lock." else
                    "This device has no biometric or screen lock set up, so NetRunner stays locked.",
                color = Tokens.muted, modifier = Modifier.testTag("lock-status"),
            )
            message?.let { Spacer(Modifier.height(10.dp)); Text(it, color = Tokens.warning, modifier = Modifier.testTag("lock-message")) }
        }
        Column {
            Button(onClick = onUnlock, modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp),
                colors = ButtonDefaults.buttonColors(containerColor = Tokens.accent)) { Text("Unlock") }
            Spacer(Modifier.height(24.dp))
            Credit()
        }
    }
}

// ---- shell --------------------------------------------------------------------------------

enum class Section(val label: String, val glyph: String) {
    STELLA("Stella", "◉"), BOARD("Board", "▤"), MAP("Map", "◇"), TERMINAL("Terminal", "▮"), SETTINGS("Settings", "⚙")
}

/**
 * The unlocked app. Phones get a bottom bar; tablets, unfolded foldables and landscape get a rail.
 * The Board and the Map read the same [PlanRepository] and share the selected plan.
 */
@Composable
fun NetRunnerShell(plans: PlanRepository, onLock: () -> Unit) {
    var section by rememberSaveable { mutableStateOf(Section.BOARD) }
    var selected by rememberSaveable { mutableStateOf<String?>(null) }
    var revision by remember { mutableStateOf(0) }
    val listing = remember(revision) { plans.list() }
    val plan = listing.plans.firstOrNull { it.id == selected } ?: listing.plans.firstOrNull()

    val body: @Composable (Modifier) -> Unit = { modifier ->
        Box(modifier.background(Tokens.bg).padding(horizontal = 20.dp, vertical = 16.dp)) {
            when (section) {
                Section.STELLA -> StellaScreen()
                Section.BOARD -> BoardScreen(listing.plans, listing.unreadable, plan,
                    onSelect = { selected = it },
                    onNew = {
                        val g = initialGraph("Plan ${listing.plans.size + 1}")
                        plans.save(g); selected = g.id; revision++
                    })
                Section.MAP -> MapScreen(plan)
                Section.TERMINAL -> TerminalScreen()
                Section.SETTINGS -> SettingsScreen(onLock)
            }
        }
    }

    BoxWithConstraints(Modifier.fillMaxSize().background(Tokens.bg).safeDrawingPadding()) {
        if (maxWidth >= 600.dp) {
            Row(Modifier.fillMaxSize()) {
                NavigationRail(containerColor = Tokens.surface) {
                    Section.entries.forEach { s ->
                        NavigationRailItem(selected = s == section, onClick = { section = s },
                            icon = { Text(s.glyph) }, label = { Text(s.label) })
                    }
                }
                body(Modifier.weight(1f).fillMaxSize())
            }
        } else {
            Column(Modifier.fillMaxSize()) {
                body(Modifier.weight(1f).fillMaxWidth())
                NavigationBar(containerColor = Tokens.surface) {
                    Section.entries.forEach { s ->
                        NavigationBarItem(selected = s == section, onClick = { section = s },
                            icon = { Text(s.glyph) }, label = { Text(s.label) })
                    }
                }
            }
        }
    }
}

@Composable
private fun Heading(kicker: String, title: String) {
    Text(kicker.uppercase(), style = MaterialTheme.typography.labelSmall, color = Tokens.accent)
    Text(title, style = MaterialTheme.typography.headlineSmall, modifier = Modifier.semantics { heading() })
    Spacer(Modifier.height(12.dp))
}

@Composable
private fun Notice(text: String, tag: String = "") {
    Surface(color = Tokens.surface, shape = RoundedCornerShape(10.dp),
        modifier = Modifier.fillMaxWidth().border(1.dp, Tokens.border, RoundedCornerShape(10.dp)).testTag(tag)) {
        Text(text, color = Tokens.muted, modifier = Modifier.padding(14.dp))
    }
}

// ---- Stella -------------------------------------------------------------------------------

@Composable
fun StellaScreen() {
    Column(Modifier.verticalScroll(rememberScrollState())) {
        Heading("Stella", "Voice")
        // Honest state: nothing here pretends to answer. Local inference and offline speech are
        // ledger rows M9.12 and M9.13; the voice control appears when they work on this device.
        Notice("Stella's on-device model and offline speech are not in this Android build yet. " +
            "When they are, you will talk to Stella here, with no keyboard, and nothing will leave the device unless you allow it.",
            tag = "stella-status")
    }
}

// ---- Board --------------------------------------------------------------------------------

@Composable
fun BoardScreen(plans: List<GoalGraph>, unreadable: List<String>, plan: GoalGraph?, onSelect: (String) -> Unit, onNew: () -> Unit) {
    Column(Modifier.verticalScroll(rememberScrollState())) {
        Heading("Cyberdeck", "Plan Board")
        Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically) {
            plans.forEach { p ->
                val on = p.id == plan?.id
                OutlinedButton(onClick = { onSelect(p.id) }, modifier = Modifier.heightIn(min = 48.dp).semantics {
                    contentDescription = "Plan ${p.title}${if (on) ", selected" else ""}"
                }) { Text(p.title, color = if (on) Tokens.accent else Tokens.text) }
            }
            Button(onClick = onNew, modifier = Modifier.heightIn(min = 48.dp).testTag("new-plan"),
                colors = ButtonDefaults.buttonColors(containerColor = Tokens.accent)) { Text("+ New plan") }
        }
        if (unreadable.isNotEmpty()) {
            Spacer(Modifier.height(10.dp))
            Notice("${unreadable.size} saved plan file(s) could not be read and were left untouched.")
        }
        Spacer(Modifier.height(16.dp))
        if (plan == null) {
            Notice("No plans yet. A plan always has a protected start and end, with the work in between.", tag = "board-empty")
            return@Column
        }
        val byId = plan.nodes.associateBy { it.id }
        layoutColumns(plan).forEach { column ->
            column.mapNotNull(byId::get).forEach { node ->
                CardRow(node)
                Spacer(Modifier.height(8.dp))
            }
        }
    }
}

private fun stateColor(s: GraphState): Color = when (s) {
    GraphState.ACCEPTED -> Tokens.success
    GraphState.ACTIVE -> Tokens.info
    GraphState.REJECTED, GraphState.BLOCKED -> Tokens.warning
    else -> Tokens.faint
}

@Composable
private fun CardRow(node: GraphNode) {
    val anchor = node.kind != GraphKind.MIDDLE
    Surface(color = if (anchor) Tokens.elevated else Tokens.surface, shape = RoundedCornerShape(10.dp),
        modifier = Modifier.fillMaxWidth().border(1.dp, if (anchor) Tokens.borderStrong else Tokens.border, RoundedCornerShape(10.dp))
            .testTag("card-${node.kind.wire}")) {
        Column(Modifier.padding(14.dp)) {
            Text(when (node.kind) { GraphKind.START -> "START"; GraphKind.END -> "END · PROTECTED"; else -> node.role.wire.uppercase() },
                style = MaterialTheme.typography.labelSmall, color = if (anchor) Tokens.accent else Tokens.muted)
            Text(node.title, style = MaterialTheme.typography.titleMedium, maxLines = 2, overflow = TextOverflow.Ellipsis)
            Text(node.state.wire, style = MaterialTheme.typography.labelSmall, color = stateColor(node.state))
        }
    }
}

// ---- Map ----------------------------------------------------------------------------------

/** The same plan as the Board, drawn as columns of cards with their links. */
@Composable
fun MapScreen(plan: GoalGraph?) {
    Column(Modifier.fillMaxSize()) {
        Heading("Cyberdeck", "Map")
        if (plan == null) {
            Notice("No plan selected. Create one on the Board.", tag = "map-empty"); return@Column
        }
        Text(plan.title, color = Tokens.muted, modifier = Modifier.testTag("map-title"))
        Spacer(Modifier.height(8.dp))
        val columns = layoutColumns(plan)
        val byId = plan.nodes.associateBy { it.id }
        Canvas(Modifier.fillMaxSize().semantics {
            contentDescription = "Plan map: ${plan.nodes.size} cards in ${columns.size} columns, ${plan.edges.size} links"
        }) {
            val colW = size.width / columns.size
            val boxW = colW * 0.72f
            val boxH = 56.dp.toPx()
            val centre = mutableMapOf<String, Offset>()
            columns.forEachIndexed { c, ids ->
                val gap = size.height / (ids.size + 1)
                ids.forEachIndexed { r, id -> centre[id] = Offset(colW * c + colW / 2, gap * (r + 1)) }
            }
            plan.edges.forEach { e ->
                val a = centre[e.from] ?: return@forEach
                val b = centre[e.to] ?: return@forEach
                val back = e.condition == GraphCondition.FAILURE || e.condition == GraphCondition.REASSESS
                drawLine(if (back) Tokens.warning else Tokens.borderStrong, a, b, strokeWidth = 2.dp.toPx(),
                    pathEffect = if (back) PathEffect.dashPathEffect(floatArrayOf(10f, 8f)) else null)
            }
            centre.forEach { (id, p) ->
                val n = byId.getValue(id)
                drawRoundRect(if (n.kind == GraphKind.MIDDLE) Tokens.surface else Tokens.elevated,
                    topLeft = Offset(p.x - boxW / 2, p.y - boxH / 2), size = androidx.compose.ui.geometry.Size(boxW, boxH),
                    cornerRadius = androidx.compose.ui.geometry.CornerRadius(10.dp.toPx()))
                drawCircle(stateColor(n.state), radius = 4.dp.toPx(), center = Offset(p.x - boxW / 2 + 10.dp.toPx(), p.y))
            }
        }
    }
}

// ---- Terminal and Settings -----------------------------------------------------------------

@Composable
fun TerminalScreen() {
    Column {
        Heading("Multi-Terminal", "Sessions")
        Notice("No Mac is paired with this phone. Pairing with NetRunner Gateway, and real Claude Code sessions, are not in this Android build yet.",
            tag = "terminal-status")
    }
}

@Composable
fun SettingsScreen(onLock: () -> Unit) {
    Column(Modifier.verticalScroll(rememberScrollState())) {
        Heading("Settings", "This device")
        Notice("Plans are stored only on this device, in NetRunner's private storage. Android backup and device transfer are switched off for them.")
        Spacer(Modifier.height(16.dp))
        OutlinedButton(onClick = onLock, modifier = Modifier.heightIn(min = 48.dp).width(160.dp)) { Text("Lock now") }
        Spacer(Modifier.height(28.dp))
        Credit()
        Spacer(Modifier.height(8.dp))
        Text("Version ${BuildConfigVersion.NAME}", style = MaterialTheme.typography.labelSmall, color = Tokens.faint)
        Spacer(Modifier.size(24.dp))
    }
}

object BuildConfigVersion {
    const val NAME = "0.1.0"
}
