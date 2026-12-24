(*
  Declared experiences (Tools/experience.ML; DECLARED_EXPERIENCE_PLAN.md §16 in
  Semantic_Embedding): the scope at theory level, in a locale and after an
  interpretation, in a bundle, in a proof, under `context fixes`; one entry for
  one content, also at a merge; the recorded theory; the keys and the digest;
  the hit rates of a declared key; a re-application over a free variable that
  is not fixed; the checks, with the approved texts.
*)
theory Test_Declared_Experience
  imports Test_Declared_Experience_Base
begin

interpretation nat_plus: odot "(+) :: nat \<Rightarrow> nat \<Rightarrow> nat" .

unbundle experience_bundle

ML \<open>
structure Test_Declared_Experience =
struct

fun assert msg b = if b then () else error ("Test_Declared_Experience: " ^ msg)

fun declared ctxt category = Experience.declared (Context.Proof ctxt) category
fun names ctxt category = sort_strings (map (#name o #2) (declared ctxt category))
fun the_entry ctxt category name =
  (case filter (fn (_, decl : Experience.declaration, _) => #name decl = name)
      (declared ctxt category) of
    [entry] => entry
  | entries => error ("Test_Declared_Experience: " ^ string_of_int (length entries) ^
      " entries named " ^ quote name))

fun hit_rates ctxt queries experiences =
  Context_Callbacks.experience_hit_rates (Context.Proof ctxt) queries experiences
fun rates_are expected actual =
  eq_list (fn ((k1, r1), (k2, r2)) => k1 = k2 andalso Real.== (r1, r2)) (actual, expected)

(*the attribute `name` applied from its source text, as `declare [[name text]]`
  applies it*)
fun apply_attribute name ctxt text =
  let
    val toks =
      filter Token.is_proper (Token.explode (Thy_Header.get_keywords' ctxt) Position.none text)
    val att = Attrib.attribute_cmd ctxt (Token.make_src (name, Position.none) toks)
  in Context.the_proof (snd (Thm.apply_attribute att Drule.dummy_thm (Context.Proof ctxt))) end

fun failure_of f =
  (case Exn.result f () of
    Exn.Exn exn => Protocol_Message.clean_output (Runtime.exn_message exn)
  | Exn.Res _ => error "Test_Declared_Experience: expected a failure")

end
\<close>

ML \<open>
local
open Test_Declared_Experience
val ctxt = \<^context>
val this_thy = Context.theory_long_name \<^theory>
val base_thy = Context.theory_long_name \<^theory>\<open>Test_Declared_Experience_Base\<close>
in

(*the scope: theory level in the imported theory, the interpretation, the bundle;
  the content declared twice is one entry*)
val _ = assert "formalization names"
  (names ctxt Experience.Formalization = ["card_of_infinite_set", "from_bundle"])
val _ = assert "proof names" (names ctxt Experience.Proof = ["dvd_by_witness", "odot_regroup"])

(*the recorded theory: the theory whose context applied the declaration*)
fun recorded category name = #3 (the_entry ctxt category name)
val _ = assert "recorded: theory level" (recorded Experience.Formalization "card_of_infinite_set" = base_thy)
val _ = assert "recorded: the interpretation" (recorded Experience.Proof "odot_regroup" = this_thy)
val _ = assert "recorded: the bundle" (recorded Experience.Formalization "from_bundle" = this_thy)

(*the keys: the recorded theory's hash, the tag 0x08, 15 bytes; ascending*)
val _ = List.app (fn category =>
    let val entries = declared ctxt category
    in
      List.app (fn (uk, _, thy_name) =>
        assert "a key's shape"
          (Word8Vector.length uk = 32 andalso Word8Vector.sub (uk, 16) = 0wx08 andalso
           Word8VectorSlice.vector (Word8VectorSlice.slice (uk, 0, SOME 16)) =
             Theory_Hash.hash_of_long (Context.Proof ctxt) thy_name)) entries;
      assert "ascending keys"
        (map #1 entries = sort (Word8Vector.collate Word8.compare) (map #1 entries))
    end) [Experience.Proof, Experience.Formalization]

(*the digest: 16 bytes; the same declarations give the same digest; none gives
  the empty value*)
fun digest context category = Experience.declared_digest context category
val proof_digest = digest (Context.Proof ctxt) Experience.Proof
val _ = assert "a digest is 16 bytes" (Word8Vector.length proof_digest = 16)
val _ = assert "the theory gives the same digest" (digest (Context.Theory \<^theory>) Experience.Proof = proof_digest)
val _ = assert "the categories differ" (digest (Context.Proof ctxt) Experience.Formalization <> proof_digest)
val _ = assert "nothing declared" (Word8Vector.length (digest (Context.Theory \<^theory>\<open>Main\<close>) Experience.Proof) = 0)
val _ = assert "the content again is the same digest"
  (digest (Context.Proof (apply_attribute "proof_experience" ctxt
      "dvd_by_witness when_to_use \<open>Proving a divisibility.\<close> goal_patterns \<open>_ dvd _\<close> and \<open>?a dvd ?a * _\<close> experience \<open>Give the witness `k` of `b = a * k`.\<close>"))
    Experience.Proof = proof_digest)
val changed = apply_attribute "proof_experience" ctxt
  "dvd_by_witness when_to_use \<open>Proving a divisibility.\<close> goal_patterns \<open>_ dvd _\<close> experience \<open>Give the witness `k` of `b = a * k`.\<close>"
val _ = assert "a changed declaration is another entry"
  (names changed Experience.Proof = ["dvd_by_witness", "dvd_by_witness", "odot_regroup"])
val _ = assert "and another digest" (digest (Context.Proof changed) Experience.Proof <> proof_digest)

(*the hit rate of a declared key comes from its terms in the context, whatever
  text comes with the key; an agent-written experience's text is read*)
val (odot_key, odot_decl, _) = the_entry ctxt Experience.Proof "odot_regroup"
val _ = assert "the pattern as written" (map #1 (#goal_patterns odot_decl) = ["(_ \<odot> _) \<odot> _ = _"])
val _ = assert "the term after the interpretation"
  (exists (fn (_, t) => exists_Const (fn (c, _) => c = \<^const_name>\<open>plus\<close>) t) (#goal_patterns odot_decl))
val _ = assert "a declared key: its terms"
  (rates_are [(odot_key, 1.0)] (hit_rates ctxt ["(_::nat) + _ + _"] [(odot_key, ["("])]))
val other_key = Word8Vector.tabulate (32, K 0w0)
val _ = assert "an agent-written key: its text"
  (rates_are [(other_key, 1.0)] (hit_rates ctxt ["(_::nat) * _"] [(other_key, ["?a * ?b"])]))
val _ = assert "an agent-written key: an unreadable text"
  (null (hit_rates ctxt ["(_::nat) + _ + _"] [(other_key, ["("])]))

end
\<close>

context odot
begin

ML \<open>
local
open Test_Declared_Experience
val ctxt = \<^context>
val (key, decl, thy_name) = the_entry ctxt Experience.Proof "odot_regroup"
in
(*`context` applies the locale's declarations in this theory*)
val _ = assert "recorded: the context" (thy_name = Context.theory_long_name \<^theory>)
val _ = assert "the term in the locale"
  (exists (fn (_, t) => exists_subterm (fn Free ("odot", _) => true | _ => false) t)
    (#goal_patterns decl))
val _ = assert "a declared key in the locale: its terms"
  (rates_are [(key, 1.0)] (hit_rates ctxt ["_ \<odot> _ \<odot> _"] [(key, ["("])]))
end
\<close>

end

lemma True
proof -
  note [[formalization_experience in_proof
    when_to_use \<open>Formalizing in this proof.\<close>
    experience \<open>Only here.\<close>]]
  ML_val \<open>
    Test_Declared_Experience.assert "in the proof"
      (member (op =) (Test_Declared_Experience.names \<^context> Experience.Formalization) "in_proof")
  \<close>
  (*a re-application over a free variable that is not fixed: the pattern is not
    checked again*)
  interpret r: odot "\<lambda>x y. x + y + (z::nat)" .
  ML_val \<open>
    Test_Declared_Experience.assert "interpret over an unfixed free"
      (exists (fn (_, t) => exists_subterm (fn Free ("z", _) => true | _ => false) t)
        (#goal_patterns (#2 (Test_Declared_Experience.the_entry \<^context> Experience.Proof
          "odot_regroup"))))
  \<close>
  show True ..
qed

ML \<open>
Test_Declared_Experience.assert "not after the proof"
  (Test_Declared_Experience.names \<^context> Experience.Formalization =
    ["card_of_infinite_set", "from_bundle"])
\<close>

(*the same at theory level: the entry gains the term over f*)
interpretation f: odot f .

ML \<open>
Test_Declared_Experience.assert "interpretation over an unfixed free"
  (exists (fn (_, t) => exists_subterm (fn Free ("f", _) => true | _ => false) t)
    (#goal_patterns (#2 (Test_Declared_Experience.the_entry \<^context> Experience.Proof
      "odot_regroup"))))
\<close>

(*a pattern over a fixed variable is accepted; `declare` also applies the
  declaration to the theory, which reuses the term read here, Free g included*)
context
  fixes g :: "nat \<Rightarrow> nat"
begin

declare [[proof_experience g_fixed
  when_to_use \<open>Rewriting with `g`.\<close>
  goal_patterns \<open>g _ = _\<close>
  experience \<open>Unfold `g`.\<close>]]

end

ML \<open>
local
open Test_Declared_Experience
val (_, decl, thy_name) = the_entry \<^context> Experience.Proof "g_fixed"
in
val _ = assert "under context fixes: recorded here" (thy_name = Context.theory_long_name \<^theory>)
val _ = assert "under context fixes: the term over g"
  (exists (fn (_, t) => exists_subterm (fn Free ("g", _) => true | _ => false) t)
    (#goal_patterns decl))
end
\<close>

ML \<open>
local
open Test_Declared_Experience
val ctxt = \<^context>
val main = \<^theory>\<open>Main\<close>

(*a merge of two parents declaring the same content: one entry, the first
  parent's recorded theory, the pattern terms of both*)
val text = "_ dvd ?b"
fun pattern T = (text, Const (\<^const_name>\<open>dvd\<close>, T --> T --> HOLogic.boolT) $ Var (("_dummy_", 1), T) $ Var (("b", 0), T))
fun decl T =
  {category = Experience.Proof, name = "merged", when_to_use = "w", experience = "e",
   goal_patterns = [pattern T]} : Experience.declaration
fun parent name T =
  Theory.begin_theory (name, Position.none) [main]
  |> Context.theory_map (Experience.declare (decl T))
  |> Theory.end_theory
val merged =
  Theory.begin_theory ("Test_Declared_Experience_Merge", Position.none)
    [parent "Test_Declared_Experience_A" \<^typ>\<open>nat\<close>,
     parent "Test_Declared_Experience_B" \<^typ>\<open>int\<close>]
val entries = Experience.declared (Context.Theory merged) Experience.Proof
in
val _ = assert "one entry at a merge" (length entries = 1)
val _ = assert "the first parent's recorded theory" (#3 (hd entries) = "Test_Declared_Experience_A")
val _ = assert "the terms of both"
  (map #2 (#goal_patterns (#2 (hd entries))) = map (#2 o pattern) [\<^typ>\<open>nat\<close>, \<^typ>\<open>int\<close>])

(*the checks, with the approved texts*)
fun refused name text msg =
  let val actual = failure_of (fn () => apply_attribute name ctxt text)
  in assert ("expected " ^ quote msg ^ ", got " ^ quote actual) (actual = msg) end
val _ = refused "formalization_experience"
  "\"\" when_to_use \<open>w\<close> experience \<open>e\<close>"
  "Formalization experience: name must not be empty"
val _ = refused "formalization_experience"
  "card_of_infinite_set when_to_use \<open>  \<close> experience \<open>e\<close>"
  "Formalization experience \"card_of_infinite_set\": when_to_use must not be empty"
val _ = refused "proof_experience"
  "derivative_by_intros when_to_use \<open>w\<close> goal_patterns \<open>_ dvd _\<close> experience \<open>\<close>"
  "Proof experience \"derivative_by_intros\": experience must not be empty"
val _ = refused "proof_experience"
  "derivative_by_intros when_to_use \<open>w\<close> goal_patterns \<open>f x dvd D\<close> experience \<open>e\<close>"
  ("Proof experience \"derivative_by_intros\", goal pattern \"f x dvd D\": f is neither a " ^
   "constant nor fixed here; write _ or ?f for an open position, or import the theory that " ^
   "defines it")
(*Isabelle's own errors: no pattern, an unreadable one*)
val _ = failure_of (fn () => apply_attribute "proof_experience" ctxt
  "p when_to_use \<open>w\<close> experience \<open>e\<close>")
val _ = failure_of (fn () => apply_attribute "proof_experience" ctxt
  "p when_to_use \<open>w\<close> goal_patterns \<open>_ +\<close> experience \<open>e\<close>")
end
\<close>

end
