(*
  Context entity enumeration callbacks.

  Each callback generator takes a `context_unpacker` — a msgpack unpacker that
  reads context-identifying data from the callback argument stream and returns
  a Context.generic.  Static callers supply `static_context_unpacker ctx` which
  reads msgpack nil and returns the fixed context; the agent supplies an unpacker
  that reads a state-id string and resolves the current proof state.

  Each callback's wire argument is a pair  (ctxt_data, payload)  where
  ctxt_data is consumed by the unpacker and payload is:
    (target_theory: string option, the_theory_only: bool, exclude: string list,
     term_patterns: string list, type_patterns: string list,
     theories_include: string list, name_contains: string list, limit: int,
     target_type: string, synced_length: int)

  - target_theory: if SOME, resolve that long theory name and enumerate entities
    from its context; if NONE, use the unpacked context.
  - the_theory_only: if true, return only entities defined in the target theory
    itself; otherwise all entities from the target theory and its ancestors.
    The exclude list is ignored in this case.
  - exclude: long theory names (e.g. "HOL.List") whose entities to exclude.
  - term_patterns: Isabelle term pattern strings. Empty = no restriction.
    All patterns must match (conjunction). Uses higher-order pattern matching
    via matches_subterm on entity propositions. Only applicable to thm-like entities.
  - type_patterns: Isabelle type pattern strings. Empty = no restriction.
    All patterns must match (conjunction). Uses Sign.typ_instance on subtypes.
    Applicable to thm-like entities (types in proposition) and constants (constant type).
  - theories_include: case-insensitive substrings matched against each entity's
    fully-qualified theory name (any match keeps it, i.e. disjunction; short
    fragments and full names both work). Empty = no restriction. A substring
    matching no loaded theory yields a warning.
  - name_contains: case-insensitive substrings. Empty = no restriction.
    All substrings must match (conjunction).
  - limit: maximum number of results. <0 means no limit.
  - synced_length: the caller's mirror holds the entries [0, synced_length) of
    this callback's catalog (Entity_Catalog).

  Every reply is Entity_Catalog.reply: the indices of the results in the
  catalog, the catalog entries from synced_length on, and the warnings.  No
  position travels in it; positions come from the resolver (entry_of_name).

  An optional filter parameter allows callers to further restrict which entities
  are returned, applied after exclude_set/target_thy/the_theory_only filtering.
  It takes the query context (the target theory's when target_theory is given)
  and is applied to it once per invocation: an entity of a context derived after
  the callback was built must be judged in that context.
*)

signature CONTEXT_CALLBACKS = sig
  (* Definition position on the wire: (file_path, line, symbol_offset).
     file_path is the standardized absolute path, or "" when the position has no usable
     file (none, an undefined variable, an illegal character); line and symbol_offset then
     carry no meaning, except that a command-id position keeps its offset.
     line is the 1-based line number (0 if unknown).
     symbol_offset is the Isabelle symbol offset from file start (0 if unknown). *)
  type def_pos = string * int * int
  (* packs a Position.T as its def_pos; never raises *)
  val pack_pos : Position.T MessagePackBinIO.Pack.packer

  (* Name of a cached theorem entry. `Fixed`: a static fact's name+index
     (stable). `Member_of_Dynamic`: a member of a dynamic collection, carrying
     the collection's full name; its display name is computed live at query time
     as "coll(i)", where i is the member's position in the collection's CURRENT
     content (a stored index would go stale on collection mutation). *)
  datatype entry_name =
      Fixed             of Thm_Name.T
    | Member_of_Dynamic of string

  (* Cached theorem entry: pre-computed at theory-load time, used to skip
     entry_lookup / infra_filter / key_compute at query time.  `theories` are
     the constituent theory long-names of the proposition (post-XOR-refactor
     notion of theory membership), used for theory-scope query filtering. *)
  type cached_thm_entry = {
    uk: Universal_Key.universal_key,
    name: entry_name,
    thm: thm,
    theories: string list
  }

  (* The entry's name as one plain string, with no live index resolution:
     `Fixed` -> its stable "name(i)" form; `Member_of_Dynamic` -> the bare
     collection name.  Its roles are the live name-filter key (the cached KNN
     pass filters on it) and a display fallback -- records are NOT stored
     through it (Semantic_Store.entity_name owns the stored name,
     DYNAMIC_MEMBER_NAMING_PLAN.md §2.2). *)
  val bare_name : entry_name -> string

  (* A msgpack unpacker that produces a Context.generic from the argument stream.
     Static callers read nil; agent callers read a state-id string. *)
  type context_unpacker = Universal_Key.context_unpacker
  val static_context_unpacker : Context.generic -> context_unpacker

  (* Exported utilities for building caches externally *)
  (* THE shared spelling of "fetch the fact space's name-space entry" (NONE if
     absent).  The fact space is derived from the Facts.T PARAMETER -- which
     space a caller passes is its whole scoping decision (e.g. the global
     space rejects proof-local labels with no test written anywhere).  No
     guards live here: accessible_entry_of_fact adds the concealed/hidden
     test, and is_infra_thm already carries it. *)
  val entry_of_fact : Facts.T -> string -> Name_Space.entry option
  (* The resolver: one (kind, name) in a context, resolved by name only -- no
     infra filter, no rule-kind membership test.  pos is the declaration's raw
     Position.T (an entity of a PIDE node carries only a command id there; the
     caller may resolve it, pack_pos flattens it).  A member of a dynamic fact
     has no declaration: Position.none.  NONE when the name does not resolve,
     and for a fixed variable asked as a constant. *)
  val entry_of_name : Context.generic -> Universal_Key.entity_kind * string ->
    {uk: Universal_Key.universal_key, name: string, pos: Position.T, is_local: bool} option
  (* THE accessibility test of every enumeration: the entry is neither
     concealed nor hidden in its space *)
  val is_accessible : Name_Space.T -> string -> Name_Space.entry -> bool
  (* entry_of_fact, NONE also when the fact is not accessible *)
  val accessible_entry_of_fact : Facts.T -> string -> Name_Space.entry option
  val parse_patterns : Context.generic -> string list * string list -> term list * typ list * string list
  val mk_name_filter : string list -> string -> bool
  val mk_thm_scope_filter : Context.generic -> Context.generic -> bool ->
    string list -> string list -> (string list -> bool) * string list
  (* Whether a proposition matches every pattern.  Nothing bounds the number of
     matches: a bound would drop true matches from a search. *)
  val mk_prop_pattern_matcher : Proof.context -> term list -> typ list -> term -> bool

  (* A search pattern as read (PATTERN_PLACEHOLDER_PLAN.md §4.3): a term in which each variable
     of the table is a placeholder, applied to its arguments, with the candidates it may be read
     as; the holes, where a structure was set apart; and each variable lifted over the pattern's
     binders, with the number of its leading bound arguments.  plain_pattern: no placeholder. *)
  type pattern_as_read =
    {term: term, table: (indexname * term list) list, holes: unit Vartab.table, lifted: int Vartab.table}
  val plain_pattern : term -> pattern_as_read
  (* A pattern's term as the full match takes it: beta-normal, eta-contracted, its leading
     abstractions made variables *)
  val prepare_pattern : term -> term
  (* Whether the proposition matches the pattern at some subterm, for some choice of candidates *)
  val matches_subterm_relaxed : Proof.context -> unit Strhashtab.table -> pattern_as_read -> term -> bool
  (* The search at one subterm, given for each placeholder the indices of the candidates left,
     with its number of runs.  fit judges a run that succeeds: the choices noted, as indices of
     placeholders and candidates, its bindings, and whether its term had its lifted variables
     bare; with need_name a run counts only where its term has a name. *)
  val search_runs : unit Strhashtab.table ->
    {fit: {noted: (int * int) list, insts: Envir.tenv, bare: bool} -> bool, need_name: bool} ->
    pattern_as_read -> int list list -> term -> {found: bool, runs: int}
  (* Whether a proposition matches every pattern as read and every type pattern *)
  val mk_pattern_matcher : Proof.context -> pattern_as_read list -> typ list -> term -> bool

  (* The keys of SEARCH_INDEX_PLAN.md §4.3.  A pair is a constant, an argument's position from
     it, and that argument's head.  keys_of_prop: a proposition's, its pairs from the
     coercion-free copy of its beta-normal form; keys_of_pattern: those of a prepared pattern,
     coercions aside. *)
  type key_pair = string * int * string
  type keys = {names: string list, pairs: key_pair list}
  val keys_of_prop : unit Strhashtab.table -> term -> keys
  val keys_of_pattern : unit Strhashtab.table -> term -> keys
  (* The keys of a pattern as read (PATTERN_PLACEHOLDER_PLAN.md §6): of every reading; of each
     candidate of each placeholder; of each combination of candidates of two nested placeholders,
     by the indices of the outer and the inner one.  any_of: NONE where some part asks something;
     otherwise the names of the term and of the candidates, one of which a proposition must hold
     (none: the pattern asks no name and is rejected). *)
  type pattern_keys =
    {every: keys, candidates: keys list list, nested: ((int * int) * keys list) list,
     any_of: string list option}
  val keys_of_pattern_as_read : unit Strhashtab.table -> pattern_as_read -> pattern_keys
  (* Whether the lookup of a pattern's keys proposes a proposition with these keys *)
  val proposes : pattern_keys -> keys -> bool
  (* The name test on a proposition's names: NONE where it fails, otherwise for each placeholder
     the candidates whose names of part 2 all occur *)
  val name_test : pattern_keys -> string list -> int list list option

  (* For a dynamic fact, return its current members in the given context;
     for a static fact or a missing name, NONE.  Generalizes the previous
     named_theorems-only handling to any dynamic fact (e.g. the raw
     add_thms_dynamic collection derivative_eq_intros). *)
  val dynamic_fact_members : Context.generic -> Facts.T -> string -> thm list option

  (* The coercions that the full match looks through and the keys leave out: where F is one, the
     matcher treats F $ X as X.  Fixed when this file is loaded, never updated, so that an index
     and a query read the same set (SEARCH_INDEX_PLAN.md §4.3). *)
  val coercion_ignores : unit Strhashtab.table

  val make_constants_callback : (Context.generic -> string -> bool) option -> context_unpacker -> Remote_Procedure_Calling.callback'
  (* cache_opt: when SOME (entries, facts), uses cached entries for global theorems
     and only runs the full pipeline on facts not in the cached Facts.T; the
     filter judges only the latter (the cached entries were filtered when built). *)
  val make_theorems_callback :
    (Context.generic -> string * thm -> bool) option ->
    (cached_thm_entry list * Facts.T) option ->
    context_unpacker -> Remote_Procedure_Calling.callback'
  val make_types_callback : (Context.generic -> string -> bool) option -> context_unpacker -> Remote_Procedure_Calling.callback'
  val make_classes_callback : (Context.generic -> string -> bool) option -> context_unpacker -> Remote_Procedure_Calling.callback'
  val make_locales_callback : (Context.generic -> string -> bool) option -> context_unpacker -> Remote_Procedure_Calling.callback'
  (* First arg = bundle long-name -> its non-infra member thms (see semantic_store.ML),
     wrapped in Lazy so the (one-off) build is paid only when a patterned bundle query
     actually forces it.  When term/type patterns are supplied, a bundle is kept when
     ANY (>= 1) of its members' props match the pattern; the map is forced ONLY then,
     so empty patterns leave behaviour unchanged and cost nothing. *)
  val make_theorem_collection_callback :
    thm list Strhashtab.table Lazy.lazy -> (Context.generic -> string -> bool) option ->
    context_unpacker -> Remote_Procedure_Calling.callback'
  val make_methods_callback : (Context.generic -> string -> bool) option -> context_unpacker -> Remote_Procedure_Calling.callback'
  val make_theory_long_name_callback : context_unpacker -> Remote_Procedure_Calling.callback'
  (* Context.entries_of_names: entry_of_name of each (kind, name), in order *)
  val make_entries_of_names_callback : context_unpacker -> Remote_Procedure_Calling.callback'
  val make_theory_long_name_and_path_callback : context_unpacker -> Remote_Procedure_Calling.callback'
  (* Experience memory: goal_patterns -> (minimal-antichain constituent theories
     [(theory long name, 16-byte theory hash)], a message for each pattern that
     cannot be read).  With any message the theories are []. *)
  val experience_constituents : Context.generic -> string list ->
        (string * Theory_Hash.hash) list * string list
  val make_experience_constituents_callback : context_unpacker -> Remote_Procedure_Calling.callback'
  (* Experience memory: (query patterns, [(uk, experience patterns)]) ->
     [(uk, hit_rate)] for experiences with a positive relaxed bidirectional
     subterm hit rate.  See experience_hit_rates. *)
  val experience_hit_rates : Context.generic -> string list ->
        (Universal_Key.universal_key * string list) list ->
        (Universal_Key.universal_key * real) list
  val make_experiences_callback : context_unpacker -> Remote_Procedure_Calling.callback'
  (* Experience memory: 16-byte hashes of the current theory + all ancestors
     (loaded theories), for Python-side availability. See loaded_theory_hashes. *)
  val make_loaded_theory_hashes_callback : context_unpacker -> Remote_Procedure_Calling.callback'
  (* Declared experiences (experience.ML; DECLARED_EXPERIENCE_PLAN.md §6.2 in
     Semantic_Embedding):
       Experience.declared_digest  (ctxt, category) -> Experience.declared_digest
       Experience.declared_keys    (ctxt, category) -> (that digest, the keys)
       Experience.declared_records (ctxt, keys) ->
         [(uk, name, when_to_use, experience, distinct pattern texts,
           (recorded theory, its hash))]
     The last stores the theory hashes of the recorded theories first. *)
  val make_declared_digest_callback : context_unpacker -> Remote_Procedure_Calling.callback'
  val make_declared_keys_callback : context_unpacker -> Remote_Procedure_Calling.callback'
  val make_declared_records_callback : context_unpacker -> Remote_Procedure_Calling.callback'
  (* Rule callbacks share the theorems engine (make_thm_like_callback).  Per-kind
     wrapper differences collapse to: the live sources + key_of.  Arguments:
       extract_net : the classical/Induct net (Source-1), a flat thm list.  Supplied
         by the caller because Classical requires HOL (not available Pure-level).
       name_pred   : Source-2 fact-name predicate (which static facts to scan by
         suffix), passed in because Theory_Structure lives in Semantic_Embedding.
       shape_ok    : Source-2 per-thm gate (has_rule_shape for induct/case, K true
         for intro/elim per decision 6).
       cache_opt   : prep-built (Source-2 statics + dynamic members) bucket for this
         kind, plus the snapshot Facts.T whose complement is the live Source-2 delta. *)
  val make_introduction_rules_callback :
    (Context.generic -> thm list) -> (string -> bool) -> (thm -> bool) ->
    (Context.generic -> string * thm -> bool) option ->
    (cached_thm_entry list * Facts.T) option ->
    context_unpacker -> Remote_Procedure_Calling.callback'
  val make_elimination_rules_callback :
    (Context.generic -> thm list) -> (string -> bool) -> (thm -> bool) ->
    (Context.generic -> string * thm -> bool) option ->
    (cached_thm_entry list * Facts.T) option ->
    context_unpacker -> Remote_Procedure_Calling.callback'
  val make_induction_rules_callback :
    (Context.generic -> thm list) -> (string -> bool) -> (thm -> bool) ->
    (Context.generic -> string * thm -> bool) option ->
    (cached_thm_entry list * Facts.T) option ->
    context_unpacker -> Remote_Procedure_Calling.callback'
  val make_case_split_rules_callback :
    (Context.generic -> thm list) -> (string -> bool) -> (thm -> bool) ->
    (Context.generic -> string * thm -> bool) option ->
    (cached_thm_entry list * Facts.T) option ->
    context_unpacker -> Remote_Procedure_Calling.callback'
end

structure Context_Callbacks : CONTEXT_CALLBACKS = struct

type context_unpacker = Universal_Key.context_unpacker

val static_context_unpacker = Universal_Key.static_context_unpacker

type def_pos = string * int * int

datatype entry_name =
    Fixed             of Thm_Name.T
  | Member_of_Dynamic of string

type cached_thm_entry = {
  uk: Universal_Key.universal_key,
  name: entry_name,
  thm: thm,
  theories: string list
}

(* One plain string, no live index resolution: the live name-filter key and a
   display fallback.  Records are NOT stored through it -- see the signature. *)
fun bare_name (Fixed nm)               = Thm_Name.print nm
  | bare_name (Member_of_Dynamic coll) = coll

(* Live display name for a query result.  `memo` (allocated per query) caches
   coll -> current member thms, so a dynamic collection is synthesized at most
   once per query even when several of its members are returned.  The member's
   index is its position in the collection's CURRENT content (1-based, like
   Isabelle fact selection `coll(i)`).  Returns NONE if the member is no longer
   present (the collection mutated since the prep-phase snapshot): such an entry
   is stale and the caller drops it from the results, rather than citing it by a
   bare collection name that would be ambiguous and un-resolvable to this thm. *)
fun resolve_name _ _ (Fixed nm) _ = SOME (Thm_Name.print nm)
  | resolve_name memo ctxt (Member_of_Dynamic coll) thm =
      let
        val thms =
          case Strhashtab.lookup memo coll of
            SOME ts => ts
          | NONE =>
              let
                val facts = Context.cases Global_Theory.facts_of Proof_Context.facts_of ctxt
                val ts = case Facts.lookup ctxt facts coll of
                           SOME {thms, ...} => thms | NONE => []
              in Strhashtab.update memo (coll, ts); ts end
      in
        case find_index (fn t => Thm.prop_of t aconv Thm.prop_of thm) thms of
          ~1 => NONE
        | i => SOME (coll ^ "(" ^ string_of_int (i + 1) ^ ")")
      end


(* THE shared spelling of "fetch the fact space's name-space entry"; the fact
   space passed in is the caller's whole scoping decision (signature comment). *)
fun entry_of_fact facts name : Name_Space.entry option =
  try (Name_Space.the_entry (Facts.space_of facts)) name

fun is_accessible space name (entry : Name_Space.entry) =
  not (#concealed entry orelse Long_Name.is_hidden (Name_Space.intern space name))

fun accessible_entry_of_fact facts name =
  (case entry_of_fact facts name of
    SOME e => if is_accessible (Facts.space_of facts) name e then SOME e else NONE
  | NONE => NONE)

(* proof-context-local: no theory owns the fact's entry *)
fun is_local_entry (e : Name_Space.entry) = #theory_long_name e = ""

(* Extract definition position (file, line, symbol_offset) from a Name_Space entry's
   position.  File paths are expanded (e.g. ~~/src/HOL/HOL.thy → /path/to/Isabelle/src/HOL/HOL.thy).
   ("", 0, 0) for Position.none; a position with no file keeps its line and offset.
   Total: a file Path.explode or the expansion rejects packs as "", so nothing raises while a
   reply is written. *)
fun entry_def_pos pos =
  let val file = the_default "" (Position.file_of pos)
      val file' = if file = "" then "" else the_default "" (try (File.standard_path o Path.explode) file)
  in (file',
      the_default 0 (Position.line_of pos),
      the_default 0 (Position.offset_of pos))
  end

fun entry_of_name context (kind, name) =
  let
    fun theorem rekey =
      let
        val (uk, thm, is_global, full_name, disp_name) =
          Universal_Key.key_of_theorem NONE context name
        val facts = Context.cases Global_Theory.facts_of Proof_Context.facts_of context
        val pos =
          if Facts.is_dynamic facts full_name then Position.none
          else (case entry_of_fact facts full_name of
                  SOME e => Name_Space.entry_pos e
                | NONE => Position.none)
      in SOME {uk = rekey uk thm, name = disp_name, pos = pos, is_local = not is_global} end
    fun rule key_of' _ thm = key_of' NONE context thm
    fun name_space key_of =
      (case key_of context name of
        (uk, full_name, SOME pos) =>
          SOME {uk = uk, name = full_name, pos = pos, is_local = false}
      | (_, _, NONE) => NONE)
  in
    (case kind of
      Universal_Key.TheoremK => theorem (fn uk => fn _ => uk)
    | Universal_Key.IntroductionRuleK => theorem (rule Universal_Key.key_of_introduction_rule')
    | Universal_Key.EliminationRuleK => theorem (rule Universal_Key.key_of_elimination_rule')
    | Universal_Key.InductionRuleK => theorem (rule Universal_Key.key_of_induction_rule')
    | Universal_Key.CaseSplitRuleK => theorem (rule Universal_Key.key_of_case_split_rule')
    | Universal_Key.ConstantK => name_space Universal_Key.key_of_constant
    | Universal_Key.TypeK => name_space Universal_Key.key_of_type
    | Universal_Key.ClassK => name_space Universal_Key.key_of_class
    | Universal_Key.LocaleK => name_space Universal_Key.key_of_locale
    | Universal_Key.Theorem_CollectionK => name_space Universal_Key.key_of_theorem_collection
    | Universal_Key.MethodK => name_space Universal_Key.key_of_method)
    handle ERROR _ => NONE
  end

fun resolve_ctx context target_thy_opt =
  case target_thy_opt of
    NONE => context
  | SOME name =>
      Context.Theory (Theory.resolve_theory (Context.proof_of context) (name, Position.none))

(* Debug: return (key, name) pairs instead of just keys.
   Uncomment pack_key_name, dedup_key_names, and the SOME(..., name) lines below,
   and change ret_schema to packList pack_key_name.
val pack_key_name = packPair (Universal_Key.pack_universal_key, packString)
fun dedup_key_names pairs =
  let val seen = Bytehashtab.empty (length pairs)
  in map_filter (fn (k, name) =>
      if Bytehashtab.defined seen k then NONE
      else (Bytehashtab.update seen (k, ()); SOME (k, name))) pairs
  end
*)

fun dedup_keys keys =
  let val seen = Bytehashtab.empty (length keys)
  in map_filter (fn k =>
      if Bytehashtab.defined seen k then NONE
      else (Bytehashtab.update seen (k, ()); SOME k)) keys
  end


(* --- Pattern matching utilities (from find_theorems.ML) --- *)

fun expand_abs t =
  let
    val m = Term.maxidx_of_term t + 1;
    val vs = strip_abs_vars t;
    val ts = map_index (fn (k, (_, T)) => Var ((Name.aT, m + k), T)) vs;
  in betapplys (t, ts) end;

fun get_names t = Term.add_const_names t (Term.add_free_names t []);

val coercion_ignores : unit Strhashtab.table =
  let val tab = Strhashtab.empty 8
  in
    List.app (fn c => Strhashtab.update tab (c, ()))
      [\<^unchecked_name>\<open>Nat.semiring_1_class.of_nat\<close>,
       \<^unchecked_name>\<open>Int.ring_1_class.of_int\<close>,
       \<^unchecked_name>\<open>Rat.field_char_0_class.of_rat\<close>,
       \<^unchecked_name>\<open>Real_Vector_Spaces.of_real\<close>,
       \<^unchecked_name>\<open>Rings.zero_neq_one_class.of_bool\<close>,
       \<^unchecked_name>\<open>Extended_Nat.enat\<close>,
       \<^unchecked_name>\<open>Extended_Real.ereal.ereal\<close>,
       \<^unchecked_name>\<open>Extended_Nonnegative_Real.ennreal\<close>];
    tab
  end

fun matches_subterm ctxt (pat, obj) =
  let
    val thy = Proof_Context.theory_of ctxt;
    fun matches obj ctxt' = Pattern.matches thy (pat, obj) orelse
      (case obj of
        Abs _ =>
          let val ((_, t'), ctxt'') = Variable.dest_abs obj ctxt'
          in matches t' ctxt'' end
      | t $ u => matches t ctxt' orelse matches u ctxt'
      | _ => false);
  in matches obj ctxt end;


(* --- Relaxed pattern matching / unification ---
   "relaxed" = (a) type-agnostic (ignores types), (b) coercion-transparent
   (skips the unary coercion wrappers of coercion_ignores, e.g.
   of_nat/of_int/of_real/…).  The matchers here are copied from PLPR_Pattern
   (Performant_Isabelle_ML/library/pattern.ML) with typ_match removed and the
   coercion-skip added; unify_relaxed below is the analogous relaxed copy of the
   Isabelle stdlib higher-order *pattern* unifier (Pure/pattern.ML `unify`).
   For a search pattern with placeholders (PATTERN_PLACEHOLDER_PLAN.md §5.2) the two matchers
   take a test for placeholders, and the first-order one asks before each attempt at an
   application; every other caller passes NONE and make_attempt, which is today's matcher. *)

(* Raised by the matchers at a placeholder whose candidate is not chosen yet *)
exception PLACEHOLDER of indexname

(* The first-order matcher's three attempts at an application f $ t against g $ u, in order *)
datatype attempt_kind = As_It_Stands | Proposition_Coercion_Skipped | Pattern_Coercion_Skipped
type attempt =
  {kind: attempt_kind, pattern: term * term, proposition: term * term, insts: Envir.tenv}
type match_env = Type.tyenv * Envir.tenv

fun make_attempt (_ : attempt) (d : unit -> match_env) = d ()

(* the outermost, leftmost placeholder *)
fun first_placeholder is_ph =
  let
    fun first (Var (xi, _)) = if is_ph xi then SOME xi else NONE
      | first (Abs (_, _, b)) = first b
      | first (f $ u) = (case first f of NONE => first u | some => some)
      | first _ = NONE
  in first end

fun stop_at_placeholder first t =
  (case first t of SOME xi => raise PLACEHOLDER xi | NONE => ())

local
  open Pattern (* for MATCH exception, Unif exception *)

  fun idx_t [] j     = raise Unif
    | idx_t(i::is) j = if (i:int) =j then length is else idx_t is j;

  fun mkabs_t (binders,is,t)  =
      let fun mk(i::is) = let val (x,T) = nth binders i
                          in Abs(x,T,mk is) end
            | mk []     = t
      in mk is end;

  fun ints_of_t []             = []
    | ints_of_t (Bound i ::bs) =
        let val is = ints_of_t bs
        in if member (op =) is i then raise Pattern else i::is end
    | ints_of_t _              = raise Pattern;

  fun downto0_t (i :: is, n) = i = n andalso downto0_t (is, n - 1)
    | downto0_t ([], n) = n = ~1;

  fun mapbnd_t f =
      let fun mpb d (Bound(i))     = if i < d then Bound(i) else Bound(f(i-d)+d)
            | mpb d (Abs(s,T,t))   = Abs(s,T,mpb(d+1) t)
            | mpb d ((u1 $ u2))    = (mpb d u1)$(mpb d u2)
            | mpb _ atom           = atom
      in mpb 0 end;

  fun app_t (s,(i::is)) = app_t (s$Bound(i),is)
    | app_t (s,[])      = s;

  fun red_t (Abs(_,_,s)) (i::is) js = red_t s is (i::js)
    | red_t t            []      [] = t
    | red_t t            is      jn = app_t (mapbnd_t (fn k => nth jn k handle Subscript => k) t,is);

  val incr_t = mapbnd_t (fn i => i+1);

  (* First-order matching — type-agnostic, coercion-transparent.
     Copied from PLPR_Pattern.first_order_match with typ_match removed.  With placeholders it
     raises at a node headed by one and at an abstraction that holds one (§5.2, instances 1
     and 3); `attempt` may pass an attempt by, raising MATCH in its place. *)
  fun first_order_match_relaxed (ignores : unit Strhashtab.table) phs
        (attempt : attempt -> (unit -> match_env) -> match_env) fixed_bounds bv_tys (t,u) env =
    let
      val bs = Inttab.make_set (loose_bnos u)
      val stop =
        (case phs of
          NONE => K ()
        | SOME is_ph =>
            let val first = first_placeholder is_ph
            in fn Abs (_, _, b) => stop_at_placeholder first b
                | t => (case head_of t of
                          Var (xi, _) => if is_ph xi then raise PLACEHOLDER xi else ()
                        | _ => ())
            end)
      fun mtch bv_tys lev instsp (tu as (t, _)) = (stop t; mtch' bv_tys lev instsp tu)
      and mtch' bv_tys lev (instsp as (tyinsts,insts)) = fn
          (Var(ixn,T), t)  =>
            if forall (Inttab.defined bs) (loose_bnos t)
            then (case Envir.lookup1 insts (ixn, T) of
                    NONE => (tyinsts, Vartab.update_new (ixn, (T, t)) insts)
                  | SOME u => if Envir.aeconv (t, u) then instsp else raise MATCH)
            else raise MATCH
        | (Free (a,_), Free (b,_)) =>
            if a=b then instsp else raise MATCH
        | (Const (a,_), Const (b,_))  =>
            if a=b then instsp else raise MATCH
        | (Bound i, Bound j)  =>  if  i=j  then  instsp  else raise MATCH
        | (Abs(_,_,t), Abs(_,U,u))  =>
            mtch bv_tys lev instsp (t,u)
        | (f$t, g$u) =>
            let
              fun try kind d =
                attempt {kind = kind, pattern = (f, t), proposition = (g, u), insts = insts} d
            in
              (try As_It_Stands (fn () => mtch bv_tys lev (mtch bv_tys lev instsp (f,g)) (t, u))
               handle MATCH =>
                 (case g of Const(name,_) =>
                    if Strhashtab.defined ignores name
                    then try Proposition_Coercion_Skipped (fn () => mtch bv_tys lev instsp (f$t, u))
                    else raise MATCH
                  | _ => raise MATCH)
               handle MATCH =>
                 (case f of Const(name,_) =>
                    if Strhashtab.defined ignores name
                    then try Pattern_Coercion_Skipped (fn () => mtch bv_tys lev instsp (t, g$u))
                    else raise MATCH
                  | _ => raise MATCH))
            end
        | (t, Abs(_,T,u))  => mtch (T::bv_tys) (lev+1) instsp ((incr_t t)$(Bound 0), u)
        | _ => raise MATCH
    in mtch bv_tys 0 env (t,u) end;

  (* Higher-order pattern matching — type-agnostic, coercion-transparent.
     Copied from PLPR_Pattern.match with typ_match removed, and without its restart in the
     first-order matcher, which match_relaxed adds.  With placeholders it raises at a variable
     that is one or whose arguments hold one, and at an abstraction that holds one met by a
     non-abstraction (§5.2, instances 1 to 3). *)
  fun match_ho (ignores : unit Strhashtab.table) phs
        (fixed_bounds : int -> bool) bvs (po as (pat,obj)) envir =
  let
    val stop = (case phs of NONE => K () | SOME is_ph => stop_at_placeholder (first_placeholder is_ph))
    val len_initial = length bvs
    fun match_bind_t(itms,binders,ixn,T,is,t) =
      let val len = length binders
          val diff = len - len_initial
          val js = loose_bnos t
                |> filter (fn i => i < diff orelse not (fixed_bounds (i - diff)))
      in if null is
         then if null js then Vartab.update_new (ixn, (T, t)) itms else raise MATCH
         else if subset (op =) (js, is)
              then let val t' = if downto0_t(is, diff - 1) then t
                                else mapbnd_t (idx_t is) t
                   in Vartab.update_new (ixn, (T, mkabs_t (binders, is, t'))) itms end
              else raise MATCH
      end

    fun mtch binders (pat,obj) (env as (iTs,itms)) =
      case pat of
        Abs(ns,Ts,ts) =>
          (case obj of
             Abs(nt,Tt,tt) => mtch ((nt,Tt)::binders) (ts,tt) env
           | _ => let val _ = stop ts
                      val Tt = Envir.subst_type iTs Ts
                  in mtch((ns,Tt)::binders) (ts,(incr_t obj)$Bound(0)) env end)
      | _ => (case obj of
                Abs(nt,Tt,tt) =>
                  mtch((nt,Tt)::binders) ((incr_t pat)$Bound(0),tt) env
              | _ => cases(binders,env,pat,obj))

    and cases(binders,env as (iTs,itms),pat,obj) =
      let val (ph,pargs) = strip_comb pat
          fun rigrig1(iTs,oargs) = fold (mtch binders) (pargs~~oargs) (iTs,itms)
            handle ListPair.UnequalLengths => raise MATCH
          fun rigrig2((a:string,_),(b,_),oargs) =
                if a <> b then raise MATCH
                else rigrig1(iTs, oargs)
      in case ph of
           Var(ixn,T) =>
             let val _ =
                   (case phs of
                     SOME is_ph => if is_ph ixn then raise PLACEHOLDER ixn else List.app stop pargs
                   | NONE => ())
                 val is = ints_of_t pargs
             in case Envir.lookup1 itms (ixn, T) of
                  NONE => (iTs,match_bind_t(itms,binders,ixn,T,is,obj))
                | SOME u => if Envir.aeconv (obj, red_t u is []) then env
                            else raise MATCH
             end
         | _ =>
             let val (oh,oargs) = strip_comb obj
             in (case (ph,oh) of
                   (Const c,Const d) => rigrig2(c,d,oargs)
                 | (Free f,Free g)   => rigrig2(f,g,oargs)
                 | (Bound i,Bound j) => if i<>j then raise MATCH
                                        else rigrig1(iTs,oargs)
                 | (Abs _, _)        => raise Pattern
                 | (_, Abs _)        => raise Pattern
                 | _                 => raise MATCH)
             handle MATCH =>
               (case (oh, oargs) of
                  (Const(name,_), [inner]) =>
                    if Strhashtab.defined ignores name
                    then cases(binders, env, pat, inner)
                    else raise MATCH
                | _ => raise MATCH)
             handle MATCH =>
               (case (ph, pargs) of
                  (Const(name,_), [inner]) =>
                    if Strhashtab.defined ignores name
                    then cases(binders, env, inner, obj)
                    else raise MATCH
                | _ => raise MATCH)
             end
      end;

  in mtch bvs po envir end;

  fun match_relaxed ignores phs attempt fixed_bounds bvs po envir =
    match_ho ignores phs fixed_bounds bvs po envir
    handle Pattern =>
      first_order_match_relaxed ignores phs attempt (K true) (map snd bvs) po envir;

  (* Higher-order *pattern* unification — type-agnostic, coercion-transparent.
     A relaxed copy of the Isabelle stdlib unifier (Pure/pattern.ML `unify`):
     - type unification stripped (no unify_types call) -> type-agnostic;
     - failure-tracing dropped (clash/proj_fail/ocheck -> plain `raise Unif`);
     - on a rigid clash, a unary coercion wrapper (a Const in `ignores` applied
       to one argument) is peeled from either side and unification retried;
     - the `context` argument is dropped (only unify_types used it).
     The helpers below (ints_of'/split_type/type_of_G/mk_hnf/mk_new_hnf/
     mk_proj_list/proj/mk_ff_list/flexflex1/flexflex2/occurs) are verbatim
     copies of the stdlib internals, reusing the local *_t helpers (mkabs_t/
     app_t/idx_t/incr_t/downto0_t/ints_of_t) that are byte-identical to their
     stdlib counterparts.  Inherits the stdlib Miller restriction: a non-pattern
     (applied/repeated schematic) raises `Pattern`, which unifies_relaxed catches
     to fall back to a bidirectional first-order match (mirroring match_relaxed's
     own HO->FO fallback). *)

  fun ints_of' env ts = ints_of_t (map (Envir.head_norm env) ts);

  fun split_type (T,0,Ts)                    = (Ts,T)
    | split_type (Type ("fun",[T1,T2]),n,Ts) = split_type (T2,n-1,T1::Ts)
    | split_type _                           = raise Fail "split_type";

  fun type_of_G env (T, n, is) =
    let val tyenv = Envir.type_env env;
        val (Ts, U) = split_type (Envir.norm_type tyenv T, n, []);
    in map (nth Ts) is ---> U end;

  fun mk_hnf (binders,is,G,js) = mkabs_t (binders, is, app_t(G,js));

  fun mk_new_hnf(env,binders,is,F as (a,_),T,js) =
    let val (env',G) = Envir.genvar a (env,type_of_G env (T,length is,js))
    in Envir.update ((F, T), mk_hnf (binders, is, G, js)) env' end;

  fun mk_proj_list is =
      let fun mk(i::is,j) = if is_some i then j :: mk(is,j-1) else mk(is,j-1)
            | mk([],_)    = []
      in mk(is,length is - 1) end;

  fun proj(s,env,binders,is) =
      let fun trans d i = if i<d then i else (idx_t is (i-d))+d;
          fun pr(s,env,d,binders) = (case Envir.head_norm env s of
                Abs(a,T,t) => let val (t',env') = pr(t,env,d+1,((a,T)::binders))
                              in (Abs(a,T,t'),env') end
              | t => (case strip_comb t of
                  (c as Const _,ts) =>
                           let val (ts',env') = prs(ts,env,d,binders)
                           in (list_comb(c,ts'),env') end
                   | (f as Free _,ts) =>
                           let val (ts',env') = prs(ts,env,d,binders)
                           in (list_comb(f,ts'),env') end
                   | (Bound(i),ts) =>
                           let val j = trans d i
                               val (ts',env') = prs(ts,env,d,binders)
                           in (list_comb(Bound j,ts'),env') end
                   | (Var(F as (a,_),Fty),ts) =>
                        let val js = ints_of' env ts;
                            val js' = map (try (trans d)) js;
                            val ks = mk_proj_list js';
                            val ls = map_filter I js'
                            val Hty = type_of_G env (Fty,length js,ks)
                            val (env',H) = Envir.genvar a (env,Hty)
                            val env'' =
                              Envir.update ((F, Fty), mk_hnf (binders, js, H, ks)) env'
                        in (app_t(H,ls),env'') end
                   | _  => raise Pattern))
          and prs(s::ss,env,d,binders) =
                let val (s',env1) = pr(s,env,d,binders)
                    val (ss',env2) = prs(ss,env1,d,binders)
                in (s'::ss',env2) end
            | prs([],env,_,_) = ([],env)
     in if downto0_t(is,length binders - 1) then (s,env)
        else pr(s,env,0,binders)
     end;

  fun mk_ff_list(is,js) =
      let fun mk([],[],_)        = []
            | mk(i::is,j::js, k) = if (i:int) = j then k :: mk(is,js,k-1)
                                          else mk(is,js,k-1)
            | mk _               = raise Fail "mk_ff_list"
      in mk(is,js,length is-1) end;

  fun flexflex1(env,binders,F,Fty,is,js) =
    if is=js then env
    else let val ks = mk_ff_list(is,js)
         in mk_new_hnf(env,binders,is,F,Fty,ks) end;

  fun flexflex2(env,binders,F,Fty,is,G,Gty,js) =
    let fun ff(F,Fty,is,G as (a,_),Gty,js) =
              if subset (op =) (js, is)
              then let val t= mkabs_t(binders,is,app_t(Var(G,Gty),map (idx_t is) js))
                   in Envir.update ((F, Fty), t) env end
              else let val ks = inter (op =) js is
                       val Hty = type_of_G env (Fty,length is,map (idx_t is) ks)
                       val (env',H) = Envir.genvar a (env,Hty)
                       fun lam(is) = mkabs_t(binders,is,app_t(H,map (idx_t is) ks));
                   in Envir.update ((G, Gty), lam js) (Envir.update ((F, Fty), lam is) env')
                   end;
    in if Term_Ord.indexname_ord (G,F) = LESS then ff(F,Fty,is,G,Gty,js) else ff(G,Gty,js,F,Fty,is) end;

  fun occurs(F,t,env) =
      let fun occ(Var (G, T))   = (case Envir.lookup env (G, T) of
                                   SOME(t) => occ t
                                 | NONE    => F=G)
            | occ(t1$t2)      = occ t1 orelse occ t2
            | occ(Abs(_,_,t)) = occ t
            | occ _           = false
      in occ t end;

  (* mutually recursive core; `ignores` = coercion constants to peel. *)
  fun unif_relaxed ignores binders (s,t) env =
    case (Envir.head_norm env s, Envir.head_norm env t) of
        (Abs(ns,Ts,ts),Abs(nt,_,tt)) =>
           let val name = if ns = "" then nt else ns
           in unif_relaxed ignores ((name,Ts)::binders) (ts,tt) env end
      | (Abs(ns,Ts,ts),t) => unif_relaxed ignores ((ns,Ts)::binders) (ts,(incr_t t)$Bound(0)) env
      | (t,Abs(nt,Tt,tt)) => unif_relaxed ignores ((nt,Tt)::binders) ((incr_t t)$Bound(0),tt) env
      | p => cases_relaxed ignores (binders,env,p)

  and cases_relaxed ignores (binders,env,(s,t)) =
    let
      fun rigid () = (case (strip_comb s,strip_comb t) of
             ((Var(F,Fty),ss),(Var(G,Gty),ts)) =>
               if F = G then flexflex1(env,binders,F,Fty,ints_of' env ss,ints_of' env ts)
                        else flexflex2(env,binders,F,Fty,ints_of' env ss,G,Gty,ints_of' env ts)
           | ((Var(F,Fty),ss),_)           => flexrigid ignores (env,binders,F,Fty,ints_of' env ss,t)
           | (_,(Var(F,Fty),ts))           => flexrigid ignores (env,binders,F,Fty,ints_of' env ts,s)
           | ((Const c,ss),(Const d,ts))   => rigidrigid ignores (env,binders,c,d,ss,ts)
           | ((Free f,ss),(Free g,ts))     => rigidrigid ignores (env,binders,f,g,ss,ts)
           | ((Bound i,ss),(Bound j,ts))   => rigidrigidB ignores (env,binders,i,j,ss,ts)
           | ((Abs _,_),_)                 => raise Pattern
           | (_,(Abs _,_))                 => raise Pattern
           | _                             => raise Unif)
    in
      rigid ()
      handle Unif =>          (* peel a coercion wrapper off the RHS and retry *)
        (case strip_comb t of
           (Const(n,_),[inner]) =>
             if Strhashtab.defined ignores n
             then unif_relaxed ignores binders (s, inner) env else raise Unif
         | _ => raise Unif)
      handle Unif =>          (* else peel one off the LHS and retry *)
        (case strip_comb s of
           (Const(n,_),[inner]) =>
             if Strhashtab.defined ignores n
             then unif_relaxed ignores binders (inner, t) env else raise Unif
         | _ => raise Unif)
    end

  and rigidrigid ignores (env,binders,(a,_),(b,_),ss,ts) =
        if a<>b then raise Unif
        else fold (unif_relaxed ignores binders) (ss~~ts) env
             handle ListPair.UnequalLengths => raise Unif

  and rigidrigidB ignores (env,binders,i,j,ss,ts) =
       if i <> j then raise Unif
       else fold (unif_relaxed ignores binders) (ss~~ts) env
            handle ListPair.UnequalLengths => raise Unif

  and flexrigid ignores (env,binders,F,Fty,is,t) =
        if occurs(F,t,env) then raise Unif
        else let val (u,env') = proj(t,env,binders,is)
             in Envir.update ((F, Fty), mkabs_t (binders, is, u)) env' end;

in

val env0 : match_env = (Vartab.empty, Vartab.empty)

fun matches_relaxed ignores fixed_bounds bvs po =
  (match_relaxed ignores NONE make_attempt fixed_bounds bvs po env0; true)
  handle MATCH => false
       | TYPE _ => false

(* Relaxed unifiability (whole term), type-agnostic + coercion-transparent.
   On a non-pattern (Miller) problem the stdlib core raises `Pattern`; we then
   fall back to a BIDIRECTIONAL relaxed first-order match (t ⊑ u or u ⊑ t),
   mirroring match_relaxed's own HO->FO fallback. *)
fun unifies_relaxed ignores (t, u) =
  let
    val maxidx = Int.max (Term.maxidx_of_term t, Term.maxidx_of_term u)
    fun fo (a, b) =
      (first_order_match_relaxed ignores NONE make_attempt (K true) [] (a, b) env0; true)
      handle MATCH => false | TYPE _ => false
  in
    (unif_relaxed ignores [] (t, u) (Envir.empty maxidx); true)
    handle Unif => false
         | TYPE _ => false
         | ListPair.UnequalLengths => false
         | Pattern => fo (t, u) orelse fo (u, t)
  end

(* The object and each of its subterms, a bound variable opened as a fresh free one *)
fun subterm_walk ctxt hit obj =
  let
    fun walk ob ctxt' =
      hit ob orelse
        (case ob of
          Abs _ =>
            let val ((_, t'), ctxt'') = Variable.dest_abs ob ctxt'
            in walk t' ctxt'' end
        | t $ u => walk t ctxt' orelse walk u ctxt'
        | _ => false)
  in walk obj ctxt end

(* Two-flag relaxed subterm hit (§4.2 of EXPERIENCE_MEMORY.md):
   `unify`   true  => relaxed unifiability (unifies_relaxed, bidirectional-capable);
             false => one-directional relaxed match (pat ⊑ obj);
   `subterm` true  => also try every subterm of obj; false => whole obj only. *)
fun hit_relaxed {unify, subterm} ctxt ignores (pat, obj) =
  let
    fun hit1 ob = if unify then unifies_relaxed ignores (pat, ob)
                           else matches_relaxed ignores (K true) [] (pat, ob)
  in if subterm then subterm_walk ctxt hit1 obj else hit1 obj end


(* --- Search patterns with placeholders (PATTERN_PLACEHOLDER_PLAN.md §5) ---
   A pattern as read is a term with placeholders, each with its candidates.  At each subterm a
   search chooses candidates as far as runs of the matcher meet placeholders, and passes by
   attempts at a coercion where a first success would hide a later one (§5.3).  Every run is
   today's matcher on today's preparation of a partly filled term; an empty table, with no hole,
   is today's full match. *)

(* holes: the variables that stand where a structure was set apart; lifted: each variable that
   reading applied to the bound variables in scope, with their number (§4.4 step 7) *)
type pattern_as_read =
  {term: term, table: (indexname * term list) list, holes: unit Vartab.table, lifted: int Vartab.table}

fun plain_pattern t : pattern_as_read =
  {term = t, table = [], holes = Vartab.empty, lifted = Vartab.empty}

(* the preparation of a pattern for the full match (SEARCH_INDEX_PLAN.md §4.3) *)
val prepare_pattern = expand_abs o Envir.beta_eta_contract

(* the term with each lifted variable bare: without its leading bound arguments *)
fun bare_lifted lifted =
  let
    fun bare t =
      (case strip_comb t of
        (v as Var (xi, _), args) =>
          list_comb (v, map bare (drop (the_default 0 (Vartab.lookup lifted xi)) args))
      | (Abs (x, T, b), args) => list_comb (Abs (x, T, bare b), map bare args)
      | (h, args) => list_comb (h, map bare args))
  in bare end

(* each choice is a placeholder's index with its candidate's, in order *)
structure Noted_Table = Table(type key = (int * int) list val ord = list_ord (prod_ord int_ord int_ord));

datatype preparation =
    Prepared of {term: term, open_ph: bool, named: bool}  (*open_ph: it holds a placeholder*)
  | Raises of indexname

datatype entry =
    Noted of int * int * int list  (*a placeholder, its candidate, the further ones*)
  | Attempt of {counts: bool, further: bool, made: bool, returned: bool Unsynchronized.ref,
      keyed: (int * int) list Unsynchronized.ref}

datatype outcome = Stopped of indexname | Matched of Envir.tenv * bool * bool | Failed

(* The search over assignments (§5.3), made once for a query.  It gives, for the candidates that
   are left of each placeholder for a proposition, the search at a subterm and its number of runs.
   fit judges a run that succeeds, given the noted choices, its bindings and whether its term was
   bare (§5.7); with need_name a run counts only where its prepared term has a name (§5.4). *)
fun mk_search ignores {fit, need_name} ({term, table, holes, lifted} : pattern_as_read) =
  let
    val index = Vartab.make (map_index (fn (i, (xi, _)) => (xi, i)) table)
    val is_ph = Vartab.defined index
    val first_ph = first_placeholder is_ph
    val xis = Vector.fromList (map #1 table)
    val cands = Vector.fromList (map (Vector.fromList o #2) table)
    val is_hole = Vartab.defined holes
    fun has_hole t = Term.exists_subterm (fn Var (xi, _) => is_hole xi | _ => false) t
    val holey = Vector.fromList (map (exists has_hole o #2) table)
    val noting = not (Vartab.is_empty holes)
    val lifting = not (Vartab.is_empty lifted)
    val bare = bare_lifted lifted
    fun named t = exists (not o Strhashtab.defined ignores) (get_names t)

    (*the index plan's preparation; a root abstraction that holds a placeholder raises (instance 4)*)
    fun preparation t =
      let val t' = Envir.beta_eta_contract t
      in
        (case (t', first_ph t') of
          (Abs _, SOME xi) => Raises xi
        | (_, ph) =>
            let val t'' = expand_abs t'
            in Prepared {term = t'', open_ph = is_some ph, named = not need_name orelse named t''} end)
      end
    (*bare is run itself where bareness changes nothing*)
    fun prepare noted =
      let
        val filled = Term.subst_Vars (map (fn (i, c) =>
          (Vector.sub (xis, i), Vector.sub (Vector.sub (cands, i), c))) noted) term
        val run = preparation filled
        val bare_filled = if lifting then bare filled else filled
      in {run = run, bare = if bare_filled aconv filled then run else preparation bare_filled} end
    (*kept for each set of noted choices, so that a run's nodes are the same in every run*)
    val cache = Synchronized.var "search_preparations" Noted_Table.empty
    fun prepared noted =
      Synchronized.change_result cache (fn tab =>
        (case Noted_Table.lookup tab noted of
          SOME p => (p, tab)
        | NONE => let val p = prepare noted in (p, Noted_Table.update (noted, p) tab) end))

    (*an attempt counts where its pattern side holds a hole not yet bound, free or not, or a
      placeholder one of whose candidates has a hole*)
    fun open_in insts =
      Term.exists_subterm (fn Var (xi, _) =>
          (is_hole xi andalso not (Vartab.defined insts xi)) orelse
          (case Vartab.lookup index xi of SOME i => Vector.sub (holey, i) | NONE => false)
        | _ => false)
    fun open_side ({pattern = (f, t), insts, ...} : attempt) = open_in insts f orelse open_in insts t
    fun coercion (Const (c, _)) = Strhashtab.defined ignores c
      | coercion _ = false
    (*the matcher follows it by another attempt on MATCH*)
    fun followed ({kind = As_It_Stands, pattern = (f, _), proposition = (g, _), ...} : attempt) =
          coercion g orelse coercion f
      | followed {kind = Proposition_Coercion_Skipped, pattern = (f, _), ...} = coercion f
      | followed _ = false
    fun same_bindings (a, b) =
      pointer_eq (a, b) orelse
      eq_list (fn ((x, (_, t)), (y, (_, u))) => x = y andalso t aconv u) (Vartab.dest a, Vartab.dest b)
    fun same (a : attempt, b : attempt) =
      #kind a = #kind b andalso
      pointer_eq (#1 (#pattern a), #1 (#pattern b)) andalso pointer_eq (#2 (#pattern a), #2 (#pattern b)) andalso
      pointer_eq (#1 (#proposition a), #1 (#proposition b)) andalso
      pointer_eq (#2 (#proposition a), #2 (#proposition b)) andalso same_bindings (#insts a, #insts b)

    fun search_at remaining {run = start_run, bare = start_bare} initial ob =
      let
        val runs = Unsynchronized.ref 0
        val seen = Unsynchronized.ref ([] : ((int * int) list * attempt list) list)
        fun known noted a =
          (case AList.lookup (op =) (!seen) noted of
            SOME l => exists (fn b => same (a, b)) l
          | NONE => false)
        fun remember noted a = seen := AList.map_default (op =) (noted, []) (cons a) (!seen)
        fun run stack =
          let
            val _ = runs := !runs + 1
            val entries = rev stack
            val chosen = map_filter (fn Noted (i, c, _) => SOME (i, c) | _ => NONE) entries
            val noted = sort (prod_ord int_ord int_ord) (initial @ chosen)
            val {run = run_prep, bare = bare_prep} =
              if null chosen then {run = start_run, bare = start_bare} else prepared noted
            (*a new run gives the attempts it meets the noted answers, in order*)
            val replay = Unsynchronized.ref (filter (fn Attempt _ => true | _ => false) entries)
            val fresh = Unsynchronized.ref ([] : entry list)
            fun note e = fresh := e :: !fresh
            fun at a d =
              (case !replay of
                Attempt {counts, made, returned, keyed, ...} :: rest =>
                  (replay := rest;
                   if counts andalso !keyed <> noted
                   then (keyed := noted; if known noted a then () else remember noted a) else ();
                   if made then let val r = d () in returned := true; r end else raise MATCH)
              | _ =>
                  let val c = open_side a in
                    if c andalso known noted a then
                      (note (Attempt {counts = true, further = false, made = false,
                         returned = Unsynchronized.ref false, keyed = Unsynchronized.ref noted});
                       raise MATCH)
                    else
                      let
                        val returned = Unsynchronized.ref false
                        val _ = if c then remember noted a else ()
                        val _ = note (Attempt {counts = c, further = c andalso followed a, made = true,
                          returned = returned, keyed = Unsynchronized.ref noted})
                        val r = d ()
                      in returned := true; r end
                  end)
            val attempt = if noting then at else make_attempt
            (*a term without a placeholder and without a name cannot count*)
            fun go (Raises xi) _ _ = raise PLACEHOLDER xi
              | go (Prepared {open_ph = false, named = false, ...}) _ _ = Failed
              | go (Prepared {term = t, open_ph, named}) ho_only is_bare =
                  let val phs = if open_ph then SOME is_ph else NONE
                  in
                    Matched (#2 (if ho_only then match_ho ignores phs (K true) [] (t, ob) env0
                       else match_relaxed ignores phs attempt (K true) [] (t, ob) env0), is_bare, named)
                    handle MATCH => Failed | TYPE _ => Failed
                  end
            (*a lifted term goes to the higher-order matcher alone, and where it raises Pattern
              the term with its lifted variables bare to today's matcher*)
            val outcome =
              (if pointer_eq (run_prep, bare_prep) then go run_prep false false
               else (go run_prep true false handle Pattern => go bare_prep false true))
              handle PLACEHOLDER xi => Stopped xi
            val stack' = !fresh @ stack
          in
            (case outcome of
              Stopped xi =>
                let val i = the (Vartab.lookup index xi) in
                  (case Vector.sub (remaining, i) of
                    c :: rest => run (Noted (i, c, rest) :: stack')
                  | [] => back stack')
                end
            | Matched (insts, is_bare, named) =>
                (named andalso fit {noted = noted, insts = insts, bare = is_bare}) orelse back stack'
            | Failed => back stack')
          end
        (*the newest choice with a further value takes it*)
        and back [] = false
          | back (Noted (i, _, c :: rest) :: older) = run (Noted (i, c, rest) :: older)
          | back (Attempt {counts, further = true, made = true, returned, keyed} :: older) =
              if !returned
              then run (Attempt {counts = counts, further = true, made = false, returned = returned,
                keyed = keyed} :: older)
              else back older
          | back (_ :: older) = back older
        val found = run []
      in {found = found, runs = !runs} end
  in
    fn remaining =>
      let
        val initial = Vector.foldri (fn (i, [c], acc) => (i, c) :: acc | (_, _, acc) => acc) [] remaining
        val start = prepared initial
      in search_at remaining start initial end
  end

(* The search at one subterm, given the candidates left of each placeholder *)
fun search_runs ignores tests p remaining = mk_search ignores tests p (Vector.fromList remaining)

(* The subterm walk of hit_relaxed with the search at each subterm, every candidate left.
   Without placeholders and holes it is hit_relaxed's match mode. *)
fun matches_subterm_relaxed ctxt ignores (p as {term, table, holes, lifted} : pattern_as_read) =
  if null table andalso Vartab.is_empty holes andalso Vartab.is_empty lifted then
    let val t = prepare_pattern term
    in fn obj => hit_relaxed {unify = false, subterm = true} ctxt ignores (t, obj) end
  else
    let
      val at = search_runs ignores {fit = K true, need_name = false} p
        (map (fn (_, cs) => 0 upto length cs - 1) table)
    in subterm_walk ctxt (#found o at) end


(* --- The keys of a term (SEARCH_INDEX_PLAN.md §4.3) and of a pattern as read (§6) --- *)

(* a pair: a constant, the position of one of its arguments from it, and that argument's head *)
type key_pair = string * int * string
type keys = {names: string list, pairs: key_pair list}

val key_pair_ord = prod_ord fast_string_ord (prod_ord int_ord fast_string_ord) o
  apply2 (fn (c, i, d) => (c, (i, d)))

(* each application of a coercion to an argument replaced by the argument *)
fun coercion_free ignores =
  let
    fun erase (Abs (x, T, b)) = Abs (x, T, erase b)
      | erase (f $ u) =
          (case f of
            Const (c, _) => if Strhashtab.defined ignores c then erase u else f $ erase u
          | _ => erase f $ erase u)
      | erase t = t
  in erase end

fun app_pairs head_of_arg t acc =
  let
    val (h, args) = strip_comb t
    val acc' =
      (case h of
        Const (c, _) =>
          fold_index (fn (i, a) => (case head_of_arg a of SOME d => cons (c, i, d) | NONE => I)) args acc
      | Abs (_, _, b) => app_pairs head_of_arg b acc
      | _ => acc)
  in fold (app_pairs head_of_arg) args acc' end

(* A proposition's keys: its names as it stands; its pairs from the coercion-free copy of its
   beta-normal form, an abstraction's heads being those of its body *)
fun keys_of_prop ignores t : keys =
  let
    fun head (Abs (_, _, b)) = head b
      | head a = (case head_of a of Const (d, _) => SOME d | _ => NONE)
  in
    {names = get_names t,
     pairs = sort_distinct key_pair_ord (app_pairs head (coercion_free ignores (Envir.beta_norm t)) [])}
  end

(* A prepared pattern's keys, coercions aside *)
fun keys_of_pattern ignores t : keys =
  let
    val co = Strhashtab.defined ignores
    fun head a = (case head_of a of Const (d, _) => if co d then NONE else SOME d | _ => NONE)
    (*in the coercion-free copy a coercion has no argument, so it heads no pair*)
    val pairs = app_pairs head (coercion_free ignores t) []
  in {names = filter_out co (get_names t), pairs = sort_distinct key_pair_ord pairs} end

fun keys_minus ({names, pairs} : keys) ({names = n', pairs = p'} : keys) : keys =
  {names = subtract (op =) n' names, pairs = subtract (op =) p' pairs}
fun keys_ask ({names, pairs} : keys) = not (null names andalso null pairs)

(* The keys of a pattern as read in three parts: of every reading; of each candidate of each
   placeholder; of each combination of candidates of two nested placeholders, by the indices of
   the outer and the inner one.  any_of: NONE where some part asks something; otherwise the names
   of the term and of the candidates, coercions aside, one of which a proposition must hold
   (none: the pattern asks no name and is rejected). *)
type pattern_keys =
  {every: keys, candidates: keys list list, nested: ((int * int) * keys list) list,
   any_of: string list option}

(* which of the first n arguments a candidate keeps: one after its leading abstractions, or one
   whose bound variable occurs in its body; none where it applies one of them *)
fun candidate_keeps n cand =
  let
    fun strip k (Abs (_, _, b)) = strip (k + 1) b
      | strip k b = (k, b)
    val (k, body) = strip 0 cand
    val m = Int.min (k, n)
    fun applied d t =
      let val (h, args) = strip_comb t
      in
        (case h of
          Bound i => not (null args) andalso i >= d + (k - m) andalso i < d + k
        | Abs (_, _, b) => applied (d + 1) b
        | _ => false) orelse exists (applied d) args
      end
    val head_gets_more = n > k andalso (case body of Bound _ => true | _ => false)
  in
    if applied 0 body orelse head_gets_more then K false
    else (fn i => i >= k orelse Term.loose_bvar1 (body, k - 1 - i))
  end

fun keys_of_pattern_as_read ignores ({term, table, ...} : pattern_as_read) : pattern_keys =
  let
    val index = Vartab.make (map_index (fn (i, (xi, _)) => (xi, i)) table)
    fun ph_of t = (case head_of t of Var (xi, _) => Vartab.lookup index xi | _ => NONE)
    val maxidx = fold (fn (_, cs) => fold (curry Int.max o maxidx_of_term) cs) table (maxidx_of_term term)
    val serial = Unsynchronized.ref maxidx
    fun fresh () = (serial := !serial + 1; Var (("k", !serial), dummyT))
    fun kept_by_all p n =
      let val ks = map (candidate_keeps n) (#2 (nth table p)) in fn i => forall (fn k => k i) ks end
    (*step 2: in a placeholder not read, an argument that one of its candidates does not keep is
      replaced by a fresh variable*)
    fun open_up t =
      (case ph_of t of
        SOME p =>
          let
            val (h, args) = strip_comb t
            val kept = kept_by_all p (length args)
          in list_comb (h, map_index (fn (i, a) => if kept i then open_up a else fresh ()) args) end
      | NONE =>
          (case t of
            f $ u => open_up f $ open_up u
          | Abs (x, T, b) => Abs (x, T, open_up b)
          | _ => t))
    (*step 1: the placeholders read filled, beta-normal; step 3: prepared as a run's term*)
    fun keys_at choices =
      let val s = map (fn (p, c) => let val (xi, cs) = nth table p in (xi, nth cs c) end) choices
      in keys_of_pattern ignores (prepare_pattern (open_up (Envir.beta_norm (Term.subst_Vars s term)))) end
    val every = keys_at []
    val candidates =
      map_index (fn (p, (_, cs)) => map_index (fn (c, _) => keys_minus (keys_at [(p, c)]) every) cs) table
    (*the placeholders that stand inside an argument of another*)
    fun nested t acc =
      let
        val (h, args) = strip_comb t
        val acc' =
          (case ph_of t of
            SOME p =>
              let
                val qs = fold (Term.fold_aterms (fn Var (xi, _) =>
                  (case Vartab.lookup index xi of SOME q => insert (op =) q | NONE => I) | _ => I)) args []
              in fold (fn q => insert (op =) (p, q)) qs acc end
          | NONE => (case h of Abs (_, _, b) => nested b acc | _ => acc))
      in fold nested args acc' end
    val nested_keys =
      rev (nested term []) |> map (fn (p, q) => ((p, q),
        maps (fn c => map (fn d =>
            keys_minus (keys_minus (keys_minus (keys_at [(p, c), (q, d)]) every)
              (nth (nth candidates p) c)) (nth (nth candidates q) d))
          (0 upto length (#2 (nth table q)) - 1)) (0 upto length (#2 (nth table p)) - 1)))
    val asks =
      keys_ask every orelse exists (forall keys_ask) candidates orelse
      exists (forall keys_ask o #2) nested_keys
    val any_of =
      if asks then NONE
      else
        SOME (fold (fn t => fold (insert (op =)) (get_names t)) (term :: maps #2 table) []
          |> filter_out (Strhashtab.defined ignores))
  in {every = every, candidates = candidates, nested = nested_keys, any_of = any_of} end

(* Whether a proposition with these keys is proposed by the lookup of the pattern's keys *)
fun proposes ({every, candidates, nested, any_of} : pattern_keys) ({names, pairs} : keys) =
  let
    fun has ({names = ns, pairs = ps} : keys) =
      subset (op =) (ns, names) andalso subset (op =) (ps, pairs)
  in
    (case any_of of
      NONE => has every andalso forall (exists has) candidates andalso forall (exists has o #2) nested
    | SOME ns => exists (member (op =) names) ns)
  end

(* The name test (§5.4) on a proposition's names: NONE where it fails, otherwise for each
   placeholder the candidates whose names of part 2 all occur *)
fun name_test ({every, candidates, any_of, ...} : pattern_keys) prop_names =
  let
    fun occur ns = subset (op =) (ns, prop_names)
    fun left [] acc = SOME (rev acc)
      | left (ks :: rest) acc =
          (case map_filter (fn (c, k : keys) => if occur (#names k) then SOME c else NONE) (map_index I ks) of
            [] => NONE
          | cs => left rest (cs :: acc))
  in
    (case any_of of
      NONE => if occur (#names every) then left candidates [] else NONE
    | SOME ns =>
        if exists (member (op =) prop_names) ns then SOME (map (fn ks => 0 upto length ks - 1) candidates)
        else NONE)
  end

end (* local *)


(* --- Pattern filter construction --- *)

(* Build a theories_include filter: case-insensitive substring match on a
   theory's fully-qualified (long) name. A theory passes if its long name
   contains ANY of the given substrings (OR). Returns (thy_name -> bool,
   warnings).
   - names = [] → ((fn _ => true), []) meaning "no restriction".
   - Substring match on the long name accepts both short fragments
     ("Transcendental") and fully-qualified names ("HOL.Transcendental").
   - Each substring that matches no loaded theory (the current theory or any
     ancestor) yields a warning, so a typo surfaces instead of silently
     filtering everything out. It does not abort the query. *)
fun mk_include_filter context names =
  if null names then ((fn _ : string => true), [])
  else
    let
      val pats_lower = map (String.map Char.toLower) names
      val pred = fn thy_name =>
        let val lower = String.map Char.toLower thy_name
        in List.exists (fn pat => String.isSubstring pat lower) pats_lower end
      val thy = Context.theory_of context
      val loaded_lower =
        map (String.map Char.toLower o Context.theory_long_name)
            (thy :: Theory.ancestors_of thy)
      val warnings =
        distinct (op =)
          (map_filter (fn (orig, pat) =>
             if List.exists (fn nm => String.isSubstring pat nm) loaded_lower
             then NONE
             else SOME ("No loaded theory name contains " ^ quote orig ^
                        " in theories_include; skipped"))
           (names ~~ pats_lower))
    in (pred, warnings) end

(* Read a type pattern: each "_" a fresh schematic type variable, as in a term pattern.
   read_typ leaves "_" as dummyT, and "_::s" as TFree "'_dummy_"; only type inference
   of a term makes them variables (type_infer_context.ML). *)
fun read_type_pattern ctxt s =
  let
    fun wildcard S i = (TVar (("'_dummy_", i), S), i + 1)
    fun wild (Type ("dummy", [])) = wildcard []
      | wild (TFree ("'_dummy_", S)) = wildcard S
      | wild (Type (a, Ts)) = fold_map wild Ts #>> curry Type a
      | wild T = pair T
    val T = Syntax.read_typ ctxt s
  in #1 (wild T (Term.maxidx_of_typ T + 1)) end

(* Parse term and type pattern strings. Returns (term list, typ list, warnings).
   Empty input lists produce empty output lists (= no restriction).
   Warns when term patterns contain undeclared free variables
   (which likely indicate misspelled constant names).
   Each pattern is parsed individually so one bad pattern does not discard the
   rest.  On parse failure, a cascade of fallbacks is tried:
     1. "(" ^ s ^ ")"      — bare operators: ≤ / < / * via operator section (≤)
     2. s ^ "('a)"         — type-argument syntax: CARD, TYPE, OFCLASS, …
                              ('a is generalized to schematic in pattern mode)
     3. s ^ " ?x"          — prefix unary syntax
     4. "?x " ^ s ^ " ?y"  — infix binary syntax
   If all fail, the pattern is dropped with a warning (reporting the original
   error). *)
fun parse_patterns context (term_pat_strs, type_pat_strs) =
  if null term_pat_strs andalso null type_pat_strs then ([], [], [])
  else
    let val ctxt = Context.cases Proof_Context.init_global I context
        val ctxt_pat = Proof_Context.set_mode Proof_Context.mode_pattern ctxt
        fun format_parse_exn exn =
          case Par_Exn.dest exn of
            SOME exns =>
              let val msgs = map_filter (fn ERROR msg => SOME msg | _ => NONE) exns
              in if length msgs = length exns
                 then String.concatWith "\n" (map RPC_Pretty.trim_markup msgs)
                 else Exn.reraise exn
              end
          | NONE =>
              (case exn of
                ERROR msg => RPC_Pretty.trim_markup msg
              | _ => Exn.reraise exn)
        fun try_read s =
          Exn.capture (Syntax.read_term ctxt_pat) s
        fun try_read_term s =
          (case try_read s of
            Exn.Res t => Exn.Res t
          | Exn.Exn exn =>
              let val attempts =
                    ["(" ^ s ^ ")",
                     s ^ "('a)",
                     s ^ " ?x",
                     "?x " ^ s ^ " ?y"]
              in case get_first (fn a => case try_read a of Exn.Res t => SOME t | _ => NONE) attempts of
                  SOME t => Exn.Res t
                | NONE => Exn.Exn exn
              end)
        (* Last-resort fallback: anonymize every named wildcard (?x, ?'a -> _).
           "_" is a valid dummy in BOTH term and type position, so a pattern that
           failed only because a schematic var sits where a type/binder is required
           (e.g. (?x :: (real, ?n) vec)) re-parses after wildcarding.  Tokenize with
           the context's inner-syntax lexicon and rebuild: Var/Type_Var tokens become
           "_", every other token (incl. Space) keeps its verbatim source via
           str_of_token, so spacing is preserved.  SOME only when something changed.
           tokenize raises ERROR on a lexically bad string (stray ?, unbalanced
           cartouche); then the fallback cannot help, so return NONE (load-bearing). *)
        fun deschematize s =
          let val syn = Proof_Context.syntax_of ctxt
              val toks =
                Syntax.tokenize syn {raw = false} (Symbol_Pos.explode (s, Position.none))
              fun is_wild tok =
                (case Lexicon.kind_of_token tok of
                  Lexicon.Var => true | Lexicon.Type_Var => true | _ => false)
              fun render tok = if is_wild tok then "_" else Lexicon.str_of_token tok
          in if exists is_wild toks then SOME (implode (map render toks)) else NONE end
          handle ERROR _ => NONE
        (* On a total parse failure, re-parse the ORIGINAL pattern POSITIONED so the
           error carries a <position>; mark the failing token with 【 】.  The cascade
           above stays on plain strings (success detection only).  NONE => no usable
           position (e.g. unexpected end of input) => caller keeps format_parse_exn.
           `ignored = SOME noun` prepends the "pattern was ignored" banner; the
           deschematize-fallback branch passes NONE (the pattern is KEPT, not ignored)
           and appends `approx_suffix` instead. *)
        fun positioned_warn ignored suffix parse_fn pat_str =
          case Exn.capture parse_fn (Inner_Syntax_Error.positioned pat_str) of
            Exn.Res _ => NONE
          | Exn.Exn e =>
              let val msgs =
                    (case Par_Exn.dest e of
                      SOME exns => map_filter (fn ERROR m => SOME m | _ => NONE) exns
                    | NONE => (case e of ERROR m => [m] | _ => []))
                  fun look id = if id = Inner_Syntax_Error.sentinel_id then SOME pat_str else NONE
              in Option.map (fn body => body ^ suffix)
                   (get_first (Inner_Syntax_Error.format {ignored = ignored} look) msgs) end
        fun marker_warn noun = positioned_warn (SOME noun) ""
        val approx_suffix = "\nFell back to anonymous wildcards, which parsed."
        val (term_pairs, term_parse_warnings) =
          fold_rev (fn pat_str => fn (pairs, warns) =>
            case try_read_term pat_str of
              Exn.Res pat => ((pat_str, pat) :: pairs, warns)
            | Exn.Exn exn =>
                let fun dropped () =
                      (pairs, the_default (format_parse_exn exn)
                         (marker_warn "Term" (Syntax.read_term ctxt_pat) pat_str) :: warns)
                in case deschematize pat_str of
                     NONE => dropped ()
                   | SOME s' =>
                       (case try_read s' of
                          Exn.Res pat =>
                            ((pat_str, pat) :: pairs,
                             the_default (format_parse_exn exn ^ approx_suffix)
                               (positioned_warn NONE approx_suffix
                                  (Syntax.read_term ctxt_pat) pat_str) :: warns)
                        | Exn.Exn _ => dropped ())
                end)
          term_pat_strs ([], [])
        val term_pats = map snd term_pairs
        val warnings = term_parse_warnings @
          (maps (fn (pat_str, pat) =>
             let val undeclared = filter (not o Variable.is_declared ctxt)
                                         (Term.add_free_names pat [])
             in if null undeclared then []
                else let val plural = length undeclared > 1
                         val wildcards = commas_quote (map (fn s => "?" ^ s) undeclared)
                     in [String.concat [
                         "Term pattern ", quote pat_str,
                         " contains undeclared free variable",
                         if plural then "s: " else ": ",
                         commas_quote undeclared, ". Use ", wildcards,
                         if plural then " to express named wildcards."
                         else " to express a named wildcard."]]
                     end
             end) term_pairs)
        (* Per-pattern (mirrors the term path): one malformed type pattern drops only
           itself, not all of them; and a type pattern that failed only because of a
           schematic var (e.g. (real, ?n) vec) is rescued via the same deschematize
           fallback (?n -> _, a wildcard). *)
        val (type_pairs, type_parse_warnings) =
          fold_rev (fn pat_str => fn (pairs, warns) =>
            case Exn.capture (read_type_pattern ctxt_pat) pat_str of
              Exn.Res T => ((pat_str, T) :: pairs, warns)
            | Exn.Exn exn =>
                let fun dropped () =
                      (pairs, the_default (format_parse_exn exn)
                         (marker_warn "Type" (Syntax.read_typ ctxt_pat) pat_str) :: warns)
                in case deschematize pat_str of
                     NONE => dropped ()
                   | SOME s' =>
                       (case Exn.capture (read_type_pattern ctxt_pat) s' of
                          Exn.Res T =>
                            ((pat_str, T) :: pairs,
                             the_default (format_parse_exn exn ^ approx_suffix)
                               (positioned_warn NONE approx_suffix
                                  (Syntax.read_typ ctxt_pat) pat_str) :: warns)
                        | Exn.Exn _ => dropped ())
                end)
          type_pat_strs ([], [])
        val type_pats = map snd type_pairs
    in (term_pats, type_pats, warnings @ type_parse_warnings)
    end

(* Collect type constructor names from a type. *)
fun get_type_con_names (Type (name, Ts)) acc = fold get_type_con_names Ts (insert (op =) name acc)
  | get_type_con_names _ acc = acc

(* Collect all type constructor names occurring in a term. *)
fun get_type_con_names_of_term t =
  let val acc = Unsynchronized.ref ([] : string list)
  in Term.fold_types (fn T => fn () => acc := get_type_con_names T (!acc)) t ();
     !acc
  end

(* Pre-compute type pattern info: (parsed_type, constructor_names_in_pattern). *)
fun mk_type_pat_infos type_pats =
  map (fn typat => (typat, get_type_con_names typat [])) type_pats

(* Check if a type matches a type pattern via typ_instance, with constructor-name pre-filter. *)
fun type_matches_in_term typ_inst (type_pat_infos : (typ * string list) list) prop =
  let val term_type_con_names = get_type_con_names_of_term prop
  in List.all (fn (typat, pat_type_cons) =>
       subset (op =) (pat_type_cons, term_type_con_names)
       andalso Term.exists_type (fn T =>
         Term.exists_subtype (fn ty =>
           typ_inst (ty, typat) handle TYPE _ => false) T) prop)
     type_pat_infos
  end

(* Check if a single type matches all type patterns via typ_instance, with constructor-name pre-filter. *)
fun type_matches_in_type typ_inst (type_pat_infos : (typ * string list) list) T =
  let val type_con_names = get_type_con_names T []
  in List.all (fn (typat, pat_type_cons) =>
       subset (op =) (pat_type_cons, type_con_names)
       andalso Term.exists_subtype (fn ty =>
         typ_inst (ty, typat) handle TYPE _ => false) T)
     type_pat_infos
  end

(* A pattern c ?x1 ... ?xn with distinct variables, c no coercion: a beta-normal
   proposition, which mk_pattern_matcher gives it, matches iff it holds c applied to n
   arguments or more.  matches_subterm_relaxed ignores types, and an argument that is an
   abstraction fits a variable applied to the bound variables.  Other patterns: NONE. *)
fun simple_matcher ignores pat =
  (case strip_comb pat of
    (Const (c, _), args) =>
      if Strhashtab.defined ignores c orelse not (forall is_Var args) orelse
        has_duplicates (op =) (map (#1 o dest_Var) args) then NONE
      else
        let
          fun applied 0 (Const (d, _)) = c = d
            | applied n (f $ _) = n > 0 andalso applied (n - 1) f
            | applied _ _ = false
        in SOME (exists_subterm (applied (length args))) end
  | _ => NONE)

(* Build a prop filter from patterns as read and type patterns: a proposition passes where it
   fits every pattern and every type pattern; always where both lists are empty.  A reading that is
   a constant applied to distinct variables, with no hole, is judged by simple_matcher (§5.6): the
   pattern itself where it has no placeholder, and each candidate of a placeholder applied to
   distinct variables that is the whole pattern.  The rest, the pattern or its other candidates,
   goes to the name test and then to the search with the candidates the test leaves.
   simple_matcher and the search judge the proposition in beta-normal form, made once; the name
   test reads it as it stands.  Matching is coercion-transparent (the coercions of
   coercion_ignores) and ignores types. *)
fun mk_pattern_matcher ctxt (pats : pattern_as_read list) (type_pats : typ list) : term -> bool =
  if null pats andalso null type_pats then (fn _ => true)
  else
    let val thy = Proof_Context.theory_of ctxt
        val typ_inst = Sign.typ_instance thy
        val ignores = coercion_ignores
        fun full (p as {table, holes, lifted, ...} : pattern_as_read) =
          let
            val keys = keys_of_pattern_as_read ignores p
            val run =
              if null table andalso Vartab.is_empty holes andalso Vartab.is_empty lifted
              then K (matches_subterm_relaxed ctxt ignores p)
              else
                let val search = mk_search ignores {fit = K true, need_name = is_some (#any_of keys)} p
                in fn left => subterm_walk ctxt (#found o search (Vector.fromList left)) end
          in (name_test keys, run) end
        (*each pattern: the simple matchers of its readings, one of which suffices, and the full
          match of the rest*)
        fun prepare (p as {term, table, holes, ...} : pattern_as_read) =
          let
            val is_ph = AList.defined (op =) table
            fun simple t =
              let val t' = prepare_pattern t
              in
                if Term.exists_subterm (fn Var (xi, _) => Vartab.defined holes xi orelse is_ph xi | _ => false) t'
                then NONE else simple_matcher ignores t'
              end
            val distinct_vars = forall (fn Var (xi, _) => not (is_ph xi) | _ => false) andf
              (not o has_duplicates (op aconv))
          in
            (case strip_comb term of
              (Var (xi, _), args) =>
                if is_ph xi andalso distinct_vars args then
                  let
                    val cands = the (AList.lookup (op =) table xi)
                    val (ss, rest) = cands |> map (fn c => (c, simple (list_comb (c, args))))
                      |> List.partition (is_some o #2)
                  in
                    (map (the o #2) ss,
                     if null rest then NONE
                     else SOME (full {term = term, table = AList.update (op =) (xi, map #1 rest) table,
                       holes = holes, lifted = #lifted p}))
                  end
                else ([], SOME (full p))
            | _ =>
                (case if null table then simple term else NONE of
                  SOME m => ([m], NONE)
                | NONE => ([], SOME (full p))))
          end
        val matchers = map prepare pats
        (*every reading is judged on the beta-normal form, made once; the name test reads the
          proposition as it stands, as the name index does*)
        fun match_prop prop =
          let
            val prop' = Envir.beta_norm prop
            fun pending [] acc = SOME acc
              | pending ((ss, f) :: rest) acc =
                  if exists (fn m => m prop') ss then pending rest acc
                  else (case f of NONE => NONE | SOME f' => pending rest (f' :: acc))
          in
            (case pending matchers [] of
              NONE => false
            | SOME [] => true
            | SOME fulls =>
                let
                  val names = get_names prop
                  val lefts = map (fn (test, _) => test names) fulls
                in
                  forall is_some lefts andalso
                    ListPair.all (fn ((_, run), left) => run (the left) prop') (fulls, lefts)
                end)
          end
        val type_pat_infos = mk_type_pat_infos type_pats
    in fn prop =>
         (null pats orelse match_prop prop)
         andalso (null type_pats orelse type_matches_in_term typ_inst type_pat_infos prop)
    end

fun mk_prop_pattern_matcher ctxt term_pats = mk_pattern_matcher ctxt (map plain_pattern term_pats)

(* Permissive: returns types of *all* schematic Vars in the rule's prop, not
   only the inducted-on variable.  A more targeted extraction (e.g. only the
   conclusion's last arg) would miss case-split rules whose conclusion is a
   bare ?P, miss mutual induction with multiple eigen-vars, and miss rules
   whose major premise has constraint shape (well_founded ?r ⟹ ...).  The
   downstream filter is bidirectional unification, so extra candidate types
   only widen the match and never produce false negatives. *)
fun rule_target_types thm : typ list =
  let
    val prop = Thm.full_prop_of thm
    val vars = Term.fold_aterms
                 (fn t as Var _ => cons t | _ => I) prop []
  in distinct (op =) (map (#2 o Term.dest_Var) vars) end
  handle THM _ => [] | TERM _ => []

(* Build a target-type filter for induction / case-split rules. NONE = no filter
   (always true). SOME qT = keep rule iff some Var-type in the rule unifies with
   qT in either direction (bidirectional Sign.typ_instance handles wildcards on
   both sides). *)
fun mk_target_type_filter _   NONE      = (fn _ : thm => true)
  | mk_target_type_filter ctx (SOME qT) =
      let val thy = Context.theory_of ctx
          val typ_inst = Sign.typ_instance thy
          fun unifies rT =
            (typ_inst (qT, rT) handle TYPE _ => false)
            orelse (typ_inst (rT, qT) handle TYPE _ => false)
      in fn thm => List.exists unifies (rule_target_types thm) end

(* "" => no filter (NONE).  Parse failure => no filter + warning (so the
   agent learns the type string was malformed instead of silently getting
   unfiltered results). *)
fun parse_target_type context "" = (NONE, [])
  | parse_target_type context s =
      let val ctxt = Context.cases Proof_Context.init_global I context
          val ctxt_pat = Proof_Context.set_mode Proof_Context.mode_pattern ctxt
      in
        \<^try>\<open>(SOME (read_type_pattern ctxt_pat s), [])
        catch _ =>
          (NONE, ["target_type " ^ quote s ^ " could not be parsed; filter ignored."])\<close>
      end

(* Build a constant-name filter from parsed type patterns.
   Only type_pats apply; term_pats are ignored for constants.
   Returns (string -> bool). Always true when type_pats is empty. *)
fun mk_const_pattern_matcher ctx (type_pats : typ list) : string -> bool =
  if null type_pats then (fn _ => true)
  else
    let val thy = Context.theory_of ctx
        val typ_inst = Sign.typ_instance thy
        val consts = Context.cases Sign.consts_of Proof_Context.consts_of ctx
        val type_pat_infos = mk_type_pat_infos type_pats
    in fn name =>
      (let val T = Consts.the_constraint consts name
       in type_matches_in_type typ_inst type_pat_infos T
       end) handle ERROR _ => false
    end


(* --- name_contains filter: case-insensitive substring match on fully qualified name --- *)

fun mk_name_filter [] = (fn _ : string => true)
  | mk_name_filter pats =
      let val pats_lower = map (String.map Char.toLower) pats
      in fn name =>
        let val name_lower = String.map Char.toLower name
        in List.all (fn pat => String.isSubstring pat name_lower) pats_lower end
      end

(* For a dynamic fact, return its current members; for a static fact or a
   missing name, NONE.  Facts.lookup evaluates the registered dynamic function,
   so this works uniformly for named_theorems and raw add_thms_dynamic
   collections (e.g. derivative_eq_intros). *)
fun dynamic_fact_members context facts name =
  case Facts.lookup context facts name of
    SOME {dynamic = true, thms} => SOME thms
  | _ => NONE

(* --- ns_filter: shared for constants, types, classes, locales --- *)

fun ns_filter ctx limit key_of space target_name exclude_set include_pred extra_filter filter_opt =
  let
    val keep = Option.map (fn f => f ctx) filter_opt
    val names = Name_Space.get_names space
    val seen = Bytehashtab.empty 128
    fun collect [] acc _ = rev acc
      | collect _ acc 0 = rev acc
      | collect (name :: rest) acc remaining =
          let val result =
            (let val entry = Name_Space.the_entry space name
             in if not (is_accessible space name entry) then NONE
                else
                  let val thy_name = #theory_long_name entry
                      val pass = case exclude_set of
                           NONE => thy_name = target_name
                         | SOME es => not (Strhashtab.defined es thy_name)
                      val pass_include = include_pred thy_name
                  in if not pass orelse not pass_include then NONE
                     else if not (extra_filter name) then NONE
                     else
                       let val pass_filter = case keep of
                               NONE => true | SOME f => f name
                       in if not pass_filter then NONE
                          else SOME {uk = key_of name, name = name, is_local = false}
                       end
                  end
             end) handle ERROR _ => NONE
          in case result of
               NONE => collect rest acc remaining
             | SOME (e : Entity_Catalog.entry) =>
                 if Bytehashtab.defined seen (#uk e) then collect rest acc remaining
                 else (Bytehashtab.update seen (#uk e, ());
                       collect rest (e :: acc) (remaining - 1))
          end
  in collect names [] limit end


(* --- Entity enumeration callbacks --- *)

local open MessagePackBinIO.Pack MessagePackBinIO.Unpack in

val arg_schema = unpackTuple10 (unpackOption unpackString, unpackBool,
      unpackList unpackString, unpackList unpackString,
      unpackList unpackString, unpackList unpackString,
      unpackList unpackString (* name_contains *),
      unpackInt (* limit, <0 = no limit *),
      unpackString (* target_type, "" = no filter; only used by induction/case-split rules *),
      unpackInt (* synced_length *))

val pack_pos = packTuple3 (packString, packInt, packInt) o entry_def_pos

(* An entity enumeration callback: its catalog is made here, once per application,
   and lives as long as the callback; `body` returns the results and warnings. *)
fun mk_enumeration_callback name (ctxt_unpack : context_unpacker) body =
  let val catalog = Entity_Catalog.new ()
  in Remote_Procedure_Calling.mk_callback {
    name = name,
    on_interrupt = Remote_Procedure_Calling.Reraise,
    arg_schema = unpackPair (ctxt_unpack, arg_schema),
    ret_schema = Entity_Catalog.pack_reply,
    function = fn arg as (_, (_, _, _, _, _, _, _, _, _, synced_length)) =>
      let val (entries, warnings) = body arg
      in Entity_Catalog.answer catalog synced_length entries warnings end,
    timeout = NONE
  } end

(* --- Experience memory: minimal-antichain constituent theories of patterns ---
   Only the goal_patterns reach ML (name/description/experience stay Python-side).
   Parse each pattern, union the defining theories of their constants, type
   constructors and sort classes (Universal_Key.compute_constituents), then
   reduce to the maximal theories under the import order (Context.subthy): an
   ancestor theory is dropped when a descendant that imports it is also present
   (sound because the loaded set is import-closed).  Python XORs the returned
   hashes into the 16-byte key prefix and stores the list as the record's
   theory_constituents (which drives experience availability).  A pattern that
   cannot be read is answered by its message, not raised: the writer refuses the
   write with it (FORMALIZATION_EXPERIENCE_PLAN.md §4.2 in Semantic_Embedding). *)
fun experience_constituents context (pattern_strs : string list)
    : (string * Theory_Hash.hash) list * string list =
  let
    (* Reject the write if any goal_pattern is unparseable EVEN AFTER
       parse_patterns' fallbacks (bracket-completion, deschematize wildcarding) —
       a pattern rescued by approximation counts as parsed. parse_patterns drops a
       genuine failure (its term list is []) WITHOUT raising, so `null` flags it;
       reuse its parsed terms. For the message, build the positioned diagnostic here
       with Inner_Syntax_Error (the failing token marked with 【 】) using
       `ignored = NONE`: parse_patterns' own warnings say "was ignored" (its query
       semantics), but here we REJECT the write, not ignore the pattern. *)
    val ctxt_pat = Proof_Context.set_mode Proof_Context.mode_pattern
                     (Context.cases Proof_Context.init_global I context)
    fun parse_error pat_str =
      let val header = "Could not parse pattern " ^ quote pat_str
      in case Exn.capture (Syntax.read_term ctxt_pat) (Inner_Syntax_Error.positioned pat_str) of
           Exn.Res _ => header ^ "."
         | Exn.Exn e =>
             let val msgs = case Par_Exn.dest e of
                              SOME exns => map_filter (fn ERROR m => SOME m | _ => NONE) exns
                            | NONE => (case e of ERROR m => [m] | _ => [])
                 fun look id = if id = Inner_Syntax_Error.sentinel_id then SOME pat_str else NONE
             (* positioned diagnostic when the failure has a locatable token; else
                just name the pattern (e.g. an error at end of input). *)
             in case get_first (Inner_Syntax_Error.format {ignored = NONE} look) msgs of
                  SOME diag => header ^ ":\n" ^ diag
                | NONE => header ^ "."
             end
      end
    val parsed = map (fn pat => (pat, #1 (parse_patterns context ([pat], [])))) pattern_strs
    val failed = map_filter (fn (pat, ts) => if null ts then SOME pat else NONE) parsed
    fun maximal_constituents () =
      let
        val tab : Theory_Hash.hash Symtab.table =
          fold (fn t => fold (fn (n, h) => Symtab.update (n, h))
                             (#2 (Universal_Key.compute_constituents context t)))
               (maps snd parsed) Symtab.empty
        val consts = Symtab.dest tab
        (* resolve each theory against the context, not a process-wide registry: every
           constituent is the context's theory or one of its ancestors, including the
           unfinished theory itself and theories no registry holds (loaded from source
           by PIDE, or of a theories section still being built).  Unresolvable -> keep,
           cannot compare.  Keep the maximal ones. *)
        val ctxt = Context.proof_of context
        val items =
          map (fn (n, h) => (n, h, try (Theory.resolve_theory ctxt) (n, Position.none))) consts
        fun is_max (ni, _, SOME ti) =
              not (exists (fn (nj, _, tj_opt) =>
                     nj <> ni andalso
                     (case tj_opt of SOME tj => Context.subthy (ti, tj) | NONE => false))
                   items)
          | is_max (_, _, NONE) = true
      in map (fn (n, h, _) => (n, h)) (filter is_max items) end
  in if null failed then (maximal_constituents (), []) else ([], map parse_error failed) end

fun make_experience_constituents_callback (ctxt_unpack : context_unpacker)
    : Remote_Procedure_Calling.callback' =
  Remote_Procedure_Calling.mk_callback {
    name = \<^unchecked_name>\<open>Experience.constituents\<close>,
    on_interrupt = Remote_Procedure_Calling.Reraise,
    arg_schema = unpackPair (ctxt_unpack, unpackList unpackString),
    ret_schema = packPair (packList (packPair (packString, packBytes)), packList packString),
    function = fn (context, pattern_strs) => experience_constituents context pattern_strs,
    timeout = NONE
  }

(* --- Experience memory: retrieval-time hit rates ---
   For each available experience (uk + its stored goal_patterns), compute the
   hit rate against the query's term patterns: the fraction of QUERY patterns q
   for which some experience pattern e matches, where a match is the relaxed,
   BIDIRECTIONAL subterm test (q unifies a subterm of e, OR e unifies a subterm
   of q).  Only experiences with a positive rate are returned (the availability
   gate is applied Python-side; the hit_rate>0 gate lives here).  With no query
   patterns the caller disables the boost entirely, so we return [] (no gate,
   pure semantic ranking).  Availability + candidate selection is Python-driven;
   here ML only parses + scores the (uk, patterns) it is handed.  The patterns
   of a key declared in the context are its terms there (experience.ML), not
   the texts read again: a declaration in a locale is matched after an
   interpretation. *)
fun experience_hit_rates context (query_pat_strs : string list)
      (experiences : (Universal_Key.universal_key * string list) list)
      : (Universal_Key.universal_key * real) list =
  let
    val ctxt = Context.cases Proof_Context.init_global I context
    val (query_pats, _, _) = parse_patterns context (query_pat_strs, [])
    val nq = length query_pats
    fun hit (q, e) =
      hit_relaxed {unify = true, subterm = true} ctxt coercion_ignores (q, e) orelse
      hit_relaxed {unify = true, subterm = true} ctxt coercion_ignores (e, q)
    fun rates () =
      let
        val declared =
          Experience.declared context Experience.Proof
          |> map (fn (uk, {goal_patterns, ...} : Experience.declaration, _) =>
               (uk, map #2 goal_patterns))
        fun rate (uk, exp_pat_strs) =
          let
            val exp_pats =
              (case AList.lookup (op =) declared uk of
                SOME ts => ts
              | NONE => #1 (parse_patterns context (exp_pat_strs, [])))
            val hits = length (filter (fn q => exists (fn e => hit (q, e)) exp_pats) query_pats)
          in Real.fromInt hits / Real.fromInt nq end
      in
        map_filter (fn exp as (uk, _) =>
            let val r = rate exp
            in if r > 0.0 then SOME (uk, r) else NONE end)
          experiences
      end
  in if nq = 0 then [] else rates () end

fun make_experiences_callback (ctxt_unpack : context_unpacker)
    : Remote_Procedure_Calling.callback' =
  Remote_Procedure_Calling.mk_callback {
    name = \<^unchecked_name>\<open>Context.experiences\<close>,
    on_interrupt = Remote_Procedure_Calling.Reraise,
    arg_schema = unpackPair (ctxt_unpack,
                   unpackPair (unpackList unpackString,
                     unpackList (unpackPair (Universal_Key.unpack_universal_key,
                                             unpackList unpackString)))),
    ret_schema = packList (packPair (Universal_Key.pack_universal_key, packReal)),
    function = fn (context, (query_pats, experiences)) =>
                 experience_hit_rates context query_pats experiences,
    timeout = NONE
  }

(* Experience memory: the 16-byte theory hashes of every loaded theory (the
   current context's theory plus all its ancestors).  Python intersects these
   with the experience inverted index to find available experiences (those whose
   full constituent set is loaded).  Hashes are Theory_Hash-memoized, so this is
   cheap; Python caches the result per run. *)
fun loaded_theory_hashes context : Theory_Hash.hash list =
  let val thy = Context.theory_of context
  in map Theory_Hash.hash_of (thy :: Theory.ancestors_of thy) end

fun make_loaded_theory_hashes_callback (ctxt_unpack : context_unpacker)
    : Remote_Procedure_Calling.callback' =
  Remote_Procedure_Calling.mk_callback {
    name = \<^unchecked_name>\<open>Context.loaded_theory_hashes\<close>,
    on_interrupt = Remote_Procedure_Calling.Reraise,
    arg_schema = ctxt_unpack,
    ret_schema = packList packBytes,
    function = fn context => loaded_theory_hashes context,
    timeout = NONE
  }

(* --- Declared experiences (experience.ML; see the signature) --- *)

val unpack_category = unpackString >> Experience.category_of_name

fun make_declared_digest_callback (ctxt_unpack : context_unpacker)
    : Remote_Procedure_Calling.callback' =
  Remote_Procedure_Calling.mk_callback {
    name = \<^unchecked_name>\<open>Experience.declared_digest\<close>,
    on_interrupt = Remote_Procedure_Calling.Reraise,
    arg_schema = unpackPair (ctxt_unpack, unpack_category),
    ret_schema = packBytes,
    function = fn (context, category) => Experience.declared_digest context category,
    timeout = NONE
  }

fun make_declared_keys_callback (ctxt_unpack : context_unpacker)
    : Remote_Procedure_Calling.callback' =
  Remote_Procedure_Calling.mk_callback {
    name = \<^unchecked_name>\<open>Experience.declared_keys\<close>,
    on_interrupt = Remote_Procedure_Calling.Reraise,
    arg_schema = unpackPair (ctxt_unpack, unpack_category),
    ret_schema = packPair (packBytes, packList Universal_Key.pack_universal_key),
    function = fn (context, category) =>
      (Experience.declared_digest context category,
       map #1 (Experience.declared context category)),
    timeout = NONE
  }

(*the records of the keys declared in the context, after the theory hashes of
  their recorded theories are stored (the registry's one write path)*)
fun declared_records context keys =
  let
    val records =
      (Experience.declared context Experience.Proof @
        Experience.declared context Experience.Formalization)
      |> filter (member (op =) keys o #1)
    val _ =
      records |> map #3 |> distinct (op =)
      |> List.app (fn thy_name =>
           Theory_Hash_Store.store_theory_hash
             (Theory.resolve_theory (Context.proof_of context) (thy_name, Position.none)))
  in
    records |> map (fn (uk, {name, when_to_use, experience, goal_patterns, ...}
                             : Experience.declaration, thy_name) =>
      (uk, name, when_to_use, experience, distinct (op =) (map #1 goal_patterns),
       (thy_name, Theory_Hash.hash_of_long context thy_name)))
  end

fun make_declared_records_callback (ctxt_unpack : context_unpacker)
    : Remote_Procedure_Calling.callback' =
  Remote_Procedure_Calling.mk_callback {
    name = \<^unchecked_name>\<open>Experience.declared_records\<close>,
    on_interrupt = Remote_Procedure_Calling.Reraise,
    arg_schema = unpackPair (ctxt_unpack, unpackList Universal_Key.unpack_universal_key),
    ret_schema = packList (packTuple6 (Universal_Key.pack_universal_key, packString, packString,
                   packString, packList packString, packPair (packString, packBytes))),
    function = fn (context, keys) => declared_records context keys,
    timeout = NONE
  }

fun make_constants_callback filter_opt (ctxt_unpack : context_unpacker)
    : Remote_Procedure_Calling.callback' =
  mk_enumeration_callback \<^unchecked_name>\<open>Context.constants\<close> ctxt_unpack
    (fn (context, (target_thy_opt, the_theory_only, exclude,
                    _, type_pat_strs, theories_include, name_contains, limit, _, _)) =>
      let
        val ctx = resolve_ctx context target_thy_opt
        val target_name = Context.theory_long_name (Context.theory_of ctx)
        val key_of = #1 o Universal_Key.key_of_constant ctx
        val space = Consts.space_of (Context.cases Sign.consts_of Proof_Context.consts_of ctx)
        val exclude_set = if the_theory_only then NONE
                          else SOME (Strhashtab.make_set exclude)
        val (include_pred, include_warnings) = mk_include_filter context theories_include
        val (_, type_pats, warnings) = parse_patterns context ([], type_pat_strs)
        val const_pat_filter = mk_const_pattern_matcher ctx type_pats
        val name_filter = mk_name_filter name_contains
        val entries = ns_filter ctx limit key_of space target_name exclude_set include_pred
                    (fn name => const_pat_filter name andalso name_filter name) filter_opt
      in (entries, include_warnings @ warnings) end)

(* Match constituent theories in the resolved context.  Include warnings
   refer to the theories loaded in the original request context. *)
fun mk_thm_scope_filter context ctx the_theory_only exclude theories_include =
  let
    val target_name = Context.theory_long_name (Context.theory_of ctx)
    val exclude_set = if the_theory_only then NONE else SOME (Strhashtab.make_set exclude)
    val (include_pred, warnings) = mk_include_filter context theories_include
    fun scope_ok [] = true
      | scope_ok theories =
          (case exclude_set of
            NONE => member (op =) theories target_name
          | SOME es => not (forall (Strhashtab.defined es) theories)) andalso
          exists include_pred theories
  in (scope_ok, warnings) end

(* Shared engine for theorem-like entities (theorems + the four rule kinds).
   Two passes over a single key_seen / name_memo:
     (1) LIVE: candidates produced by `mk_live` (a (display, filter_name, thm,
         is_local) 4-tuple list; no position).  Folded first so a live hit wins the uk on overlap
         (live-first), seeding key_seen.  filter_opt (applied to ctx once per
         invocation) + constituent scope + prop/type pattern + target_type are
         applied here per candidate.
     (2) CACHED: cache_opt's pre-filtered cached_thm_entry list (infra already removed
         at build time, so filter_opt is NOT re-applied), with the query-specific
         filters + resolve_name (drops stale dynamic members), is_local = false.
   key_of computes the (kind-tagged) universal key for LIVE candidates; cached entries
   carry their own uk.  target_type_str = "" => no target-type filter (theorems case). *)
fun make_thm_like_callback cb_name key_of mk_live filter_opt cache_opt
    (ctxt_unpack : context_unpacker) : Remote_Procedure_Calling.callback' =
  mk_enumeration_callback cb_name ctxt_unpack
    (fn (context, (target_thy_opt, the_theory_only, exclude,
                    term_pat_strs, type_pat_strs, theories_include, name_contains, limit,
                    target_type_str, _)) =>
      let
        val ctx = resolve_ctx context target_thy_opt
        val thy = Context.theory_of ctx
        val facts = Context.cases Global_Theory.facts_of Proof_Context.facts_of ctx
        val (scope_ok, include_warnings) =
          mk_thm_scope_filter context ctx the_theory_only exclude theories_include
        val ctxt = Context.cases Proof_Context.init_global I ctx
        val (term_pats, type_pats, warnings) = parse_patterns ctx (term_pat_strs, type_pat_strs)
        val prop_matches = mk_prop_pattern_matcher ctxt term_pats type_pats
        val (target_type_opt, target_type_warnings) = parse_target_type ctx target_type_str
        val target_type_filter = mk_target_type_filter ctx target_type_opt
        val name_filter = mk_name_filter name_contains
        val live_filter = Option.map (fn f => f ctx) filter_opt
        val key_seen = Bytehashtab.empty 128
        (* per-query memo for live display-name resolution: coll -> member thms *)
        val name_memo : thm list Strhashtab.table = Strhashtab.empty 16

        (* --- LIVE pass --- *)
        val snapshot = Option.map #2 cache_opt
        val live = mk_live {ctx = ctx, thy = thy, facts = facts, snapshot = snapshot}
        val (live_entries, _) =
          fold (fn (disp, filt_name, thm, is_local) => fn (acc, remaining) =>
            (* filters ordered cheap-to-expensive: filter_opt (infra: name + blacklist)
               before prop_matches / target_type_filter which walk the whole prop. *)
            if remaining = 0 then (acc, 0)
            else if not (name_filter disp) then (acc, remaining)
            else if not (scope_ok (map #1 (#2 (Universal_Key.thm_constituents ctx thm))))
                 then (acc, remaining)
            else if not (case live_filter of NONE => true | SOME f => f (filt_name, thm))
                 then (acc, remaining)
            else if not (prop_matches (Thm.full_prop_of thm)) then (acc, remaining)
            else if not (target_type_filter thm) then (acc, remaining)
            else
              let val k = key_of ctx thm
              in if Bytehashtab.defined key_seen k then (acc, remaining)
                 else (Bytehashtab.update key_seen (k, ());
                       ({uk = k, name = disp, is_local = is_local} :: acc, remaining - 1))
              end) live ([], limit)

        (* --- CACHED pass: query-specific filters only --- *)
        val remaining_after_live =
          if limit < 0 then ~1 else Int.max (0, limit - length live_entries)
        val cached_entries = case cache_opt of
            NONE => []
          | SOME (cached, _) =>
              if remaining_after_live = 0 then []
              else
              let val (results, _) = fold (fn (entry : cached_thm_entry) => fn (acc, remaining) =>
                    if remaining = 0 then (acc, 0)
                    else if not (scope_ok (#theories entry)) then (acc, remaining)
                    else if not (name_filter (bare_name (#name entry))) then (acc, remaining)
                    else if not (prop_matches (Thm.full_prop_of (#thm entry))) then (acc, remaining)
                    else if not (target_type_filter (#thm entry)) then (acc, remaining)
                    else if Bytehashtab.defined key_seen (#uk entry) then (acc, remaining)
                    else (case resolve_name name_memo ctx (#name entry) (#thm entry) of
                            (* stale member: gone from its collection since the
                               snapshot => drop it, keep `remaining` so the slot
                               goes to the next valid candidate. *)
                            NONE => (acc, remaining)
                          | SOME nm =>
                              (Bytehashtab.update key_seen (#uk entry, ());
                               (* cached = snapshot/global fact => not proof-local *)
                               ({uk = #uk entry, name = nm, is_local = false} :: acc,
                                remaining - 1))))
                  cached ([], remaining_after_live)
              in results end

        val entries = rev live_entries @ rev cached_entries
      in (entries, include_warnings @ warnings @ target_type_warnings) end)

(* theorems: live = the uncached delta (facts in the query context not in the prep
   snapshot, i.e. proof-context-local, is_local = true); display name = name(i) for a
   member of a fact with several theorems (Thm_Name.make_list), filter name = the bare
   fact name. *)
fun make_theorems_callback filter_opt cache_opt (ctxt_unpack : context_unpacker)
    : Remote_Procedure_Calling.callback' =
  make_thm_like_callback \<^unchecked_name>\<open>Context.theorems\<close> (Universal_Key.key_of_theorem' NONE)
    (fn {ctx = _, thy, facts, snapshot} =>
       let val uncached = case snapshot of
               NONE => Facts.dest_static false [] facts
             | SOME cf => Facts.dest_static false [cf] facts
       in maps (fn (name, thms) =>
            case accessible_entry_of_fact facts name of
              NONE => []
            | SOME _ =>
                Thm_Name.make_list (name, thms)
                |> map (fn (nm, thm) => (Thm_Name.print nm, name, Thm.transfer thy thm, true)))
          uncached
       end)
    filter_opt cache_opt ctxt_unpack

fun make_types_callback filter_opt (ctxt_unpack : context_unpacker)
    : Remote_Procedure_Calling.callback' =
  mk_enumeration_callback \<^unchecked_name>\<open>Context.types\<close> ctxt_unpack
    (fn (context, (target_thy_opt, the_theory_only, exclude, _, _, theories_include, name_contains, limit, _, _)) =>
      let
        val ctx = resolve_ctx context target_thy_opt
        val target_name = Context.theory_long_name (Context.theory_of ctx)
        val key_of = #1 o Universal_Key.key_of_type ctx
        val space = Context.cases Sign.type_space Proof_Context.type_space ctx
        val exclude_set = if the_theory_only then NONE
                          else SOME (Strhashtab.make_set exclude)
        val (include_pred, include_warnings) = mk_include_filter context theories_include
      in (ns_filter ctx limit key_of space target_name exclude_set include_pred (mk_name_filter name_contains) filter_opt, include_warnings) end)

fun make_classes_callback filter_opt (ctxt_unpack : context_unpacker)
    : Remote_Procedure_Calling.callback' =
  mk_enumeration_callback \<^unchecked_name>\<open>Context.classes\<close> ctxt_unpack
    (fn (context, (target_thy_opt, the_theory_only, exclude, _, _, theories_include, name_contains, limit, _, _)) =>
      let
        val ctx = resolve_ctx context target_thy_opt
        val target_name = Context.theory_long_name (Context.theory_of ctx)
        val key_of = #1 o Universal_Key.key_of_class ctx
        val space = Context.cases Sign.class_space Proof_Context.class_space ctx
        val exclude_set = if the_theory_only then NONE
                          else SOME (Strhashtab.make_set exclude)
        val (include_pred, include_warnings) = mk_include_filter context theories_include
      in (ns_filter ctx limit key_of space target_name exclude_set include_pred (mk_name_filter name_contains) filter_opt, include_warnings) end)

fun make_locales_callback filter_opt (ctxt_unpack : context_unpacker)
    : Remote_Procedure_Calling.callback' =
  mk_enumeration_callback \<^unchecked_name>\<open>Context.locales\<close> ctxt_unpack
    (fn (context, (target_thy_opt, the_theory_only, exclude, _, _, theories_include, name_contains, limit, _, _)) =>
      let
        val ctx = resolve_ctx context target_thy_opt
        val target_name = Context.theory_long_name (Context.theory_of ctx)
        val key_of = #1 o Universal_Key.key_of_locale ctx
        val space = Locale.locale_space (Context.theory_of ctx)
        val exclude_set = if the_theory_only then NONE
                          else SOME (Strhashtab.make_set exclude)
        val (include_pred, include_warnings) = mk_include_filter context theories_include
      in (ns_filter ctx limit key_of space target_name exclude_set include_pred (mk_name_filter name_contains) filter_opt, include_warnings) end)

fun make_theorem_collection_callback collection_member_thms filter_opt
    (ctxt_unpack : context_unpacker)
    : Remote_Procedure_Calling.callback' =
  mk_enumeration_callback \<^unchecked_name>\<open>Context.theorem_collection\<close> ctxt_unpack
    (fn (context, (target_thy_opt, the_theory_only, exclude,
                             term_pat_strs, type_pat_strs,
                             theories_include, name_contains, limit, _, _)) =>
      let
        val ctx = resolve_ctx context target_thy_opt
        val target_name = Context.theory_long_name (Context.theory_of ctx)
        val key_of = #1 o Universal_Key.key_of_theorem_collection ctx
        val ctxt = Context.cases Proof_Context.init_global I ctx
        val facts = Proof_Context.facts_of ctxt
        val space = Facts.space_of facts
        val exclude_set = if the_theory_only then NONE
                          else SOME (Strhashtab.make_set exclude)
        val (include_pred, include_warnings) = mk_include_filter context theories_include
        val name_filter = mk_name_filter name_contains
        (* Pattern gate (applies uniformly to both the augmented and the explicit
           kinds:[named theorem bundles] paths): when term/type patterns are present,
           keep a bundle if ANY of its non-infra members' props match.  Gate on
           the PARSED patterns, not the raw strings: a total parse failure then degrades
           to a genuine no-op (matcher = K true) like the theorems engine, instead of a
           gate that would still drop unmapped bundles.  Empty/unparseable patterns
           never touch the member map.

           Why ANY (>= 1) rather than a member-fraction: a named_theorems bundle is a
           single citable entity standing for its whole topic, and its members are
           heterogeneous (e.g. continuous_intros has 313 members spanning openness/
           closedness/continuity).  No specific pattern can match a large fraction of
           such a bundle, so a proportional ">= half" gate structurally hides exactly
           the big, useful bundles; one relevant member already means the bundle is the
           right tool to surface.  Noise stays bounded: infra mega-bundles (simp/intro/
           dest) are excluded upstream, only a handful of topical bundles remain, and
           semantic ranking still orders whatever passes. *)
        val (term_pats, type_pats, pattern_warnings) =
          parse_patterns ctx (term_pat_strs, type_pat_strs)
        val has_real_patterns = not (null term_pats andalso null type_pats)
        val matches = mk_prop_pattern_matcher ctxt term_pats type_pats
        fun any_member_matches name =
          if not has_real_patterns then true
          else
            (* Lazy.force builds the member map on first patterned query and memoizes;
               the no-pattern path above never reaches here, so unpatterned queries
               pay nothing. *)
            (case Strhashtab.lookup (Lazy.force collection_member_thms) name of
               NONE => false  (* no cached members => not shown under patterns *)
             | SOME thms => exists (matches o Thm.full_prop_of) thms)
        (* Any dynamic fact is a theorem collection (a named_theorems or a raw
           add_thms_dynamic collection like derivative_eq_intros); Facts.is_dynamic
           is a cheap, no-content prefilter that identifies all of them.  any_member_matches
           runs last and consults only the prep-built map (no live collection eval). *)
        val extra_filter = fn name =>
          name_filter name andalso Facts.is_dynamic facts name andalso any_member_matches name
      in (ns_filter ctx limit key_of space target_name exclude_set include_pred extra_filter filter_opt,
          include_warnings @ pattern_warnings) end)

fun make_methods_callback filter_opt (ctxt_unpack : context_unpacker)
    : Remote_Procedure_Calling.callback' =
  mk_enumeration_callback \<^unchecked_name>\<open>Context.methods\<close> ctxt_unpack
    (fn (context, (target_thy_opt, the_theory_only, exclude, _, _, theories_include, name_contains, limit, _, _)) =>
      let
        val ctx = resolve_ctx context target_thy_opt
        val target_name = Context.theory_long_name (Context.theory_of ctx)
        val key_of = #1 o Universal_Key.key_of_method ctx
        val space = Method.method_space ctx
        val exclude_set = if the_theory_only then NONE
                          else SOME (Strhashtab.make_set exclude)
        val (include_pred, include_warnings) = mk_include_filter context theories_include
      in (ns_filter ctx limit key_of space target_name exclude_set include_pred (mk_name_filter name_contains) filter_opt, include_warnings) end)

fun make_theory_long_name_callback (ctxt_unpack : context_unpacker)
    : Remote_Procedure_Calling.callback' =
  Remote_Procedure_Calling.mk_callback {
    name = \<^unchecked_name>\<open>Context.the_theory_long_name\<close>,
    on_interrupt = Remote_Procedure_Calling.Reraise,
    arg_schema = ctxt_unpack,
    ret_schema = packString,
    function = fn context =>
      Context.theory_long_name (Context.theory_of context),
    timeout = NONE
  }

fun make_entries_of_names_callback (ctxt_unpack : context_unpacker)
    : Remote_Procedure_Calling.callback' =
  Remote_Procedure_Calling.mk_callback {
    name = \<^unchecked_name>\<open>Context.entries_of_names\<close>,
    on_interrupt = Remote_Procedure_Calling.Reraise,
    arg_schema = unpackPair (ctxt_unpack,
                   unpackList (unpackPair (Universal_Key.unpack_entity_kind, unpackString))),
    ret_schema = packList (packOption (packTuple4 (Universal_Key.pack_universal_key,
                   packString, pack_pos, packBool))),
    function = fn (context, items) =>
      map (Option.map (fn {uk, name, pos, is_local} => (uk, name, pos, is_local))
           o entry_of_name context) items,
    timeout = NONE
  }

fun make_theory_long_name_and_path_callback (ctxt_unpack : context_unpacker)
    : Remote_Procedure_Calling.callback' =
  Remote_Procedure_Calling.mk_callback {
    name = \<^unchecked_name>\<open>Context.theory_long_name_and_path\<close>,
    on_interrupt = Remote_Procedure_Calling.Reraise,
    arg_schema = unpackPair (ctxt_unpack, unpackString),
    ret_schema = packPair (packString, packString),
    function = fn (context, name) =>
      let
        val thy = Theory.resolve_theory (Context.proof_of context) (name, Position.none)
      in
        (Context.theory_long_name thy, File.platform_path (Theory_Hash.get_theory_path thy))
      end,
    timeout = NONE
  }

(* Introduction / elimination / induction / case-split rule callbacks, sharing the
   theorems engine (make_thm_like_callback).  The live source has two sub-sources
   folded in pinned order (Source-1 before Source-2) so a classical-net hit wins the
   uk on overlap:
     Source-1 = the classical / Induct net (extract_net), bare thms named by their
       name hint (no-hint thms dropped — ~330 anonymous claset rules); the filter
       judges the hint's fact name (the printed `name(i)` names no fact), and
       is_local is Source-2's, false when no fact has that name.  extract_net is
       given by the caller because Classical requires HOL (not available Pure-level).
     Source-2 = the live DELTA of static rule facts not in the prep snapshot (i.e.
       proof-context-local rule facts), name-suffix matched by name_pred and shape-
       gated by shape_ok, fact-position named Thm_Name.print(name,i), is_local derived
       from theory ownership (is_local_entry: empty owning theory => proof-local).
   The bulk of static rule facts live in cache_opt (built once at prep), surfaced by
   make_thm_like_callback's cached pass; the snapshot Facts.T pins Source-2's delta. *)
local
fun make_rules_callback cb_name key_of extract_net name_pred shape_ok
    filter_opt cache_opt ctxt_unpack =
  make_thm_like_callback cb_name (key_of NONE)
    (fn {ctx, thy, facts, snapshot} =>
       let
         val seen : unit Strhashtab.table = Strhashtab.empty 128
         (* Source-1: classical / Induct net (full each query) *)
         val src1 = extract_net ctx
           |> map_filter (fn thm =>
               let val thm = Thm.transfer thy thm in
                 if not (Thm.has_name_hint thm) then NONE
                 else
                   let val (name, i) = Thm.get_name_hint thm
                       val name_str = Thm_Name.print (name, i)
                       val is_local =
                         (case entry_of_fact facts name of
                           SOME e => is_local_entry e
                         | NONE => false)
                   in if Strhashtab.defined seen name_str then NONE
                      else
                        (Strhashtab.update seen (name_str, ());
                         SOME (name_str, name, thm, is_local))
                   end
               end)
         (* Source-2: live delta of static rule facts (proof-local), name+shape gated *)
         val delta = case snapshot of
             NONE => Facts.dest_static false [] facts
           | SOME cf => Facts.dest_static false [cf] facts
         val src2 = delta
           |> maps (fn (name, thms) =>
               if not (name_pred name) then []
               else case accessible_entry_of_fact facts name of
                 NONE => []
               | SOME e =>
                     let val is_local = is_local_entry e
                         (* index over the FULL thm list (shape drop AFTER indexing),
                            matching the collect side so coll/query names align. *)
                         val n = length thms
                     in map_index (fn (i, thm) =>
                          let val thm' = Thm.transfer thy thm
                              val disp = Thm_Name.print (name, if n = 1 then 0 else i + 1)
                          in if not (shape_ok thm') then NONE
                             else if Strhashtab.defined seen disp then NONE
                             else (Strhashtab.update seen (disp, ());
                                   SOME (disp, name, thm', is_local))
                          end) thms |> map_filter I
                     end)
       in src1 @ src2 end)
    filter_opt cache_opt ctxt_unpack
in
fun make_introduction_rules_callback extract_net name_pred shape_ok =
  make_rules_callback \<^unchecked_name>\<open>Context.introduction_rules\<close>
    Universal_Key.key_of_introduction_rule' extract_net name_pred shape_ok
fun make_elimination_rules_callback extract_net name_pred shape_ok =
  make_rules_callback \<^unchecked_name>\<open>Context.elimination_rules\<close>
    Universal_Key.key_of_elimination_rule' extract_net name_pred shape_ok
fun make_induction_rules_callback extract_net name_pred shape_ok =
  make_rules_callback \<^unchecked_name>\<open>Context.induction_rules\<close>
    Universal_Key.key_of_induction_rule' extract_net name_pred shape_ok
fun make_case_split_rules_callback extract_net name_pred shape_ok =
  make_rules_callback \<^unchecked_name>\<open>Context.case_split_rules\<close>
    Universal_Key.key_of_case_split_rule' extract_net name_pred shape_ok
end

end (*local*)

end
