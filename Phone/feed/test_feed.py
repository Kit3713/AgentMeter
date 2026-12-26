"""python3 test_feed.py: the feed keeps answering when its sources are missing, damaged or old."""
import json, os, tempfile, threading, time, unittest, urllib.error, urllib.request
import feed

class T(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.d = temp.name; feed.HOME = self.d; feed.REPORTS = self.d; feed.MONITOR = "http://127.0.0.1:9/none"
    def put(self, name, text):
        with open(os.path.join(self.d, name), "w") as handle: handle.write(text)
    def test_nothing(self):
        d = feed.document(); self.assertEqual((d["v"], d["models"], d["machines"]), (1, None, None)); json.dumps(d, allow_nan=False)
    def test_damaged(self):
        for bad in ("", "{", "[]", "null", '{"machines":[{}]}', '{"machines":5}'):
            self.put("mac.json", bad); self.put("a.agentmeter.json", bad); feed.document()
    def test_newest_machine_wins(self):
        self.put("mac.json", json.dumps({"machines": [{"name": "x", "cpu": 1, "mem": 1, "seen": 10}]}))
        self.put("x.agentmeter.json", json.dumps({"id": "x", "aiCPUPercent": 7, "aiMemoryBytes": 9, "timestamp": 20}))
        self.assertEqual(feed.document()["machines"], [{"name": "x", "cpu": 7, "mem": 9, "seen": 20}])
    def test_models(self):
        now = time.time()
        rows = feed.models({"hosts": [{"name": "a", "seen_ago": 2, "phase": "writing", "last_write": 9.5, "live_write": 0, "mem": {"gpu_temp": 85}, "hot": 80},
                                      {"name": "b", "seen_ago": 900, "phase": "writing", "last_write": 5},
                                      {"name": "unused", "seen_ago": 1, "phase": "idle", "periods": {"week": [0, 0, 0]}}, {}]}, now)
        self.assertEqual([(r["name"], r["busy"], r["hot"], r["speed"]) for r in rows], [("a", True, True, 9.5), ("b", False, False, 5), ("", False, False, None)])
    def test_only_allowed_addresses(self):
        s = feed.ThreadingHTTPServer(("127.0.0.1", 0), feed.H); threading.Thread(target=s.serve_forever, daemon=True).start()
        self.addCleanup(s.server_close)
        self.addCleanup(s.shutdown)
        u = "http://127.0.0.1:%d" % s.server_port
        with urllib.request.urlopen(u + "/feed.json") as response:
            self.assertEqual(json.load(response)["v"], 1)
        for allow, path, code in (({"10.0.0.1"}, "/feed.json", 403), ({"127.0.0.1"}, "/token", 404), ({"127.0.0.1"}, "/../feed.py", 404)):
            feed.ALLOW = allow
            with self.assertRaises(urllib.error.HTTPError) as e: urllib.request.urlopen(u + path)
            with e.exception: self.assertEqual(e.exception.code, code)

unittest.main()
