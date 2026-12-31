package io.ente.photos.platform.localmedia

import android.content.Context
import org.json.JSONObject

internal class MoveReceiptStore(context: Context) : MoveJournal {
    private val prefs = context.getSharedPreferences("gallery_verified_moves", Context.MODE_PRIVATE)
    override fun find(key: String): MoveReceipt? = prefs.getString(key, null)?.let(::decode)
    override fun save(receipt: MoveReceipt) {
        val value = JSONObject().apply {
            put("key", receipt.key)
            put("sourceID", receipt.source.id)
            put("sourceVolume", receipt.source.volume)
            put("sourceIdentity", receipt.source.identity)
            put("sourceVersion", receipt.source.version)
            put("copyID", receipt.destination.id)
            put("copyIdentity", receipt.destination.identity)
            put("sha256", receipt.destination.sha256)
            put("volume", receipt.volume)
            put("path", receipt.path)
            put("completed", receipt.completed)
        }
        check(prefs.edit().putString(receipt.key, value.toString()).commit()) { "Could not persist move recovery record" }
    }
    override fun all(): List<MoveReceipt> = prefs.all.values.mapNotNull { value ->
        // Do not silently reuse or overwrite a malformed recovery record.
        try { (value as? String)?.let(::decode) } catch (_: Exception) { null }
    }
    override fun remove(keys: List<String>) {
        val edit = prefs.edit()
        keys.forEach(edit::remove)
        check(edit.commit()) { "Could not acknowledge completed moves" }
    }
    private fun decode(value: String): MoveReceipt {
        val v = JSONObject(value)
        return MoveReceipt(
            key = v.getString("key"),
            source = MoveSource(
                v.getString("sourceID"),
                v.getString("sourceIdentity"),
                v.getString("sourceVersion"),
                v.getString("sourceVolume"),
            ),
            destination = VerifiedCopy(v.getString("copyID"), v.getString("copyIdentity"), v.getString("sha256")),
            volume = v.getString("volume"),
            path = v.getString("path"),
            completed = v.getBoolean("completed"),
        )
    }
}
