---
name: isabelle-rpc
description: How to use Isabelle_RPC — call async Python procedures from Isabelle/ML over MessagePack/TCP, and call back into ML from Python. Covers the command/callback API, procedure registration, starting the host, errors and timeouts, and the built-in procedures and callbacks (config lookup, entity enumeration, universal keys).
---

# Isabelle_RPC: call Python from Isabelle/ML

Isabelle/ML calls Python procedures; Python may call back into ML *during* a call.
For the opposite direction (Python drives Isabelle) use **Isa-REPL** instead.

> **The Python side is fully `async`.** Every procedure is an `async def`; every
> `connection.*` call must be `await`ed. A plain `def` procedure will not work.

## Session setup

```isabelle
theory My_Theory
  imports Isabelle_RPC.Remote_Procedure_Calling
begin
```

In the `ROOT`, `Isabelle_RPC` is the parent session or is listed under `sessions`.

## Starting the host

- **`RPC_Host` unset (default)**: on the first `call_command`, ML launches a private
  **ephemeral host**. It ends at most 30 s after this Isabelle process; a new Isabelle
  process always gets a new host running the current code.
- **`RPC_Host` set** (e.g. `export RPC_Host=127.0.0.1:9999`): ML just connects, and
  **errors if nothing is listening**. Launch the host yourself, with `host:port` and a log
  path as arguments: `isabelle-rpc-host` or `python launcher.py` in the repository root
  (both stay in the foreground), or
  `python -c 'import Isabelle_RPC_Host; Isabelle_RPC_Host.fork_and_launch__()'` (detaches).
  Use it when the operator must own the lifetime (batch builds, slurm), or when several
  Isabelle processes must share one host.

`ISABELLE_RPC_PYTHON` names the interpreter that runs the ephemeral host; unset, it is the
`python3` (else `python`) that Isabelle's bash finds. On Windows it must be a native
interpreter.

Ephemeral host logs land in `$ISABELLE_HOME_USER/log/RPC_attached_<token>.log`
(the token starts with the launching ML process's pid).

## Writing a procedure (Python)

```python
from Isabelle_RPC_Host import isabelle_remote_procedure, Connection

@isabelle_remote_procedure("compute_sum")        # the name ML calls
async def compute_sum(arg, connection: Connection) -> int:
    await connection.writeln(f"summing {len(arg)} ints")   # prints in Isabelle's output
    return sum(arg)
```

`arg` is the unpacked MessagePack payload; the return value is packed back to ML.

## Calling it (Isabelle/ML)

```sml
open MessagePackBinIO.Pack MessagePackBinIO.Unpack

val compute_sum_cmd : (int list, int) Remote_Procedure_Calling.command = {
  name       = "compute_sum",
  arg_schema = packList packInt,          (* ML -> Python *)
  ret_schema = unpackInt,                 (* Python -> ML *)
  callback   = [],
  timeout    = SOME (Time.fromSeconds 30) (* see Errors and timeouts; NONE = wait forever *)
}

val n = Remote_Procedure_Calling.call_command compute_sum_cmd [1,2,3,4]   (* = 10 *)
```

For an explicit connection: `get_connection ()` → `call_command' cmd conn arg` →
`release_connection conn`. After an exception call `close_connection conn` instead: what is
left unread on the connection would disturb the next call.

## Making the procedure reachable

The host only knows procedures whose module has been imported.
`Remote_Procedure_Calling.load ["Isabelle_Semantic_Embedding"]` tells the running host
to `import` that package, which registers its `@isabelle_remote_procedure` functions.
Raises on import failure.

Every host also imports, when it starts, the modules listed one per line in
`$ISABELLE_HOME_USER/etc/rpc_components` (optional; a line starting with `#` is a comment). A line that fails
to import stops the host from starting.

Edited a `.py` procedure? Restart the **host** (an ephemeral one: restart Isabelle) — `load`
does nothing for an already-imported module.

## Callbacks: Python → ML, mid-call

```sml
val my_callback : (string, int) Remote_Procedure_Calling.callback = {
  name       = "my_callback",
  on_interrupt = Remote_Procedure_Calling.Reraise,  (* an interrupt ends the call; Tools/RPC.ML says when Swallow is sound *)
  arg_schema = unpackString,   (* Python -> ML *)
  ret_schema = packInt,        (* ML -> Python *)
  function   = String.size,
  timeout    = NONE   (* never applied *)
}
```

**The schema fields are inverted between the two records**: `arg_schema` is a packer in a
command and an unpacker in a callback; `ret_schema` is the reverse.

Two registration scopes:

```sml
(* Global — visible to every command once this line has run, in whatever theory;
   a later callback of the same name silently replaces it *)
val _ = Theory.setup (Context.theory_map
          (Remote_Procedure_Calling.register_global_callback my_callback))

(* Per-command (the code calls it local) — only during calls of this command;
   shadows a global of the same name *)
val my_cmd = { name = "my_rpc", arg_schema = packUnit, ret_schema = unpackString,
               callback = [Remote_Procedure_Calling.mk_callback my_callback],
               timeout = SOME (Time.fromSeconds 10) }
```

A command's `callback` list holds `callback'` values. `mk_callback` makes one from a
`callback` record; the built-in `make_*_callback` constructors return one already, to put in
the list as it is. `register_global_callback'` registers a `callback'` for every command.

```python
@isabelle_remote_procedure("my_rpc")
async def my_rpc(arg, connection: Connection):
    n = await connection.callback("my_callback", "hello")   # n = 5
    return f"callback returned {n}"
```

Several callbacks may be awaited at once; ML runs them one after another.

To wrap the callbacks of a request in Python, set `connection.callback_handler` to an async
function of `(name, arg)`; it forwards with `await connection.raw_callback(name, arg)`. The
host clears it at the end of the request. In ML,
`Remote_Procedure_Calling.observe_callbacks start body` runs `body ()`; for each callback made
by `mk_callback`, `start name` is called when its function begins and returns the function then
called with `NONE`, or `SOME exn` on failure. Details: README, "Using Callbacks".

### `Connection` helpers

| Method | Backing ML callback |
| --- | --- |
| `await connection.writeln/warning/tracing(msg)` | `log` (global) |
| `await connection.callback(name, arg)` | any registered callback |
| `await connection.dialogue(question, options) -> str \| None` | `dialogue` (global) — blocks until the user clicks an option. `None`: nobody could answer, and the question was not shown. Only Isabelle/jEdit counts as able to answer, unless the system option `isabelle_rpc_dialogue` is `present` (always ask) or `absent` (never ask) |
| `await connection.config_lookup(name, ctxt=None)` | `Config.lookup` — **per-command only**: fails unless the command's `callback` list contains it |
| `Connection.current()` | the current task's connection, or `None` |

`connection.server.logger` writes to the host log file, not to Isabelle.

## MessagePack schemas

Packers (ML → Python) and unpackers (Python → ML) mirror each other:

`packUnit` `packBool` `packInt` `packReal` `packString` `packBytes` `packList s`
`packOption s` `packPair (s1,s2)` `packPairList (s1,s2)` `packTuple3` … **`packTuple12`**
`packVector` `packArray` `packWord64`
— and the `unpack*` counterparts, likewise up to `unpackTuple12`.

- `packString` ↔ Python `str`; `packBytes` ↔ Python `bytes` (msgpack *bin*).
- `packPairList` ↔ a Python `dict`. From ML its keys must be strings or bytes: with any other
  key Python never answers the call. For a list of pairs use `packList (packPair (s1,s2))`.
- Full list: [`mlmsgpack.sml`](https://github.com/xqyww123/Performant_Isabelle_ML/blob/main/contrib/mlmsgpack/mlmsgpack.sml).

## Errors and timeouts

| ML | meaning |
| --- | --- |
| `Remote_Calling_Failure of {func_name, message}` | Python raised (`message` is the traceback), the host has no such procedure, or Python's reply does not fit `ret_schema` |
| `Timeout.TIMEOUT` | the command's `timeout` elapsed while waiting for Python's next message, be it the result or a callback |

When `call_command` ends by an exception (a timeout, an interrupt), it closes the connection;
a procedure still running gets 3 seconds to finish, then its task is cancelled.

Python sees ML errors as `IsabelleError(errors: list[str], obj)` — except an interrupt of a
callback, which arrives as its subclass `IsabelleInterrupt` and so is also caught by every
`except IsabelleError`; put `except IsabelleInterrupt: raise` above a handler that must not
treat a cancellation as a failure.

A callback name that ML does not know raises `IsabelleError(["Unknown callback: <name>"])`.
An exception raised by a callback's `function` raises `IsabelleError` in Python, and the call
goes on. One raised by its `arg_schema` is answered the same way, but then ends the command.

## Where to look next

`references/registry.md` lists the built-in procedures and callbacks with their wire
shapes. Read it before you pass a built-in callback to a command, enumerate the entities of
a context, look up a config option from Python, or read or send a universal key.

Real call sites to imitate:
[`proof_store_AoA.ML`](https://github.com/xqyww123/Isa-Mini/blob/main/Agent/proof_store_AoA.ML) (ML side) with
[`proof_store.py`](https://github.com/xqyww123/Isa-Mini/blob/main/IsaMini/proof_store.py) (Python side);
[`agent_server.ML`](https://github.com/xqyww123/Isa-Mini/blob/main/Agent/agent_server.ML) (a command with callbacks).
