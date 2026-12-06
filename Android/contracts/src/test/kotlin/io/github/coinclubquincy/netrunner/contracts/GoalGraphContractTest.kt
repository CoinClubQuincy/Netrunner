package io.github.coinclubquincy.netrunner.contracts

import java.io.File
import java.nio.file.Files
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** The same fixtures the iPhone (Swift) and desktop (TypeScript) suites read. */
class GoalGraphContractTest {
    private val fixtures: List<File> = File(System.getProperty("netrunner.fixtures")).listFiles { f -> f.name.endsWith(".json") }
        .orEmpty().sortedBy { it.name }

    @Test
    fun `fixtures are present`() {
        assertTrue(fixtures.count { it.name.startsWith("valid-") } >= 3, "valid fixtures missing")
        assertTrue(fixtures.count { it.name.startsWith("invalid-") } >= 10, "invalid fixtures missing")
        assertTrue(fixtures.all { it.name.startsWith("valid-") || it.name.startsWith("invalid-") })
    }

    @Test
    fun `valid fixtures decode, validate and survive a round trip`() {
        for (f in fixtures.filter { it.name.startsWith("valid-") }) {
            val g = decodeGraph(f.readText())
            assertEquals(g, decodeGraph(encodeGraph(g)), f.name)
        }
    }

    @Test
    fun `invalid fixtures are refused`() {
        for (f in fixtures.filter { it.name.startsWith("invalid-") }) {
            assertFailsWith<InvalidGraph>(f.name) { decodeGraph(f.readText()) }
        }
    }

    @Test
    fun `ids are read in either case and written upper case`() {
        val g = decodeGraph(fixtures.first { it.name == "valid-lowercase-ids.json" }.readText())
        assertTrue(g.nodes.all { it.id == it.id.uppercase() })
        assertTrue(encodeGraph(g).contains(g.nodes.first().id))
    }

    @Test
    fun `a top-level parent is omitted, as Swift writes it`() {
        val text = encodeGraph(initialGraph())
        assertTrue(!text.contains("\"parent\""))
        assertNull(decodeGraph(text).nodes.first().parent)
    }

    @Test
    fun `the initial plan matches the other clients`() {
        val g = initialGraph()
        validate(g)
        assertEquals(listOf("Starting conditions", "Execution plan", "Independent evaluation", "End conditions"), g.nodes.map { it.title })
        assertEquals(listOf("advance", "advance", "success", "failure", "reassess"), g.edges.map { it.condition.wire })
        assertEquals(listOf(listOf(g.nodes[0].id), listOf(g.nodes[1].id), listOf(g.nodes[2].id), listOf(g.nodes[3].id)), layoutColumns(g))
    }

    @Test
    fun `layout terminates on cyclic plans`() {
        for (f in fixtures.filter { it.name.startsWith("valid-") }) {
            val g = decodeGraph(f.readText())
            assertEquals(g.nodes.size, layoutColumns(g).sumOf { it.size }, f.name)
        }
    }

    @Test
    fun `the repository saves atomically and reports unreadable files`() {
        val dir = Files.createTempDirectory("plans").toFile()
        val repo = PlanRepository(dir)
        val g = initialGraph("Garden watering")
        repo.save(g)
        assertEquals(g, repo.load(g.id))
        File(dir, "${newId()}.json").writeText("{\"not\":\"a plan\"}")
        val listing = repo.list()
        assertEquals(listOf(g), listing.plans)
        assertEquals(1, listing.unreadable.size)
        assertTrue(dir.listFiles().orEmpty().none { it.name.endsWith(".tmp") })
        assertTrue(repo.delete(g.id))
        assertNull(repo.load(g.id))
    }
}
