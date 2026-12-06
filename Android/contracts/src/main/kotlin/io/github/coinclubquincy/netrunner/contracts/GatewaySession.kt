// Agent sessions and the NetRunner Gateway chat contract (Android port).
//
// Mirrors Tools/NetRunnerAgentSessions.swift and Desktop/src/contracts/session.ts, and the request
// fields MacGateway/Sources/PhoneClawGateway/ClaudeCodeProvider.swift reads. The gateway is the
// enforcement point; a client's job is to show the owner exactly what will be sent and never to
// send a build turn, or any turn that requests commands, without an explicit yes.
package io.github.coinclubquincy.netrunner.contracts

import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.json.Json

enum class WorkMode(val wire: String) { PLAN("plan"), EVALUATE("evaluate"), BUILD("build") }

data class AgentSession(val id: String, val model: String, val workdir: String? = null)

object SessionLimits {
    const val MAX_PROMPT = 32_000
}

/** Words the gateway refuses in any operation; the client refuses them earlier with a clear reason. */
val FORBIDDEN_OPERATION_WORDS = listOf("push", "deploy", "publish", "release", "sudo", "rm -rf", "curl", "ssh", "scp")

class SessionRequestError(message: String) : Exception(message)

/**
 * The exact body sent for one owner turn in a persistent agent session. Only the new prompt is
 * sent: the gateway resumes the session's own context, so history is not repeated.
 */
fun sessionTurnRequest(session: AgentSession, prompt: String, mode: WorkMode, operations: List<String> = emptyList()): JsonObject {
    val text = prompt.trim()
    if (text.isEmpty()) throw SessionRequestError("Say the instruction first.")
    if (text.length > SessionLimits.MAX_PROMPT) throw SessionRequestError("That instruction is too long for one turn.")
    for (op in operations) {
        val word = FORBIDDEN_OPERATION_WORDS.firstOrNull { op.lowercase().contains(it) }
        if (word != null) throw SessionRequestError("\"$op\" is never permitted through the gateway ($word).")
    }
    if (mode == WorkMode.PLAN && operations.isNotEmpty()) throw SessionRequestError("Plan mode is read-only and runs no commands.")
    return buildJsonObject {
        put("model", session.model)
        put("stream", true)
        put("messages", buildJsonArray { add(buildJsonObject { put("role", "user"); put("content", text) }) })
        put("netrunner_session", session.id.lowercase())
        put("netrunner_mode", mode.wire)
        session.workdir?.let { put("netrunner_workdir", it) }
        if (operations.isNotEmpty()) put("netrunner_operations", buildJsonArray { operations.forEach { add(JsonPrimitive(it)) } })
    }
}

/** Whether a turn needs the owner's explicit approval before it is sent. */
fun requiresApproval(mode: WorkMode, operations: List<String>): Boolean = mode == WorkMode.BUILD || operations.isNotEmpty()

/**
 * One server-sent-events line to the delta text it carries; null for keep-alives, [DONE], comments
 * and anything that is not an OpenAI-style chat delta. Same rule as `NetRunnerSSE.delta`.
 */
fun sseDelta(line: String): String? {
    if (!line.startsWith("data: ")) return null
    val payload = line.removePrefix("data: ")
    if (payload == "[DONE]") return null
    return runCatching {
        val root = Json.parseToJsonElement(payload).jsonObject
        val choice = root["choices"]?.jsonArray?.firstOrNull()?.jsonObject ?: return null
        val content = (choice["delta"] as? JsonObject)?.get("content") as? JsonPrimitive ?: return null
        if (content.isString) content.content else null
    }.getOrNull()
}

/** Incremental SSE splitter: feed it arbitrary chunks, get back complete deltas. */
class SseDecoder {
    private val buffer = StringBuilder()

    fun push(chunk: String): List<String> {
        buffer.append(chunk)
        val out = mutableListOf<String>()
        var nl = buffer.indexOf("\n")
        while (nl >= 0) {
            val line = buffer.substring(0, nl).removeSuffix("\r")
            buffer.delete(0, nl + 1)
            sseDelta(line)?.let(out::add)
            nl = buffer.indexOf("\n")
        }
        return out
    }

    fun finish(): List<String> {
        val rest = buffer.toString().removeSuffix("\r")
        buffer.clear()
        return listOfNotNull(sseDelta(rest))
    }
}
