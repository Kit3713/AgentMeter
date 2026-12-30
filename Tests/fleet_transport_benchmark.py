"""Fixed-payload comparison inside the networkless Fleet SSH CI container.

The SSH side starts a fresh forced command. The TLS side models an already
running application service, with a new verified TLS connection per burst.
Neither endpoint can read a report or execute input. The only response is
a constant byte string. No application grants or credentials participate.
"""
import json
import os
from pathlib import Path
import socket
import ssl
import statistics
import subprocess
import sys
import tempfile
import threading
import time

PAYLOAD = b"x" * 65536
SELECT = b"R"
SESSIONS = 8
READS = 5


def require(ok):
    if not ok:
        raise RuntimeError("invalid transport fixture")


def isolated():
    require(sys.platform == "linux" and os.geteuid() != 0 and Path("/.dockerenv").is_file())
    require({name for _, name in socket.if_nameindex()} == {"lo"})
    require(Path(__file__).resolve() == Path("/opt/fleet_transport_benchmark.py"))


def answer(read, write):
    for _ in range(READS):
        require(read(1) == SELECT)
        write(PAYLOAD)


def identity(folder, name, purpose):
    cert = str(folder / (name + ".crt"))
    key = str(folder / (name + ".key"))
    subprocess.run(["/usr/bin/openssl", "req", "-x509", "-newkey", "ec",
                    "-pkeyopt", "ec_paramgen_curve:prime256v1", "-nodes",
                    "-days", "1", "-subj", "/CN=" + name,
                    "-addext", "subjectAltName=DNS:" + name,
                    "-addext", "basicConstraints=critical,CA:FALSE",
                    "-addext", "keyUsage=critical,digitalSignature",
                    "-addext", "extendedKeyUsage=" + purpose,
                    "-out", cert, "-keyout", key],
                   stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE,
                   check=True, timeout=10)
    return cert, key


def mutual_tls(folder):
    server = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    client = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    a = identity(folder, "reporter.test", "serverAuth")
    b = identity(folder, "controller.test", "clientAuth")
    for context, local, peer in ((server, a, b), (client, b, a)):
        context.minimum_version = ssl.TLSVersion.TLSv1_3
        context.maximum_version = ssl.TLSVersion.TLSv1_3
        context.load_cert_chain(*local)
        context.verify_mode = ssl.CERT_REQUIRED
        context.load_verify_locations(cafile=peer[0])
    server.num_tickets = 0
    client.check_hostname = True
    return server, client


def set_limits(sock):
    sock.settimeout(5)
    sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)


def server_loop(listener, context, completed):
    for _ in range(SESSIONS):
        raw, address = listener.accept()
        with raw:
            require(address[0] == "127.0.0.1")
            set_limits(raw)
            with context.wrap_socket(raw, server_side=True) as conn:
                require(conn.version() == "TLSv1.3" and conn.getpeercert())
                answer(conn.recv, conn.sendall)
                completed.append(True)


def take(start, write, read, cold, warm):
    for index in range(READS):
        then = start if index == 0 else time.perf_counter_ns()
        write(SELECT)
        value = bytearray()
        while len(value) < len(PAYLOAD):
            part = read(len(PAYLOAD)-len(value))
            require(part)
            value.extend(part)
        ms = (time.perf_counter_ns() - then) / 1_000_000
        require(value == PAYLOAD)
        (cold if index == 0 else warm).append(ms)


def compare():
    os.umask(0o077)
    ssh_new, ssh_same, tls_new, tls_same, completed = [], [], [], [], []
    with tempfile.TemporaryDirectory(dir="/tmp") as folder:
        server, client = mutual_tls(Path(folder))
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as listener:
        listener.settimeout(12)
        listener.bind(("127.0.0.1", 0))
        listener.listen(1)
        worker = threading.Thread(target=server_loop, args=(listener, server, completed), daemon=True)
        worker.start()
        for _ in range(SESSIONS):
            begin = time.perf_counter_ns()
            with subprocess.Popen(["/usr/bin/ssh", "-T", "-oControlMaster=no", "-oControlPath=none",
                                   "-oClearAllForwardings=yes", "-oForwardAgent=no", "-oConnectTimeout=5",
                                   "--", "fixture-payload", "sample"], stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, bufsize=0) as channel:
                take(begin, channel.stdin.write, channel.stdout.read, ssh_new, ssh_same)
                channel.stdin.close()
                require(channel.wait(timeout=5) == 0)
            begin = time.perf_counter_ns()
            with socket.create_connection(listener.getsockname(), timeout=5) as raw:
                set_limits(raw)
                with client.wrap_socket(raw, server_hostname="reporter.test") as conn:
                    require(conn.getpeercert() and not conn.session_reused)
                    take(begin, conn.sendall, conn.recv, tls_new, tls_same)
        worker.join(timeout=5)
        require(len(completed) == SESSIONS and not worker.is_alive())
    def stats(values):
        return dict(count=len(values), medianMs=round(statistics.median(values), 3),
                    minMs=round(min(values), 3), maxMs=round(max(values), 3))
    print(json.dumps(dict(responseBytes=len(PAYLOAD), openSSHPlusProcess=stats(ssh_new),
                          sameSSH=stats(ssh_same), newMutualTLS=stats(tls_new), sameTLS=stats(tls_same))))


if __name__ == "__main__":
    isolated()
    if sys.argv[1:] == ["--ssh-payload"]:
        require(os.getenv("SSH_ORIGINAL_COMMAND") == "sample")
        answer(sys.stdin.buffer.read, sys.stdout.buffer.write)
    elif sys.argv[1:] == ["--compare"]:
        require(os.getenv("AGENTMETER_CI_TRANSPORT") == "1")
        compare()
    else:
        raise SystemExit(2)
