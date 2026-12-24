(*
  Declared experiences (Semantic_Embedding ai-artifacts/DECLARED_EXPERIENCE_PLAN.md).

    declare [[formalization_experience name when_to_use text experience text]]
    declare [[proof_experience name when_to_use text
                goal_patterns pattern (and pattern)* experience text]]

  A declaration lives in Generic_Data, keyed by a digest of its content; the
  semantic DB holds a copy as a cache.  Its DB key is the hash of the recorded
  theory (the theory whose context applied the declaration), the tag 0x08 and
  15 bytes of that digest.  Nothing here talks to Python: the callbacks that read
  this data are in context.ML.
*)

signature EXPERIENCE =
sig
  datatype category = Proof | Formalization
  val category_of_name : string -> category
  (* a goal pattern is its text as written and its term *)
  type declaration = {category: category, name: string, when_to_use: string,
                      experience: string, goal_patterns: (string * term) list}
  (* no reading, no checks: its ML callers are trusted *)
  val declare : declaration -> Context.generic -> Context.generic
  (* key, declaration, long name of the recorded theory; in ascending order of
     keys.  A pattern text may come with several terms: one per interpretation
     that applied the declaration. *)
  val declared : Context.generic -> category ->
    (Universal_Key.universal_key * declaration * string) list
  (* 16 bytes over the keys of declared; empty when there are none *)
  val declared_digest : Context.generic -> category -> Word8Vector.vector
  (* raises the error naming a free variable of the pattern that is not fixed in
     the context; the string is the head of the message, naming the pattern *)
  val check_pattern_frees : Proof.context -> string -> term -> unit
end

structure Experience : EXPERIENCE =
struct

datatype category = Proof | Formalization

fun category_name Proof = "proof"
  | category_name Formalization = "formalization"

fun category_of_name "proof" = Proof
  | category_of_name "formalization" = Formalization
  | category_of_name s = raise Fail ("Experience.category_of_name: " ^ quote s)

type declaration = {category: category, name: string, when_to_use: string,
                    experience: string, goal_patterns: (string * term) list}


(** the data **)

structure Digest_Table = Table(type key = Term_Digest.digest128
                               val ord = prod_ord Word64.compare Word64.compare)

(*over the content as declared: the identity of a declaration (§3.3)*)
fun content_digest ({category, name, when_to_use, experience, goal_patterns} : declaration) =
  Term_Digest.string128 (space_implode "\000"
    (["declared", category_name category, name, when_to_use, experience] @
      map #1 goal_patterns))

fun same_pattern ((s1, t1), (s2, t2)) = s1 = s2 andalso t1 aconv t2

(*the first entry, with the pattern terms of the second that it lacks*)
fun join_entries ((decl : declaration, thy_name : string), (decl' : declaration, _)) =
  (case subtract same_pattern (#goal_patterns decl) (#goal_patterns decl') of
    [] => raise Digest_Table.SAME
  | new =>
      ({category = #category decl, name = #name decl, when_to_use = #when_to_use decl,
        experience = #experience decl, goal_patterns = #goal_patterns decl @ new},
       thy_name))

val join = Digest_Table.join (K join_entries)

(*content digest -> declaration, long name of the recorded theory*)
structure Data = Generic_Data
(
  type T = (declaration * string) Digest_Table.table
  val empty = Digest_Table.empty
  val merge = join
)

fun declare decl context =
  let val entry = (decl, Context.theory_long_name (Context.theory_of context))
  in Data.map (fn tab => join (tab, Digest_Table.make [(content_digest decl, entry)])) context end

fun declared context category =
  Digest_Table.fold (fn (digest, (decl : declaration, thy_name)) =>
      if #category decl = category then
        cons (Universal_Key.key_of_digest128 (Theory_Hash.hash_of_long context thy_name)
                0wx08 (*the tag of an experience*) digest,
              decl, thy_name)
      else I)
    (Data.get context) []
  |> sort (Word8Vector.collate Word8.compare o apply2 #1)

fun declared_digest context category =
  (case declared context category of
    [] => Word8Vector.fromList []
  | entries =>
      Term_Digest.string128 (Byte.bytesToString (Word8Vector.concat (map #1 entries)))
      |> Term_Digest.digest128_to_array |> Word8Array.vector)


(** the attributes **)

fun check_pattern_frees ctxt what pat =
  (case rev (Variable.add_frees ctxt pat []) of
    [] => ()
  | (x, _) :: _ =>
      error (what ^ ": " ^ x ^ " is neither a constant nor fixed here; write _ or ?" ^ x ^
             " for an open position, or import the theory that defines it"))

fun head Proof = "Proof experience"
  | head Formalization = "Formalization experience"

fun named_head category name = head category ^ " " ^ quote name

(*the blank checks of §3.4; a pattern is checked where it is read*)
fun check ({category, name, when_to_use, experience, ...} : declaration) =
  let
    fun blank s = Symbol.trim_blanks s = ""
    val _ = blank name andalso error (head category ^ ": name must not be empty")
    val _ = blank when_to_use andalso
      error (named_head category name ^ ": when_to_use must not be empty")
    val _ = blank experience andalso
      error (named_head category name ^ ": experience must not be empty")
  in () end

fun experience_attribute decl = (check decl; Thm.declaration_attribute (K (declare decl)))

fun field keyword = Scan.lift (Args.$$$ keyword |-- Parse.embedded)

(* A pattern is read, and its free variables checked, at the first application
   only: a re-application takes the token's term as the morphism left it
   (Args.named_term), so an interpretation cannot fail on it.  The token keeps the
   text the author wrote: a term read in pattern mode cannot be printed back
   faithfully. *)
fun pattern name =
  Scan.lift (Scan.ahead Parse.embedded) :|-- (fn src =>
    Scan.peek (fn context => Args.named_term (fn s =>
      let
        val ctxt = Context.proof_of context
        val pat = Envir.beta_eta_contract (Proof_Context.read_term_pattern ctxt s)
        val _ = check_pattern_frees ctxt (named_head Proof name ^ ", goal pattern " ^ quote src) pat
      in pat end))
    >> (fn pat => (src, Envir.beta_eta_contract pat)))

val _ =
  Theory.setup
   (Attrib.setup \<^binding>\<open>formalization_experience\<close>
      (Scan.lift Args.name -- field "when_to_use" -- field "experience" >>
        (fn ((name, when_to_use), experience) =>
          experience_attribute
            {category = Formalization, name = name, when_to_use = when_to_use,
             experience = experience, goal_patterns = []}))
      "declare a formalization experience, found by the agents' search where this declaration is in scope" #>
    Attrib.setup \<^binding>\<open>proof_experience\<close>
      (Scan.lift Args.name :|-- (fn name =>
        field "when_to_use" --
        (Scan.lift (Args.$$$ "goal_patterns") |-- Parse.and_list1' (pattern name)) --
        field "experience" >>
        (fn ((when_to_use, goal_patterns), experience) =>
          experience_attribute
            {category = Proof, name = name, when_to_use = when_to_use,
             experience = experience, goal_patterns = goal_patterns})))
      "declare a proof experience, found by the agents' search where this declaration is in scope")

end
