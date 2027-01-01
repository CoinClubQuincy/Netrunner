// NetRunner Key Service (Android): named, sealed, rotatable secrets with an audit trail.
//
// Mirrors LLM/Backends/Remote/NetRunnerKeyService.swift and Desktop/src-tauri/src/secrets.rs.
// The vault never holds a value in clear: a KeySealer (the Android Keystore in the app,
// StrongBox where the device has it) seals each version, bound to its slot, and only the
// sealed bytes reach disk. A record keeps the current version and one previous version for
// in-flight readers; revoke destroys both. Every operation is appended to an audit log chained
// by SHA-256 that records slot, version, actor and result, never a value. UI code may ask
// whether a slot exists, store or forget; only request-authenticating code reveals.
//
// Independent of ARC's key service: NetRunner keeps its own keys on its own devices.
package io.github.coinclubquincy.netrunner.contracts

import java.io.File
import java.security.MessageDigest
import java.time.Instant
import java.util.Base64
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json

/** Seals values with a key the vault never sees. */
interface KeySealer {
    /** Human-readable protection, e.g. "Android Keystore (StrongBox)". */
    val protection: String
    fun seal(slot: String, value: ByteArray): ByteArray
    fun open(slot: String, sealed: ByteArray): ByteArray
}

class KeyVaultException(message: String) : Exception(message)

@Serializable
data class SealedVersion(val version: Int, val sealed: String, val retired: String? = null)

@Serializable
data class KeyRecord(
    val name: String,
    val purpose: String = "",
    val created: String,
    val rotated: String? = null,
    val revoked: String? = null,
    val current: SealedVersion? = null,
    val previous: SealedVersion? = null,
    // Highest version ever issued for this slot. Kept through revoke so a later put never reuses
    // a version number, and with it the slot binding of a sealed value from before the revoke.
    val lastVersion: Int = 0,
) {
    val version: Int get() = maxOf(current?.version ?: 0, previous?.version ?: 0, lastVersion)
}

class KeyVault(
    private val dir: File,
    private val sealer: KeySealer,
    private val clock: () -> Instant = Instant::now,
) {
    companion object {
        const val MAX_VALUE = 64 * 1024
        const val GENESIS = "0000000000000000000000000000000000000000000000000000000000000000"
        private val NAME = Regex("^[a-z0-9][a-z0-9._-]{0,63}$")
        private val json = Json { ignoreUnknownKeys = true; encodeDefaults = true }

        fun sha256(bytes: ByteArray): String =
            MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
    }

    val protection: String get() = sealer.protection

    private val lock = Any()
    private val secretsDir get() = File(dir, "secrets")
    private val auditFile get() = File(dir, "audit.jsonl")

    private fun prepare() {
        if (!secretsDir.isDirectory && !secretsDir.mkdirs()) throw KeyVaultException("key vault unavailable")
        for (d in listOf(dir, secretsDir)) {
            d.setReadable(false, false); d.setWritable(false, false); d.setExecutable(false, false)
            d.setReadable(true, true); d.setWritable(true, true); d.setExecutable(true, true)
        }
    }

    private fun recordFile(name: String): File {
        if (!NAME.matches(name)) throw KeyVaultException("secret names are 1-64 characters: a-z 0-9 . _ -")
        return File(secretsDir, "$name.json")
    }

    private fun read(name: String): KeyRecord? {
        val file = recordFile(name)
        return if (file.isFile) json.decodeFromString<KeyRecord>(file.readText()) else null
    }

    private fun write(record: KeyRecord) {
        prepare()
        val file = recordFile(record.name)
        val tmp = File(secretsDir, ".${record.name}.${System.nanoTime()}.tmp")
        tmp.writeText(json.encodeToString(record))
        tmp.setReadable(false, false); tmp.setReadable(true, true)
        if (!tmp.renameTo(file)) { tmp.delete(); throw KeyVaultException("could not write ${record.name}") }
    }

    private fun ref(name: String, version: Int) = "netrunner.$name.v$version"

    private fun sealVersion(name: String, version: Int, value: ByteArray): SealedVersion {
        if (value.isEmpty() || value.size > MAX_VALUE) throw KeyVaultException("value must be 1..$MAX_VALUE bytes")
        return SealedVersion(version, Base64.getEncoder().encodeToString(sealer.seal(ref(name, version), value)))
    }

    fun put(name: String, value: ByteArray, purpose: String = "", actor: String = "app"): Int = synchronized(lock) {
        val existing = read(name)
        if (existing != null && existing.revoked == null) {
            audit(actor, "put", name, existing.version, "refused-exists")
            throw KeyVaultException("secret $name exists; rotate it")
        }
        val version = (existing?.version ?: 0) + 1
        write(KeyRecord(name, purpose.take(200), clock().toString(), current = sealVersion(name, version, value)))
        audit(actor, "put", name, version, "ok")
        version
    }

    fun rotate(name: String, value: ByteArray, actor: String = "app"): Int = synchronized(lock) {
        val record = read(name)?.takeIf { it.revoked == null && it.current != null }
            ?: throw KeyVaultException("no secret named $name")
        val current = record.current!!
        val version = current.version + 1
        write(record.copy(
            rotated = clock().toString(),
            current = sealVersion(name, version, value),
            previous = current.copy(retired = clock().toString()),
        ))
        audit(actor, "rotate", name, version, "ok")
        version
    }

    /** For request-authenticating code only. Never hand the result to UI or a model. */
    fun reveal(name: String, previous: Boolean = false, actor: String = "app"): ByteArray? {
        val record = read(name)?.takeIf { it.revoked == null } ?: return null
        val item = (if (previous) record.previous else record.current) ?: return null
        return try {
            sealer.open(ref(name, item.version), Base64.getDecoder().decode(item.sealed))
        } catch (e: Exception) {
            audit(actor, "reveal", name, item.version, "error")
            throw KeyVaultException("could not unseal $name v${item.version}")
        }
    }

    fun contains(name: String): Boolean = read(name)?.let { it.revoked == null && it.current != null } ?: false

    fun revoke(name: String, actor: String = "app") = synchronized(lock) {
        val record = read(name)?.takeIf { it.revoked == null } ?: throw KeyVaultException("no secret named $name")
        write(record.copy(revoked = clock().toString(), current = null, previous = null, lastVersion = record.version))
        audit(actor, "revoke", name, record.version, "ok")
    }

    /** Names and metadata; never values or sealed bytes. */
    fun list(): List<Map<String, String?>> = synchronized(lock) {
        (secretsDir.listFiles { f -> f.name.endsWith(".json") } ?: emptyArray()).sortedBy { it.name }.map {
            val r = json.decodeFromString<KeyRecord>(it.readText())
            mapOf("name" to r.name, "version" to r.version.toString(), "purpose" to r.purpose,
                  "created" to r.created, "rotated" to r.rotated, "revoked" to r.revoked)
        }
    }

    @Serializable
    data class AuditEntry(val time: String, val actor: String, val action: String, val name: String,
                          val version: Int, val result: String, val prev: String)

    private fun auditLines(): List<ByteArray> =
        if (!auditFile.isFile) emptyList()
        else auditFile.readBytes().toString(Charsets.UTF_8).split('\n').filter { it.isNotEmpty() }.map { it.toByteArray() }

    private fun audit(actor: String, action: String, name: String, version: Int, result: String) {
        prepare()
        val prev = auditLines().lastOrNull()?.let(::sha256) ?: GENESIS
        val line = json.encodeToString(AuditEntry(clock().toString(), actor, action, name, version, result, prev))
        auditFile.appendText(line + "\n")
        auditFile.setReadable(false, false); auditFile.setReadable(true, true)
    }

    fun auditEntries(): List<AuditEntry> = auditLines().map { json.decodeFromString<AuditEntry>(it.toString(Charsets.UTF_8)) }

    /** (intact, entries checked) */
    fun verifyAudit(): Pair<Boolean, Int> {
        var prev = GENESIS
        val lines = auditLines()
        lines.forEachIndexed { i, line ->
            val entry = runCatching { json.decodeFromString<AuditEntry>(line.toString(Charsets.UTF_8)) }.getOrNull()
            if (entry?.prev != prev) return false to i + 1
            prev = sha256(line)
        }
        return true to lines.size
    }
}
