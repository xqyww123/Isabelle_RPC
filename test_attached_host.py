"""Cross-platform tests for the attached (ephemeral) RPC host.

No Isabelle required: hosts are spawned via ``sys.executable`` exactly the way the
ML side does (RPC_EPHEMERAL_HOST_PLAN.md §3.1), and the client side speaks the wire
protocol over a raw socket.  This is the CI-side evidence for the plan's §5
cross-platform matrix — on Windows in particular: NTFS ``os.replace`` atomicity of
the ready-file, RST-on-process-termination driving the lifeline (the load-bearing
Windows assumption), and the daemon-thread leak guard.

Run with pytest, or directly: ``python test_attached_host.py``.
"""

import asyncio
import contextlib
import logging
import msgpack
import os
import signal
import socket
import subprocess
import sys
import tempfile
import textwrap
import time
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))

# Generous bounds: CI runners are slow and noisy.
READY_TIMEOUT = 30.0
EXIT_TIMEOUT = 15.0


def _spawn(tmpdir: str, token: str, env_extra: dict | None = None):
    """Spawn run_attached__ the way RPC.ML does; return (proc, port, log_path)."""
    log = os.path.join(tmpdir, f"RPC_attached_{token}.log")
    ready = os.path.join(tmpdir, f"RPC_attached_{token}.info")
    env = {**os.environ,
           "PYTHONPATH": HERE + os.pathsep + os.environ.get("PYTHONPATH", ""),
           # The real launch script always exports ISABELLE_HOME_USER; mirror that.
           # Without it, _load_remote_procedures -> isabelle_home_user() sys.exit(1)s
           # right after the ready-file is written (no Isabelle on CI runners), and
           # every connect gets ECONNREFUSED.  Pointing it at the tmpdir also isolates
           # the tests from the developer machine's real etc/rpc_components.
           "ISABELLE_HOME_USER": tmpdir}
    if env_extra:
        env.update(env_extra)
    errf = open(log, "a")
    try:
        proc = subprocess.Popen(
            [sys.executable, "-c",
             "import Isabelle_RPC_Host\nIsabelle_RPC_Host.run_attached__()",
             "127.0.0.1:0", log, ready, token],
            env=env, stdout=subprocess.DEVNULL, stderr=errf)
    finally:
        errf.close()  # the child inherited the fd; keeping ours open pins the file on Windows
    deadline = time.monotonic() + READY_TIMEOUT
    while time.monotonic() < deadline:
        if os.path.exists(ready):
            break
        if proc.poll() is not None:
            raise AssertionError(
                f"host died at launch (rc={proc.returncode}):\n" + open(log).read())
        time.sleep(0.05)
    else:
        proc.kill()
        raise AssertionError("ready-file never appeared:\n" + open(log).read())
    port_s, tok = open(ready).read().split()
    assert tok == token, f"ready-file token {tok!r} != {token!r}"
    assert not os.path.exists(ready + ".tmp"), "temp file left behind"
    os.remove(ready)  # what the ML side does after parsing
    return proc, int(port_s), log


def _rpc(sock: socket.socket, name: str, arg):
    """One request, one tagged reply, like RPC.ML's write + read_tagged."""
    sock.sendall(msgpack.packb((0, (name, arg))))
    unp = msgpack.Unpacker()
    while True:
        data = sock.recv(65536)
        if not data:
            raise ConnectionResetError("peer closed")
        unp.feed(data)
        for msg in unp:
            return msg


def _wait_exit(proc: subprocess.Popen, what: str, timeout: float = EXIT_TIMEOUT) -> int:
    t0 = time.monotonic()
    while time.monotonic() - t0 < timeout:
        rc = proc.poll()
        if rc is not None:
            print(f"  {what}: host exited rc={rc} after {time.monotonic() - t0:.2f}s")
            return rc
    proc.kill()
    raise AssertionError(f"{what}: host still alive after {timeout}s")


def _stop(proc: subprocess.Popen):
    """Hard-stop and REAP: kill() alone races Windows tempdir cleanup (WinError 32)."""
    if proc.poll() is None:
        proc.kill()
    try:
        proc.wait(timeout=10)
    except subprocess.TimeoutExpired:
        pass


def _assert_alive(proc: subprocess.Popen, what: str):
    assert proc.poll() is None, f"{what}: host died unexpectedly (rc={proc.returncode})"


def test_identity_and_ready_file():
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as d:
        proc, port, _ = _spawn(d, "tokA")
        try:
            with socket.create_connection(("127.0.0.1", port)) as s:
                tag, tok = _rpc(s, "rpc_host_identity", None)
                assert (tag, tok) == (0, "tokA")
        finally:
            _stop(proc)


def test_lifeline_clean_close():
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as d:
        proc, port, _ = _spawn(d, "tokB")
        try:
            s = socket.create_connection(("127.0.0.1", port))
            tag, _ack = _rpc(s, "attached_lifeline", "tokB")
            assert tag == 0, "claim must be acked with a tag-0 reply"
            time.sleep(0.2)
            _assert_alive(proc, "after claim")
            s.close()
            assert _wait_exit(proc, "clean lifeline EOF") == 0
        finally:
            _stop(proc)


def test_same_chunk_claim_plus_fin_race():
    """The dominant ordering when the client dies at claim time (plan §3.2)."""
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as d:
        proc, port, _ = _spawn(d, "tokC")
        try:
            s = socket.create_connection(("127.0.0.1", port))
            s.sendall(msgpack.packb((0, ("attached_lifeline", "tokC"))))
            s.close()
            assert _wait_exit(proc, "same-chunk claim+FIN") == 0
        finally:
            _stop(proc)


def test_wrong_token_rejected_then_claimable():
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as d:
        proc, port, _ = _spawn(d, "tokD")
        try:
            s = socket.create_connection(("127.0.0.1", port))
            tag, _err = _rpc(s, "attached_lifeline", "WRONG")
            assert tag == 1, "wrong token must be rejected with a tag-1 error"
            time.sleep(0.3)
            _assert_alive(proc, "after rejected claim")
            s2 = socket.create_connection(("127.0.0.1", port))
            tag, _ack = _rpc(s2, "attached_lifeline", "tokD")
            assert tag == 0
            s2.close()
            s.close()
            assert _wait_exit(proc, "claim-after-rejection EOF") == 0
        finally:
            _stop(proc)


def test_garbage_after_claim():
    """Garbage where Isabelle writes nothing: the host ends as at a close."""
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as d:
        proc, port, _ = _spawn(d, "tokE")
        try:
            s = socket.create_connection(("127.0.0.1", port))
            tag, _ack = _rpc(s, "attached_lifeline", "tokE")
            assert tag == 0
            s.sendall(b"\xc1\xc1\xc1\xc1")  # 0xc1: invalid msgpack byte
            s.close()
            assert _wait_exit(proc, "garbage-after-claim") == 0
        finally:
            _stop(proc)


_CLIENT = textwrap.dedent("""
    import msgpack, socket, sys, time
    port, token = int(sys.argv[1]), sys.argv[2]
    s = socket.create_connection(("127.0.0.1", port))
    s.sendall(msgpack.packb((0, ("attached_lifeline", token))))
    u = msgpack.Unpacker()
    while True:
        d = s.recv(65536)
        u.feed(d)
        for _m in u:
            print("CLAIMED", flush=True)
            time.sleep(600)
""")


def test_killed_client_process_drops_lifeline():
    """SIGKILL/TerminateProcess of the lifeline holder must kill the host.

    This is the design's central promise ("the host ends once its Isabelle process
    has, on every exit path") reduced to its OS kernel core: forced process termination
    closes the socket (FIN on POSIX, RST on Windows handle cleanup) and the host's
    reader sees it.  On Windows CI this is the only automated evidence for that.
    """
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as d:
        proc, port, _ = _spawn(d, "tokF")
        client = None
        try:
            client = subprocess.Popen(
                [sys.executable, "-c", _CLIENT, str(port), "tokF"],
                stdout=subprocess.PIPE, text=True)
            assert client.stdout is not None
            line = client.stdout.readline().strip()
            assert line == "CLAIMED", f"client failed to claim: {line!r}"
            time.sleep(0.2)
            _assert_alive(proc, "while client holds the lifeline")
            client.kill()  # SIGKILL / TerminateProcess — no cleanup runs in the client
            assert _wait_exit(proc, "client hard-killed") == 0
        finally:
            if client:
                _stop(client)
            _stop(proc)


def test_leak_guard_fires_when_never_claimed():
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as d:
        proc, _port, _ = _spawn(d, "tokG",
                                env_extra={"ISABELLE_RPC_LEAK_GUARD_SECONDS": "2"})
        try:
            t0 = time.monotonic()
            rc = _wait_exit(proc, "leak guard (2 s, never claimed)", timeout=20)
            assert rc == 1, f"guard exit code must be 1, got {rc}"
            assert time.monotonic() - t0 >= 1.0, "guard fired implausibly early"
        finally:
            _stop(proc)


def test_leak_guard_disarmed_by_claim():
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as d:
        proc, port, _ = _spawn(d, "tokH",
                               env_extra={"ISABELLE_RPC_LEAK_GUARD_SECONDS": "2"})
        try:
            s = socket.create_connection(("127.0.0.1", port))
            tag, _ack = _rpc(s, "attached_lifeline", "tokH")
            assert tag == 0
            time.sleep(3.5)  # well past the shortened guard
            _assert_alive(proc, "claimed host must outlive the guard deadline")
            s.close()
            assert _wait_exit(proc, "post-guard clean EOF") == 0
        finally:
            _stop(proc)


def test_external_server_path_untouched():
    """The back-compat contract (plan §3.6): no guard/ready machinery unless
    run_attached__ passes it — an external Server() must never self-terminate."""
    sys.path.insert(0, HERE)
    from Isabelle_RPC_Host import Server, run_attached__  # noqa: F401  (export check)
    srv = Server("127.0.0.1:0", logging.getLogger("x"))
    assert srv.attached_token is None
    assert srv.ready_file is None
    assert srv._leak_guard is None



# ---- What an attached host still does once its Isabelle has ended ----------------------
#
# The host runs as RPC.ML starts it, below a bash that leads a process group; ending the
# Isabelle closes its connections and signals that group as bash.scala's `terminate` does.
# A request of the dead Isabelle is cancelled 3 s after the close.

_PROCEDURES = textwrap.dedent("""
    import asyncio, os, subprocess, time
    from Isabelle_RPC_Host import isabelle_remote_procedure

    DIRECTORY = os.environ["ISABELLE_HOME_USER"]
    RELEASE, WATCHDOG_CLOSED = asyncio.Event(), asyncio.Event()

    def mark(text):
        with open(os.path.join(DIRECTORY, "marks"), "a") as f:
            f.write(text + "\\n")

    @isabelle_remote_procedure("work")
    async def work(arg, connection):
        # Works until it is cancelled, then cleans up.
        how, seconds = arg
        callbacks = [asyncio.create_task(connection.raw_callback("op", i))
                     for i in range(3 if how == "callbacks" else 0)]
        try:
            await asyncio.sleep(3600)
        finally:
            if how == "write":
                for _ in range(3):
                    try:
                        await connection.write(None)
                    except OSError:
                        pass
                    await asyncio.sleep(0.1)
            if how == "call back":
                try:
                    await connection.tracing("closing")
                except ConnectionResetError:
                    mark("refused")
            if how == "block":
                time.sleep(3600)
            if callbacks:
                await asyncio.wait(callbacks)
            await asyncio.sleep(seconds)
            RELEASE.set()
            if how == "await the watchdog":
                await WATCHDOG_CLOSED.wait()
                mark("watchdog closed")
            mark("cleaned")

    @isabelle_remote_procedure("watchdog")
    async def watchdog(arg, connection):
        connection.on_close.append(WATCHDOG_CLOSED.set)
        await RELEASE.wait()
        return "dismissed"

    @isabelle_remote_procedure("sleep")
    async def sleep(arg, connection):
        seconds, answer = arg
        await asyncio.sleep(seconds)
        return answer

    @isabelle_remote_procedure("block")
    async def block(seconds, connection):
        time.sleep(seconds)

    @isabelle_remote_procedure("further_listener")
    async def further_listener(arg, connection):
        return (await connection.server.listen("127.0.0.1:0")).sockets[0].getsockname()[1]

    @isabelle_remote_procedure("children")
    async def children(arg, connection):
        return [subprocess.Popen(["sleep", "60"], start_new_session=own).pid for own in (False, True)]
""")


def _alive(pid: int) -> bool:
    out = subprocess.run(["ps", "-o", "stat=", "-p", str(pid)], capture_output=True, text=True).stdout
    return out.strip() != "" and not out.startswith("Z")


class _Isabelle:
    """A stand-in for the Isabelle an attached host belongs to."""

    def __init__(self, directory: str, seconds: float, exec_: bool):
        self.directory = directory
        self.log, ready = os.path.join(directory, "log"), os.path.join(directory, "ready")
        pid = os.path.join(directory, "pid")
        os.mkdir(os.path.join(directory, "etc"))
        with open(os.path.join(directory, "etc", "rpc_components"), "w") as f:
            f.write("test_procedures\n")
        with open(os.path.join(directory, "test_procedures.py"), "w") as f:
            f.write(_PROCEDURES)
        script = os.path.join(directory, "script")
        with open(script, "w") as f:
            f.write(("exec " if exec_ else "") +
                    f"'{sys.executable}' -c \"import os; open('{pid}', 'w').write(str(os.getpid()))\n"
                    f"import Isabelle_RPC_Host\nIsabelle_RPC_Host.run_attached__()\" "
                    f"127.0.0.1:0 '{self.log}' '{ready}' token >> '{self.log}' 2>&1")
        self.bash = subprocess.Popen(
            ["bash", script], start_new_session=True,
            env={**os.environ, "ISABELLE_HOME_USER": directory,
                 "ISABELLE_RPC_UNWIND_SECONDS": str(seconds),
                 "PYTHONPATH": os.pathsep.join([HERE, directory, os.environ.get("PYTHONPATH", "")])})
        deadline = time.monotonic() + READY_TIMEOUT
        while not os.path.exists(ready):
            assert self.bash.poll() is None and time.monotonic() < deadline, self.log_text()
            time.sleep(0.05)
        self.host = int(open(pid).read())
        self.port = int(open(ready).read().split()[0])
        self.connections: list[socket.socket] = []
        self.lifeline = self.connect()
        assert _rpc(self.lifeline, "attached_lifeline", "token") == [0, None]

    def log_text(self) -> str:
        with open(self.log) as f:
            return f.read()

    def connect(self) -> socket.socket:
        """A connection of this Isabelle, closed at its end."""
        s = self.other(self.port)
        self.connections.append(s)
        return s

    def other(self, port: int) -> socket.socket:
        """A connection of another process."""
        s = socket.create_connection(("127.0.0.1", port))
        s.settimeout(30)
        return s

    def work(self, how: str = "", seconds: float = 0.5) -> socket.socket:
        s = self.connect()
        s.sendall(msgpack.packb((0, ("work", (how, seconds)))))
        time.sleep(0.3)
        return s

    def end(self) -> None:
        self.ended = time.monotonic()
        for s in self.connections:
            s.close()
        for sig in [signal.SIGINT] * 7 + [signal.SIGTERM] * 3 + [signal.SIGKILL]:
            with contextlib.suppress(ProcessLookupError, PermissionError):  # macOS: a group of zombies
                os.killpg(self.bash.pid, sig)
            time.sleep(0.1)

    def outlived(self, what: str) -> float:
        """How long the host lived after its Isabelle."""
        while _alive(self.host):
            assert time.monotonic() - self.ended < 25, f"{what}: the host is still alive\n{self.log_text()}"
            time.sleep(0.05)
        return time.monotonic() - self.ended

    def marks(self) -> list[str]:
        with contextlib.suppress(FileNotFoundError):
            with open(os.path.join(self.directory, "marks")) as f:
                return f.read().split("\n")[:-1]
        return []


@contextlib.contextmanager
def _isabelle(seconds: float = 20, exec_: bool = False):
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as directory:
        isabelle = _Isabelle(directory, seconds, exec_)
        try:
            yield isabelle
        finally:
            for pid in (isabelle.host, isabelle.bash.pid):
                with contextlib.suppress(ProcessLookupError):
                    os.kill(pid, signal.SIGKILL)
            isabelle.bash.wait()


def _ask(s: socket.socket, name: str, arg) -> None:
    s.sendall(msgpack.packb((0, (name, arg))))


def _answer(s: socket.socket):
    unpacker = msgpack.Unpacker()
    while data := s.recv(65536):
        unpacker.feed(data)
        for message in unpacker:
            return message
    return "closed"


def _end_with_another_request():
    with _isabelle() as isabelle:
        watchdog = isabelle.other(isabelle.port)
        _ask(watchdog, "watchdog", None)
        isabelle.work()
        isabelle.end()
        assert _answer(watchdog) == [0, "dismissed"]
        assert isabelle.outlived("another request") < 6     # `watchdog`, answered and open, delays nothing
        assert isabelle.marks() == ["cleaned"]


def _end_idle():
    with _isabelle() as isabelle:
        assert _rpc(isabelle.connect(), "heartbeat", None) == [0, None]
        isabelle.end()
        assert isabelle.outlived("idle") < 2.5


def _end_with_an_unread_callback():
    """Closed with data unread, the connection is reset."""
    with _isabelle() as isabelle:
        isabelle.work("callbacks")
        isabelle.end()
        assert isabelle.outlived("unread callback") < 6
        assert isabelle.marks() == ["cleaned"]


def _end_with_callbacks_in_progress():
    with _isabelle() as isabelle:
        s = isabelle.work("callbacks")
        callback, _name = _answer(s)
        s.sendall(msgpack.packb((callback, (None, None))))  # found; its argument and the next name follow
        time.sleep(0.3)
        s.recv(65536)
        isabelle.end()
        assert isabelle.outlived("callbacks in progress") < 6
        assert isabelle.marks() == ["cleaned"]


def _clean_up_that_calls_back():
    with _isabelle() as isabelle:
        isabelle.work("call back")
        isabelle.end()
        assert isabelle.outlived("clean-up calls back") < 6
        assert isabelle.marks() == ["refused", "cleaned"]


def _clean_up_that_writes():
    with _isabelle() as isabelle:
        isabelle.work("write")
        isabelle.end()
        assert isabelle.outlived("clean-up writes") < 6
        assert isabelle.marks() == ["cleaned"]


def _request_on_a_further_listener():
    """It outlasts the dead Isabelle's own request, and is answered."""
    with _isabelle() as isabelle:
        _tag, port = _rpc(isabelle.connect(), "further_listener", None)
        other = isabelle.other(port)
        _ask(other, "sleep", (6, "slept"))
        isabelle.work()
        isabelle.end()
        assert _answer(other) == [0, "slept"]
        assert isabelle.outlived("further listener") < 8


def _long_answer_to_a_slow_reader():
    """The answer is sent whole before the host exits."""
    with _isabelle() as isabelle:
        other = socket.socket()
        other.setsockopt(socket.IPPROTO_TCP, socket.TCP_MAXSEG, 1400)   # as over a network
        other.settimeout(30)
        other.connect(("127.0.0.1", isabelle.port))
        _ask(other, "sleep", (1.5, "x" * 80_000))
        time.sleep(0.3)
        isabelle.end()
        time.sleep(1.5)
        assert _answer(other) == [0, "x" * 80_000]


def _clean_up_that_awaits_a_close():
    """An answered connection stays open until its peer closes it."""
    with _isabelle() as isabelle:
        watchdog = isabelle.other(isabelle.port)
        _ask(watchdog, "watchdog", None)
        isabelle.work("await the watchdog")
        isabelle.end()
        assert _answer(watchdog) == [0, "dismissed"]
        watchdog.settimeout(2)
        try:
            assert watchdog.recv(1) != b"", "the host closed an answered connection"
        except TimeoutError:
            pass
        watchdog.close()
        assert isabelle.outlived("await a close") < 9
        assert isabelle.marks() == ["watchdog closed", "cleaned"]


def _clean_up_longer_than_the_bound():
    with _isabelle(seconds=4) as isabelle:
        isabelle.work(seconds=3600)
        isabelle.end()
        assert 3.5 < isabelle.outlived("bound") < 6
        assert isabelle.marks() == []


def _clean_up_that_blocks():
    with _isabelle(seconds=4) as isabelle:
        isabelle.work("block")
        isabelle.end()
        assert 3.5 < isabelle.outlived("blocked in the clean-up") < 6


def _blocked_before_the_end():
    with _isabelle(seconds=2) as isabelle:
        _ask(isabelle.connect(), "block", 3600)
        time.sleep(0.3)
        isabelle.end()
        assert 1.5 < isabelle.outlived("blocked before the end") < 4


def _children():
    """Those in the host's group end with it; one in a session of its own does not."""
    with _isabelle() as isabelle:
        _tag, (child, own) = _rpc(isabelle.connect(), "children", None)
        try:
            isabelle.end()
            assert isabelle.outlived("children") < 5
            time.sleep(0.3)
            assert not _alive(child) and _alive(own)
        finally:
            for pid in (child, own):
                with contextlib.suppress(ProcessLookupError):
                    os.kill(pid, signal.SIGKILL)


def _launched_by_an_old_script():
    """With `exec` the host leads the group Isabelle kills, cannot leave it, and says so."""
    with _isabelle(exec_=True) as isabelle:
        isabelle.work()
        isabelle.end()
        assert isabelle.outlived("exec") < 2.5
        assert isabelle.marks() == []
        assert "killed with its Isabelle" in isabelle.log_text()


def test_the_host_answers_what_is_in_progress_when_its_isabelle_ends():
    if os.name != "posix":
        return      # no sessions, and other means of killing: the host dies with its Isabelle
    cases = [_end_with_another_request, _end_idle, _end_with_an_unread_callback,
             _end_with_callbacks_in_progress, _clean_up_that_calls_back, _clean_up_that_writes,
             _request_on_a_further_listener, _long_answer_to_a_slow_reader, _clean_up_that_awaits_a_close,
             _clean_up_longer_than_the_bound, _clean_up_that_blocks, _blocked_before_the_end,
             _children, _launched_by_an_old_script]
    with ThreadPoolExecutor(len(cases)) as pool:    # each mostly waits: at once, they take 10 s
        futures = {case.__name__: pool.submit(case) for case in cases}
    failed = {name: e for name, f in futures.items() if (e := f.exception()) is not None}
    if failed:
        raise ExceptionGroup("; ".join(f"{name}: {e}" for name, e in failed.items()),
                             [e if isinstance(e, Exception) else Exception(e) for e in failed.values()])


# ---- Server.start and Server.listen, and the launcher's address --------------------------

def test_start_and_listen():
    sys.path.insert(0, HERE)
    from Isabelle_RPC_Host import Server

    async def heartbeat(port: int) -> bytes:
        reader, writer = await asyncio.open_connection("127.0.0.1", port)
        writer.write(msgpack.packb((0, ("heartbeat", None))))
        try:
            return msgpack.unpackb(await asyncio.wait_for(reader.read(100), 5))
        finally:
            writer.close()

    async def main():
        server = Server("127.0.0.1:0", logging.getLogger("x"))
        await server.start()
        assert server.port != 0 and server.addr == f"127.0.0.1:{server.port}"
        serving = asyncio.create_task(server.run_server())
        assert await heartbeat(server.port) == [0, None]

        further = await server.listen("127.0.0.1:0")
        port = further.sockets[0].getsockname()[1]
        assert port != server.port and await heartbeat(port) == [0, None]
        reader, writer = await asyncio.open_connection("127.0.0.1", port)
        await asyncio.sleep(0.1)
        further.close()
        try:
            await heartbeat(port)
            raise AssertionError("a closed listener accepts")
        except ConnectionRefusedError:
            pass
        writer.write(msgpack.packb((0, ("heartbeat", None))))
        assert msgpack.unpackb(await reader.read(100)) == [0, None]
        writer.close()
        assert await heartbeat(server.port) == [0, None] and not serving.done()

        second = Server(server.addr, logging.getLogger("y"))
        try:
            await second.start()
            raise AssertionError("two servers at one address")
        except OSError:
            assert not second.running

        alone = Server("127.0.0.1:0", logging.getLogger("z"))
        serving_alone = asyncio.create_task(alone.run_server())     # opens the address itself
        while not alone.running:
            await asyncio.sleep(0.01)
        assert await heartbeat(alone.port) == [0, None]
        for task in (serving, serving_alone):
            task.cancel()
        await asyncio.wait([serving, serving_alone], timeout=5)

    asyncio.run(main())


def test_listen_address():
    sys.path.insert(0, HERE)
    from Isabelle_RPC_Host import launcher
    saved = sys.argv, {k: os.environ.pop(k, None) for k in ("RPC_Host", "RPC_Listen")}
    try:
        def address(argument=None, **env):
            for k in ("RPC_Host", "RPC_Listen"):
                os.environ.pop(k, None)
            os.environ.update(env)
            sys.argv = ["isabelle-rpc-host"] + ([argument] if argument else [])
            return launcher.listen_address()
        assert address() == "127.0.0.1:27182"
        assert address(RPC_Host="h:1") == "h:1"
        assert address(RPC_Host="h:1", RPC_Listen="0.0.0.0:2") == "0.0.0.0:2"
        assert address("a:3", RPC_Host="h:1", RPC_Listen="0.0.0.0:2") == "a:3"
        try:
            address(RPC_Listen="0.0.0.0:2")
            raise AssertionError("RPC_Listen alone is accepted")
        except SystemExit as e:
            assert "RPC_Host is not" in str(e)
    finally:
        sys.argv = saved[0]
        for k, v in saved[1].items():
            os.environ.pop(k, None)
            if v is not None:
                os.environ[k] = v


if __name__ == "__main__":
    fns = [v for k, v in sorted(globals().items()) if k.startswith("test_")]
    for fn in fns:
        print(f"== {fn.__name__}")
        fn()
    print(f"ALL {len(fns)} TESTS PASSED")
