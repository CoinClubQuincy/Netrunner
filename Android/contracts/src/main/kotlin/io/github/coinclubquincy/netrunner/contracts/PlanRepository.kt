package io.github.coinclubquincy.netrunner.contracts

import java.io.File

/**
 * Durable storage for project plans: one JSON file per graph in an app-private directory.
 * The Plan Board and the Cyberdeck Map both read and write through this one repository, so they
 * always show the same plan; neither keeps its own copy or runs its own execution engine.
 *
 * Writes are atomic (temporary file, then rename). A file that no longer decodes and validates is
 * reported, never silently repaired or dropped.
 */
class PlanRepository(private val directory: File) {
    data class Listing(val plans: List<GoalGraph>, val unreadable: List<String>)

    init {
        directory.mkdirs()
    }

    private fun fileFor(id: String): File {
        require(Regex("^[0-9A-F-]{36}$").matches(id)) { "plan id must be an upper-case UUID" }
        return File(directory, "$id.json")
    }

    fun list(): Listing {
        val plans = mutableListOf<GoalGraph>()
        val unreadable = mutableListOf<String>()
        for (file in directory.listFiles { f -> f.isFile && f.name.endsWith(".json") }.orEmpty().sortedBy { it.name }) {
            runCatching { decodeGraph(file.readText()) }.fold({ plans += it }, { unreadable += file.name })
        }
        return Listing(plans.sortedBy { it.title.lowercase() }, unreadable)
    }

    fun load(id: String): GoalGraph? = fileFor(id.uppercase()).takeIf { it.exists() }?.let { decodeGraph(it.readText()) }

    fun save(graph: GoalGraph) {
        val text = encodeGraph(graph)
        val target = fileFor(graph.id)
        val temp = File(directory, ".${graph.id}.tmp")
        temp.writeText(text)
        if (!temp.renameTo(target)) {
            temp.delete()
            throw java.io.IOException("could not save plan ${graph.id}")
        }
    }

    fun delete(id: String): Boolean = fileFor(id.uppercase()).delete()
}
