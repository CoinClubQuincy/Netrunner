// NetRunner planning graph contract (Android port).
//
// Mirrors Tools/NetRunnerGoalGraph.swift on the iPhone and Desktop/src/contracts/graph.ts on the
// desktop. All three read and write the same JSON (Docs/contracts/netrunner-goal-graph.schema.json)
// and are tested against the same fixtures in Docs/contracts/fixtures/. Change all three together
// and add a fixture that pins the new behaviour.
//
// A planning graph is distinct from executable work: directed cycles are allowed, and editing a
// graph grants no execution authority.
package io.github.coinclubquincy.netrunner.contracts

import java.util.UUID
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

enum class GraphKind(val wire: String) { START("start"), MIDDLE("middle"), END("end") }
enum class GraphRole(val wire: String) { STELLA("stella"), PLANNER("planner"), EXECUTOR("executor"), EVALUATOR("evaluator"), OWNER("owner") }
enum class GraphCondition(val wire: String) { ADVANCE("advance"), SUCCESS("success"), FAILURE("failure"), DEPENDENCY("dependency"), REASSESS("reassess") }
enum class GraphState(val wire: String) { DRAFT("draft"), READY("ready"), ACTIVE("active"), BLOCKED("blocked"), ACCEPTED("accepted"), REJECTED("rejected") }

data class GraphNode(
    val id: String,
    val kind: GraphKind,
    val title: String,
    val plan: String = "",
    val acceptance: String = "",
    val role: GraphRole = GraphRole.OWNER,
    val state: GraphState = GraphState.DRAFT,
    /** Only middle nodes may have a parent, and only a middle node may be a parent. */
    val parent: String? = null,
)

data class GraphEdge(val id: String, val from: String, val to: String, val condition: GraphCondition)

data class GoalGraph(val id: String, val title: String, val nodes: List<GraphNode>, val edges: List<GraphEdge>)

object GraphLimits {
    const val MIN_NODES = 2
    const val MAX_NODES = 32
    const val MAX_EDGES = 128
    const val MAX_TITLE = 120
    const val MAX_TEXT = 8000
}

class InvalidGraph(val reason: String) : Exception("Invalid graph: check anchors, limits, links and parent relationships.")

private val UUID_RE = Regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")

/** Swift's UUID().uuidString is upper-case; emit the same so files compare cleanly. */
fun newId(): String = UUID.randomUUID().toString().uppercase()

/** Swift counts grapheme clusters; code points are the closest portable measure, as on desktop. */
private fun String.units(): Int = codePointCount(0, length)

/** Swift's .whitespacesAndNewlines trimming, matching the desktop port. */
private fun String.trimmedLikeSwift(): String = trim { it.isWhitespace() || it == '\u0085' || it == '﻿' }

/** The default four-card plan, identical in shape to `NetRunnerGoalGraph.initial`. */
fun initialGraph(title: String = "New goal graph"): GoalGraph {
    val start = GraphNode(newId(), GraphKind.START, "Starting conditions", role = GraphRole.PLANNER)
    val middle = GraphNode(newId(), GraphKind.MIDDLE, "Execution plan", role = GraphRole.EXECUTOR)
    val evaluate = GraphNode(newId(), GraphKind.MIDDLE, "Independent evaluation", role = GraphRole.EVALUATOR)
    val end = GraphNode(newId(), GraphKind.END, "End conditions", role = GraphRole.OWNER)
    return GoalGraph(
        newId(), title, listOf(start, middle, evaluate, end),
        listOf(
            GraphEdge(newId(), start.id, middle.id, GraphCondition.ADVANCE),
            GraphEdge(newId(), middle.id, evaluate.id, GraphCondition.ADVANCE),
            GraphEdge(newId(), evaluate.id, end.id, GraphCondition.SUCCESS),
            GraphEdge(newId(), evaluate.id, middle.id, GraphCondition.FAILURE),
            GraphEdge(newId(), end.id, start.id, GraphCondition.REASSESS),
        ),
    )
}

/** Throws [InvalidGraph] when the graph breaks any rule `NetRunnerGoalGraph.validate()` enforces. */
fun validate(g: GoalGraph) {
    fun fail(reason: String): Nothing = throw InvalidGraph(reason)
    val ids = g.nodes.map { it.id }.toSet()
    if (g.nodes.size < GraphLimits.MIN_NODES || g.nodes.size > GraphLimits.MAX_NODES) fail("node count")
    if (g.edges.size > GraphLimits.MAX_EDGES) fail("edge count")
    if (g.title.trimmedLikeSwift().isEmpty() || g.title.units() > GraphLimits.MAX_TITLE) fail("graph title")
    if (ids.size != g.nodes.size) fail("duplicate node id")
    if (g.edges.map { it.id }.toSet().size != g.edges.size) fail("duplicate edge id")
    if (g.nodes.count { it.kind == GraphKind.START } != 1) fail("exactly one start")
    if (g.nodes.count { it.kind == GraphKind.END } != 1) fail("exactly one end")

    val byId = g.nodes.associateBy { it.id }
    for (n in g.nodes) {
        if (n.title.trimmedLikeSwift().isEmpty() || n.title.units() > GraphLimits.MAX_TITLE) fail("node title")
        if (n.plan.units() > GraphLimits.MAX_TEXT || n.acceptance.units() > GraphLimits.MAX_TEXT) fail("node text")
        if (n.parent != null && n.kind != GraphKind.MIDDLE) fail("only middle nodes nest")
        val visited = mutableSetOf(n.id)
        var parent = n.parent
        while (parent != null) {
            if (!visited.add(parent)) fail("parent cycle")
            val owner = byId[parent]
            if (owner == null || owner.kind != GraphKind.MIDDLE) fail("parent must be a middle node")
            parent = owner.parent
        }
    }
    val keys = mutableSetOf<String>()
    for (e in g.edges) {
        if (e.from !in ids || e.to !in ids) fail("dangling edge")
        if (!keys.add(e.from.uppercase() + e.to.uppercase() + e.condition.wire)) fail("duplicate edge")
    }
}

fun isValid(g: GoalGraph): Boolean = runCatching { validate(g) }.isSuccess

private val json = Json { prettyPrint = false }

/** Decodes and validates a graph with the same strictness as the Swift and desktop readers. */
fun decodeGraph(text: String): GoalGraph {
    val root = runCatching { json.parseToJsonElement(text) }.getOrElse { throw InvalidGraph("not JSON") }
    return decodeGraph(root)
}

fun decodeGraph(value: JsonElement): GoalGraph {
    fun obj(v: JsonElement?, what: String): JsonObject = v as? JsonObject ?: throw InvalidGraph("$what is not an object")
    fun str(o: JsonObject, k: String): String {
        val v = o[k] as? JsonPrimitive
        if (v == null || !v.isString) throw InvalidGraph("$k must be a string")
        return v.content
    }
    fun id(o: JsonObject, k: String): String {
        val v = str(o, k)
        if (!UUID_RE.matches(v)) throw InvalidGraph("$k must be a UUID")
        return v.uppercase()
    }
    fun <T> oneOf(o: JsonObject, k: String, values: Array<T>, wire: (T) -> String): T {
        val v = str(o, k)
        return values.firstOrNull { wire(it) == v } ?: throw InvalidGraph("$k has an unknown value")
    }
    val root = obj(value, "graph")
    val nodes = root["nodes"] as? JsonArray ?: throw InvalidGraph("nodes and edges must be arrays")
    val edges = root["edges"] as? JsonArray ?: throw InvalidGraph("nodes and edges must be arrays")
    val g = GoalGraph(
        id = id(root, "id"),
        title = str(root, "title"),
        nodes = nodes.map { raw ->
            val o = obj(raw, "node")
            GraphNode(
                id = id(o, "id"),
                kind = oneOf(o, "kind", GraphKind.entries.toTypedArray()) { it.wire },
                title = str(o, "title"),
                plan = str(o, "plan"),
                acceptance = str(o, "acceptance"),
                role = oneOf(o, "role", GraphRole.entries.toTypedArray()) { it.wire },
                state = oneOf(o, "state", GraphState.entries.toTypedArray()) { it.wire },
                parent = if (o["parent"] == null || o["parent"] is JsonNull) null else id(o, "parent"),
            )
        },
        edges = edges.map { raw ->
            val o = obj(raw, "edge")
            GraphEdge(id(o, "id"), id(o, "from"), id(o, "to"), oneOf(o, "condition", GraphCondition.entries.toTypedArray()) { it.wire })
        },
    )
    validate(g)
    return g
}

/** Encodes in the field order Swift writes, omitting a nil parent as Swift does. */
fun encodeGraph(g: GoalGraph): String {
    validate(g)
    val element = buildJsonObject {
        put("id", g.id)
        put("title", g.title)
        put("nodes", buildJsonArray {
            for (n in g.nodes) add(buildJsonObject {
                put("id", n.id)
                put("kind", n.kind.wire)
                put("title", n.title)
                put("plan", n.plan)
                put("acceptance", n.acceptance)
                put("role", n.role.wire)
                put("state", n.state.wire)
                n.parent?.let { put("parent", it) }
            })
        })
        put("edges", buildJsonArray {
            for (e in g.edges) add(buildJsonObject {
                put("id", e.id)
                put("from", e.from)
                put("to", e.to)
                put("condition", e.condition.wire)
            })
        })
    }
    return element.toString()
}

/**
 * Columns for the Cyberdeck Map, the same layout the desktop draws: start first, end last,
 * middle cards by their longest forward distance from the start. Cycles cannot loop forever.
 */
fun layoutColumns(g: GoalGraph): List<List<String>> {
    val forward = g.edges.filter { it.condition == GraphCondition.ADVANCE || it.condition == GraphCondition.SUCCESS || it.condition == GraphCondition.DEPENDENCY }
    val start = g.nodes.firstOrNull { it.kind == GraphKind.START }
    val depth = mutableMapOf<String, Int>()
    if (start != null) depth[start.id] = 0
    for (pass in g.nodes.indices) {
        var changed = false
        for (e in forward) {
            val d = depth[e.from] ?: continue
            if (e.to == start?.id) continue
            val next = minOf(d + 1, g.nodes.size)
            if ((depth[e.to] ?: -1) < next) {
                depth[e.to] = next
                changed = true
            }
        }
        if (!changed) break
    }
    var maxMiddle = 0
    for (n in g.nodes) if (n.kind == GraphKind.MIDDLE) maxMiddle = maxOf(maxMiddle, depth[n.id] ?: 1)
    val columns = mutableListOf<MutableList<String>>()
    fun put(col: Int, id: String) {
        while (columns.size <= col) columns.add(mutableListOf())
        columns[col].add(id)
    }
    for (n in g.nodes) when (n.kind) {
        GraphKind.START -> put(0, n.id)
        GraphKind.END -> put(maxMiddle + 1, n.id)
        GraphKind.MIDDLE -> put(maxOf(1, depth[n.id] ?: 1), n.id)
    }
    return columns.filter { it.isNotEmpty() }
}
