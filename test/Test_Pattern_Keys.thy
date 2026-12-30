(*
  The keys of SEARCH_INDEX_PLAN.md §4.3 and of a pattern as read (PATTERN_PLACEHOLDER_PLAN.md §6),
  the name test (§5.4) and Context_Callbacks.mk_pattern_matcher:
  - no match lost: every proposition the full match accepts is proposed by the pattern's keys and
    passes the name test, for hand-made patterns, patterns made from subterms of the facts of
    Main, and each of their readings as a pattern without placeholders;
  - the examples of the plan's §6 and §11, with their keys;
  - positions, and propositions with beta-redexes.
*)
theory Test_Pattern_Keys
  imports Test_Placeholder_Search "HOL-Library.Function_Algebras"
begin

consts cc :: "nat \<Rightarrow> nat" dd :: "nat \<Rightarrow> nat" ee :: nat aa :: nat gg :: "(nat \<Rightarrow> nat) \<Rightarrow> nat"
  (*stand-ins for constants of concepts: a structure in front*)
  mm :: "'s \<Rightarrow> 'a \<Rightarrow> 'a \<Rightarrow> 'a" gi :: "'s \<Rightarrow> 'a \<Rightarrow> 'a"
  plus2 :: "'s \<Rightarrow> 'a \<Rightarrow> 'a \<Rightarrow> 'a" rel :: "'s \<Rightarrow> 'a \<Rightarrow> 'a \<Rightarrow> bool"

ML \<open>
structure Pattern_Keys_Test =
struct

open Placeholder_Search_Test

val co = Context_Callbacks.coercion_ignores
val plain_pattern = Context_Callbacks.plain_pattern
(*reading here, where the stand-ins are declared*)
val here = \<^context>
fun read_here s = untyped (Syntax.read_term (Proof_Context.set_mode Proof_Context.mode_pattern here) s)
fun spec_here (s, tab) = pattern (read_here s) (map (fn (x, cs) => ((x, 0), map read_here cs)) tab)
fun pkeys p = Context_Callbacks.keys_of_pattern_as_read co p
(*each proposition's keys made once*)
val prop_keys =
  let val memo = Unsynchronized.ref (Termtab.empty : Context_Callbacks.keys Termtab.table)
  in
    fn t =>
      (case Termtab.lookup (!memo) t of
        SOME k => k
      | NONE => let val k = Context_Callbacks.keys_of_prop co t in memo := Termtab.update (t, k) (!memo); k end)
  end
fun get_names t = Term.add_const_names t (Term.add_free_names t [])

(* every proposition that the search accepts with every candidate, counting only a run whose term
   has a name where no part asks one (§5.4), is proposed and passes the name test, and
   mk_pattern_matcher agrees with that search on every proposition tried *)
fun no_match_lost label p tried =
  let
    val pk = pkeys p
    val search =
      #1 o walk_runs (Context_Callbacks.search_runs co {fit = fn _ => true, need_name = is_some (#any_of pk)} p
        (all_left p))
    val matcher = Context_Callbacks.mk_pattern_matcher ctxt [p] []
    fun check t =
      let val found = search t in
        assert (label ^ ": proposed " ^ Syntax.string_of_term ctxt t)
          (not found orelse Context_Callbacks.proposes pk (prop_keys t));
        assert (label ^ ": the name test passes " ^ Syntax.string_of_term ctxt t)
          (not found orelse is_some (Context_Callbacks.name_test pk (get_names t)));
        assert (label ^ ": mk_pattern_matcher on " ^ Syntax.string_of_term ctxt t) (matcher t = found);
        found
      end
  in length (filter check tried) end

(* each reading as a pattern without placeholders: its keys are those of every reading *)
fun readings_lose_nothing label p tried =
  readings p |> List.app (fn r =>
    let
      val keys = Context_Callbacks.keys_of_pattern co (Context_Callbacks.prepare_pattern r)
      val m = Context_Callbacks.matches_subterm_relaxed ctxt co (Context_Callbacks.plain_pattern r)
      fun has ({names, pairs} : Context_Callbacks.keys) =
        subset (op =) (#names keys, names) andalso subset (op =) (#pairs keys, pairs)
    in
      List.app (fn t => assert (label ^ ", a reading: proposed " ^ Syntax.string_of_term ctxt t)
        (not (m t) orelse has (prop_keys t))) tried
    end)

(* the facts that hold the names of a reading with a name, at most 500 of them, evenly spread *)
val named_props = map (fn t => (t, sort_distinct string_ord (names t))) props
fun with_names_at_most n p =
  let
    val nss = distinct (op =) (filter_out null (map (sort_distinct string_ord o names) (readings p)))
    val ts = named_props
      |> map_filter (fn (t, ns) => if exists (fn r => Ord_List.subset string_ord (r, ns)) nss then SOME t else NONE)
    val step = Int.max (1, length ts div n)
  in map_filter (fn (i, t) => if i mod step = 0 then SOME t else NONE) (map_index I ts) end
val with_names = with_names_at_most 500

val hand_found =
  MATCH |> map (fn (s, tab) =>
    let val p = lift (spec (s, tab)) and tried = with_names (spec (s, tab))
    in
      (*the readings of the larger tables are matched by Test_Placeholder_Search already*)
      if length (readings p) <= 8 then readings_lose_nothing s (spec (s, tab)) tried else ();
      no_match_lost s p tried
    end)
val _ = assert "hand-made patterns find something" (exists (fn n => n > 0) hand_found)

val random_found =
  let
    val state = Unsynchronized.ref 20261230
    fun rand k =
      let fun step () = (state := (!state * 1103515245 + 12345) mod 2147483648; !state div 65536)
      in (step () * 32768 + step ()) mod k end
    val pool = Vector.fromList (filter (fn t => size_of_term t <= 120) props)
    val consts = distinct (op =) (maps (fn t => Term.add_const_names t []) (take 2000 props))
    fun prop_at i = Vector.sub (pool, i)
    fun go 0 _ n = n
      | go _ 0 n = n
      | go k tries n =
          let val own = prop_at (rand (Vector.length pool)) in
            (case random_pattern rand consts own of
              SOME p =>
                let val tried = own :: map (fn _ => prop_at (rand (Vector.length pool))) (1 upto 4)
                in
                  readings_lose_nothing "a random pattern" p tried;
                  go (k - 1) tries (n + no_match_lost "a random pattern" p tried)
                end
            | NONE => go k (tries - 1) n)
          end
  in go 300 3000 0 end
val _ = assert ("random patterns: " ^ int random_found ^ " found") (random_found >= 300)


(* patterns without placeholders made from subterms of the facts, in beta-normal form, some of their
   closed subterms made variables: subterms under an abstraction or a coercion, and patterns that
   hold a coercion, half of them where the fact has one *)
val subterm_found =
  let
    val state = Unsynchronized.ref 20261231
    fun rand k =
      let fun step () = (state := (!state * 1103515245 + 12345) mod 2147483648; !state div 65536)
      in (step () * 32768 + step ()) mod k end
    val pool = Vector.fromList (filter (fn t => size_of_term t <= 120) props)
    fun closed u = null (loose_bnos u)
    fun subs u acc =
      let val acc' = if closed u andalso not (is_Var u) then u :: acc else acc
      in (case u of f $ x => subs f (subs x acc') | Abs (_, _, b) => subs b acc' | _ => acc') end
    val has_co = Term.exists_Const (fn (c, _) => Strhashtab.defined co c)
    fun pattern_of prop =
      let
        val all = subs (Envir.beta_norm prop) []
        val cos = filter has_co all
        val from = if not (null cos) andalso rand 2 = 0 then cos else all
        val k = Unsynchronized.ref 0
        fun gen top u =
          if not top andalso closed u andalso rand 10 < 3 then (k := !k + 1; Var (("g", !k), dummyT))
          else (case u of f $ x => gen false f $ gen false x | Abs (x, T, b) => Abs (x, T, gen false b) | _ => u)
        val t = gen true (nth from (rand (length from)))
      in if null (names t) then NONE else SOME t end
    fun go 0 _ n = n
      | go _ 0 n = n
      | go k tries n =
          let val own = Vector.sub (pool, rand (Vector.length pool)) in
            (case pattern_of own of
              SOME t =>
                let
                  val p = plain_pattern t
                  val tried = own :: with_names_at_most 40 p @ map (fn _ => Vector.sub (pool, rand (Vector.length pool))) (1 upto 5)
                in go (k - 1) tries (n + no_match_lost "a pattern from a subterm" p tried) end
            | NONE => go k (tries - 1) n)
          end
  in go 300 3000 0 end
val _ = assert ("patterns from subterms: " ^ int subterm_found ^ " found") (subterm_found >= 300)

(* the sums of the index plan's §10 *)
val sum_found =
  ["\<Sum>i = 0..?n. of_nat i", "\<Sum>i\<in>?A. of_nat i", "\<Sum>i\<in>?A. of_int i"]
  |> map (fn s => let val p = plain_pattern (read s) in no_match_lost s p (with_names p) end)
val _ = assert ("the sums: " ^ commas (map int sum_found)) (exists (fn n => n > 0) sum_found)

(* of_nat ?n gives nothing, as today *)
val _ = assert "of_nat ?n gives nothing"
  (not (exists (Context_Callbacks.mk_prop_pattern_matcher ctxt [read "of_nat ?n"] []) props))


(** the examples **)

fun keys_eq ({names, pairs} : Context_Callbacks.keys) (ns, ps) =
  eq_set (op =) (names, ns) andalso eq_set (op =) (pairs, ps)
fun pk_of s tab = pkeys (spec (s, tab))
val plus = \<^const_name>\<open>plus\<close> and times = \<^const_name>\<open>times\<close>
val uminus = \<^const_name>\<open>uminus\<close> and inverse = \<^const_name>\<open>inverse\<close>
val Suc = \<^const_name>\<open>Suc\<close> and size = \<^const_name>\<open>size\<close>  (*length abbreviates it*)
val less_eq = \<^const_name>\<open>less_eq\<close> and filter_c = \<^const_name>\<open>filter\<close>

(* double negation: part 1 nothing; part 2 one name each; part 3 the four pairs *)
val _ =
  let val {every, candidates, nested, any_of} = pk_of "?P (?Q ?x)" (each ["P", "Q"] ["uminus", "inverse"])
  in
    assert "- (- ?x): part 1" (keys_eq every ([], []));
    assert "- (- ?x): part 2"
      (map (map (fn k => keys_eq k ([uminus], []))) candidates = [[true, false], [true, false]] andalso
       map (map (fn k => keys_eq k ([inverse], []))) candidates = [[false, true], [false, true]]);
    assert "- (- ?x): part 3"
      (case nested of
        [((0, 1), ks)] =>
          length ks = 4 andalso
          ListPair.all (uncurry keys_eq) (ks, [([], [(uminus, 0, uminus)]), ([], [(uminus, 0, inverse)]),
            ([], [(inverse, 0, uminus)]), ([], [(inverse, 0, inverse)])])
      | _ => false);
    assert "- (- ?x): something asked" (is_none any_of)
  end

(* the positions of §6, with stand-ins mm and gi for monoid.mult and group.inv, and Isabelle's inv by
   its expansion inv_into top *)
val [mm, gi, plus2, rel] = map (fn s => #1 (dest_Const (read_here s))) ["mm", "gi", "plus2", "rel"]
val inv_into = \<^const_name>\<open>inv_into\<close> and top = \<^const_name>\<open>top\<close>
val eq = \<^const_name>\<open>HOL.eq\<close>
fun pk_here s tab = pkeys (spec_here (s, tab))
fun part3 ({nested, ...} : Context_Callbacks.pattern_keys) = maps #2 nested
val _ =
  let
    val pk as {every, candidates, ...} = pk_here "?M ?x (?I ?y)" [("M", ["(*)", "mm ?v"]), ("I", ["gi ?u", "inv"])]
  in
    assert "?x * inv ?y: part 1" (keys_eq every ([], []));
    assert "?x * inv ?y: part 2"
      (ListPair.allEq (uncurry keys_eq) (flat candidates,
        [([times], []), ([mm], []), ([gi], []), ([inv_into, top], [(inv_into, 0, top)])]));
    assert "?x * inv ?y: part 3"
      (ListPair.allEq (uncurry keys_eq) (part3 pk,
        [([], [(times, 1, gi)]), ([], [(times, 1, inv_into)]), ([], [(mm, 2, gi)]), ([], [(mm, 2, inv_into)])]))
  end
val _ =
  let val pk = pk_here "?P (?Q ?x)" (each ["P", "Q"] ["uminus", "gi ?u"])
  in
    assert "- (- ?x): part 3"
      (ListPair.allEq (uncurry keys_eq) (part3 pk,
        [([], [(uminus, 0, uminus)]), ([], [(uminus, 0, gi)]), ([], [(gi, 1, uminus)]), ([], [(gi, 1, gi)])]))
  end
(* a term handed over: read as =, ?P leaves ?Q's argument out, so that combination has no key and
   the two ask nothing *)
val _ =
  let
    val pk as {candidates, nested, ...} =
      pk_here "?P (?Q ?a ?b) (plus2 ?w (?R ?a ?b) ?c) ?c"
        [("P", ["\<lambda>e a b. a = b", "\<lambda>e a b. rel ?v e b"]), ("Q", ["(*)", "mm ?s"]), ("R", ["(*)", "mm ?t"])]
  in
    assert "a term handed over: part 2 of ?P"
      (ListPair.allEq (uncurry keys_eq) (hd candidates, [([eq, plus2], [(eq, 0, plus2)]), ([rel], [])]));
    assert "a term handed over: part 3 of ?P and ?Q"
      (case AList.lookup (op =) nested (0, 1) of
        SOME [k1, k2, k3, k4] =>
          keys_eq k1 ([], []) andalso keys_eq k2 ([], []) andalso
          keys_eq k3 ([times], [(rel, 1, times)]) andalso keys_eq k4 ([mm], [(rel, 1, mm)])
      | _ => false);
    assert "a term handed over: asked" (is_none (#any_of pk))
  end

(* a candidate that leaves out an argument: part 1 nothing, part 2 plus with length, or Suc *)
val _ =
  let val {every, candidates, ...} = pk_of "?R (length ?u) ?z" [("R", ["(+)", "\<lambda>a b. Suc b"])]
  in
    assert "?R (length ?u) ?z: part 1" (keys_eq every ([], []));
    assert "?R (length ?u) ?z: part 2"
      (case candidates of
        [[k1, k2]] => keys_eq k1 ([plus, size], [(plus, 0, size)]) andalso keys_eq k2 ([Suc], [])
      | _ => false)
  end

(* a pair of part 3 is that of the constant the outer candidate puts over the inner placeholder *)
val _ =
  let val {nested, ...} = pk_of "?R (?Q ?u) ?z" [("R", ["\<lambda>a b. Suc (a + b)", "(*)"]), ("Q", ["length", "rev"])]
  in
    assert "?R (?Q ?u) ?z: part 3 of Suc (a + b) and length"
      (case nested of [((0, 1), k :: _)] => member (op =) (#pairs k) (plus, 0, size) | _ => false)
  end

fun proposed s tab t = Context_Callbacks.proposes (pk_of s tab) (prop_keys t)
val _ = assert "?R (?Q ?x (?P ?y)) ?z proposes Suc (Suc n) \<noteq> n"
  (proposed "?R (?Q ?x (?P ?y)) ?z"
     [("R", ["(+)", "\<lambda>a b. Suc b"]), ("Q", ["(*)", "(-)"]), ("P", ["uminus", "abs"])]
     \<^prop>\<open>Suc (Suc n) \<noteq> n\<close>)
val _ = assert "?Q ?x (?P ?y 0) proposes a + b = b + a"
  (proposed "?Q ?x (?P ?y 0)" [("Q", ["(+)", "(*)"]), ("P", ["(-)", "\<lambda>a b. a"])]
     \<^prop>\<open>(a::nat) + b = b + a\<close>)

(* a candidate that applies an argument keeps none: every Suc a = b that the full match accepts is
   proposed; without = ?y the pattern is not rejected *)
val CR = [("C", ["(\<circ>)", "\<lambda>f g x. f (g x)"]), ("R", ["(+)", "\<lambda>a b. Suc a"])]
val _ =
  let
    val p = spec ("?C (?R ?a) abs ?x = ?y", CR)
    val m = Context_Callbacks.matches_subterm_relaxed ctxt co (lift p)
    val sucs = filter (fn t => member (op =) (names t) Suc) props
  in
    assert "?C (?R ?a) abs ?x = ?y: what it finds is proposed"
      (forall (fn t => not (m t) orelse Context_Callbacks.proposes (pkeys p) (prop_keys t)) sucs);
    assert "?C (?R ?a) abs ?x: not rejected" (is_none (#any_of (pk_of "?C (?R ?a) abs ?x" CR)))
  end

(* no name for certain: looked up by the union of the candidates' names *)
val _ =
  let val {any_of, ...} = pk_of "?P (?Q ?x)" [("P", ["of_nat", "\<lambda>k. top"]), ("Q", ["Suc", "abs"])]
  in
    assert "?P (?Q ?x): the names of its candidates"
      (case any_of of
        SOME ns => eq_set (op =) (ns, [\<^const_name>\<open>top\<close>, Suc, \<^const_name>\<open>abs\<close>])
      | NONE => false)
  end

(* the heads of a body: part 1 has the pair (filter, 0, less_eq), and both are proposed *)
val _ =
  let
    val tab = [("Q", ["Suc", "\<lambda>u. 0"])]
    val {every, ...} = pk_of "filter (\<lambda>z. ?Q z \<le> z) ?ys" tab
  in
    assert "filter (\<lambda>z. ?Q z \<le> z) ?ys: part 1" (member (op =) (#pairs every) (filter_c, 0, less_eq));
    assert "filter (\<lambda>z. ?Q z \<le> z) ?ys proposes both"
      (proposed "filter (\<lambda>z. ?Q z \<le> z) ?ys" tab \<^prop>\<open>filter (\<lambda>z. Suc z \<le> z) xs = []\<close> andalso
       proposed "filter (\<lambda>z. ?Q z \<le> z) ?ys" tab \<^prop>\<open>filter ((\<le>) (0::nat)) xs = xs\<close>)
  end


(** a placeholder applied to distinct variables as the whole pattern (§5.6) **)

(* mk_pattern_matcher against the readings matched one by one and against the search alone, on the
   facts of Main that hold the names of a reading, at most 3,000 *)
fun agrees label p =
  let
    val props = with_names_at_most 3000 p
    (*a reading without a name is no reading (§5.4)*)
    val ms = readings p |> filter_out (null o names)
      |> map (Context_Callbacks.matches_subterm_relaxed ctxt co o Context_Callbacks.plain_pattern)
    val matcher = Context_Callbacks.mk_pattern_matcher ctxt [p] []
    (*the search alone, every candidate given to it*)
    val alone =
      #1 o walk_runs (Context_Callbacks.search_runs co
        {fit = fn _ => true, need_name = is_some (#any_of (pkeys p))} p (all_left p))
    val _ = List.app (fn t => assert (label ^ ": the search alone on " ^ Syntax.string_of_term ctxt t)
      (matcher t = alone t)) props
    val wrong = filter (fn t => matcher t <> exists (fn m => m t) ms) props
    val found = length (filter matcher props)
  in
    assert (label ^ ": " ^ int (length wrong) ^ " differ, first " ^
      (case wrong of t :: _ => Syntax.string_of_term ctxt t | [] => "")) (null wrong);
    found
  end
fun with_hole v ({term, table, lifted, ...} : Context_Callbacks.pattern_as_read) : Context_Callbacks.pattern_as_read =
  {term = term, table = table, holes = Vartab.make [((v, 0), ())], lifted = lifted}

val P2 = "?P ?x ?y"
(*every candidate judged by simple_matcher*)
val n1 = agrees "simple candidates" (spec (P2, [("P", ["(\<le>)", "\<lambda>a b. Suc b", "(+)"])]))
(*one candidate goes to the full match, the others not*)
val n2 = agrees "a candidate to match" (spec (P2, [("P", ["(\<le>)", "\<lambda>a b. a + Suc b"])]))
(*a hole: If ?v ?x ?y goes to the full match*)
val n3 = agrees "a candidate with a hole"
  (with_hole "v" (spec (P2, [("P", ["(\<le>)", "\<lambda>a b. If ?v a b"])])))
(*an argument that is a placeholder: not this case*)
val n4 = agrees "an argument that is a placeholder" (spec ("?P ?x ?Q", [("P", ["(\<le>)", "(+)"]), ("Q", ["0", "Suc 0"])]))
val _ = assert ("the counts " ^ commas (map int [n1, n2, n3, n4]))
  (n1 > 0 andalso n2 > 0 andalso n3 > 0 andalso n4 > 0)


(* the term's own names, where no part asks anything: each candidate leaves out an argument, and a
   reading has its name from the term *)
val n5 = agrees "a name of the term" (spec ("?P (Suc ?u) ?z", [("P", ["\<lambda>a b. a", "\<lambda>a b. b"])]))
val n6 = agrees "a name of the term, below a coercion"
  (spec ("?Q (?P (Suc ?u) ?z)", [("Q", ["of_nat", "abs"]), ("P", ["\<lambda>a b. a", "\<lambda>a b. b"])]))
val _ = assert ("the counts " ^ commas (map int [n5, n6])) (n5 > 0 andalso n6 > n5)


(** positions, and beta-redexes **)

(* in the coercion-free copy, a coercion at a function part leaves its argument's arguments where
   the matcher meets them; a pattern's pair is taken from the head *)
val _ =
  let
    val tab : unit Strhashtab.table = Strhashtab.empty 8
    val _ = Strhashtab.update tab ("k", ())
    val ob = c "k" [c "c" [C "a"]] $ C "x"
    val {pairs, ...} = Context_Callbacks.keys_of_prop tab ob
  in
    assert "k (c a) x: the pairs of c a x" (eq_set (op =) (pairs, [("c", 0, "a"), ("c", 1, "x")]));
    assert "c (d ?x) against c (d a) b"
      (#pairs (Context_Callbacks.keys_of_pattern tab (c "c" [c "d" [V "x" 0]])) = [("c", 0, "d")] andalso
       member (op =) (#pairs (Context_Callbacks.keys_of_prop tab (c "c" [c "d" [C "a"], C "b"]))) ("c", 0, "d"));
    assert "an argument the pattern has eta-contracted"
      (member (op =) (#pairs (Context_Callbacks.keys_of_prop tab (c "c" [Abs ("x", D, c "d" [Bound 0])])))
         ("c", 0, "d"))
  end

(* an abstraction in the pattern against a term that is not one *)
val _ =
  let val t = HOLogic.mk_Trueprop (HOLogic.mk_eq (read_here "gg ((+) (dd aa))", read_here "aa"))
  in
    assert "gg (\<lambda>x. dd (?f x) + x) finds gg ((+) (dd aa))"
      (no_match_lost "an abstraction against a term that is not one"
        (plain_pattern (read_here "gg (\<lambda>x. dd (?f x) + x)")) [t] = 1)
  end

(* a coercion into a function type, with patterns that are not higher-order patterns
   (SEARCH_INDEX_PLAN.md §10) *)
val _ =
  let
    val fact = Thm.full_prop_of @{thm of_nat_fun_apply}
    val t = \<^prop>\<open>(g :: 'a \<Rightarrow> 'b :: semiring_1) y = of_nat (a + b) x\<close>
    fun found s ts = no_match_lost s (plain_pattern (read_here s)) ts
  in
    assert "of_nat ?n ?x = ?y finds of_nat_fun_apply" (found "of_nat ?n ?x = ?y" [fact] = 1);
    assert "?f ?n ?x = of_nat ?n finds of_nat_fun_apply" (found "?f ?n ?x = of_nat ?n" [fact] = 1);
    assert "?P ?a = (?f + ?h) ?x finds g y = of_nat (a + b) x" (found "?P ?a = (?f + ?h) ?x" [t] = 1)
  end

(* a proposition is matched in beta-normal form; the propositions are made with their redexes,
   which reading would take away *)
val [cc, dd, ee, aa] = [\<^term>\<open>cc\<close>, \<^term>\<open>dd\<close>, \<^term>\<open>ee\<close>, \<^term>\<open>aa\<close>]
fun lam b = Abs ("x", \<^typ>\<open>nat\<close>, b)
fun eqp (a, b) = HOLogic.mk_Trueprop (HOLogic.mk_eq (a, b))
fun matches s t =
  (assert "a beta-redex" (not (Envir.beta_norm t aconv t));
   Context_Callbacks.mk_prop_pattern_matcher here [read_here s] [] t)
val _ = assert "cc ee finds (\<lambda>x. cc x) ee" (matches "cc ee" (eqp (lam (cc $ Bound 0) $ ee, ee)))
val _ = assert "cc (dd ?x) finds cc ((\<lambda>y. dd y) aa)"
  (matches "cc (dd ?x)" (eqp (cc $ (lam (dd $ Bound 0) $ aa), aa)))
val _ = assert "cc aa finds cc ((\<lambda>x. x) aa)" (matches "cc aa" (eqp (cc $ (lam (Bound 0) $ aa), aa)))
val _ = assert "dd ee does not find (\<lambda>x. cc) (dd ee)"
  (not (matches "dd ee" (eqp (lam cc $ (dd $ ee) $ aa, aa))))
val _ = assert "cc ee does not find (\<lambda>x. aa) ((\<lambda>y. cc y) ee)"
  (not (matches "cc ee" (eqp (lam aa $ (lam (cc $ Bound 0) $ ee), aa))))
(* the same for a pattern that simple_matcher judges, by itself and as the candidate of a placeholder *)
val gone = eqp (lam cc $ (dd $ ee) $ aa, aa)
val made = eqp (Abs ("f", \<^typ>\<open>nat \<Rightarrow> nat\<close>, Bound 0 $ aa) $ cc, aa)
fun matches_as_read p t =
  (assert "a beta-redex" (not (Envir.beta_norm t aconv t));
   Context_Callbacks.mk_pattern_matcher here [spec_here p] [] t)
val _ = assert "dd ?x does not find (\<lambda>x. cc) (dd ee)" (not (matches "dd ?x" gone))
val _ = assert "cc ?x finds (\<lambda>f. f aa) cc" (matches "cc ?x" made)
val _ = assert "?P ?x with dd, Suc does not find (\<lambda>x. cc) (dd ee)"
  (not (matches_as_read ("?P ?x", [("P", ["dd", "Suc"])]) gone))
val _ = assert "?P ?x with cc, Suc finds (\<lambda>f. f aa) cc"
  (matches_as_read ("?P ?x", [("P", ["cc", "Suc"])]) made)

end
\<close>

end
