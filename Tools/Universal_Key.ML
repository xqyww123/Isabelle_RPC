(*
  Universal Keys
  ==============

  A universal key is a Word8Vector.vector that uniquely identifies an Isabelle
  entity (theory, constant, theorem, type, class, or locale) across sessions.
  Keys are used as persistent identifiers in external stores (e.g. embedding
  databases) so that entries survive Isabelle restarts.

  Key format
  ----------

  Theory keys are just the 16-byte theory hash from Theory_Hash.hash_of.

  Entity keys have the layout:

    <theory_hash (16 bytes)> <tag (1 byte)> <entity (variable)>

  - theory_hash: 16-byte hash from Theory_Hash.hash_of, identifying the
    theory that defines the entity.  Works for both heap and non-heap theories.
    Exception: for theorem/rule entities the defining theory is in general
    unrecoverable (empirically: the name hint may be absent, the certificate
    theory is overwritten by whoever retrieves the thm, the derivation id is
    <none>, the tags carry no provenance).  Their theory_hash is instead the
    XOR of the theory hashes of the proposition's *constituent* theories —
    the defining theories of all constants, type constructors and sort
    classes occurring in Thm.prop_of (every name thm128 digests) — making the
    key computable from the thm alone and stable along whatever path the thm
    is reached.
    See "Constituent theories" in the implementation.
  - tag: 1-byte entity kind discriminator:
      0x01 = Constant, 0x02 = Theorem,
      0x03 = Type, 0x04 = Class, 0x05 = Locale,
      0x06 = Theorem_Collection, 0x07 = Method,
      0x08 = Experience (an agent-written one's key is computed in Python,
             a declared one's in experience.ML),
      0x12 = Introduction_Rule, 0x22 = Elimination_Rule,
      0x32 = Induction_Rule, 0x42 = Case_Split_Rule
  - entity: variable-length payload identifying the entity within its theory.

  Key sizes
  ---------

  - Theory keys:           16 bytes  (hash only)
  - Namespace entity keys: 17 + |name| bytes  (constant, type, class, locale,
                                                named_theorems, method)
  - Theorem keys:          32 bytes  (16 + 1 + 15, always)
  - Intro/Elim rule keys:  32 bytes  (same layout as theorem keys)
  - Induct/Cases rule keys: 32 bytes (same layout as theorem keys)

  Theorem keys (and introduction/elimination rule keys) use the first 15 bytes
  of the 128-bit term digest (Term_Digest.thm128) as entity payload,
  guaranteeing a fixed 32-byte key.

  Theorem/rule theory keys: the XOR scheme
  -----------------------------------------

  This is the one place where the 16-byte prefix is NOT a real theory hash, so
  the consequences are spelled out here:

  - Constituent theories.  The prefix is the XOR of the theory hashes of the
    proposition's constituent theories — the defining theory of every constant,
    type constructor and sort class in Thm.prop_of: every name thm128 hashes, so
    two propositions that share a digest and a prefix are the same proposition.
    A constant/type/class's defining theory is read off its Name_Space entry
    (#theory_long_name), the same source key_of_ns_entity uses, and is
    therefore a theory LONG name.  NOT the leading qualifier of the internal
    name: that qualifier is a theory BASE name, and
    1,652 of AFP-ALL-4's 10,614 theories share one with another theory
    (BUG_UNIVERSAL_KEY_SHORT_NAME.md).

    The key is therefore a function of the proposition and of the CONE it is read
    in, not of the path the thm was reached along.  Within one cone a theory base
    name is unique by construction — Context.eq_thy_consistent
    (Pure/context.ML:380-383 in eq_thy_consistent, 385-388 in extend_ancestors,
    390 in val merge_ancestors) rejects two ancestors that share one — so two
    contexts over the same ancestor set agree, in either resolution order.
    (See compute_constituents below.)

  - LSB / WIP.  Hashes are XORed in full; the result's byte-0 LSB is then OR'd
    with the constituents' LSBs, so a key is WIP iff any constituent theory is
    WIP.  (Masking byte 0 before XOR would be redundant: the final OR dominates
    its parity.)  An empty constituent set yields the all-zero prefix.

  - Addressing (load-bearing for the Python store).  A namespace entity's prefix
    IS its defining theory's hash, so "which theory owns this entry" is read off
    the prefix.  A theorem/rule prefix is an XOR PSEUDO-theory that matches no
    real theory, so theory membership — for deletion and for hash-change
    migration — must instead be decided from the constituent list stored in the
    record (carried out of ML as build_entries' provenance).  Prefix range scans
    (e.g. migrating a theory's entries) must therefore SKIP theorem/rule keys and
    handle them by recomputing the XOR from the constituent list.

  - Degeneration.  A thm with a single constituent theory T has a prefix equal
    to T's hash byte-for-byte, indistinguishable by prefix alone from T's own
    keys.  Operations that range over a theory's keys by prefix must therefore
    discriminate theorem/rule keys (by tag/length), never trust the prefix.
*)
signature UNIVERSAL_KEY = sig

type context_unpacker = Context.generic MessagePackBinIO.Unpack.unpacker
val static_context_unpacker : Context.generic -> context_unpacker

eqtype universal_key
type fully_quantified_name = string
type theory_long_name = string

datatype entity_kind = ConstantK | TheoremK | TypeK | ClassK | LocaleK
                     | Theorem_CollectionK | MethodK
                     | IntroductionRuleK | EliminationRuleK
                     | InductionRuleK | CaseSplitRuleK

datatype entity =
      Constant of fully_quantified_name
    | Theorem  of thm
    | Named_Theorem of fully_quantified_name
    | Type     of fully_quantified_name
    | Class    of fully_quantified_name
    | Locale   of fully_quantified_name
    (* NB: Theorem_Collection is a named-collection entity (tag 0x06) covering
       any dynamic fact (named_theorems and raw add_thms_dynamic collections
       like derivative_eq_intros), distinct from Named_Theorem (singular) above
       which is the name-carrying variant of a Theorem (tag 0x02). *)
    | Theorem_Collection of fully_quantified_name
    | Method   of fully_quantified_name
    | Introduction_Rule of thm
    | Named_Introduction_Rule of fully_quantified_name
    | Elimination_Rule of thm
    | Named_Elimination_Rule of fully_quantified_name
    | Induction_Rule of thm
    | Named_Induction_Rule of fully_quantified_name
    | Case_Split_Rule of thm
    | Named_Case_Split_Rule of fully_quantified_name

val hasher : universal_key -> word

structure UK_Table : HASH_TABLE where type key = universal_key

val key_of_theory'  : theory -> universal_key
val key_of_theory   : Context.generic -> xstring -> universal_key * string
(* The third component of the six name-kind functions: the position of the
   name-space entry the key comes from; NONE for a fixed variable. *)
val key_of_constant : Context.generic -> xstring -> universal_key * string * Position.T option
(* Propositions matched exactly, bound-variable names included. *)
type thm_uk_cache
val new_thm_uk_cache : unit -> thm_uk_cache
(* The fifth component is the DISPLAY name: full_name with the selected
   member's index appended for a multi-theorem fact, the bare full_name for a
   singleton -- the same rule key_of_theorems_tagged renders.  It is what the
   by-name query paths hand Python as the live name
   (DYNAMIC_MEMBER_NAMING_PLAN.md §2.1); full_name (the fourth component)
   stays the bare interned name, which is what is_global must be computed
   from and what the other consumers key on. *)
val key_of_theorem  : thm_uk_cache option -> Context.generic -> xstring
                    -> universal_key * thm * bool * string * string
val key_of_theorem' : thm_uk_cache option -> Context.generic -> thm -> universal_key
val key_of_type     : Context.generic -> xstring -> universal_key * string * Position.T option
val key_of_class    : Context.generic -> xstring -> universal_key * string * Position.T option
val key_of_locale   : Context.generic -> xstring -> universal_key * string * Position.T option
val key_of_theorem_collection : Context.generic -> xstring -> universal_key * string * Position.T option
val key_of_method   : Context.generic -> xstring -> universal_key * string * Position.T option
val key_of_introduction_rule  : thm_uk_cache option -> Context.generic -> xstring
                              -> universal_key * string
val key_of_introduction_rule' : thm_uk_cache option -> Context.generic -> thm -> universal_key
val key_of_elimination_rule   : thm_uk_cache option -> Context.generic -> xstring
                              -> universal_key * string
val key_of_elimination_rule'  : thm_uk_cache option -> Context.generic -> thm -> universal_key
val key_of_induction_rule     : thm_uk_cache option -> Context.generic -> xstring
                              -> universal_key * string
val key_of_induction_rule'    : thm_uk_cache option -> Context.generic -> thm -> universal_key
val key_of_case_split_rule    : thm_uk_cache option -> Context.generic -> xstring
                              -> universal_key * string
val key_of_case_split_rule'   : thm_uk_cache option -> Context.generic -> thm -> universal_key
val key_of          : thm_uk_cache option -> Context.generic -> entity -> universal_key
(* key_of'' pre-captures name spaces from the context, returning a closure.
   Use when computing keys for many entities from the same context. *)
val key_of''        : thm_uk_cache option -> Context.generic -> entity -> universal_key

(* Shared wording for "fact name resolves, but the requested member index is
   past the end".  `tail` is spliced inside the parenthesis, after "theorems",
   so a caller working in a proof context can append " here". *)
val out_of_range_msg : string -> int -> int -> string -> string

(* The 15-byte entity payload of theorem keys (tag 0x02), as a standalone
   content fingerprint: thm_digest15 computes it for an arbitrary thm (no name
   hint or theory resolution involved), theorem_key_digest extracts it back
   from a theorem universal key (NONE for any other key shape).  Two keys'
   payloads agree iff the underlying propositions have equal thm128 prefixes.
   The payload compares cleanly across theories; the 16-byte prefix does not
   (it is an XOR pseudo-theory — use constituents_of for theory membership).
   Single source of truth for the payload layout; keep in sync with
   build_key/ent_digest128_15 below. *)
val thm_digest15        : thm -> Word8Vector.vector
val theorem_key_digest  : universal_key -> Word8Vector.vector option
(* the 32-byte key <theory hash> <tag> <first 15 bytes of the digest>, the shape of
   theorem, rule and experience keys *)
val key_of_digest128    : Theory_Hash.hash -> Word8.word -> Term_Digest.digest128 -> universal_key
(* O(1) re-tag of a 32-byte thm-shaped key (theorem or any rule kind) to another
   kind, by overwriting tag byte 16.  Because build_thm_key makes ONLY byte 16
   tag-dependent (the 16-byte thy_hash and 15-byte thm128 payload depend solely on
   the thm), retag_thm_key uk tag is byte-identical to key_of_<that kind>' for the
   same thm — including the anonymous all-zero-thy_hash case.  Tag bytes are the
   entity_kind_int values (theorem 0x02, intro 0x12, elim 0x22, induct 0x32,
   case 0x42).  NB: this deliberately does NOT replicate build_thm_key's
   constituents_registry write — safe ONLY because every consumer of a retag'd
   rule uk is a thm-carrying entity that recomputes constituents via
   thm_constituents, never the Named_* registry branch; routing a retag'd uk
   through a Named_* constructor or calling constituents_of on it would hit a hard
   error (see registry_constituents in semantic_store.ML). *)
val retag_thm_key       : universal_key -> Word8.word -> universal_key

(* Constituent theories of a thm's proposition: the XOR theory hash (the
   16-byte theory-key component of theorem/rule keys) together with the
   sorted (theory long name, theory hash) list it was XORed from. *)
type constituent = theory_long_name * Theory_Hash.hash
(* The two ways the computation can be less than exact, so callers can gate on them:
   - `skipped`: internal names with no entry in their name space.  Each contributes
     nothing to the XOR and nothing to the constituent list.  A batch is exact iff
     its total is 0.
   - `empty_name_fallback`: some entry carried no theory name (proof-local and
     global_naming declarations) and default_thy_long_name substituted the reading
     context's own theory, making the result a function of that context rather than
     of the proposition alone.  thm_constituents refuses to cache such a result. *)
type constituents_report = {skipped : int, empty_name_fallback : bool}
(* Running totals over every compute_constituents call in this process, so a batch
   too deep to thread a report out of (key construction) can still gate: its
   constituent sets are complete iff #skipped has not moved. *)
val constituents_totals : unit -> {skipped : int, empty_name_fallback : int}
(* Identity of the constituents cache a theory shares.  NONE means the theory
   carries no cache — every theory of a heap built before this code.  Two theories
   with the same id share one cache; a different id means the cache was forked or
   freshly merged.  Diagnostic only. *)
val cache_scope_id : theory -> int option
val thm_constituents : Context.generic -> thm
                     -> Theory_Hash.hash * constituent list * constituents_report
(* Constituent theories of an arbitrary term (the defining theories of its
   constants, type constructors and sort classes), same XOR-hash + sorted
   (long name, hash) list as thm_constituents.  Exposed for experience-memory
   keys, whose patterns are bare terms, not thms. *)
val compute_constituents : Context.generic -> term
                         -> Theory_Hash.hash * constituent list * constituents_report
(* Constituent list of a theorem/rule key built earlier in this session
   (populated as a side effect of key construction); NONE for any other key
   shape, or a thm/rule key not yet built in this session. *)
val constituents_of : universal_key -> constituent list option
(* The XOR/WIP fold shared by every XOR-prefixed kind: XOR of the hashes, then
   byte 0's LSB forced to the OR of the hashes' LSBs (WIP iff any is WIP).
   Mirrored by xor_theory_prefix in universal_key.py — keep the two in sync. *)
val xor_theory_prefix : Theory_Hash.hash list -> Theory_Hash.hash

(* Resolve an xname that may already be a declared full internal name (whose
   accesses are all shadowed): prefer it verbatim; otherwise intern normally.
   See the comment at the definition. *)
val intern_declared : Name_Space.T -> xstring -> string

val make_universal_key_callback  : context_unpacker -> Remote_Procedure_Calling.callback'
val make_universal_key_callback' : thm_uk_cache option -> context_unpacker -> Remote_Procedure_Calling.callback'
val make_key_of_theorems_callback' : thm_uk_cache option -> context_unpacker -> Remote_Procedure_Calling.callback'

val pack_universal_key : universal_key MessagePackBinIO.Pack.packer
val unpack_universal_key : universal_key MessagePackBinIO.Unpack.unpacker

val entity_kind_int : entity -> int
(* The wire kind-int of a kind, and its inverse (NONE for an unknown int); the
   single source of truth that pack_entity_kind' and unpack_entity_kind use. *)
val int_of_entity_kind : entity_kind -> int
val entity_kind_of_int : int -> entity_kind option
val pack_entity_kind : entity MessagePackBinIO.Pack.packer
val pack_entity_kind' : entity_kind MessagePackBinIO.Pack.packer
val unpack_entity_kind : entity_kind MessagePackBinIO.Unpack.unpacker
val pack_entity : entity MessagePackBinIO.Pack.packer
val unpack_entity : entity MessagePackBinIO.Unpack.unpacker

end

structure Universal_Key : UNIVERSAL_KEY = struct

type context_unpacker = Context.generic MessagePackBinIO.Unpack.unpacker

fun static_context_unpacker (ctx: Context.generic) : context_unpacker =
  fn src => let val (_, src') = MessagePackBinIO.Unpack.unpackUnit src
            in (ctx, src') end

type fully_quantified_name = string
type theory_long_name = string
datatype entity_kind = ConstantK | TheoremK | TypeK | ClassK | LocaleK
                     | Theorem_CollectionK | MethodK
                     | IntroductionRuleK | EliminationRuleK
                     | InductionRuleK | CaseSplitRuleK
datatype entity =
      Constant of fully_quantified_name
    | Theorem  of thm
    | Named_Theorem of fully_quantified_name
    | Type     of fully_quantified_name
    | Class    of fully_quantified_name
    | Locale   of fully_quantified_name
    (* NB: Theorem_Collection is a named-collection entity (tag 0x06) covering
       any dynamic fact (named_theorems and raw add_thms_dynamic collections
       like derivative_eq_intros), distinct from Named_Theorem (singular) above
       which is the name-carrying variant of a Theorem (tag 0x02). *)
    | Theorem_Collection of fully_quantified_name
    | Method   of fully_quantified_name
    | Introduction_Rule of thm
    | Named_Introduction_Rule of fully_quantified_name
    | Elimination_Rule of thm
    | Named_Elimination_Rule of fully_quantified_name
    | Induction_Rule of thm
    | Named_Induction_Rule of fully_quantified_name
    | Case_Split_Rule of thm
    | Named_Case_Split_Rule of fully_quantified_name
type caching_key = entity * theory_long_name
type universal_key = Word8Vector.vector
val hasher = Hashers.bitvec

fun resolve_theory context name =
  Theory.resolve_theory (Context.proof_of context) (name, Position.none)

(* --- Cache --- *)

structure CacheTab = Hash_Table(struct
  type key = caching_key
  fun hash (Constant name, thy) =
        Word.xorb (0w1, Word.xorb (Hashers.string name, Hashers.string thy))
    | hash (Theorem thm, thy) =
        Word.xorb (Term_Digest.digest128_hasher (Term_Digest.thm128 thm),
                   Hashers.string thy)
    | hash (Named_Theorem name, thy) =
        Word.xorb (0w3, Word.xorb (Hashers.string name, Hashers.string thy))
    | hash (Type name, thy) =
        Word.xorb (0w4, Word.xorb (Hashers.string name, Hashers.string thy))
    | hash (Class name, thy) =
        Word.xorb (0w5, Word.xorb (Hashers.string name, Hashers.string thy))
    | hash (Locale name, thy) =
        Word.xorb (0w6, Word.xorb (Hashers.string name, Hashers.string thy))
    | hash (Theorem_Collection name, thy) =
        Word.xorb (0w7, Word.xorb (Hashers.string name, Hashers.string thy))
    | hash (Method name, thy) =
        Word.xorb (0w8, Word.xorb (Hashers.string name, Hashers.string thy))
    | hash (Introduction_Rule thm, thy) =
        Word.xorb (0wx12, Word.xorb (Term_Digest.digest128_hasher (Term_Digest.thm128 thm),
                   Hashers.string thy))
    | hash (Named_Introduction_Rule name, thy) =
        Word.xorb (0wx13, Word.xorb (Hashers.string name, Hashers.string thy))
    | hash (Elimination_Rule thm, thy) =
        Word.xorb (0wx22, Word.xorb (Term_Digest.digest128_hasher (Term_Digest.thm128 thm),
                   Hashers.string thy))
    | hash (Named_Elimination_Rule name, thy) =
        Word.xorb (0wx23, Word.xorb (Hashers.string name, Hashers.string thy))
    | hash (Induction_Rule thm, thy) =
        Word.xorb (0wx32, Word.xorb (Term_Digest.digest128_hasher (Term_Digest.thm128 thm),
                   Hashers.string thy))
    | hash (Named_Induction_Rule name, thy) =
        Word.xorb (0wx33, Word.xorb (Hashers.string name, Hashers.string thy))
    | hash (Case_Split_Rule thm, thy) =
        Word.xorb (0wx42, Word.xorb (Term_Digest.digest128_hasher (Term_Digest.thm128 thm),
                   Hashers.string thy))
    | hash (Named_Case_Split_Rule name, thy) =
        Word.xorb (0wx43, Word.xorb (Hashers.string name, Hashers.string thy))
  fun eq ((Constant n1, t1), (Constant n2, t2)) = n1 = n2 andalso t1 = t2
    | eq ((Theorem thm1, t1), (Theorem thm2, t2)) =
        Thm.eq_thm (thm1, thm2) andalso t1 = t2
    | eq ((Named_Theorem n1, t1), (Named_Theorem n2, t2)) = n1 = n2 andalso t1 = t2
    | eq ((Type n1, t1), (Type n2, t2)) = n1 = n2 andalso t1 = t2
    | eq ((Class n1, t1), (Class n2, t2)) = n1 = n2 andalso t1 = t2
    | eq ((Locale n1, t1), (Locale n2, t2)) = n1 = n2 andalso t1 = t2
    | eq ((Theorem_Collection n1, t1), (Theorem_Collection n2, t2)) = n1 = n2 andalso t1 = t2
    | eq ((Method n1, t1), (Method n2, t2)) = n1 = n2 andalso t1 = t2
    | eq ((Introduction_Rule thm1, t1), (Introduction_Rule thm2, t2)) =
        Thm.eq_thm (thm1, thm2) andalso t1 = t2
    | eq ((Named_Introduction_Rule n1, t1), (Named_Introduction_Rule n2, t2)) =
        n1 = n2 andalso t1 = t2
    | eq ((Elimination_Rule thm1, t1), (Elimination_Rule thm2, t2)) =
        Thm.eq_thm (thm1, thm2) andalso t1 = t2
    | eq ((Named_Elimination_Rule n1, t1), (Named_Elimination_Rule n2, t2)) =
        n1 = n2 andalso t1 = t2
    | eq ((Induction_Rule thm1, t1), (Induction_Rule thm2, t2)) =
        Thm.eq_thm (thm1, thm2) andalso t1 = t2
    | eq ((Named_Induction_Rule n1, t1), (Named_Induction_Rule n2, t2)) =
        n1 = n2 andalso t1 = t2
    | eq ((Case_Split_Rule thm1, t1), (Case_Split_Rule thm2, t2)) =
        Thm.eq_thm (thm1, thm2) andalso t1 = t2
    | eq ((Named_Case_Split_Rule n1, t1), (Named_Case_Split_Rule n2, t2)) =
        n1 = n2 andalso t1 = t2
    | eq _ = false
end)

structure UK_Table = Hash_Table(struct
  type key = universal_key
  val hash = hasher
  val eq = op = : universal_key * universal_key -> bool
end)

(* --- Key cache --- *)

val cache : universal_key CacheTab.table = CacheTab.empty 1024
val cache_lock = Synchronized.var \<^unchecked_name>\<open>Universal_Key.cache\<close> ()

fun cached_key ck compute =
  Synchronized.change_result cache_lock (fn () =>
    case CacheTab.lookup cache ck of
      SOME k => (k, ())
    | NONE => let val k = compute ()
              in CacheTab.update cache (ck, k); (k, ()) end)

(* --- Theorem and rule key cache --- *)

(* Keyed by the key's tag byte and the proposition, matched exactly
   (syntax_term_ord is EQUAL iff =): term128 hashes bound-variable names, so an
   alpha-variant has a key of its own.  The tag is part of the entry because one
   proposition may be keyed as a theorem (0x02) and as rule kinds
   (0x12/0x22/0x32/0x42) in the same cache. *)
structure Thm_UK_Tab = Table(
  type key = Word8.word * term
  val ord = prod_ord Word8.compare Term_Ord.syntax_term_ord)

type thm_uk_cache = universal_key Thm_UK_Tab.table Synchronized.var

fun new_thm_uk_cache () : thm_uk_cache = Synchronized.var "thm_uk_cache" Thm_UK_Tab.empty

(* computed outside the lock; the first writer wins *)
fun cached_thm_key (cache : thm_uk_cache option) (tag : Word8.word) (thm : thm)
                   (compute : unit -> universal_key) =
  case cache of
    NONE => compute ()
  | SOME c =>
      let val entry = (tag, Thm.prop_of thm)
      in case Thm_UK_Tab.lookup (Synchronized.value c) entry of
           SOME k => k
         | NONE => let val k = compute ()
                   in Synchronized.change c (Thm_UK_Tab.default (entry, k)); k end
      end

(* --- Key construction helpers --- *)

type entity_writer = int * (Word8Array.array -> int -> unit)

fun ent_string (s : string) : entity_writer =
  (String.size s, fn buf => fn off =>
    Word8Array.copyVec {src = Byte.stringToBytes s, dst = buf, di = off})

fun ent_digest128_15 (d : Term_Digest.digest128) : entity_writer =
  (15, fn buf => fn off =>
    let val tmp = Term_Digest.digest128_to_array d
    in Word8ArraySlice.copy {
         src = Word8ArraySlice.slice (tmp, 0, SOME 15),
         dst = buf, di = off}
    end)

fun build_key (thy_hash : Theory_Hash.hash) (tag : Word8.word)
              ((ent_len, write_ent) : entity_writer) : universal_key =
  let val buf = Word8Array.array (16 + 1 + ent_len, 0w0)
  in
    Word8Array.copyVec {src = thy_hash, dst = buf, di = 0};
    Word8Array.update (buf, 16, tag);
    write_ent buf 17;
    Word8Array.vector buf
  end

fun key_of_digest128 thy_hash tag d = build_key thy_hash tag (ent_digest128_15 d)

(* Standalone theorem-key payload (see signature comment): the first 15 bytes
   of thm128, i.e. bytes 17..31 of a full theorem key, without prefix or tag. *)
fun thm_digest15 thm : Word8Vector.vector =
  let val arr = Term_Digest.digest128_to_array (Term_Digest.thm128 thm)
  in Word8Vector.tabulate (15, fn i => Word8Array.sub (arr, i)) end

fun theorem_key_digest (uk : universal_key) : Word8Vector.vector option =
  if Word8Vector.length uk = 32 andalso Word8Vector.sub (uk, 16) = 0wx02
  then SOME (Word8Vector.tabulate (15, fn i => Word8Vector.sub (uk, 17 + i)))
  else NONE

fun retag_thm_key (uk : universal_key) (tag : Word8.word) : universal_key =
  if Word8Vector.length uk <> 32
  then raise Fail "retag_thm_key: not a 32-byte thm-shaped key"
  else Word8Vector.tabulate (32, fn i => if i = 16 then tag else Word8Vector.sub (uk, i))

(* Proof-local facts have theory_long_name = "" in their name space entry.
   Fall back to the context's theory in that case. *)
fun default_thy_long_name context "" = Context.theory_long_name (Context.theory_of context)
  | default_thy_long_name _ name = name

(* --- Constituent theories of a theorem (XOR theory key) ---

   The defining theory of a thm is in general unrecoverable (see the signature
   header).  Instead, the 16-byte theory-key component of theorem/rule keys is
   the XOR of the theory hashes of the proposition's constituent theories: the
   defining theories of all constants, type constructors and sort classes
   occurring in Thm.prop_of (the same term, and the same names,
   Term_Digest.thm128 digests).  The key is thus computable from the
   proposition and the cone it is read in, identical along whatever path the
   thm is reached within that cone, and changes whenever any constituent
   theory's content changes (automatic invalidation of derived records).

   LSB convention: hashes are XORed in full and the result's byte-0 LSB is then
   OR'd with the constituents' LSBs, so a key is WIP iff any constituent theory
   is WIP.  (The final OR dominates the LSB's XOR parity, so masking byte 0
   before XOR would be redundant — see the fold in compute_constituents.)  A
   proposition with no constituents yields the all-zero hash (the empty XOR).

   The key prefix is therefore an XOR pseudo-theory, not a real theory hash:
   theory membership (deletion, hash-change migration) is decided from the
   constituent list stored in the record, never from the prefix.  See the
   signature header's "XOR scheme" section. *)

type constituent = theory_long_name * Theory_Hash.hash

type constituents_report = {skipped : int, empty_name_fallback : bool}

structure Digest_Tab = Hash_Table(struct
  type key = Term_Digest.digest128
  val hash = Term_Digest.digest128_hasher
  val eq = op = : Term_Digest.digest128 * Term_Digest.digest128 -> bool
end)

(* theorem/rule universal key -> sorted constituent list, for record writers.
   Process-global, and sound as such: the key embeds the XOR and the WIP OR of
   exactly the list stored, so the key determines the value. *)
val registry_lock = Synchronized.var \<^unchecked_name>\<open>Universal_Key.constituents_registry\<close> ()
val constituents_registry : constituent list UK_Table.table = UK_Table.empty 1024

val totals = Synchronized.var \<^unchecked_name>\<open>Universal_Key.constituents_totals\<close>
  {skipped = 0, empty_name_fallback = 0}

fun constituents_totals () = Synchronized.value totals

(* Only an inexact run takes the lock. *)
fun note_report {skipped = s, empty_name_fallback = f} =
  if s = 0 andalso not f then ()
  else
    Synchronized.change totals (fn {skipped, empty_name_fallback} =>
      {skipped = skipped + s,
       empty_name_fallback = empty_name_fallback + (if f then 1 else 0)})

(* XOR all 16 bytes uniformly; the final `acc[0] |= wip` forces the LSB to the
   OR of the hashes' LSBs, which dominates the LSB's XOR parity (parity = 1
   implies some LSB = 1 implies wip = 1), so masking byte 0's LSB before XORing
   would be redundant.  The one fold every XOR-prefixed kind uses. *)
fun xor_theory_prefix (hashes : Theory_Hash.hash list) : Theory_Hash.hash =
  let
    val acc = Word8Array.array (16, 0w0)
    val wip = fold (fn h => fn wip =>
        let
          fun loop i = if i >= 16 then ()
            else (Word8Array.update (acc, i,
                    Word8.xorb (Word8Array.sub (acc, i), Word8Vector.sub (h, i)));
                  loop (i + 1))
        in loop 0; Word8.orb (wip, Word8.andb (Word8Vector.sub (h, 0), 0w1)) end)
      hashes (0w0 : Word8.word)
    val _ = Word8Array.update (acc, 0, Word8.orb (Word8Array.sub (acc, 0), wip))
  in Word8Array.vector acc end

(* The constituent theories of a proposition: the defining theories of its
   constants, type constructors and sort classes, deduplicated by theory long
   name before the XOR, so a theory met twice does not cancel out. *)
fun compute_constituents (context : Context.generic) (prop : term)
    : Theory_Hash.hash * constituent list * constituents_report =
  let
    val const_space =
      Consts.space_of (Context.cases Sign.consts_of Proof_Context.consts_of context)
    val type_space = Context.cases Sign.type_space Proof_Context.type_space context
    val class_space = Context.cases Sign.class_space Proof_Context.class_space context

    (* Constituent theories keyed by theory LONG name.  The defining theory comes
       from the name-space entry — the same source key_of_ns_entity uses — never
       from the internal name's leading qualifier, which is a theory BASE name
       shared by 1,652 of AFP-ALL-4's 10,614 theories. *)
    val thys : constituent Strhashtab.table = Strhashtab.empty 16
    (* One `seen` table PER NAME SPACE: a constant and a type constructor may
       carry the same internal name, and a single shared table would then look up
       only whichever of the two the walk met first. *)
    val seen_const : unit Strhashtab.table = Strhashtab.empty 32
    val seen_type  : unit Strhashtab.table = Strhashtab.empty 32
    val seen_class : unit Strhashtab.table = Strhashtab.empty 8
    val skipped = Unsynchronized.ref 0
    val fallback = Unsynchronized.ref false

    (* `try` around the lookup rather than a Name_Space.declared guard followed by
       the projection: both are Change_Table lookups on the same table, so the
       guard would double the common case. *)
    fun add seen space name =
      if Strhashtab.defined seen name then ()
      else
        (Strhashtab.update seen (name, ());
         case try (Name_Space.theory_name {long = true} space) name of
           NONE => skipped := ! skipped + 1
         | SOME raw =>
             let
               val _ = if raw = "" then fallback := true else ()
               val long = default_thy_long_name context raw
             in
               if Strhashtab.defined thys long then ()
               else Strhashtab.update thys
                      (long, (long, Theory_Hash.hash_of_long context long))
             end)

    (* NB: Term.Type qualified — the bare constructor name is shadowed by
       this structure's entity datatype. *)
    fun walk_typ (Term.Type (c, Ts)) = (add seen_type type_space c; List.app walk_typ Ts)
      | walk_typ (TFree (_, S)) = List.app (add seen_class class_space) S
      | walk_typ (TVar (_, S)) = List.app (add seen_class class_space) S
    fun walk (Const (c, T)) = (add seen_const const_space c; walk_typ T)
      | walk (Free (_, T)) = walk_typ T
      | walk (Var (_, T)) = walk_typ T
      | walk (Abs (_, T, t)) = (walk_typ T; walk t)
      | walk (t $ u) = (walk t; walk u)
      | walk (Bound _) = ()
    val _ = walk prop

    val provenance =
      Strhashtab.fold (fn (_, c) => fn cs => c :: cs) thys []
      |> sort (string_ord o apply2 #1)
    val report = {skipped = ! skipped, empty_name_fallback = ! fallback}
    val _ = note_report report
  in (xor_theory_prefix (map #2 provenance), provenance, report) end

(* --- The constituents cache, and the population that may share one ---

   Term_Digest.thm128 hashes a Const by its internal name, and an internal name is
   qualified by its declaring theory's BASE name.  Two theories that share a base
   name therefore give the same digest to two DIFFERENT propositions, so a cache
   keyed by digest is sound only over a population in which every theory base name
   is claimed by at most one theory.

   That population is a shared mutable pair — the cache, plus a claims map (theory
   base name -> theory long name) — carried in Theory_Data.  The invariant is over
   CONES, not over the theories that ran the hook: for every theory T sharing the
   pair and every theory A in T's cone, claims[base A] = long A.  Then two members
   whose cones both hold a theory of base name b must hold the SAME one, so both
   resolve the internal names it qualifies identically — which is exactly what the
   digest key cannot distinguish.

   Checking the whole cone is what the hook must do, because a theory can join the
   population without any of its cone running the hook: Context.merge_data skips
   the merge function entirely when only one parent carries the data
   (Pure/context.ML:454 in merge_data), so a theory inherits the pair from one
   parent while dragging in the cones of its other parents.  Theory.ancestors_of
   is a materialised field (Pure/context.ML:323 in val ancestors_of), so the walk
   is one Symtab lookup per ancestor, not a graph traversal.

   The pair's Synchronized.var is the lock for every read and write of the cache
   it holds: a fork's `dest` must not walk a table being rehashed in place. *)

type cache_and_claims =
  {cache : (Theory_Hash.hash * constituent list * constituents_report) Digest_Tab.table,
   claims : theory_long_name Symtab.table}

(* `id` because Synchronized.var is abstract and admits no equality, so a fork is
   otherwise unobservable (cache_scope_id, and the tests that use it). *)
type shared_pair = {id : int, var : cache_and_claims Synchronized.var}

datatype cache_scope = No_Cache | Cache of shared_pair

fun make_pair cache claims : cache_scope =
  {id = serial (),
   var = Synchronized.var \<^unchecked_name>\<open>Universal_Key.cache_scope\<close> {cache = cache, claims = claims}}
  |> Cache

structure Cache_Scope = Theory_Data'(
  type T = cache_scope
  (* No_Cache is load-bearing.  THEORY_DATA'_ARGS' `empty` is a VALUE, evaluated
     once and handed by get_data to every theory without an entry of its own
     (Pure/context.ML:442-445 in get_data, 744-749 in signature
     THEORY_DATA'_ARGS), so a Cache-valued default would be ONE cache shared by
     all 10,614 theories of a heap built before this code — the defect this
     scoping exists to prevent.  thm_constituents bypasses the cache entirely on
     No_Cache, so such a heap runs uncached. *)
  val empty = No_Cache
  (* Any parent's pair will do.  claim_cache_scope then checks the beginning
     theory's WHOLE cone — which subsumes every parent's — against that pair's
     claims and forks if the other parents' cones disagree.  Merge cannot do more
     anyway: the beginning theory is not among its arguments. *)
  fun merge args =
    (case map_filter (fn (_, No_Cache) => NONE | (_, Cache p) => SOME p) args of
       [] => No_Cache
     | p :: _ => Cache p)
)

(* A beginning theory accounts for its whole cone under the pair it inherits.
   Per ancestor (and itself), the claims map either
   - maps its base name to its own long name: already accounted for;
   - has no entry for its base name: record one.  NOT a reason to fork — the first
     theory to allocate a pair brings thousands of never-claimed ancestors, none of
     which collides with anything;
   - maps its base name to a DIFFERENT long name: a collision.

   With no collision the theory value is unchanged, so the hook returns NONE and
   Theory.apply_wrappers' loop (theory.ML:83 in apply_wrappers, library.ML:334-340
   in perhaps_loop) need not run again on our account.  With collisions it forks:
   a copy of the cache keeping exactly the entries whose constituent list names no
   theory of any colliding base name, and the claims map with this cone's answers
   written over the colliding ones.  A re-application then finds the whole cone
   accounted for and returns NONE, which is what stops the fork from repeating
   forever inside the critical section (semantic_store's update_thm_cache forces at
   least one extra pass). *)
fun claim_cache_scope thy =
  let
    val cone =
      map (fn t => let val long = Context.theory_long_name t
                   in (Long_Name.base_name long, long) end)
          (Theory.nodes_of thy)

    (* base names this cone answers differently from the claims map, and the
       claims the map is missing *)
    fun classify claims =
      fold (fn (base, long) => fn (missing, clashing) =>
               case Symtab.lookup claims base of
                 NONE => ((base, long) :: missing, clashing)
               | SOME claimed =>
                   if claimed = long then (missing, clashing)
                   else (missing, Symtab.update (base, ()) clashing))
           cone ([], Symtab.empty)

    fun purge clashing cache =
      Digest_Tab.make
        (filter (fn (_, (_, cs, _)) =>
                    not (exists (fn (n, _) =>
                                    Symtab.defined clashing (Long_Name.base_name n))
                                cs))
                (Digest_Tab.dest cache))
  in
    case Cache_Scope.get thy of
      No_Cache =>
        SOME (Cache_Scope.put
                (make_pair (Digest_Tab.empty 1024) (fold Symtab.update cone Symtab.empty))
                thy)
    | Cache p =>
        Synchronized.change_result (#var p) (fn content =>
          let val (missing, clashing) = classify (#claims content) in
            if Symtab.is_empty clashing then
              (NONE,
               {cache = #cache content,
                claims = fold Symtab.update missing (#claims content)})
            else
              (SOME (Cache_Scope.put
                       (make_pair (purge clashing (#cache content))
                                  (fold Symtab.update cone (#claims content)))
                       thy),
               content)
          end)
  end

val _ = Theory.setup (Theory.at_begin claim_cache_scope)

fun cache_scope_id thy =
  case Cache_Scope.get thy of No_Cache => NONE | Cache p => SOME (#id p)

fun thm_constituents (context : Context.generic) (thm : thm)
    : Theory_Hash.hash * constituent list * constituents_report =
  case Cache_Scope.get (Context.theory_of context) of
    No_Cache => compute_constituents context (Thm.prop_of thm)
  | Cache p =>
      let val d = Term_Digest.thm128 thm
      in
        case Synchronized.change_result (#var p)
               (fn c => (Digest_Tab.lookup (#cache c) d, c)) of
          SOME r => r
        | NONE =>
            let
              val r as (_, _, report) = compute_constituents context (Thm.prop_of thm)
              (* A result that fell back to the reading context's own theory is a
                 function of that context, not of the proposition: two theories
                 with textually identical local statements share a thm128, and no
                 base-name collision need occur, so no fork would purge it. *)
              val _ =
                if #empty_name_fallback report then ()
                else Synchronized.change (#var p)
                       (fn c => (Digest_Tab.update (#cache c) (d, r); c))
            in r end
      end

fun constituents_of (uk : universal_key) : constituent list option =
  Synchronized.change_result registry_lock
    (fn () => (UK_Table.lookup constituents_registry uk, ()))

(* Unified key builder for theorem/rule keys: all tags, named or anonymous. *)
fun build_thm_key (cache : thm_uk_cache option) (context : Context.generic)
                  (tag : Word8.word) (thm : thm) : universal_key =
  cached_thm_key cache tag thm (fn () =>
    let
      val (thy_hash, prov, _) = thm_constituents context thm
      val uk = key_of_digest128 thy_hash tag (Term_Digest.thm128 thm)
      val _ = Synchronized.change_result registry_lock
                (fn () => (UK_Table.update constituents_registry (uk, prov), ()))
    in uk end)

(* --- Namespace-based entities (constant, type, class, locale) --- *)

(* Resolve xname to its full internal name.  A name coming from
   Name_Space.get_names (the enumeration path in Theory_Structure) is ALREADY a
   full internal name and must be used verbatim: a datatype constructor whose
   short accesses are all shadowed (e.g. Amortized_Framework.rose_tree.T, whose
   bare `T` is taken over by a later declaration) is genuinely declared and has a
   the_entry, yet Name_Space.intern maps it to the hidden marker
   "??.<name>" — which is NOT declared and has NO the_entry.  So prefer the raw
   name when it is already a declared full internal name; otherwise intern the
   (external, possibly short) xname the way an agent-supplied name needs. *)
fun intern_declared space xname =
  if Name_Space.declared space xname then xname
  else Name_Space.intern space xname

fun key_of_ns_entity tag make_ck space context xname =
  let
    val fq_name = intern_declared space xname
    val ns_entry = Name_Space.the_entry space fq_name
    val thy_long_name = default_thy_long_name context (#theory_long_name ns_entry)
    val ck = (make_ck fq_name, thy_long_name)
    val uk =
      cached_key ck (fn () =>
        build_key (Theory_Hash.hash_of (resolve_theory context thy_long_name))
                  tag (ent_string fq_name))
  in (uk, fq_name, SOME (Name_Space.entry_pos ns_entry)) end

fun key_of_theory' thy = Theory_Hash.hash_of thy

fun key_of_theory context xname =
  let val thy = resolve_theory context xname
  in (key_of_theory' thy, Context.theory_long_name thy) end

fun key_of_constant context xname =
  let val space = Consts.space_of (Context.cases Sign.consts_of Proof_Context.consts_of context)
  in
    if Name_Space.declared space (intern_declared space xname) then
      key_of_ns_entity 0wx01 Constant space context xname
    else
      Context.cases
        (fn _ => error ("Undefined constant: " ^ quote xname))
        (fn ctxt =>
          case Variable.lookup_fixed ctxt xname of
            SOME fq_name =>
              let val thy = Proof_Context.theory_of ctxt
              in (build_key (Theory_Hash.hash_of thy) 0wx01 (ent_string fq_name),
                  fq_name, NONE) end
          | NONE => error ("Undefined constant: " ^ quote xname))
        context
  end

fun key_of_type context =
  key_of_ns_entity 0wx03 Type
    (Context.cases Sign.type_space Proof_Context.type_space context)
    context

fun key_of_class context =
  key_of_ns_entity 0wx04 Class
    (Context.cases Sign.class_space Proof_Context.class_space context)
    context

fun key_of_locale context =
  key_of_ns_entity 0wx05 Locale
    (Locale.locale_space (Context.theory_of context))
    context

(* Theorem_Collection collections live in the fact name space (registered as a
   dynamic fact via Local_Theory.add_thms_dynamic). *)
fun key_of_theorem_collection context =
  key_of_ns_entity 0wx06 Theorem_Collection
    (Facts.space_of (Context.cases Global_Theory.facts_of Proof_Context.facts_of context))
    context

fun key_of_method context =
  key_of_ns_entity 0wx07 Method
    (Method.method_space context)
    context

(* --- Theorems --- *)

fun out_of_range_msg display_name i total tail =
  "Theorem index " ^ Int.toString i ^ " out of range for " ^ display_name ^
  " (has " ^ Int.toString total ^ " theorems" ^ tail ^ ")"

local
  fun parse_thm_xname xname =
    let val len = size xname
    in
      if len > 2 andalso String.sub (xname, len - 1) = #")"
      then case Substring.fields (fn c => c = #"(")
                  (Substring.full xname) of
          [base, idx_paren] =>
            let val idx_str = Substring.string
                  (Substring.trimr 1 idx_paren)
            in case Int.fromString idx_str of
                SOME i => (Substring.string base, SOME i)
              | NONE => (xname, NONE)
            end
        | _ => (xname, NONE)
      else (xname, NONE)
    end
in

fun key_of_theorem cache context =
  let
    val thy = Context.theory_of context
    val ctxt = Context.cases Proof_Context.init_global I context
    val facts = Proof_Context.facts_of ctxt
    val fact_space = Facts.space_of facts
    val global_facts = Global_Theory.facts_of thy
  in fn xname =>
    let
      val (base_name, idx_opt) = parse_thm_xname xname
      val full_name = Name_Space.intern fact_space base_name
      (* lookup doubles as the existence check *)
      val {thms, ...} =
        case Facts.lookup context facts full_name of
          SOME r => r
        | NONE => error ("Undefined fact: " ^ quote full_name)
      val thm = case (thms, idx_opt) of
          ([thm], NONE) => thm
        | ([thm], SOME _) => thm
        | (_ :: _, SOME i) =>
            if i >= 1 andalso i <= length thms
            then nth thms (i - 1)
            else error (out_of_range_msg full_name i (length thms) "")
        | (_ :: _ :: _, NONE) =>
            error ("Fact " ^ full_name ^ " has " ^
                   Int.toString (length thms) ^
                   " theorems; specify an index like " ^
                   full_name ^ "(1)")
        | ([], _) => error ("No theorems in fact " ^ full_name)
      val thm = Thm.transfer thy thm
      val uk = build_thm_key cache context 0wx02 thm
      val is_global = Facts.defined global_facts full_name
      (* display name: key_of_theorems_tagged's rule (index for a multi-thm
         fact, bare name for a singleton).  A singleton's display name is
         index-free ON PURPOSE: Python's apply_live_name_if_member must reject
         it for a member record (§2.1's second site). *)
      val disp_name =
        case (thms, idx_opt) of
          (_ :: _ :: _, SOME i) => full_name ^ "(" ^ Int.toString i ^ ")"
        | _ => full_name
    in (uk, thm, is_global, full_name, disp_name) end
  end

(* Resolve a fact name to the universal keys of its member theorems.  A bare
   multi-theorem fact name (e.g. `foo`, members `foo(1)/foo(2)`) expands to up
   to `limit` members (all when `limit < 0`); an explicitly indexed name `foo(i)`
   resolves to just that member.  Returns (total_N, [(uk, ref_name), ...]) where
   ref_name is the INTERNED/qualified name with index — the agent-facing short
   display name is produced downstream by the externing in IsaMini.retrieve_entity. *)
fun key_of_theorems_tagged tag cache context =
  let
    val thy = Context.theory_of context
    val ctxt = Context.cases Proof_Context.init_global I context
    val facts = Proof_Context.facts_of ctxt
    val fact_space = Facts.space_of facts
    fun key_of_one thm = build_thm_key cache context tag (Thm.transfer thy thm)
  in fn (xname, limit) =>
    let
      val (base_name, idx_opt) = parse_thm_xname xname
      val full_name = Name_Space.intern fact_space base_name
      val {thms, ...} =
        case Facts.lookup context facts full_name of
          SOME r => r
        | NONE => error ("Undefined fact: " ^ quote full_name)
      val n = length thms
      fun ref_at i = full_name ^ "(" ^ Int.toString i ^ ")"
    in case idx_opt of
        SOME i =>
          if i >= 1 andalso i <= n
          then (1, [(key_of_one (nth thms (i - 1)), ref_at i)])
          else error (out_of_range_msg full_name i n "")
      | NONE =>
          if n = 0 then error ("No theorems in fact " ^ full_name)
          else
            let
              val take_n = if limit < 0 then n else Int.min (n, limit)
              val members = map_index (fn (j, thm) =>
                    (key_of_one thm,
                     if n > 1 then ref_at (j + 1) else full_name))
                  (List.take (thms, take_n))
            in (n, members) end
    end
  end

end (* local parse_thm_xname *)

fun key_of_theorem' cache context thm = build_thm_key cache context 0wx02 thm

(* --- Introduction / Elimination rules --- *)
(* Same key layout as theorems (32 bytes) but with different tags. *)

local
fun key_of_rule tag cache context thm = build_thm_key cache context tag thm
in
val key_of_introduction_rule' = key_of_rule 0wx12
val key_of_elimination_rule'  = key_of_rule 0wx22
val key_of_induction_rule'    = key_of_rule 0wx32
val key_of_case_split_rule'   = key_of_rule 0wx42
end

(* The (uk, name) pairs return the DISPLAY name, not full_name: a member's
   rule faces are the store's dominant member population, and an index-free
   full_name is exactly what apply_live_name_if_member must reject -- the
   stale stored coll(i) would keep being shown for precisely the records
   DYNAMIC_MEMBER_NAMING_PLAN.md §1 calls the defect. *)
fun key_of_introduction_rule cache context xname =
  let val (_, thm, _, _, disp_name) = key_of_theorem cache context xname
  in (key_of_introduction_rule' cache context thm, disp_name) end

fun key_of_elimination_rule cache context xname =
  let val (_, thm, _, _, disp_name) = key_of_theorem cache context xname
  in (key_of_elimination_rule' cache context thm, disp_name) end

fun key_of_induction_rule cache context xname =
  let val (_, thm, _, _, disp_name) = key_of_theorem cache context xname
  in (key_of_induction_rule' cache context thm, disp_name) end

fun key_of_case_split_rule cache context xname =
  let val (_, thm, _, _, disp_name) = key_of_theorem cache context xname
  in (key_of_case_split_rule' cache context thm, disp_name) end

fun key_of _     context (Constant name) = #1 (key_of_constant context name)
  | key_of cache context (Theorem thm) = key_of_theorem' cache context thm
  | key_of cache context (Named_Theorem name) = #1 (key_of_theorem cache context name)
  | key_of _     context (Type name) = #1 (key_of_type context name)
  | key_of _     context (Class name) = #1 (key_of_class context name)
  | key_of _     context (Locale name) = #1 (key_of_locale context name)
  | key_of _     context (Theorem_Collection name) = #1 (key_of_theorem_collection context name)
  | key_of _     context (Method name) = #1 (key_of_method context name)
  | key_of cache context (Introduction_Rule thm) = key_of_introduction_rule' cache context thm
  | key_of cache context (Named_Introduction_Rule name) = #1 (key_of_introduction_rule cache context name)
  | key_of cache context (Elimination_Rule thm) = key_of_elimination_rule' cache context thm
  | key_of cache context (Named_Elimination_Rule name) = #1 (key_of_elimination_rule cache context name)
  | key_of cache context (Induction_Rule thm) = key_of_induction_rule' cache context thm
  | key_of cache context (Named_Induction_Rule name) = #1 (key_of_induction_rule cache context name)
  | key_of cache context (Case_Split_Rule thm) = key_of_case_split_rule' cache context thm
  | key_of cache context (Named_Case_Split_Rule name) = #1 (key_of_case_split_rule cache context name)

fun key_of'' cache context =
  let
    val const_key  = key_of_constant context
    val thm_key    = key_of_theorem cache context
    val type_key   = key_of_type context
    val class_key  = key_of_class context
    val locale_key = key_of_locale context
    val theorem_collection_key = key_of_theorem_collection context
    val method_key = key_of_method context
  in fn (Constant name)      => #1 (const_key name)
      | (Theorem thm)        => key_of_theorem' cache context thm
      | (Named_Theorem name) => #1 (thm_key name)
      | (Type name)          => #1 (type_key name)
      | (Class name)         => #1 (class_key name)
      | (Locale name)        => #1 (locale_key name)
      | (Theorem_Collection name) => #1 (theorem_collection_key name)
      | (Method name)        => #1 (method_key name)
      | (Introduction_Rule thm) => key_of_introduction_rule' cache context thm
      | (Named_Introduction_Rule name) =>
          key_of_introduction_rule' cache context (#2 (thm_key name))
      | (Elimination_Rule thm) => key_of_elimination_rule' cache context thm
      | (Named_Elimination_Rule name) =>
          key_of_elimination_rule' cache context (#2 (thm_key name))
      | (Induction_Rule thm) => key_of_induction_rule' cache context thm
      | (Named_Induction_Rule name) =>
          key_of_induction_rule' cache context (#2 (thm_key name))
      | (Case_Split_Rule thm) => key_of_case_split_rule' cache context thm
      | (Named_Case_Split_Rule name) =>
          key_of_case_split_rule' cache context (#2 (thm_key name))
  end

val pack_universal_key = MessagePackBinIO.Pack.packBytes
val unpack_universal_key = MessagePackBinIO.Unpack.unpackBytes

(* --- Callback for Python --- *)

fun make_universal_key_callback' (cache : thm_uk_cache option)
    (ctxt_unpack : context_unpacker)
    : Remote_Procedure_Calling.callback' =
  Remote_Procedure_Calling.mk_callback {
    name = "universal_key_of",
    on_interrupt = Remote_Procedure_Calling.Reraise,
    arg_schema = MessagePackBinIO.Unpack.unpackPair
                   (ctxt_unpack,
                    MessagePackBinIO.Unpack.unpackPair
                      (MessagePackBinIO.Unpack.unpackInt,
                       MessagePackBinIO.Unpack.unpackString)),
    ret_schema = MessagePackBinIO.Pack.packPair
                   (MessagePackBinIO.Pack.packBytes,
                    MessagePackBinIO.Pack.packString),
    function = fn (context, (kind, name)) =>
      let fun no_pos (uk, n, _) = (uk, n) in
        (case kind of
          0 => key_of_theory context name
        | 1 => no_pos (key_of_constant context name)
        | 2 => let val (uk, _, _, _, disp_name) = key_of_theorem cache context name
               in (uk, disp_name) end
        | 3 => no_pos (key_of_type context name)
        | 4 => no_pos (key_of_class context name)
        | 5 => no_pos (key_of_locale context name)
        | 6 => no_pos (key_of_theorem_collection context name)
        | 7 => no_pos (key_of_method context name)
        | 18 (* 0x12 *) => key_of_introduction_rule cache context name
        | 34 (* 0x22 *) => key_of_elimination_rule cache context name
        | 50 (* 0x32 *) => key_of_induction_rule cache context name
        | 66 (* 0x42 *) => key_of_case_split_rule cache context name
        | _ => error ("Unknown entity kind: " ^ Int.toString kind))
      end,
    timeout = NONE
  }

fun make_universal_key_callback ctxt_unpack = make_universal_key_callback' NONE ctxt_unpack

fun make_key_of_theorems_callback' (cache : thm_uk_cache option)
    (ctxt_unpack : context_unpacker)
    : Remote_Procedure_Calling.callback' =
  Remote_Procedure_Calling.mk_callback {
    name = "key_of_theorems",
    on_interrupt = Remote_Procedure_Calling.Reraise,
    arg_schema = MessagePackBinIO.Unpack.unpackPair
                   (ctxt_unpack,
                    MessagePackBinIO.Unpack.unpackTuple3
                      (MessagePackBinIO.Unpack.unpackInt,
                       MessagePackBinIO.Unpack.unpackString,
                       MessagePackBinIO.Unpack.unpackInt)),
    ret_schema = MessagePackBinIO.Pack.packPair
                   (MessagePackBinIO.Pack.packInt,
                    MessagePackBinIO.Pack.packList
                      (MessagePackBinIO.Pack.packPair
                         (pack_universal_key,
                          MessagePackBinIO.Pack.packString))),
    (* `kind` is the entity-kind int, which for theorem-shaped facts equals the
       universal-key tag byte (THEOREM 0x02, intro 0x12, elim 0x22, induction
       0x32, case-split 0x42). Members are keyed with that tag so a bundle
       resolved as e.g. introduction rules yields rule-tagged keys. *)
    function = fn (context, (kind, name, limit)) =>
      let val tag = case kind of
              2 => 0wx02 | 18 => 0wx12 | 34 => 0wx22 | 50 => 0wx32 | 66 => 0wx42
            | _ => error ("key_of_theorems: not a theorem-shaped fact kind: "
                          ^ Int.toString kind)
      in key_of_theorems_tagged tag cache context (name, limit) end,
    timeout = NONE
  }

(* --- Entity serialization --- *)

local open MessagePackBinIO.Pack MessagePackBinIO.Unpack in

(*  1 = Constant, 2 = Theorem/Named_Theorem,
    3 = Type, 4 = Class, 5 = Locale, 6 = Theorem_Collection, 7 = Method,
    0x12 = Introduction_Rule, 0x22 = Elimination_Rule  *)
(* The wire kind-int of a kind, the single source of truth the three functions
   below derive from so they cannot drift.  Python's EntityKind lists the same
   ints (8 is its EXPERIENCE, which has no ML entity). *)
fun int_of_entity_kind ConstantK            = 1
  | int_of_entity_kind TheoremK             = 2
  | int_of_entity_kind TypeK                = 3
  | int_of_entity_kind ClassK               = 4
  | int_of_entity_kind LocaleK              = 5
  | int_of_entity_kind Theorem_CollectionK  = 6
  | int_of_entity_kind MethodK              = 7
  | int_of_entity_kind IntroductionRuleK    = 0x12
  | int_of_entity_kind EliminationRuleK     = 0x22
  | int_of_entity_kind InductionRuleK       = 0x32
  | int_of_entity_kind CaseSplitRuleK       = 0x42

val all_entity_kinds =
  [ConstantK, TheoremK, TypeK, ClassK, LocaleK, Theorem_CollectionK, MethodK,
   IntroductionRuleK, EliminationRuleK, InductionRuleK, CaseSplitRuleK]

fun entity_kind_of_int k = find_first (fn kind => int_of_entity_kind kind = k) all_entity_kinds

(* The wire kind-int of an entity.  Several constructors collapse to the same
   int (Theorem/Named_Theorem -> 2; each rule and its Named_ variant share a
   tag), exactly as the Python side keys its prompt label — so two entries
   share an agent-facing label iff they share (entity_kind_int, name). *)
fun entity_kind_int (Constant _)               = 1
  | entity_kind_int (Theorem _)                = 2
  | entity_kind_int (Named_Theorem _)          = 2
  | entity_kind_int (Type _)                   = 3
  | entity_kind_int (Class _)                  = 4
  | entity_kind_int (Locale _)                 = 5
  | entity_kind_int (Theorem_Collection _)     = 6
  | entity_kind_int (Method _)                 = 7
  | entity_kind_int (Introduction_Rule _)      = 0x12
  | entity_kind_int (Named_Introduction_Rule _) = 0x12
  | entity_kind_int (Elimination_Rule _)       = 0x22
  | entity_kind_int (Named_Elimination_Rule _) = 0x22
  | entity_kind_int (Induction_Rule _)         = 0x32
  | entity_kind_int (Named_Induction_Rule _)   = 0x32
  | entity_kind_int (Case_Split_Rule _)        = 0x42
  | entity_kind_int (Named_Case_Split_Rule _)  = 0x42

val pack_entity_kind = packInt o entity_kind_int

val pack_entity_kind' = packInt o int_of_entity_kind

val unpack_entity_kind : entity_kind unpacker = fn ins =>
  let val (k, ins') = unpackInt ins
  in (case entity_kind_of_int k of SOME kind => kind | NONE => raise Unpack, ins') end

fun pack_thm_entity tag thm =
  if Thm.has_name_hint thm
  then packPair (packInt, packString) (tag, Thm_Name.print (Thm.get_name_hint thm))
  else error "Cannot pack anonymous thm (no name hint)"

fun pack_entity (Constant name)      = packPair (packInt, packString) (1, name)
  | pack_entity (Theorem thm)        = pack_thm_entity 2 thm
  | pack_entity (Named_Theorem name) = packPair (packInt, packString) (2, name)
  | pack_entity (Type name)          = packPair (packInt, packString) (3, name)
  | pack_entity (Class name)         = packPair (packInt, packString) (4, name)
  | pack_entity (Locale name)        = packPair (packInt, packString) (5, name)
  | pack_entity (Theorem_Collection name) = packPair (packInt, packString) (6, name)
  | pack_entity (Method name)        = packPair (packInt, packString) (7, name)
  | pack_entity (Introduction_Rule thm)      = pack_thm_entity 0x12 thm
  | pack_entity (Named_Introduction_Rule name) = packPair (packInt, packString) (0x12, name)
  | pack_entity (Elimination_Rule thm)       = pack_thm_entity 0x22 thm
  | pack_entity (Named_Elimination_Rule name) = packPair (packInt, packString) (0x22, name)
  | pack_entity (Induction_Rule thm)        = pack_thm_entity 0x32 thm
  | pack_entity (Named_Induction_Rule name)  = packPair (packInt, packString) (0x32, name)
  | pack_entity (Case_Split_Rule thm)       = pack_thm_entity 0x42 thm
  | pack_entity (Named_Case_Split_Rule name) = packPair (packInt, packString) (0x42, name)

val unpack_entity : entity unpacker =
  unpackPair_dep' unpack_entity_kind (fn kind => case kind of
      ConstantK         => unpackString >> Constant
    | TheoremK          => unpackString >> Named_Theorem
    | TypeK             => unpackString >> Type
    | ClassK            => unpackString >> Class
    | LocaleK           => unpackString >> Locale
    | Theorem_CollectionK    => unpackString >> Theorem_Collection
    | MethodK           => unpackString >> Method
    | IntroductionRuleK => unpackString >> Named_Introduction_Rule
    | EliminationRuleK  => unpackString >> Named_Elimination_Rule
    | InductionRuleK    => unpackString >> Named_Induction_Rule
    | CaseSplitRuleK    => unpackString >> Named_Case_Split_Rule)

end (* local MessagePackBinIO *)

end
