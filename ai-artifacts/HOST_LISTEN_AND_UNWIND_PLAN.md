# The RPC host: where it listens, and how an attached one ends

Status: revision 2, 2026-12-23. Reviewed (Workflow `wf_8c03b995-b73`), and
implemented the same day; the release 0.8.0 (§4) is still to come.

TAT's cluster needs three things of this library. Its design is in
contrib/Theory-Agent-over-Trees/ai-artifacts: TAT_STARTUP_PLAN.md §3.4, §9
and §11, CLUSTER_PLAN_2.md §8.

1. A program that runs a `Server` inside its own process must learn when it
   listens and on which port. Today only an attached host tells this, by
   its ready-file.
2. Workers on other machines must reach the host. It must be able to
   listen on another address than the one Isabelle dials, and on a further
   one while it runs.
3. An **attached** host, one that Isabelle started for itself, is killed
   the moment its Isabelle ends. A conversation it runs then cannot end
   its Isabelle processes on other machines, or give back the machines.

A host that serves nobody but its own Isabelle behaves as today, save that
it may outlive that Isabelle by up to 30 s (§3).

## 1. `Server`

- **`await server.start()`** opens the server's own address and returns
  once it accepts. `server.port` and `server.addr` then hold the real port,
  also when 0 was asked for. A port in use raises `OSError`, and the server
  is as before the call.
- **`await server.listen(address)`** opens a further address, `host:port`,
  port 0 for the system's choice, served like the first. It returns the
  `asyncio.Server`, whose `sockets[0].getsockname()` is the real address
  and whose `close()` refuses new connections and leaves open ones alone.
  Whoever opened it closes it.
- `start` is `listen` on the server's own address. `run_server` calls
  `start` if nobody has, then does what it does today, so its present
  callers do not change.

## 2. `RPC_Listen`

The address a host started from outside listens on, when Isabelle dials
another: `RPC_Listen=0.0.0.0:27182 RPC_Host=127.0.0.1:27182`.

- `launcher.py` listens on its argument, else on `RPC_Listen`, else on
  `RPC_Host`, else on 127.0.0.1:27182.
- `RPC_Listen` without `RPC_Host` is an error of `launcher.py`: Isabelle
  would start a host of its own instead of dialling this one.
- Isabelle never reads it. An attached host listens on 127.0.0.1 as today.

## 3. An attached host's end

Its **lifeline** is the connection by which it learns that its Isabelle is
gone. When it drops, the host goes on serving and

1. waits until no request is being answered on any connection, their
   answers written. The dead Isabelle's own requests are cancelled 3 s
   after their connection closed, as on every host, and their `finally`
   blocks run; requests of other processes go on until they end;
2. sends SIGTERM to its own process group, which ends the child processes
   it left running, and exits.

30 s after the drop step 2 comes whatever is still running.

- **The listeners stay open.** Closing the host's own would end its
  `serve_forever`, and so `run_server`, as soon as that listener has no
  connection left; `asyncio.run` would then cancel every request. A
  connection that was reset, or that came in through a further listener,
  does not count there though its request still runs.
  - Nobody dials in by mistake: an Isabelle forgets the port in the step
    that closes its lifeline (RPC.ML, `invalidate_attached_if`), and a new
    Isabelle starts a host of its own.
- **Open connections stay open too**, and are served as always. One whose
  request is answered stays until its peer closes it or the host exits,
  and does not hold up the exit: what is waited for is requests, not
  `handle_client`'s tasks, which last as long as their connections. TAT
  needs this: it answers a watchdog's call, and the close of that
  connection tells it that the machine is clean (TAT_STARTUP_PLAN.md §9,
  step 4).
- **Who notices, and who holds the 30 s.** One thread of the host, started
  when the lifeline is claimed.
  - It waits, with `selectors`, until the lifeline is readable. Isabelle
    writes nothing there after the claim, so readable means gone: the test
    RPC.ML's `lifeline_dead` makes from the other side.
  - It has the event loop do steps 1 and 2, sleeps 30 s, and does step 2
    itself. An event loop blocked before the drop or after it does not
    delay the bound.
  - In the ordinary case the event loop, in the main thread, does step 2:
    only there can the host ignore its own SIGTERM and exit with 0.
- **The claim.** `attached_lifeline` becomes an ordinary procedure: it
  checks the token, starts that thread, disarms the leak guard, leaves the
  group (below) and returns. Its reply is the acknowledgement.
  - The thread waits on a duplicate of the lifeline's socket, since the
    event loop closes its own. The duplicate is made before the leak guard
    is disarmed: if the connection is already gone the claim fails, and the
    host is still under the guard and in Isabelle's group.
  - The two `os._exit(0)`, in the procedure and in `handle_client`, go, and
    the field `_lifeline_connection` with them.
- **Out of the group Isabelle kills.** When the prover or the JVM ends,
  Isabelle sends SIGINT, SIGTERM and SIGKILL to the process group of the
  launch script within about a second (bash.scala, `terminate`).
  - The host calls `os.setsid()` when its lifeline is claimed. Until then
    it stays in the group and dies with it.
  - A group's leader cannot do that, so the launch script in RPC.ML no
    longer replaces itself by Python: `exec` goes, and a one-line comment
    says why bash must stay. Nothing follows the Python line, since a
    script exits with its last command's status. The bash process stays for
    the host's life.
- **A callback after the close fails at once.** Today one that begins
  after the reader task has seen the close waits for ever, and would hold a
  `finally` block until the 30 s are over.
  - `raw_callback` registers its future, for each of its two phases,
    through one helper inside the write lock. The helper raises
    `ConnectionResetError("peer closed connection")` when the reader task
    has ended.
  - This holds on every host. A clean-up that calls Isabelle must expect
    that error, as a callback in progress at the close gets it today.
- **Windows** has neither sessions nor these signals: the host is killed
  with its Isabelle as today, and gets as far with step 1 as time allows.
- **Versions apart.** With a new package under an old RPC.ML, `setsid` is
  refused, the host logs it and is killed as today. An old package under a
  new RPC.ML is killed as today.

What changes for a user of an attached host:

- An Isabelle started again at once runs beside the old host for up to
  30 s. What the old one holds, TAT's lock on a working directory say, is
  released when its request has ended.
- A child process that must outlive this end, or clean up after itself, is
  started in a session of its own (`start_new_session=True`), as AoA's
  Codex driver does, and as TAT's watchdog on the host's machine will be.

## 4. Tests and documents

- test_attached_host.py, without Isabelle: §5's cases, the host started by
  Isabelle's `bash_process` or a stand-in that makes a group of its own,
  and the group killed as `terminate` does. POSIX alone; the present cases
  stay for every platform. Among §5's cases:
  - with no other connection open, the Isabelle ended with a callback
    unread, so that its connection is reset, and a clean-up that writes to
    the dead caller;
  - another process's request on a further listener that outlasts the dead
    Isabelle's own;
  - a request of the dead Isabelle whose `finally` answers another
    connection's request and waits for that peer to close, which it does
    some seconds later;
  - an answered connection that its peer never closes, which does not
    delay the exit;
  - the event loop blocked from before the drop, for longer than the bound;
  - three callbacks in progress when Isabelle ends, all that was sent
    having been read, and a clean-up that waits for them; a `finally` that
    calls back, catches the error and then cleans up. Both are done well
    before the bound.
- The tests shorten the bound by an environment variable of their own, as
  they do the leak guard. The docstring of `test_garbage_after_claim` no
  longer speaks of the task-await form.
- `start` and `listen`: the real port, a port in use, a second address, an
  open connection after `close`, `run_server` with and without `start`.
- `launcher.py`: the four sources of its address, and the error.
- With Isabelle, once, in a console (no build): a procedure whose clean-up
  takes some seconds, the prover ended, and the JVM ended by SIGTERM; its
  mark is there afterwards and no process is left.
- README.md: `RPC_Listen`, and the attached host's end. The comments of
  RPC.ML and rpc.py that say it dies at once. The docstring of
  `IsabelleInterrupt`, and the same sentence in both its places in
  CALLBACK_MECHANISM.md: a later callback fails with
  `ConnectionResetError`, whether or not the reader task has seen the
  close.
- Isabelle_RPC_Host/rpc.pyi, which a type checker reads in place of rpc.py:
  in `Server`, `async def start(self) -> None: ...` and
  `async def listen(self, address: str) -> asyncio.Server: ...`.
- The SKILL isabelle-rpc, "Starting the host": "It dies with this Isabelle
  process" becomes "It ends at most 30 s after this Isabelle process"; the
  rest stays. Read by agents, so written there only once the owner has
  approved the wording.
- Version 0.8.0, released on the owner's order. TAT then requires
  `>=0.8.0`. RPC.ML changes, so every heap above this session is built
  anew at its next use.

## 5. Measured (2026-12-23, Linux, Python of the project's `.venv`)

The host started by Isabelle2026's `bash_process`; a request of the dead
Isabelle that needs 2 s to clean up, where the case names no other, and
then releases a request of another connection; the group killed as
`terminate` does. All on one copy with everything above.

| case | clean-up done | the other request | the host lived on for |
| --- | --- | --- | --- |
| today's script, with `exec` | no | cut off | 0.3 s |
| without `exec` | yes | answered | 5.0 s |
| the lifeline alone dropped | yes | answered | 5.0 s |
| an answered connection still open | yes | answered | 5.0 s |
| garbage on the lifeline | yes | answered | 5.0 s |
| a callback unread, the connection reset | yes | - | 5.0 s |
| the clean-up, 1.5 s, writes to the dead caller | yes | - | 4.8 s |
| a request of 8 s on a further listener | yes | answered | 7.6 s |
| a watchdog that closes 4 s after its answer, then 1 s more of clean-up | yes | answered, its connection left open | 9.1 s |
| three callbacks in progress, no clean-up of its own, the bound set to 10 s | yes | - | 3.0 s |
| a clean-up of 1 s that first calls back, the bound set to 10 s | yes | - | 4.0 s |
| a clean-up of 40 s, the bound set to 5 s | no | cut off | 5.0 s |
| the event loop blocked 40 s in the clean-up, the bound set to 5 s | no | cut off | 5.0 s |
| the event loop blocked for good before the drop, the bound set to 5 s | no | - | 5.0 s |

- 5.0 s is the 3 s before the request is cancelled and its 2 s.
- With the listeners closed at the drop, the two cases with no other
  connection open were cut off, after 0.1 s and 3.1 s, and the request on
  the further listener was never answered.
- A child process the host left running survived without step 2's SIGTERM
  and ended with it. One in a session of its own survives in both, as it
  does today.
- The nine cases of test_attached_host.py pass on the changed copy.
- §1's cases pass: port 0, a second listener on the routed address, its
  `close`, a port in use.
- An answer of 80 kB to a peer that reads late, at a network's segment
  size, was cut at 46 kB by the exit until `drain` waited for asyncio's
  whole buffer (`set_write_buffer_limits(high=0)` on every connection).
- In a real Isabelle2026 (Isa-REPL on HOL, everything above loaded from
  source), a request in progress that needs 4 s to clean up: with the ML
  process killed by SIGKILL the host lived on for 7.8 s, with the JVM ended
  by SIGTERM for 8.1 s. The clean-up was done each time, and no process was
  left.
- On Windows (a dry run of release-conda.yml on GitHub) the package's tests
  pass, `start`, `listen`, a port in use and the watched lifeline among
  them.
- Not tried: macOS.
