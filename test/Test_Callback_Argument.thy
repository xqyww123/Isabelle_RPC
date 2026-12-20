(*
  A callback whose argument read fails -- its arg_schema raises, or the bytes
  are not what the schema expects -- must end the hosting command with that
  error.  Nothing has advanced the input stream, so the message is still
  pending there.  Were mk_callback to answer Python and return instead of
  re-raising, the dispatch loop would read the pending message as a request:
  for the integer argument the command would die of "Invalid response,
  protocol error", with every later callback on the connection misparsed;
  for the string argument the loop would answer "Unknown callback" and the
  command would end with Python's traceback as the remote error, which quotes
  the same reader text.  Hence the check below matches the ERROR constructor.
  The next call must get a fresh connection.
*)
theory Test_Callback_Argument
  imports Isabelle_RPC.Remote_Procedure_Calling
begin

ML \<open>
local
open MessagePackBinIO.Pack MessagePackBinIO.Unpack Remote_Procedure_Calling

fun assert msg b = if b then () else error ("Test_Callback_Argument: " ^ msg)

(* The argument reader itself rejects odd numbers. *)
val half_of_even : callback' = mk_callback {
  name = "half_of_even",
  on_interrupt = Reraise,
  arg_schema = (fn ins =>
    let val (n, ins') = unpackInt ins
     in if n mod 2 = 0 then (n, ins') else error ("not even: " ^ Int.toString n) end),
  ret_schema = packInt,
  function = (fn n => n div 2),
  timeout = NONE
}

fun call arg =
  Run_Python.run_with [half_of_even]
    ("return await connection.callback('half_of_even', " ^ arg ^ ")")

fun ends_with_error text arg =
  (case Exn.capture_body (fn () => call arg) of
      Exn.Exn (ERROR msg) =>
        assert ("the command ends with the reader's error, not " ^ quote msg)
          (String.isSubstring text msg)
    | Exn.Exn exn => error ("Test_Callback_Argument: not the reader's error: " ^ Runtime.exn_message exn)
    | Exn.Res _ => error "Test_Callback_Argument: the command returned")

(*The observer surrounds the function, not argument decoding. A handler may
  forward a callback without entering itself again.*)
val events = Unsynchronized.ref ([] : (string * string) list)
fun observe scope name =
  let
    fun record status = events := (scope ^ name, status) :: !events
    val _ = record "start"
  in fn NONE => record "ok"
      | SOME (ERROR msg) => record msg
      | SOME exn => record (if Exn.is_interrupt exn then "interrupt" else "unexpected")
  end

fun unit_callback name policy f = mk_callback {
  name = name, on_interrupt = policy, arg_schema = unpackUnit,
  ret_schema = packUnit, function = f, timeout = NONE
}

val callbacks = [half_of_even,
  unit_callback "fail" Reraise (fn () => error "failure"),
  unit_callback "swallow" Swallow Isabelle_Thread.raise_interrupt,
  unit_callback "reraise" Reraise Isabelle_Thread.raise_interrupt]

fun routed () = Run_Python.run_with callbacks (cat_lines [
  "from Isabelle_RPC_Host import IsabelleError, IsabelleInterrupt",
  "seen = []",
  "async def handler(name, arg):",
  "    seen.append(name)",
  "    return await connection.raw_callback(name, arg)",
  "connection.callback_handler = handler",
  "for name, expected in [('fail', IsabelleError), ('swallow', IsabelleInterrupt)]:",
  "    try:",
  "        await connection.callback(name, None)",
  "    except IsabelleError as e:",
  "        if type(e) is expected: continue",
  "    raise AssertionError(name)",
  "await connection.raw_callback('isabelle_heartbeat', None)",
  "return await connection.callback('half_of_even', 10), seen"])

fun check_observation () =
  let
    val _ = observe_callbacks (observe "outer:") (fn () =>
      let
        val _ = ends_with_error "not even: 3" "3"
        val _ = assert "handler forwards once; raw bypasses it"
          (observe_callbacks (observe "inner:") routed = SOME "(5, ['fail', 'swallow', 'half_of_even'])")
        val _ = assert "handler cleared after request"
          (Run_Python.run "return connection.callback_handler is None" = SOME "True")
        val res = Exn.capture_body (fn () => observe_callbacks (observe "inner:") (fn () =>
          Run_Python.run_with callbacks "await connection.callback('reraise', None)"))
        val _ = assert "interrupt propagated" (Exn.is_interrupt_proper_exn res)
      in assert "connection recovered" (call "12" = SOME "6") end)
    val _ = assert "unobserved callback" (call "14" = SOME "7")
    fun pair (name, outcome) = [(name, "start"), (name, outcome)]
  in assert "only function invocations are observed, once, by the innermost observer"
    (rev (!events) = maps pair [("inner:fail", "failure"), ("inner:swallow", "interrupt"),
      ("inner:isabelle_heartbeat", "ok"), ("inner:half_of_even", "ok"),
      ("inner:reraise", "interrupt"), ("outer:half_of_even", "ok")]) end
in
val _ = assert "a well-formed argument is answered" (call "4" = SOME "2")
val _ = ends_with_error "not even: 3" "3"
val _ = assert "the next call gets a fresh connection" (call "6" = SOME "3")
val _ = ends_with_error "Failed to unpack callback argument" "'three'"
val _ = assert "the next call gets a fresh connection" (call "8" = SOME "4")
val _ = check_observation ()
end
\<close>

end
