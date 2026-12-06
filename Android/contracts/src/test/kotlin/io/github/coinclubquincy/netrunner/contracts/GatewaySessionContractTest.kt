package io.github.coinclubquincy.netrunner.contracts

import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonPrimitive
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** Mirrors the desktop's session.test.ts cases for the gateway request contract. */
class GatewaySessionContractTest {
    private val session = AgentSession("4A7C0F52-3E21-4C2B-9E5D-1F0A6B7C8D9E", "claude/claude-code", "~/projects/garden")

    @Test
    fun `a plan turn carries only the new prompt and the session fields`() {
        val body = sessionTurnRequest(session, "  Summarise the failing test  ", WorkMode.PLAN)
        assertEquals("claude/claude-code", body["model"]!!.jsonPrimitive.content)
        assertEquals("true", body["stream"]!!.jsonPrimitive.content)
        assertEquals(1, body["messages"]!!.jsonArray.size)
        assertEquals("4a7c0f52-3e21-4c2b-9e5d-1f0a6b7c8d9e", body["netrunner_session"]!!.jsonPrimitive.content)
        assertEquals("plan", body["netrunner_mode"]!!.jsonPrimitive.content)
        assertEquals("~/projects/garden", body["netrunner_workdir"]!!.jsonPrimitive.content)
        assertNull(body["netrunner_operations"])
    }

    @Test
    fun `forbidden operations are refused before anything is sent`() {
        for (op in listOf("git push", "npm publish", "sudo make", "rm -rf build", "curl x", "ssh host", "scp a b", "deploy prod", "Release it")) {
            assertFailsWith<SessionRequestError>(op) { sessionTurnRequest(session, "x", WorkMode.BUILD, listOf(op)) }
        }
    }

    @Test
    fun `plan mode runs no commands and empty prompts are refused`() {
        assertFailsWith<SessionRequestError> { sessionTurnRequest(session, "x", WorkMode.PLAN, listOf("npm test")) }
        assertFailsWith<SessionRequestError> { sessionTurnRequest(session, "   ", WorkMode.PLAN) }
        assertFailsWith<SessionRequestError> { sessionTurnRequest(session, "x".repeat(SessionLimits.MAX_PROMPT + 1), WorkMode.PLAN) }
    }

    @Test
    fun `build turns and command requests need approval`() {
        assertTrue(requiresApproval(WorkMode.BUILD, emptyList()))
        assertTrue(requiresApproval(WorkMode.EVALUATE, listOf("npm test")))
        assertFalse(requiresApproval(WorkMode.PLAN, emptyList()))
        assertFalse(requiresApproval(WorkMode.EVALUATE, emptyList()))
        val body = sessionTurnRequest(session, "Fix it", WorkMode.BUILD, listOf("npm test"))
        assertEquals(listOf("npm test"), body["netrunner_operations"]!!.jsonArray.map { it.jsonPrimitive.content })
    }

    @Test
    fun `server-sent events are decoded across chunk boundaries`() {
        val d = SseDecoder()
        val out = d.push("data: {\"choices\":[{\"delta\":{\"content\":\"Hel\"}}]}\r\ndata: {\"choices\":[{\"del") +
            d.push("ta\":{\"content\":\"lo\"}}]}\n: keep-alive\ndata: [DONE]\n") + d.finish()
        assertEquals(listOf("Hel", "lo"), out)
        assertNull(sseDelta("data: not json"))
        assertNull(sseDelta("event: ping"))
    }
}
