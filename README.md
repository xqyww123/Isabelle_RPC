# Isabelle_RPC: Call Python from Isabelle/ML

Isabelle_RPC lets Isabelle/ML call Python functions via RPC. Communication flows Isabelle → Python (with callbacks). For Python → Isabelle, use Isa-REPL instead.

## Quick Start

1. In your theory file:
```isabelle
imports Isabelle_RPC.Remote_Procedure_Calling
```

2. Call Python procedures from ML code. The first call starts a host by itself (see
   Server Configuration).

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
  callback : callback' list,               (* callbacks of this command; [] for none *)
  timeout : Time.time option               (* optional timeout *)
}
```

Examples:

```sml
open MessagePackBinIO.Pack MessagePackBinIO.Unpack

val heartbeat_cmd : (unit, unit) Remote_Procedure_Calling.command = {
  name = "heartbeat",
  arg_schema = packUnit,
  ret_schema = unpackUnit,
  callback = [],
  timeout = SOME (Time.fromSeconds 10)
}

val compute_sum_cmd : (int list, int) Remote_Procedure_Calling.command = {
  name = "compute_sum",              (* Must match @isabelle_remote_procedure("compute_sum") *)
  arg_schema = packList packInt,     (* Send list of integers *)
  ret_schema = unpackInt,            (* Receive integer result *)
  callback = [],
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
- `packTuple4` … `packTuple12` - up to 12-tuple
- `packOption schema` - option/Optional
- `packPairList (s1, s2)` - a map (Python `dict`); its keys must be strings or bytes

### Unpacking (Python → ML)
- `unpackUnit` - unit/None
- `unpackString` - string
- `unpackInt` - integer
- `unpackBool` - boolean
- `unpackReal` - float
- `unpackList schema` - list
- `unpackPair (s1, s2)` - 2-tuple
- `unpackTuple3 (s1, s2, s3)` - 3-tuple
- `unpackTuple4` … `unpackTuple12` - up to 12-tuple
- `unpackOption schema` - option/Optional
- `unpackPairList (s1, s2)` - a map (Python `dict`)

**Schema reference:** `Performant_Isabelle_ML/contrib/mlmsgpack/mlmsgpack.sml` (relocated from Isabelle_RPC; loaded by the Performant_Isabelle_ML base session)

## Server Configuration

Since 0.4.0, **whoever launches the host owns its lifetime**:

- **`RPC_Host` unset (default): per-session ephemeral host.** On first use, Isabelle
  launches a private host on an OS-assigned port as an *attached* child. Nothing to
  configure, nothing to clean up:
  - The host ends after that Isabelle process, whatever ended it (including `kill -9`):
    as soon as the requests in progress are answered, those of the ended Isabelle being
    cancelled after 3 s, and at most 30 s later. On Windows it is killed with its Isabelle.
  - Child processes a procedure started end with the host, unless they were started in a
    session of their own (`start_new_session=True`).
  - A host whose Isabelle never connects ends after 300 s.
- **`RPC_Host` set (e.g. `export RPC_Host=127.0.0.1:9999`): external host, external
  lifecycle.** Isabelle only connects, and errors if nothing is listening — it never
  launches at a configured address. Start the host yourself with the `isabelle-rpc-host`
  console script, `python launcher.py`, or
  `python -c 'import Isabelle_RPC_Host; Isabelle_RPC_Host.fork_and_launch__()' <host:port> <log>`.
  Use this mode whenever several Isabelle processes must share one host.
  - `RPC_Listen`, read by `isabelle-rpc-host` and `launcher.py`, is the address the host
    listens on when Isabelle reaches it at another one:
    `RPC_Listen=0.0.0.0:9999 RPC_Host=127.0.0.1:9999`.
- **A host inside your own program:** `await server.start()` returns once `Server` accepts
  connections and tells the real port in `server.port`; `await server.run_server()` serves
  until cancelled; `await server.listen("host:port")` serves at a further address.
- **Protocol:** MessagePack over TCP.

**Removed in 0.4.0** (behavior change): the fixed `127.0.0.1:27182` default address,
auto-launching at a configured `RPC_Host` address, and the `AUTO_START_RPC_SERVER`
variable (now ignored; exporting `AUTO_START_RPC_SERVER=0` is a harmless no-op).
Workflows that set `RPC_Host` and relied on auto-launch must pre-launch the host
externally. Old wheels (< 0.4.0) lack the `run_attached__` entry point and fail loudly
with an actionable message. Ephemeral host logs land in
`$ISABELLE_HOME_USER/log/RPC_attached_<token>.log`.

## Modules

Calls and callbacks are explained in the SKILL [`isabelle-rpc`](.claude/skills/isabelle-rpc/SKILL.md).

| Module | File | What it is for |
| --- | --- | --- |
| `Remote_Procedure_Calling` (theory) | [`Remote_Procedure_Calling.thy`](Remote_Procedure_Calling.thy) | the theory to import; loads the `Tools/*.ML` modules below, except `Tools/list_theory_hash_app.ML` |
| `Remote_Procedure_Calling` | [`Tools/RPC.ML`](Tools/RPC.ML) | commands, callbacks, connections, and launching the host, in ML |
| `rpc` | [`Isabelle_RPC_Host/rpc.py`](Isabelle_RPC_Host/rpc.py) | the host: server, `Connection`, registration of procedures |
| `launcher` | [`Isabelle_RPC_Host/launcher.py`](Isabelle_RPC_Host/launcher.py), [`launcher.py`](launcher.py) | the command `isabelle-rpc-host`, and the same from the repository root |
| `Context_Callbacks`, `context` | [`Tools/context.ML`](Tools/context.ML), [`Isabelle_RPC_Host/context.py`](Isabelle_RPC_Host/context.py) | enumerate and resolve the entities of a context |
| `Entity_Catalog` | [`Tools/entity_catalog.ML`](Tools/entity_catalog.ML) | encodes the replies of the entity enumeration |
| `Experience` | [`Tools/experience.ML`](Tools/experience.ML) | the attributes `formalization_experience` and `proof_experience`, and the theory data that keeps the experiences they declare |
| `Universal_Key`, `universal_key` | [`Tools/Universal_Key.ML`](Tools/Universal_Key.ML), [`Isabelle_RPC_Host/universal_key.py`](Isabelle_RPC_Host/universal_key.py) | keys that identify entities across sessions |
| `Theory_Hash_Store`, `theory_hash` | [`Tools/theory_hash.ML`](Tools/theory_hash.ML), [`Isabelle_RPC_Host/theory_hash.py`](Isabelle_RPC_Host/theory_hash.py) | record which theory a theory hash belongs to |
| `Config` | [`Tools/config.ML`](Tools/config.ML) | lets Python look up config options (`Config.T`) registered with `Config.register_rpc_option` |
| `Run_Python`, `run_python` | [`Tools/run_python.ML`](Tools/run_python.ML), [`Isabelle_RPC_Host/run_python.py`](Isabelle_RPC_Host/run_python.py) | run Python source from ML |
| `Isabelle_Log` | [`Tools/tracing.ML`](Tools/tracing.ML) | prints Python's messages in Isabelle's output |
| `Dialogue`, `dialogue` | [`Tools/dialogue.ML`](Tools/dialogue.ML), [`Isabelle_RPC_Host/dialogue.py`](Isabelle_RPC_Host/dialogue.py) | ask the user a question in Isabelle's output |
| `Frontend_Identity` | [`src/scala/frontend_identity.scala`](src/scala/frontend_identity.scala) | tells which frontend is attached to Isabelle/ML |
| `PIDE_Loader` | [`Tools/pide_loader.ML`](Tools/pide_loader.ML), [`src/scala/pide_loader.scala`](src/scala/pide_loader.scala) | loads theories through the PIDE document and looks them up by name; inside an `isabelle REPL` process `Build.get_theory` sees only heap theories, `PIDE_Loader.get_theory` also sees the theories loaded through it |
| `RPC_Pretty` | [`Tools/pretty.ML`](Tools/pretty.ML) | prints and serializes terms, types and theorems |
| `Inner_Syntax_Error` | [`Tools/inner_syntax_error.ML`](Tools/inner_syntax_error.ML) | marks the failing spot in an inner-syntax parse error |
| `UUID` | [`Tools/UUID.ML`](Tools/UUID.ML) | random 16-byte identifiers |
| `position` | [`Isabelle_RPC_Host/position.py`](Isabelle_RPC_Host/position.py) | converts between Isabelle symbol offsets and line/column |
| `unicode` | [`Isabelle_RPC_Host/unicode.py`](Isabelle_RPC_Host/unicode.py) | converts between Isabelle's ASCII notation and Unicode |
| `tokens` | [`Isabelle_RPC_Host/tokens.py`](Isabelle_RPC_Host/tokens.py) | finds the occurrences of a symbol on a source line |
| `paths` | [`Isabelle_RPC_Host/paths.py`](Isabelle_RPC_Host/paths.py) | Isabelle settings paths in the platform's form, and the directory of the semantic databases |
| `List_Theory_Hash_App` | [`List_Theory_Hash_App.thy`](List_Theory_Hash_App.thy), [`Tools/list_theory_hash_app.ML`](Tools/list_theory_hash_app.ML), [`list_theory_hash.py`](list_theory_hash.py) | prints the hashes of a theory and all its ancestors, through Isa-REPL |

## Relationship with Other Projects

- **Isa-REPL:** Python → Isabelle (opposite direction from RPC)
