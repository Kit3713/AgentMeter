package biz.collver.aipocket

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class FeedTest {

    companion object {
        private val SAMPLE_JSON = """
            {"v":1,"now":1800000000,
             "mac":{"seen":1799999960,"tokensToday":42500000,"activeAgents":2,"agents":[{"title":"Example session","busy":true},{"title":"Second session","busy":false}]},
             "limits":[
              {"name":"Claude Code","plan":"Ultra","tokensToday":30000000,"windows":[{"label":"7d","left":20,"reset":1800140000}]},
              {"name":"Codex","plan":null,"tokensToday":0,"windows":[{"label":"5h","left":100,"reset":1800015000},{"label":"7d","left":90,"reset":1800200000}]}],
             "models":[
              {"name":"Server","detail":"example-35b · CPU","speed":9.3,"busy":true,"tempC":null,"hot":false,"seen":1799999998},
              {"name":"Server graphics card","detail":"example-9b · GPU","speed":19.1,"busy":true,"tempC":70,"hot":false,"seen":1799999999},
              {"name":"Laptop","detail":"example · M4","speed":55.0,"busy":false,"tempC":null,"hot":false,"seen":1799990000}],
             "machines":[{"name":"server-a","cpu":83.3,"mem":24300000000,"seen":1799999970},{"name":"server-b","cpu":0.0,"mem":320000000,"seen":1799990000}],
             "savings":{"seen":1799999960,"periods":["Today","7 days","All"],"rows":[{"name":"Opus 5.6","usd":[12.34,123.45,2345.60]},{"name":"Sonnet 5.6","usd":[6.17,61.73,1172.80]},{"name":"Haiku 5.5","usd":[0.31,3.09,58.64]}],"tokens":[2000000,145000000,300000000]}}
        """.trimIndent()
    }

    @Test
    fun parsesSampleJson() {
        val feed = Feed.parse(SAMPLE_JSON)
        assertNotNull(feed)
        feed!!

        assertEquals(1, feed.v)
        assertEquals(1800000000L, feed.now)

        val mac = feed.mac!!
        assertEquals(1799999960L, mac.seen)
        assertEquals(42500000L, mac.tokensToday)
        assertEquals(2L, mac.activeAgents)
        assertEquals(2, mac.agents?.size)
        assertEquals("Example session", mac.agents?.get(0)?.title)
        assertEquals(true, mac.agents?.get(0)?.busy)
        assertEquals("Second session", mac.agents?.get(1)?.title)
        assertEquals(false, mac.agents?.get(1)?.busy)

        val limits = feed.limits!!
        assertEquals(2, limits.size)
        assertEquals("Claude Code", limits[0].name)
        assertEquals("Ultra", limits[0].plan)
        assertEquals(30000000L, limits[0].tokensToday)
        assertEquals(1, limits[0].windows?.size)
        assertEquals("7d", limits[0].windows?.get(0)?.label)
        assertEquals(20.0, limits[0].windows?.get(0)?.left!!, 0.0001)
        assertEquals(1800140000L, limits[0].windows?.get(0)?.reset)

        assertEquals("Codex", limits[1].name)
        assertNull(limits[1].plan)
        assertEquals(0L, limits[1].tokensToday)
        assertEquals(2, limits[1].windows?.size)
        assertEquals("5h", limits[1].windows?.get(0)?.label)
        assertEquals(100.0, limits[1].windows?.get(0)?.left!!, 0.0001)

        val models = feed.models!!
        assertEquals(3, models.size)
        assertEquals("Server", models[0].name)
        assertEquals(9.3, models[0].speed!!, 0.0001)
        assertNull(models[0].tempC)
        assertEquals("Server graphics card", models[1].name)
        assertEquals(70.0, models[1].tempC!!, 0.0001)
        assertEquals(false, models[1].hot)
        assertEquals("Laptop", models[2].name)
        assertEquals(false, models[2].busy)

        val machines = feed.machines!!
        assertEquals(2, machines.size)
        assertEquals("server-a", machines[0].name)
        assertEquals(83.3, machines[0].cpu!!, 0.0001)
        assertEquals(24300000000L, machines[0].mem)
        assertEquals(1799999970L, machines[0].seen)

        val savings = feed.savings!!
        assertEquals(listOf("Today", "7 days", "All"), savings.periods)
        assertEquals(3, savings.rows?.size)
        assertEquals("Opus 5.6", savings.rows?.get(0)?.name)
        assertEquals(listOf(12.34, 123.45, 2345.60), savings.rows?.get(0)?.usd)
        assertEquals(listOf(2000000L, 145000000L, 300000000L), savings.tokens)
    }

    @Test
    fun parsesMissingSectionsAndEmptyObjects() {
        val minimal = Feed.parse("""{"v":1,"now":1800000000}""")
        assertNotNull(minimal)
        minimal!!
        assertEquals(1, minimal.v)
        assertEquals(1800000000L, minimal.now)
        assertNull(minimal.mac)
        assertNull(minimal.limits)
        assertNull(minimal.models)
        assertNull(minimal.machines)
        assertNull(minimal.savings)

        val sparseNested = Feed.parse(
            """
            {
              "v": 1,
              "now": 1800000000,
              "mac": {},
              "limits": [{"windows": [{}]}],
              "models": [{}],
              "machines": [{}],
              "savings": {"rows": [{}]}
            }
            """.trimIndent(),
        )
        assertNotNull(sparseNested)
        sparseNested!!
        assertNull(sparseNested.mac?.tokensToday)
        assertNull(sparseNested.mac?.activeAgents)
        assertNull(sparseNested.limits?.get(0)?.name)
        assertNull(sparseNested.limits?.get(0)?.windows?.get(0)?.left)
        assertNull(sparseNested.models?.get(0)?.speed)
        assertNull(sparseNested.machines?.get(0)?.cpu)
        assertNull(sparseNested.savings?.rows?.get(0)?.usd)
    }

    @Test
    fun parsesExplicitNullsAcrossSectionsAndNumbers() {
        val allNullSections = Feed.parse(
            """
            {
              "v": 1,
              "now": 1800000000,
              "mac": null,
              "limits": null,
              "models": null,
              "machines": null,
              "savings": null
            }
            """.trimIndent(),
        )
        assertNotNull(allNullSections)
        allNullSections!!
        assertNull(allNullSections.mac)
        assertNull(allNullSections.limits)
        assertNull(allNullSections.models)
        assertNull(allNullSections.machines)
        assertNull(allNullSections.savings)

        val nullNumerics = Feed.parse(
            """
            {
              "v": 1,
              "now": 1800000000,
              "mac": {"seen": null, "tokensToday": null, "activeAgents": null, "agents": [{"title": null, "busy": null}]},
              "limits": [{"name": "Claude", "plan": null, "tokensToday": null, "windows": [{"label": "7d", "left": null, "reset": null}]}],
              "models": [{"name": "Box", "detail": null, "speed": null, "busy": null, "tempC": null, "hot": null, "seen": null}],
              "machines": [{"name": "m1", "cpu": null, "mem": null, "seen": null}],
              "savings": {"seen": null, "periods": ["Today", null], "rows": [{"name": "Opus", "usd": [12.34, null]}], "tokens": [null, 500]}
            }
            """.trimIndent(),
        )
        assertNotNull(nullNumerics)
        nullNumerics!!
        assertNull(nullNumerics.mac?.tokensToday)
        assertNull(nullNumerics.limits?.get(0)?.windows?.get(0)?.left)
        assertNull(nullNumerics.models?.get(0)?.speed)
        assertNull(nullNumerics.machines?.get(0)?.mem)
        assertEquals(listOf(12.34, null), nullNumerics.savings?.rows?.get(0)?.usd)
        assertEquals(listOf(null, 500L), nullNumerics.savings?.tokens)
    }

    @Test
    fun ignoresUnknownFieldsAtEveryLevel() {
        val withExtras = Feed.parse(
            """
            {
              "v": 2,
              "now": 1800000100,
              "futureSection": {"nested": [1, 2, 3], "flag": true},
              "mac": {"seen": 1800000090, "extraMac": "ignored", "agents": [{"title": "A", "busy": true, "pid": 42}]},
              "limits": [{"name": "Svc", "tierId": 99, "windows": [{"label": "1d", "left": 55, "quotaRaw": "abc"}]}],
              "models": [{"name": "M1", "speed": 12.4, "vramBytes": 123456}],
              "machines": [{"name": "host-1", "cpu": 10.0, "arch": "arm64"}],
              "savings": {"periods": ["Today"], "currency": "USD", "rows": [{"name": "Opus", "usd": [1.5], "provider": "Anthropic"}]}
            }
            """.trimIndent(),
        )
        assertNotNull(withExtras)
        withExtras!!
        assertEquals(2, withExtras.v)
        assertEquals(1800000100L, withExtras.now)
        assertEquals("A", withExtras.mac?.agents?.get(0)?.title)
        assertEquals(55.0, withExtras.limits?.get(0)?.windows?.get(0)?.left!!, 0.0001)
        assertEquals(12.4, withExtras.models?.get(0)?.speed!!, 0.0001)
        assertEquals("host-1", withExtras.machines?.get(0)?.name)
        assertEquals(1.5, withExtras.savings?.rows?.get(0)?.usd?.get(0)!!, 0.0001)
    }

    @Test
    fun explicitNullsFalseOmitsNullPropertiesWhenEncoding() {
        val encoded = FeedJson.encodeToString(Feed.serializer(), Feed(v = 1, now = 1800000000L))
        assertEquals("""{"v":1,"now":1800000000}""", encoded)
        assertFalse(encoded.contains("null"))
    }

    @Test
    fun returnsNullOnMalformedOrNonFeedJson() {
        val badInputs = listOf(
            null,
            "",
            "   ",
            "{",
            """{"v":1,"now":""",
            "not json at all",
            "[]",
            "[1, 2, 3]",
            "null",
            "12345",
            "{}",
            """{"status":"ok"}""",
            """{"v":1}""",
            """{"now":1800000000}""",
            """{"v":null,"now":1800000000}""",
            """{"v":1,"now":null}""",
            """{"v":"one","now":1800000000}""",
            """<html><body>502 Bad Gateway</body></html>""",
        )
        for (input in badInputs) {
            assertTrue("Expected null for input: $input", Feed.parse(input) == null)
        }
    }
}
