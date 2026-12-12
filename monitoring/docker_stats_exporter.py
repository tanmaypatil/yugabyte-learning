"""Experiment 11: per-container CPU, memory, disk and network for Prometheus, from the Docker API.

Replaces cAdvisor, which can't identify containers when Docker uses the containerd image
store (the default on newer Docker Desktop). Reads /var/run/docker.sock, refreshes every 5 s,
serves :9417/metrics with cAdvisor-style metric names. Standard library only.
"""
import http.client, json, socket, threading, time
from concurrent.futures import ThreadPoolExecutor
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

SOCK, PORT, EVERY = "/var/run/docker.sock", 9417, 5
latest = ""


class UnixConn(http.client.HTTPConnection):
    def __init__(self):
        super().__init__("localhost", timeout=10)

    def connect(self):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.connect(SOCK)


def api(path):
    c = UnixConn()
    try:
        c.request("GET", path)
        return json.loads(c.getresponse().read())
    finally:
        c.close()


def one(cid, name):
    # Take the name from /containers/json: newer Docker Engine versions (e.g. Docker Desktop)
    # no longer include "name" in the stats response.
    s = api(f"/containers/{cid}/stats?stream=false&one-shot=true")
    mem = s.get("memory_stats", {})
    st = mem.get("stats", {})
    working = mem.get("usage", 0) - st.get("inactive_file", st.get("total_inactive_file", 0))
    blk = (s.get("blkio_stats", {}) or {}).get("io_service_bytes_recursive") or []
    rd = sum(e["value"] for e in blk if e.get("op", "").lower() == "read")
    wr = sum(e["value"] for e in blk if e.get("op", "").lower() == "write")
    nets = (s.get("networks") or {}).values()
    return name, {
        "container_cpu_usage_seconds_total": s.get("cpu_stats", {}).get("cpu_usage", {}).get("total_usage", 0) / 1e9,
        "container_memory_working_set_bytes": max(working, 0),
        "container_spec_memory_limit_bytes": mem.get("limit", 0),
        "container_fs_reads_bytes_total": rd,
        "container_fs_writes_bytes_total": wr,
        "container_network_receive_bytes_total": sum(n.get("rx_bytes", 0) for n in nets),
        "container_network_transmit_bytes_total": sum(n.get("tx_bytes", 0) for n in nets),
    }


def refresh():
    global latest
    pool = ThreadPoolExecutor(16)
    while True:
        try:
            found = [(c["Id"], c["Names"][0].lstrip("/")) for c in api("/containers/json")]
            rows = [r for r in pool.map(lambda c: _safe(one, *c), found) if r]
            out = []
            for metric in (rows[0][1] if rows else {}):
                kind = "counter" if metric.endswith("_total") else "gauge"
                out.append(f"# TYPE {metric} {kind}")
                out += [f'{metric}{{name="{n}"}} {v[metric]}' for n, v in rows]
            latest = "\n".join(out) + "\n"
        except Exception as e:  # keep serving the last good scrape
            print("refresh failed:", e, flush=True)
        time.sleep(EVERY)


def _safe(f, *a):
    try:
        return f(*a)
    except Exception:
        return None  # container exited mid-scrape


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        body = latest.encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/plain; version=0.0.4")
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *a):
        pass


threading.Thread(target=refresh, daemon=True).start()
ThreadingHTTPServer(("", PORT), Handler).serve_forever()
