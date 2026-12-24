package biz.collver.aipocket

import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.Json

@OptIn(ExperimentalSerializationApi::class)
val FeedJson: Json = Json {
    ignoreUnknownKeys = true
    explicitNulls = false
}

@Serializable
data class Feed(
    val v: Int? = null,
    val now: Long? = null,
    val mac: MacSection? = null,
    val limits: List<LimitService>? = null,
    val models: List<ModelStatus>? = null,
    val machines: List<MachineStatus>? = null,
    val savings: SavingsSection? = null,
    val fleet: FleetStatus? = null,
) {
    companion object {
        /**
         * Parses a feed JSON document safely.
         * Requires top-level `v` and `now` to be present and non-null per SPEC.md;
         * every other section or numeric field may be missing or null.
         */
        fun parse(raw: String?): Feed? {
            if (raw.isNullOrBlank()) return null
            return try {
                val decoded = FeedJson.decodeFromString(serializer(), raw)
                if (decoded.v == null || decoded.now == null) null else decoded
            } catch (_: SerializationException) {
                null
            } catch (_: IllegalArgumentException) {
                null
            }
        }
    }
}

@Serializable
data class FleetStatus(val fresh: Int = 0, val stale: Int = 0, val partial: Int = 0)

@Serializable
data class MacSection(
    val seen: Long? = null,
    val tokensToday: Long? = null,
    val activeAgents: Long? = null,
    val agents: List<AgentStatus>? = null,
)

@Serializable
data class AgentStatus(
    val title: String? = null,
    val busy: Boolean? = null,
)

@Serializable
data class LimitService(
    val name: String? = null,
    val plan: String? = null,
    val tokensToday: Long? = null,
    val windows: List<LimitWindow>? = null,
)

@Serializable
data class LimitWindow(
    val label: String? = null,
    val left: Double? = null,
    val reset: Long? = null,
)

@Serializable
data class ModelStatus(
    val name: String? = null,
    val detail: String? = null,
    val speed: Double? = null,
    val busy: Boolean? = null,
    val tempC: Double? = null,
    val hot: Boolean? = null,
    val seen: Long? = null,
)

@Serializable
data class MachineStatus(
    val name: String? = null,
    val cpu: Double? = null,
    val mem: Long? = null,
    val tokensToday: Long? = null,
    val activeAgents: Long? = null,
    val writeBps: Long? = null,
    val partial: Boolean? = null,
    val seen: Long? = null,
)

@Serializable
data class SavingsSection(
    val seen: Long? = null,
    val periods: List<String?>? = null,
    val rows: List<SavingsRow>? = null,
    val tokens: List<Long?>? = null,
)

@Serializable
data class SavingsRow(
    val name: String? = null,
    val usd: List<Double?>? = null,
)
