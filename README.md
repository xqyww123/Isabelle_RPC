# Isabelle_RPC: Call Python from Isabelle/ML

Isabelle_RPC lets Isabelle/ML call Python functions via RPC. Communication flows Isabelle → Python (with callbacks). For Python → Isabelle, use Isa-REPL instead.

## Quick Start

1. Start the Python RPC server:
```bash
python Isabelle_RPC/launcher.py
```

2. In your theory file:
```isabelle
imports Remote_Procedure_Calling
```

3. Call Python procedures from ML code

## Writing RPC Procedures (Python Side)

### Basic Pattern

Register Python functions that Isabelle can call:

```python
from Isabelle_RPC_Host import isabelle_remote_procedure, Connection

@isabelle_remote_procedure("my_function") # the registered procedure name
async def my_function(arg, connection: Connection):
    # arg: data sent from Isabelle
    # connection: can be used for callbacks or logging
    result = ... # Your process
    return result  # returned to Isabelle
```

### Examples

```python
@isabelle_remote_procedure("heartbeat")
async def _heartbeat_(arg, connection: Connection) -> None:
    connection.server.logger.info(f"Heartbeat from {connection.client_addr}")
    return None

@isabelle_remote_procedure("compute_sum")
async def _compute_sum(arg, connection: Connection) -> int:
    # arg is a list of integers from ML
    return sum(arg)
```

## Calling RPC Procedures (Isabelle/ML Side)

### Define a Command

Create a typed command specification with MessagePack schemas:

```sml
type ('a,'b) command = {
  name : string,                           (* registered procedure name *)
  arg_schema : 'a MessagePackBinIO.Pack.packer,     (* argument schema *)
  ret_schema : 'b MessagePackBinIO.Unpack.unpacker, (* return-value schema *)
  callback : (connection -> unit) option,  (* optional callback during call *)
  timeout : Time.time option               (* optional timeout *)
}
```

Examples:

```sml
open MessagePackBinIO.Pack MessagePackBinIO.Unpack

val heartbeat_cmd = {
  name = "heartbeat",
  arg_schema = packUnit,
  ret_schema = unpackUnit,
  callback = NONE,
  timeout = SOME (Time.fromSeconds 10)
}

val compute_sum_cmd = {
  name = "compute_sum",              (* Must match @isabelle_remote_procedure("compute_sum") *)
  arg_schema = packList packInt,     (* Send list of integers *)
  ret_schema = unpackInt,            (* Receive integer result *)
  callback = NONE,
  timeout = SOME (Time.fromSeconds 30)
}
```

### Call the Command

```sml
(* Using connection pool *)
val result = Remote_Procedure_Calling.call_command compute_sum_cmd [1, 2, 3, 4]

(* With explicit connection *)
val conn = Remote_Procedure_Calling.get_connection ()
val result = Remote_Procedure_Calling.call_command' compute_sum_cmd conn [1, 2, 3, 4]
val _ = Remote_Procedure_Calling.release_connection conn
```

## Using Callbacks

Callbacks allow Python to call back into Isabelle during RPC execution. This enables bidirectional communication within a single RPC call.

### Defining Callbacks (Isabelle/ML Side)

Define callbacks that Python can invoke:

```sml
open MessagePackBinIO.Pack MessagePackBinIO.Unpack

val my_callback : (string, int) Remote_Procedure_Calling.callback = {
  name = "my_callback",           (* callback identifier *)
  on_interrupt = Remote_Procedure_Calling.Reraise,  (* an interrupt unwinds the call *)
  arg_schema = unpackString,      (* Python → ML schema *)
  ret_schema = packInt,           (* ML → Python schema *)
  function = (fn msg => String.size msg),  (* callback logic *)
  timeout = NONE
}

(* Either register globally using Remote_Procedure_Calling.register_global_callback *)
val _ = Theory.setup (Context.theory_map
  (Remote_Procedure_Calling.register_global_callback my_callback))

(* Or pass as local callback in command definition *)
val my_cmd : (unit, string) Remote_Procedure_Calling.command = {
  name = "my_rpc",
  arg_schema = packUnit,
  ret_schema = unpackString,
  callback = [Remote_Procedure_Calling.mk_callback my_callback],  (* local *)
  timeout = SOME (Time.fromSeconds 10)
}
```

### Calling Callbacks (Python Side)

Invoke Isabelle callbacks from Python RPC procedures:

```python
@isabelle_remote_procedure("my_rpc")
async def my_rpc(arg, connection: Connection):
    # Call back to Isabelle's "my_callback"
    result = await connection.callback("my_callback", "hello")
    # result = 5 (length of "hello")
    return f"Callback returned: {result}"
```

To wrap callbacks during a request, set `connection.callback_handler` to an async function of
`(name, arg)`. Forward with `await connection.raw_callback(name, arg)` to use the same two-phase
exchange without re-entering the handler. Wrap that call in `asyncio.shield` if the handler may be
cancelled: an exchange cut off between its two phases leaves Isabelle waiting for the argument, and
the connection out of step. Set the handler to `None` to stop routing through it.
The server clears it at the end of the request, before reusing the connection.

On the ML side, `Remote_Procedure_Calling.observe_callbacks start body` runs `body ()` with a
thread-local observer. For each local or global callback made by `mk_callback`, `start name`
returns a function called with `NONE` on success or `SOME exn` on failure, including interrupts.
Neither observer function may raise. Only the callback function is observed, not decoding or
encoding. A nested observer temporarily replaces the outer one.

## Common MessagePack Schemas

### Packing (ML → Python)
- `packUnit` - unit/None
- `packString` - string
- `packInt` - integer
- `packBool` - boolean
- `packReal` - float
- `packList schema` - list
- `packPair (s1, s2)` - 2-tuple
- `packTuple3 (s1, s2, s3)` - 3-tuple
- `packTuple3`, `packTuple4`, `packTuple5` - up to 8-tuple
- `packOption schema` - option/Optional
- `packPairList (s1, s2)` - list of pairs (dict items)

### Unpacking (Python → ML)
- `unpackUnit` - unit/None
- `unpackString` - string
- `unpackInt` - integer
- `unpackBool` - boolean
- `unpackReal` - float
- `unpackList schema` - list
- `unpackPair (s1, s2)` - 2-tuple
- `unpackTuple3 (s1, s2, s3)` - 3-tuple
- `unpackTuple4`, `unpackTuple5` - up to 6-tuple
- `unpackOption schema` - option/Optional
- `unpackPairList (s1, s2)` - list of pairs (dict items)

**Schema reference:** `Performant_Isabelle_ML/contrib/mlmsgpack/mlmsgpack.sml` (relocated from Isabelle_RPC; loaded by the Performant_Isabelle_ML base session)

## Server Configuration

Since 0.4.0, **whoever launches the host owns its lifetime**:

- **`RPC_Host` unset (default): per-session ephemeral host.** On first use, Isabelle
  launches a private host on an OS-assigned port as an *attached* child. It dies with
  that Isabelle process on every exit path (including `kill -9`), guarded by a TCP
  lifeline and a 300 s startup leak guard. Nothing to configure, nothing to clean up.
- **`RPC_Host` set (e.g. `export RPC_Host=127.0.0.1:9999`): external host, external
  lifecycle.** Isabelle only connects, and errors if nothing is listening — it never
  launches at a configured address. Start the host yourself with the `isabelle-rpc-host`
  console script, `python launcher.py`, or
  `python -c 'import Isabelle_RPC_Host; Isabelle_RPC_Host.fork_and_launch__()' <host:port> <log>`.
  Use this mode whenever several Isabelle processes must share one host.
- **Protocol:** MessagePack over TCP.

**Removed in 0.4.0** (behavior change): the fixed `127.0.0.1:27182` default address,
auto-launching at a configured `RPC_Host` address, and the `AUTO_START_RPC_SERVER`
variable (now ignored; exporting `AUTO_START_RPC_SERVER=0` is a harmless no-op).
Workflows that set `RPC_Host` and relied on auto-launch must pre-launch the host
externally. Old wheels (< 0.4.0) lack the `run_attached__` entry point and fail loudly
with an actionable message. Ephemeral host logs land in
`$ISABELLE_HOME_USER/log/RPC_attached_<token>.log`.

## Key Files Reference

**Entry points:**
- `Remote_Procedure_Calling.thy` - Main theory file
- `launcher.py` - Server startup script

**Python server:**
- `Isabelle_RPC_Host/__init__.py` - Server implementation and procedure registration

**ML client:**
- `Tools/RPC.ML` - Client implementation (signature `REMOTE_PROCEDURE_CALLING`)

## Relationship with Other Projects

- **Isa-REPL:** Python → Isabelle (opposite direction from RPC)
