# Registry: the built-in procedures and callbacks

Two vocabularies, opposite directions:

- **Procedure** — lives in Python, called by ML via `call_command`.
- **Callback** — lives in ML, called by Python via `await connection.callback("name", arg)`.

## Python procedures (ML calls these)

| Name | Arg → Ret |
| --- | --- |
| `run_python` | `string → string option`. Unsandboxed `exec` in the host process. The source may use `await` and `return`; `connection` is the only injected name. In ML: `Run_Python.run source`, or `Run_Python.run_with callbacks source` if the source needs per-command callbacks. |
| `position.offset_to_line_column` | `(file, symbol_offset) → (line, column)` |
| `position.line_column_to_offset` | `(file, line, column) → symbol_offset` |
| `generate_uuids` | `int → bytes list`: that many random 16-byte identifiers. In ML: `UUID.generate n`. |
| `Theory_Hash.store` | `(bytes, string) list → unit`: records theory hashes with their long names, so that a hash can be named without this Isabelle process. In ML: `Theory_Hash_Store.store_theory_hash thy`, for a theory and all its ancestors. |

The host's own procedures (`heartbeat`, `rpc_host_identity`, `attached_lifeline`, and `load_pymodule` behind
`Remote_Procedure_Calling.load`) and the demonstration `call_heartbeat_callback` are left out.

In the two `position` procedures everything counts from 1: `symbol_offset` in Isabelle symbols
from the start of the file, `column` in characters of the source, where `\<forall>` counts as 9
characters (and as one symbol).

## Global ML callbacks (always available)

The demonstration callback `isabelle_heartbeat` is left out.

| Name | Arg → Ret |
| --- | --- |
| `log` | `(int, string) → unit`. Level `0=TRACING 1=WARNING 2=WRITELN`. |
| `dialogue` | `(string, string list) → string option`. |
| `position.symbol_explode` | `string → string list`: the text split into Isabelle symbols. |
| `Theory_Hash.theory_name_of` | `bytes → string option`. The long name of the theory with this 16-byte hash; `None` if not hashed in this Isabelle process. In Python: `Isabelle_RPC_Host.theory_hash.theory_name_of(connection, h)`. |
| `Theory_Hash.process_serial_of` | `bytes → (string * int) option`. The `(Theory_Hash.process_id (), theory serial)` behind a theory hash. |

## Per-command ML callbacks (you must pass them in `callback = [...]`)

Constructed by `make_*_callback` functions, each returning a `callback'` to put in the list as
it is. None of them self-register. Every constructor takes a `context_unpacker` as its last
argument (below); `ctxt` is what it reads. The signatures are in `CONTEXT_CALLBACKS`,
`UNIVERSAL_KEY` and `CONFIG`.

| Name | Constructor | Python function, or the argument → result of `connection.callback(name, …)` |
| --- | --- | --- |
| `Config.lookup` | `Config.make_config_lookup_callback` | `connection.config_lookup(name, ctxt)` |
| `universal_key_of` | `Universal_Key.make_universal_key_callback[']` | `universal_key_of`, `universal_key_and_name_of` (below) |
| `key_of_theorems` | `Universal_Key.make_key_of_theorems_callback'` | `key_of_theorems` (below) |
| `Context.constants` / `.theorems` / `.types` / `.classes` / `.locales` / `.methods` / `.theorem_collection` / `.introduction_rules` / `.elimination_rules` / `.induction_rules` / `.case_split_rules` | `Context_Callbacks.make_constants_callback` etc. | `entities_of` (below) |
| `Context.entries_of_names` | `Context_Callbacks.make_entries_of_names_callback` | `(ctxt, [(kind, name)])` → for each item `(key, name, pos, is_local)`, or `None` if the name does not resolve or an error occurs. `name` is the full name; for a theorem or rule, with its index when the fact has several theorems. `IsabellePosition.from_def_pos(pos)` reads `pos`; it gives `None` for an unknown position. |
| `Context.the_theory_long_name` | `Context_Callbacks.make_theory_long_name_callback` | `ctxt → str` |
| `Context.theory_long_name_and_path` | `Context_Callbacks.make_theory_long_name_and_path_callback` | `(ctxt, theory_name) → (long_name, path)` |
| `Context.loaded_theory_hashes` | `Context_Callbacks.make_loaded_theory_hashes_callback` | `ctxt → list[bytes]`: the hashes of the context's theory and all its ancestors |
| `Experience.constituents` | `Context_Callbacks.make_experience_constituents_callback` | `(ctxt, patterns) → ([(theory_long_name, theory_hash)], messages)`: the theories that define the constants, types and classes of the term patterns, without those that another of them imports. One message for each unreadable pattern; with any message the list is empty. |
| `Context.experiences` | `Context_Callbacks.make_experiences_callback` | `(ctxt, (query_patterns, [(key, patterns)])) → [(key, hit_rate)]`, only those with a positive rate; a key declared in the context is scored by its terms there |
| `Experience.declared_digest` | `Context_Callbacks.make_declared_digest_callback` | `(ctxt, category) → bytes`: 16 bytes over the keys of the context's declared experiences of `category` (`"proof"` or `"formalization"`); empty if none |
| `Experience.declared_keys` | `Context_Callbacks.make_declared_keys_callback` | `(ctxt, category) → (digest, [key])`: that digest and the keys, ascending |
| `Experience.declared_records` | `Context_Callbacks.make_declared_records_callback` | `(ctxt, [key]) → [(key, name, when_to_use, experience, patterns, (theory_long_name, theory_hash))]` for the keys declared in the context, texts as declared. Stores the hashes of those theories and their ancestors first (`Theory_Hash.store`). |

### `context_unpacker`

`type context_unpacker = Context.generic MessagePackBinIO.Unpack.unpacker`

- `Context_Callbacks.static_context_unpacker context` — reads `None`, yields that fixed context.
- The AoA agent supplies an unpacker that reads a state id and yields the context of that proof
  state, or the initial context for `None`.

## `Config.lookup`

It reads config options (`Config.T`) that ML registered for it, not system options:

```sml
val _ = Config.register_rpc_option "Semantic_Embedding.embedding_model"
          (Config.string_value embedding_model)   (* ML; also bool_value, int_value, real_value *)
```

```python
model = await connection.config_lookup("Semantic_Embedding.embedding_model")
```

An unregistered name surfaces as `IsabelleError`.

## Enumerating entities

```python
from Isabelle_RPC_Host import EntityKind
from Isabelle_RPC_Host.context import entities_of

entries, warnings = await entities_of(connection, [EntityKind.CONSTANT], name_contains=["gcd"])
# entries: list of (key, full_name, is_local)
```

The docstrings in `Isabelle_RPC_Host/context.py` explain the filters. The command must carry the
callback of every kind asked for; `Semantic_Store.make_entity_callbacks`
([`semantic_store.ML`](https://github.com/xqyww123/Isabelle_Semantic_Embedding/blob/master/Tools/semantic_store.ML))
builds all eleven.

- **Build the callbacks once per `call_command`.** Each keeps a numbering of the entries it has
  sent, meant for one call.
- **Read `warnings`.** An unreadable pattern or `target_type` is dropped with a warning, and the
  entries are then not filtered by it.
- When a query asks for `THEOREM` **and** a rule kind, an entity returned as a rule is not
  returned as a `THEOREM` too.

## Universal keys

A universal key is `bytes` that identify an Isabelle entity **across sessions**. In ML
`Universal_Key.key_of NONE context (Universal_Key.Constant name)` makes one, and
`Universal_Key.pack_universal_key` / `unpack_universal_key` are its schemas. In Python
`destruct_key(key)` gives its theory, kind and name. The layout is in the header of
`Tools/Universal_Key.ML`.

- Every `kind` on the wire is an `EntityKind` value. ML rejects `EXPERIENCE` as a kind but makes
  the keys of declared experiences (`Experience.declared_keys`). Of the callbacks only
  `universal_key_of` takes `THEORY`.
- **A theorem or rule key's 16-byte prefix is NOT a theory hash**: do not pass it to
  `Theory_Hash.theory_name_of`. It combines the hashes of the theories that define the
  constants, types and classes of the proposition.
- `universal_key_of`, `universal_key_and_name_of` and `key_of_theorems`
  (`Isabelle_RPC_Host.universal_key`) raise `UndefinedEntity` when the name is undefined; other ML
  errors surface as `IsabelleError`.
