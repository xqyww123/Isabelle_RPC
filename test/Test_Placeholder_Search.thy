(*
  Context_Callbacks.matches_subterm_relaxed and search_runs on patterns with placeholders
  (PATTERN_PLACEHOLDER_PLAN.md §5), with hand-made tables:
  - without holes the search accepts what today's full match accepts on some reading: hand-made
    patterns and patterns made from subterms of facts, over the facts of Main, and the cases of
    rounds 7 and 12 with their runs;
  - with holes and a structure test it passes attempts at a coercion by where the first success
    does not fit, with the answers and runs of round 12 (r9_freehole);
  - the runs stay bounded where coercions are stacked; the candidates left of a placeholder and
    need_name are honoured;
  - hit_relaxed, in both modes, gives on a fixed corpus what it gave before the change.
*)
theory Test_Placeholder_Search
  imports Main Isabelle_RPC.Remote_Procedure_Calling
begin

ML \<open>
structure Placeholder_Search_Test =
struct

fun assert msg b = if b then () else error ("Test_Placeholder_Search: " ^ msg)
val int = string_of_int

(* the test's own coercions; Context_Callbacks.coercion_ignores is not touched *)
val ignores : unit Strhashtab.table = Strhashtab.empty 8
val _ = List.app (fn c => Strhashtab.update ignores (c, ()))
  [\<^const_name>\<open>of_nat\<close>, \<^const_name>\<open>of_int\<close>, "coe", "coe2"]

fun pattern term table : Context_Callbacks.pattern_as_read =
  {term = term, table = table, holes = Vartab.empty, lifted = Vartab.empty}

fun all_left ({table, ...} : Context_Callbacks.pattern_as_read) =
  map (fn (_, cs) => 0 upto length cs - 1) table
fun search tests p = Context_Callbacks.search_runs ignores tests p (all_left p)

(* step 7 for a pattern without holes: a placeholder under binders of the pattern, its leading
   abstractions aside, gets them as its first arguments, each candidate abstracts over them and
   applies its own variables to them *)
fun lift ({term, table, ...} : Context_Callbacks.pattern_as_read) : Context_Callbacks.pattern_as_read =
  let
    val phs = map #1 table
    val pre = Unsynchronized.ref (Vartab.empty : int Vartab.table)
    fun go nb L t =
      (case strip_comb t of
        (Var (xi, T), args) =>
          if member (op =) phs xi then
            let val p = nb - L in
              pre := Vartab.update (xi, p) (!pre);
              list_comb (Var (xi, T), map Bound (p - 1 downto 0) @ map (go nb L) args)
            end
          else list_comb (Var (xi, T), map (go nb L) args)
      | (Abs (x, T, b), args) => list_comb (Abs (x, T, go (nb + 1) L b), map (go nb L) args)
      | (h, args) => list_comb (h, map (go nb L) args))
    fun root L (Abs (x, T, b)) = Abs (x, T, root (L + 1) b)
      | root L t = go L L t
    val term' = root 0 term
    fun pre_of xi = the_default 0 (Vartab.lookup (!pre) xi)
    fun lift_cand p c =
      let
        fun lv k (Var (xi, T)) = list_comb (Var (xi, T), map Bound (k + p - 1 downto k))
          | lv k (Abs (x, T, b)) = Abs (x, T, lv (k + 1) b)
          | lv k (f $ u) = lv k f $ lv k u
          | lv _ a = a
      in funpow p (fn b => Abs ("b", dummyT, b)) (lv 0 c) end
    val table' = map (fn (xi, cs) => (xi, map (lift_cand (pre_of xi)) cs)) table
    fun add xi p = if p > 0 then Vartab.update (xi, p) else I
    val lifted =
      fold (fn (xi, cs) => add xi (pre_of xi) #>
        fold (fn c => fold (fn (v, _) => add v (pre_of xi)) (Term.add_vars c [])) cs) table Vartab.empty
  in {term = term', table = table', holes = Vartab.empty, lifted = lifted} end

(* the readings, each a pattern without placeholders; before lifting, as the rule of §5.1 has them *)
fun readings ({term, table, ...} : Context_Callbacks.pattern_as_read) =
  fold_rev (fn (xi, cs) => fn rest => maps (fn c => map (cons (xi, c)) rest) cs) table [[]]
  |> map (fn s => Envir.beta_norm (Term.subst_Vars s term))

fun oracle ctxt p =
  let val ms = map (Context_Callbacks.matches_subterm_relaxed ctxt ignores o Context_Callbacks.plain_pattern)
    (readings p)
  in fn prop => exists (fn m => m prop) ms end

(* the subterm walk with the runs of every subterm tried *)
fun walk_runs at ob =
  let
    val total = Unsynchronized.ref 0
    fun go ob =
      let val {found, runs} = at ob in
        total := !total + runs;
        found orelse
          (case ob of
            Abs (x, T, b) => go (subst_bound (Free (x, T), b))
          | t $ u => go t orelse go u
          | _ => false)
      end
  in (go ob, !total) end

val no_fit = {fit = K true, need_name = false}


(** patterns over HOL **)

val ctxt = \<^context>
val pctxt = Proof_Context.set_mode Proof_Context.mode_pattern ctxt
val untyped = Term.map_aterms (fn Var (xi, _) => Var (xi, dummyT) | a => a)
fun read s = untyped (Syntax.read_term pctxt s)
fun spec (s, tab) = pattern (read s) (map (fn (x, cs) => ((x, 0), map read cs)) tab)

fun mirrored c = [c, "\<lambda>x y. (" ^ c ^ ") y x"]
val MT = ["(*)", "(+)"]
fun each ps cs = map (fn p => (p, cs)) ps

(* round 7's patterns of context B (round12_run_bound/run_a.ML), with Main's constants *)
val MATCH =
 [("?x * ?y = ?y * ?x", []),
  ("?P ?x ?y", [("P", MT)]),
  ("?P ?x ?y = ?Q ?y ?x", each ["P", "Q"] MT),
  ("?P ?x (?Q ?y ?z) = ?R (?S ?x ?y) (?T ?x ?z)", each ["P", "Q", "R", "S", "T"] MT),
  ("?h (?P ?x ?y) = ?Q (?h ?x) (?h ?y)", each ["P", "Q"] MT),
  ("?P (?Q ?x)", each ["P", "Q"] ["uminus", "inverse"]),
  ("?R ?x ?y \<Longrightarrow> ?S ?y ?z \<Longrightarrow> ?T ?x ?z", each ["R", "S", "T"] ["(\<le>)", "\<lambda>x y. y \<le> x", "(<)"]),
  ("?R ?x (?y + ?z)", [("R", ["(\<le>)", "\<lambda>x y. y \<le> x"])]),
  ("?R (?f ?x) ?y", [("R", ["(+)", "\<lambda>a b. Suc b"])]),
  ("sum (\<lambda>i. ?P (?f i) ?c) ?A", [("P", ["(*)", "\<lambda>a b. abs a", "(+)"])]),
  ("\<lambda>x. ?P (?f x) (?g x)", [("P", MT)]),
  ("?P (of_nat ?x) (of_int ?y) = of_nat (?Q ?x ?y)", each ["P", "Q"] MT),
  ("?P ?f ?g = ?h", [("P", ["(\<circ>)", "\<lambda>f g x. f (g x)"])]),
  ("?C (?R ?a) abs ?x = ?y", [("C", ["(\<circ>)", "\<lambda>f g x. f (g x)"]), ("R", ["(+)", "\<lambda>a b. Suc a"])]),
  ("?C (?R ?a) abs ?x", [("C", ["(\<circ>)", "\<lambda>f g x. f (g x)"]), ("R", ["(+)", "\<lambda>a b. Suc a"])]),
  ("?P (?Q ?x)", [("P", ["of_nat", "\<lambda>k. top"]), ("Q", ["Suc", "abs"])]),
  ("?P ?x ?y = ?Q ?y ?x", each ["P", "Q"] (mirrored "(*)")),
  ("?P ?x (?Q ?y ?z) = ?R (?S ?x ?y) (?T ?x ?z)",
   [("P", mirrored "(*)"), ("Q", mirrored "(+)"), ("R", mirrored "(+)"), ("S", mirrored "(*)"), ("T", mirrored "(*)")]),
  ("?P ?x (?Q ?x (?R ?x (?S ?x (?T ?x ?y))))", each ["P", "Q", "R", "S", "T"] (mirrored "(*)")),
  (*the cases of the plan's §11*)
  ("?P", [("P", ["\<lambda>x y. y \<le> x", "(*)"])]),
  ("?P ?c", [("P", ["\<lambda>x y. y \<le> x", "(*)"])]),
  ("\<lambda>x. ?P x ?c", [("P", ["\<lambda>x y. y \<le> x", "(*)"])]),
  ("?f (filter (\<lambda>z. ?P z ?c) ?xs)", [("P", ["\<lambda>x y. y \<le> x", "(*)"])]),
  ("\<lambda>z. ?P z + z", [("P", ["\<lambda>a. 0", "Suc"])]),
  ("?F (\<lambda>z. ?P z + z)", [("P", ["\<lambda>a. 0", "Suc"])]),
  ("\<lambda>z. ?F (?Q z)", [("Q", ["\<lambda>a. a", "Suc"])]),
  ("?G (\<lambda>z. ?F (?Q z))", [("Q", ["\<lambda>a. a", "Suc"])]),
  ("?P ?x 1 = ?y", [("P", ["(-)", "\<lambda>a b. b - a"])]),
  ("of_nat (?P ?x ?y) = ?z", [("P", MT)])]

(* the readings' names, coercions aside; a proposition is judged where it holds all of one's *)
fun names t = filter_out (Strhashtab.defined ignores) (Term.add_const_names t (Term.add_free_names t []))
val props =
  Facts.dest_static false [] (Global_Theory.facts_of \<^theory>)
  |> maps (fn (_, thms) => map Thm.full_prop_of thms)
  |> filter (fn t => size_of_term t <= 200)

(* without candidates that have variables of their own, lifting changes no reading, and the search
   accepts exactly what the oracle does *)
fun check_corpus (s, tab) =
  let
    val p = spec (s, tab)
    val search = Context_Callbacks.matches_subterm_relaxed ctxt ignores (lift p)
    val ref_hit = oracle ctxt p
    val nss = distinct (op =) (map (sort string_ord o names) (readings p))
    val tested = filter (fn t => let val ns = names t in exists (fn r => subset (op =) (r, ns)) nss end) props
    val found = filter search tested
    val expected = filter ref_hit tested
  in
    assert (s ^ ": " ^ int (length found) ^ " found, " ^ int (length expected) ^ " by the readings")
      (eq_list (op aconv) (found, expected));
    length found
  end
val corpus_counts = map check_corpus MATCH

(* the found and the not found of the plan's §11 *)
fun finds s tab yes no =
  let val m = Context_Callbacks.matches_subterm_relaxed ctxt ignores (lift (spec (s, tab)))
  in
    List.app (fn t => assert (s ^ " finds " ^ Syntax.string_of_term ctxt t) (m t)) yes;
    List.app (fn t => assert (s ^ " does not find " ^ Syntax.string_of_term ctxt t) (not (m t))) no
  end
val ge = [("P", ["\<lambda>x y. y \<le> x", "(*)"])]
val _ = finds "?P" ge [\<^prop>\<open>(x::nat) \<le> max x y\<close>] [\<^prop>\<open>filter ((\<le>) (a::nat)) [] = []\<close>]
val _ = finds "?P ?c" ge [\<^prop>\<open>(x::nat) \<le> max x y\<close>] [\<^prop>\<open>filter ((\<le>) (a::nat)) [] = []\<close>]
val _ = finds "\<lambda>x. ?P x ?c" ge [\<^prop>\<open>filter ((\<le>) (a::nat)) [] = []\<close>] []
val _ = finds "?f (filter (\<lambda>z. ?P z ?c) ?xs)" ge
  [\<^prop>\<open>length (filter ((\<le>) (a::nat)) xs) \<le> length xs\<close>] []
(*a candidate that drops a bound argument, under a root abstraction and under the restart*)
val _ = finds "\<lambda>z. ?P z + z" [("P", ["\<lambda>a. 0", "Suc"])] [\<^prop>\<open>(0::nat) + n = n\<close>] []
val _ = finds "?F (\<lambda>z. ?P z + z)" [("P", ["\<lambda>a. 0", "Suc"])] [\<^prop>\<open>map ((+) (0::nat)) xs = xs\<close>] []
(*a projection under a variable*)
val _ = finds "\<lambda>z. ?F (?Q z)" [("Q", ["\<lambda>a. a", "Suc"])] [\<^prop>\<open>(\<lambda>z::nat. z + z) = f\<close>] []
val _ = finds "?G (\<lambda>z. ?F (?Q z))" [("Q", ["Suc", "\<lambda>a. a"])] [\<^prop>\<open>map (\<lambda>z::nat. z + z) xs = ys\<close>] []
(*two candidates with one head: the first fits a subterm, only the second the whole*)
val _ = finds "?P ?x 1 = ?y" [("P", ["(-)", "\<lambda>a b. b - a"])]
  [\<^prop>\<open>(1::int) - n = m\<close>] [\<^prop>\<open>(1::int) - n \<le> m\<close>]

(* round 7's synthetic cases, with the runs of round 12 at the whole walk *)
val FIVE = "?P ?a ?b \<le> ?Q ?c ?d \<Longrightarrow> ?R ?e ?f \<le> ?S ?g ?h \<Longrightarrow> ?T ?i ?j = 0"
val TEN = "?U ?k ?l \<le> ?V ?m ?n \<Longrightarrow> ?W ?o ?p \<le> ?X ?q ?r \<Longrightarrow> ?Y ?s ?t \<le> ?z \<Longrightarrow> " ^ FIVE
fun obj5 s = "a * b \<le> c * d \<Longrightarrow> e * f \<le> g * h \<Longrightarrow> i * j = (" ^ s ^ "::nat)"
val M = mirrored "(*)"
val DIST = "?P ?x (?Q ?y ?z) = ?R (?S ?x ?y) (?T ?x ?z)"
val SYNTHETIC =
 [(FIVE, each ["P", "Q", "R", "S", "T"] M, obj5 "Suc 0", (false, 117)),
  (FIVE, each ["P", "Q", "R", "S", "T"] M, obj5 "0", (true, 6)),
  (FIVE, each ["P", "Q", "R", "S", "T"] MT, obj5 "Suc 0", (false, 63)),
  (DIST, [("P", M), ("Q", mirrored "(+)"), ("R", mirrored "(+)"), ("S", M), ("T", M)],
   "a * (b + c) = d * e + f * (g::nat)", (false, 45)),
  (DIST, [("P", M), ("Q", mirrored "(+)"), ("R", mirrored "(+)"), ("S", M), ("T", M)],
   "(c + b) * a = c * a + b * (a::nat)", (true, 13)),
  (TEN, each ["P", "Q", "R", "S", "T", "U", "V", "W", "X", "Y"] M,
   "k * l \<le> m * n \<Longrightarrow> p * q \<le> r * s \<Longrightarrow> t * u \<le> v \<Longrightarrow> " ^ obj5 "Suc 0",
   (false, 2217)),
  (*instance 2 of §5.2 is needed*)
  ("(\<lambda>x y. ?g y x, \<lambda>z. ?f (?P z ?k)) = ?w", [("P", ["(+)", "\<lambda>a b. a"])],
   "(\<lambda>x y. h (x::nat) (y::nat), \<lambda>z::nat. u + (v::nat)) = w", (true, 5)),
  (*instance 3, in the first-order matcher*)
  ("(?h (Suc ?x), \<lambda>z. ?P ?a z + z) = ?w", [("P", ["(*)", "\<lambda>a b. a"])],
   "(f (Suc (y * v)), (+) (b::nat)) = w", (true, 5))]
val _ = SYNTHETIC |> List.app (fn (s, tab, obj, expected) =>
  let
    val p = lift (spec (s, tab))
    val ob = Envir.beta_norm (Syntax.read_prop ctxt obj)
    val got = walk_runs (search no_fit p) ob
    val ref_got = oracle ctxt (spec (s, tab)) ob
  in
    assert (s ^ " against " ^ obj ^ ": " ^ Bool.toString (#1 got) ^ " in " ^ int (#2 got) ^ " runs")
      (got = expected andalso #1 expected = ref_got)
  end)

(* the assignments tried below a constant: their product, each run after a stop its beginning *)
val _ =
  let
    val ge = ["(\<le>)", "\<lambda>x y. y \<le> x"]
    val p = spec ("\<not> (?P ?x ?y \<and> ?Q ?y ?x)", [("P", ge), ("Q", ge)])
  in
    assert "the product of mirror images below a constant"
      (search no_fit p \<^term>\<open>\<not> (a \<le> b \<and> c < (d::nat))\<close> = {found = false, runs = 7})
  end

(* a run counts with need_name only where its term has a name: of_nat is a coercion *)
val _ =
  let val p = spec ("?P ?x", [("P", ["of_nat", "Suc"])])
  in
    assert "need_name, of_nat"
      (not (#1 (walk_runs (search {fit = K true, need_name = true} p) \<^prop>\<open>(of_nat a :: int) = b\<close>)));
    assert "without need_name, of_nat" (#1 (walk_runs (search no_fit p) \<^prop>\<open>(of_nat a :: int) = b\<close>));
    assert "need_name, Suc" (#1 (walk_runs (search {fit = K true, need_name = true} p) \<^prop>\<open>Suc a = b\<close>))
  end

(* patterns made from subterms of the facts, some constants made placeholders, with candidates
   that swap, leave out, apply or repeat arguments, and decoys (round12_run_bound/hol.ML) *)
fun random_pattern rand consts prop =
  let
    val serial = Unsynchronized.ref 0
    fun next () = (serial := !serial + 1; !serial)
    fun chance a b = rand b < a
    fun pick xs = nth xs (rand (length xs))
    val table = Unsynchronized.ref ([] : (indexname * term list) list)
    val known = Unsynchronized.ref ([] : (term * term) list)
    fun var x = Var ((x, next ()), dummyT)
    fun abss k b = funpow k (fn u => Abs ("x", dummyT, u)) b
    val const = fn c => Const (c, dummyT)
    fun variable t =
      (case sort_distinct int_ord (loose_bnos t) of
        [] =>
          (case AList.lookup (op aconv) (!known) t of
            SOME v => if chance 3 4 then v else var "x"
          | NONE => let val v = var "x" in known := (t, v) :: !known; v end)
      | js =>
          let val bs = map Bound js
          in list_comb (var "f", if chance 1 5 then bs @ [pick bs] else if chance 1 4 then rev bs else bs) end)
    fun gen root t =
      if not root andalso chance 1 6 then variable t
      else
        (case strip_comb t of
          (Const (c, _), args) =>
            if not (null args) andalso length (!table) < 4 andalso chance 2 5 then placeholder c args
            else list_comb (if not (null args) andalso chance 1 10 then var "h" else const c, map (gen false) args)
        | (Abs (x, _, b), []) => Abs (x, dummyT, gen false b)
        | (h, args) => list_comb (h, map (gen false) args))
    and placeholder c args =
      let
        val xi = ("P", next ())
        val _ = table := (xi, []) :: !table
        val n = length args
        fun bounds k = map Bound (k - 1 downto 0)
        val (cand, args') =
          (case rand 7 of
            0 => if n >= 2 then (abss 2 (const c $ Bound 0 $ Bound 1), nth args 1 :: nth args 0 :: drop 2 args)
                 else (const c, args)
          | 1 =>
              let val j = rand (n + 1)
              in (abss (j + 1) (list_comb (const c, map (fn i => Bound (j - i)) (0 upto j - 1))),
                  take j args @ [pick args] @ drop j args) end
          | 2 => (case hd args of g $ b => (abss 2 (const c $ (Bound 1 $ Bound 0)), g :: b :: tl args) | _ => (const c, args))
          | 3 =>
              (case hd args of
                g $ b => (abss 2 (const c $ (Bound 1 $ Bound 0)), Abs ("z", dummyT, incr_boundvars 1 g $ Bound 0) :: b :: tl args)
              | _ => (const c, args))
          | 4 => if n >= 2 andalso nth args 0 aconv nth args 1 then (abss 1 (const c $ Bound 0 $ Bound 0), tl args)
                 else (const c, args)
          | 5 => if null (loose_bnos (hd args)) andalso null (Term.add_vars (hd args) []) andalso size_of_term (hd args) < 4
                 then (const c $ hd args, tl args) else (abss n (list_comb (const c, bounds n)), args)
          | _ => (const c, args))
        val others =
          [const (pick consts), const (pick consts), abss 2 (Bound 1), abss 2 (Bound 0), abss 1 (Bound 0),
           abss 2 (const c $ Bound 0 $ Bound 1), abss 2 (const c $ Bound 1), abss 2 (Bound 1 $ Bound 0),
           const c $ var "v", const c, abss 2 (const (pick consts) $ Bound 0 $ Bound 1),
           abss 2 (const (pick consts) $ (Bound 1 $ Bound 0)), abss 1 (const c $ abss 1 (Bound 1))]
        val decoys = map (fn _ => pick others) (1 upto 1 + rand 3)
        val (l, r) = chop (rand (length decoys + 1)) decoys
        val cands = distinct (op aconv) (if chance 1 8 then decoys else l @ [cand] @ r)
        val args'' = map (gen false) args'
      in
        table := AList.map_entry (op =) xi (K cands) (!table);
        list_comb (Var (xi, dummyT), args'')
      end
    fun parts (t as (f $ u)) acc = parts f (parts u (t :: acc))
      | parts (t as Abs (_, _, b)) acc = parts b (t :: acc)
      | parts _ acc = acc
    val subs = filter (fn t => let val k = size_of_term t in k >= 3 andalso k <= 40 end) (parts prop [])
  in
    if null subs then NONE
    else
      let
        val t = pick subs
        val m = maxidx_of_term t
        val vars = map (fn i => Var (("b", m + 1 + i), dummyT)) (0 upto fold Integer.max (loose_bnos t) 0)
        val t = Term.map_types (K dummyT) (Term.subst_bounds (vars, t))
        val t = Term.map_aterms (fn Var ((x, i), T) => Var (("o" ^ x, i), T) | a => a) t
        val t' = gen true t
        val held = Term.add_var_names t' []
        val table' = rev (!table) |> filter (member (op =) held o #1) |> filter (fn (_, cs) => length cs >= 2)
        val size = fold (Integer.mult o length o #2) table' 1
      in if size <= 64 andalso not (null table') then SOME (pattern t' table') else NONE end
  end

(* the search, every candidate left, against the union of the oracle over the readings, at the
   fact the pattern was made from and at others that hold a reading's names *)
val corpus_random =
  let
    val state = Unsynchronized.ref 20261229
    fun rand k =
      let fun step () = (state := (!state * 1103515245 + 12345) mod 2147483648; !state div 65536)
      in (step () * 32768 + step ()) mod k end
    val pool = Vector.fromList (filter (fn t => size_of_term t <= 120) props)
    val consts = distinct (op =) (maps (fn t => Term.add_const_names t []) (take 2000 props))
    fun prop_at i = Vector.sub (pool, i)
    fun go 0 _ acc = acc
      | go _ 0 acc = acc
      | go k tries (made, accepted) =
          let val own = prop_at (rand (Vector.length pool)) in
            (case random_pattern rand consts own of
              SOME p =>
                let
                  val m = Context_Callbacks.matches_subterm_relaxed ctxt ignores p
                  val ref_hit = oracle ctxt p
                  val obs = own :: map (fn _ => prop_at (rand (Vector.length pool))) (1 upto 4)
                  val ok = filter (fn ob => m ob) obs
                in
                  assert ("a random pattern: " ^ Syntax.string_of_term ctxt (#term p))
                    (map m obs = map ref_hit obs);
                  go (k - 1) tries (made + 1, accepted + length ok)
                end
            | NONE => go k (tries - 1) (made, accepted))
          end
  in go 400 4000 (0, 0) end
val _ = assert ("random patterns: " ^ int (#1 corpus_random) ^ " made, " ^ int (#2 corpus_random) ^ " found")
  (#1 corpus_random = 400 andalso #2 corpus_random >= 400)


(** patterns over constants of no type, with holes and a structure test (round12_run_bound/run_b.ML) **)

val D = dummyT
fun C n = Const (n, D)
fun c n ts = list_comb (C n, ts)
fun V x i = Var ((x, i), D)
fun F x = Free (x, D)
fun lam n b = funpow n (fn u => Abs ("x", D, u)) b
val K = C "K" and K1 = C "K1" and G = C "G"
val i0 = Bound 0

(* first-order matching, also under abstractions, enough for the alternatives below *)
fun fits (a, b) =
  let
    fun m (Var (xi, _)) t env =
          (case AList.lookup (op =) env xi of
            NONE => SOME ((xi, t) :: env)
          | SOME u => if u aconv t then SOME env else NONE)
      | m (Abs (_, _, s)) (Abs (_, _, t)) env = m s t env
      | m (f $ s) (g $ t) env = (case m f g env of SOME env' => m s t env' | NONE => NONE)
      | m s t env = if s aconv t then SOME env else NONE
  in is_some (m a b []) end

(* holes: each with its alternatives, its number of lifted arguments, and whether it is free;
   the test of the structures: every hole that is not free and that the run bound takes one of
   its alternatives (the binding of a bare run padded with abstractions) *)
fun mkpat term table pre holes =
  let
    val alts = map_filter (fn (xi, alts, k, free) => if free then NONE else SOME (xi, (k, alts))) holes
    val lifted = fold (fn (xi, k) => if k > 0 then Vartab.update (xi, k) else I)
      (pre @ map (fn (xi, _, k, _) => (xi, k)) holes) Vartab.empty
    fun fit {insts, bare, noted = _} =
      forall (fn (xi, (k, cands)) =>
        (case Vartab.lookup insts xi of
          NONE => true
        | SOME (_, b) =>
            let val b' = if bare then lam k b else b
            in exists (fn a => fits (a, b')) cands end)) alts
  in
    ({term = term, table = table, holes = Vartab.make (map (fn (xi, _, _, _) => (xi, ())) holes),
      lifted = lifted} : Context_Callbacks.pattern_as_read,
     {fit = fit, need_name = false})
  end
fun judge (p, f) ob = walk_runs (search f p) ob
fun wrap (p : Context_Callbacks.pattern_as_read, f) =
  ({term = c "pair" [V "kk" 0 $ V "uu" 0, #term p], table = #table p, holes = #holes p, lifted = #lifted p}
     : Context_Callbacks.pattern_as_read, f)
fun wrap_ob ob = c "pair" [c "fa" [F "b"], ob]

val nest = c "coe" [c "mult" [K1, F "a", c "mult" [K, F "b", F "c"]]]
val hand =
 [("since: ?f (?P ?x ?y) = ?z, ?P as mult on K or inv  /  coe (a *K1 (b *K c)) = w",
   mkpat (c "eq" [V "f" 9 $ (V "P" 1 $ V "x" 0 $ V "y" 0), V "z" 0])
     [(("P", 1), [lam 2 (c "mult" [V "h" 2, Bound 1, Bound 0]), lam 2 (c "inv" [V "h" 3, Bound 1])])]
     [(("P", 1), 0)] [(("h", 2), [K], 0, false), (("h", 3), [K], 0, false)],
   c "eq" [nest, F "w"], (true, 3)),
  ("since, the placeholder met in the first-order matcher",
   wrap (mkpat (c "eq" [V "f" 9 $ (V "P" 1 $ V "x" 0 $ V "y" 0), V "z" 0])
     [(("P", 1), [lam 2 (c "mult" [V "h" 2, Bound 1, Bound 0]), lam 2 (c "inv" [V "h" 3, Bound 1])])]
     [(("P", 1), 0)] [(("h", 2), [K], 0, false), (("h", 3), [K], 0, false)]),
   wrap_ob (c "eq" [nest, F "w"]), (true, 5)),
  ("when it was noted: ?P as mult on K or fa of its first argument",
   wrap (mkpat (c "eq" [V "f" 9 $ (V "P" 1 $ V "x" 0 $ V "y" 0), V "z" 0])
     [(("P", 1), [lam 2 (c "mult" [V "h" 2, Bound 1, Bound 0]), lam 2 (c "fa" [Bound 1])])]
     [(("P", 1), 0)] [(("h", 2), [K], 0, false)]),
   wrap_ob (c "eq" [nest, F "w"]), (true, 5)),
  ("the same under a binder",
   wrap (mkpat (c "all" [Abs ("i", D, c "eq" [V "f" 9 $ (V "P" 1 $ i0 $ V "x" 0 $ V "y" 0), V "z" 0])])
     [(("P", 1), [lam 3 (c "mult" [V "h" 2 $ Bound 2, Bound 1, Bound 0]), lam 3 (c "inv" [V "h" 3 $ Bound 2, Bound 1])])]
     [(("P", 1), 1)] [(("h", 2), [lam 1 K], 1, false), (("h", 3), [lam 1 K], 1, false)]),
   wrap_ob (c "all" [Abs ("i", D, c "eq" [nest, F "w"])]), (true, 3)),
  ("since, the placeholder under a binder of the pattern",
   wrap (mkpat (V "f" 9 $ c "map" [Abs ("z", D, V "P" 1 $ i0 $ V "x" 0 $ i0), V "w" 0])
     [(("P", 1), [lam 3 (c "mult" [V "h" 2 $ Bound 2, Bound 1, Bound 0]), lam 3 (c "inv" [V "h" 3 $ Bound 2, Bound 1])])]
     [(("P", 1), 1)] [(("h", 2), [lam 1 K], 1, false), (("h", 3), [lam 1 K], 1, false)]),
   wrap_ob (c "coe" [c "map" [Abs ("z", D, c "mult" [K1, F "a", i0]),
     c "map" [Abs ("z", D, c "mult" [K, F "b", i0]), F "c"]]]), (true, 5)),
  ("since, under a binder: all (%i. ?f (?P i ?x ?y))",
   mkpat (c "all" [Abs ("i", D, V "f" 9 $ (V "P" 1 $ i0 $ V "x" 0 $ V "y" 0))])
     [(("P", 1), [lam 3 (c "mult" [V "h" 2 $ Bound 2, Bound 1, Bound 0]), lam 3 (c "inv" [V "h" 3 $ Bound 2, Bound 1])])]
     [(("P", 1), 1)] [(("h", 2), [lam 1 K], 1, false), (("h", 3), [lam 1 K], 1, false)],
   c "all" [Abs ("i", D, nest)], (true, 3)),
  ("a family: all (%i. ?P i (?x i) (?y i)), ?P as mult on gm (?S i) or its mirror on K",
   mkpat (c "all" [Abs ("i", D, V "P" 1 $ i0 $ (V "x" 0 $ i0) $ (V "y" 0 $ i0))])
     [(("P", 1), [lam 3 (c "mult" [V "h" 2 $ Bound 2, Bound 1, Bound 0]), lam 3 (c "mult" [V "h" 3 $ Bound 2, Bound 0, Bound 1])])]
     [(("P", 1), 1)] [(("h", 2), [lam 1 (C "gm" $ (V "S" 4 $ Bound 0))], 1, false), (("h", 3), [lam 1 K], 1, false)],
   c "all" [Abs ("i", D, c "mult" [C "gm" $ (F "Fm" $ i0), F "u" $ i0, F "w" $ i0])], (true, 2)),
  ("the pattern's coercion: coe (?f (?P ?x ?y)) = ?z",
   mkpat (c "eq" [c "coe" [V "f" 9 $ (V "P" 1 $ V "x" 0 $ V "y" 0)], V "z" 0])
     [(("P", 1), [lam 2 (c "mult" [V "h" 2, Bound 1, Bound 0]), lam 2 (c "inv" [V "h" 3, Bound 1])])]
     [(("P", 1), 0)] [(("h", 2), [K], 0, false), (("h", 3), [K], 0, false)],
   c "eq" [c "coe" [nest], F "w"], (true, 3)),
  ("a free hole: ?P as mult on a free hole or inv",
   mkpat (c "eq" [V "f" 9 $ (V "P" 1 $ V "x" 0 $ V "y" 0), V "z" 0])
     [(("P", 1), [lam 2 (c "mult" [V "h" 2, Bound 1, Bound 0]), lam 2 (c "inv" [V "h" 3, Bound 1])])]
     [(("P", 1), 0)] [(("h", 2), [V "v" 5], 0, true), (("h", 3), [K], 0, false)],
   c "eq" [nest, F "w"], (true, 2)),
  ("a term handed over: all (%i. ?P i (?g i) (fa (?g i)) (?b i) = ?b i)",
   mkpat (c "all" [Abs ("i", D, c "eq" [V "P" 1 $ i0 $ (V "g" 0 $ i0) $ c "fa" [V "g" 0 $ i0] $ (V "b" 0 $ i0), V "b" 0 $ i0])])
     [(("P", 1), [lam 4 (c "mult" [V "h" 2 $ Bound 3, Bound 1, Bound 0]), lam 4 (c "fld" [V "h" 3 $ Bound 3, Bound 2, Bound 0])])]
     [(("P", 1), 1)] [(("h", 2), [lam 1 K], 1, false), (("h", 3), [lam 1 K], 1, false)],
   c "all" [Abs ("i", D, c "eq" [c "fld" [K, F "k" $ i0, F "d" $ i0], F "d" $ i0])], (true, 3)),
  ("the bindings in the key: ?f (coe (mult ?h (?f ?x) ?y)) = ?z",
   mkpat (c "eq" [V "f" 9 $ c "coe" [c "mult" [V "h" 2, V "f" 9 $ V "x" 0, V "y" 0]], V "z" 0])
     [] [] [(("h", 2), [K], 0, false)],
   c "eq" [c "coe2" [c "coe" [c "mult" [K, c "coe" [F "a"], F "b"]]], F "w"], (true, 1)),
  ("a hole twice, through a candidate that uses its argument twice",
   mkpat (V "P" 1 $ c "coe" [c "inv" [V "h" 2, V "x" 0]])
     [(("P", 1), [lam 1 (c "mult" [V "h" 3, Bound 0, Bound 0]), lam 1 (c "fa" [Bound 0])])]
     [(("P", 1), 0)] [(("h", 2), [K1], 0, false), (("h", 3), [K], 0, false)],
   c "mult" [K, c "coe" [c "inv" [K1, F "a"]], c "coe" [c "inv" [K1, F "a"]]], (true, 2)),
  ("the same, the proposition's two arguments one term",
   mkpat (V "P" 1 $ c "coe" [c "inv" [V "h" 2, V "x" 0]])
     [(("P", 1), [lam 1 (c "mult" [V "h" 3, Bound 0, Bound 0]), lam 1 (c "fa" [Bound 0])])]
     [(("P", 1), 0)] [(("h", 2), [K1], 0, false), (("h", 3), [K], 0, false)],
   let val arg = c "coe" [c "inv" [K1, F "a"]] in c "mult" [K, arg, arg] end, (true, 2)),
  ("stacked coercions, the fitting structure deeper",
   mkpat (c "eq" [c "coe" [c "coe" [V "f" 9 $ c "mult" [V "h" 2, V "x" 0, V "y" 0]]], V "z" 0])
     [] [] [(("h", 2), [K], 0, false)],
   c "eq" [c "coe" [nest], F "w"], (true, 1)),
  ("a hole three times, every run first-order",
   wrap (mkpat (V "P" 1 $ c "coe" [c "inv" [V "h" 2, V "x" 0]])
     [(("P", 1), [lam 1 (c "mult" [V "h" 3, c "pair" [Bound 0, Bound 0], Bound 0]), lam 1 (c "fa" [Bound 0])])]
     [(("P", 1), 0)] [(("h", 2), [K1], 0, false), (("h", 3), [K], 0, false)]),
   let val arg = c "coe" [c "inv" [K1, F "a"]] in wrap_ob (c "mult" [K, c "pair" [arg, arg], arg]) end,
   (true, 2)),
  ("the same, the hole's structure the other one",
   wrap (mkpat (V "P" 1 $ c "coe" [c "inv" [V "h" 2, V "x" 0]])
     [(("P", 1), [lam 1 (c "mult" [V "h" 3, c "pair" [Bound 0, Bound 0], Bound 0]), lam 1 (c "fa" [Bound 0])])]
     [(("P", 1), 0)] [(("h", 2), [K], 0, false), (("h", 3), [K], 0, false)]),
   let val arg = c "coe" [c "inv" [K1, F "a"]] in wrap_ob (c "mult" [K, c "pair" [arg, arg], arg]) end,
   (false, 40))]
val _ = hand |> List.app (fn (name, pf, ob, expected) =>
  let val got = judge pf ob
  in assert (name ^ ": " ^ Bool.toString (#1 got) ^ " in " ^ int (#2 got) ^ " runs") (got = expected) end)

(* review 9's concern 5 (r9_freehole/hand.ML): ?f (?x * ?y) = ?f ?z with the hole of * in eight
   ways, against ob1 and ob2, the second also with every run first-order *)
fun hole_pat alts fr =
  mkpat (c "eq" [V "f" 9 $ c "mult" [V "h" 2, V "x" 0, V "y" 0], V "f" 9 $ V "z" 0]) [] []
    [(("h", 2), alts, 0, fr)]
val vS = [V "v" 5, c "gm" [V "S" 6]]
val ob1 = c "eq" [c "coe" [c "mult" [K1, F "a", c "mult" [c "gm" [G], F "b", F "c"]]], c "mult" [K1, F "a", F "d"]]
val ob2 = c "eq" [c "coe" [c "mult" [K1, F "a", c "mult" [K, F "b", F "c"]]], c "mult" [K1, F "a", F "d"]]
val variants =
 [("free hole [?v | gm ?S]", vS, true, (true, 2), (true, 2)),
  ("hole [gm ?S]", [c "gm" [V "S" 6]], false, (true, 2), (false, 26)),
  ("free hole [?v]", [V "v" 5], true, (true, 2), (true, 2)),
  ("hole [?v]", [V "v" 5], false, (true, 2), (true, 2)),
  ("written ?G", [V "G" 0], false, (true, 2), (true, 2)),
  ("written K", [K], false, (false, 28), (true, 2)),
  ("written K1", [K1], false, (false, 28), (false, 26)),
  ("written group.monoid G", [c "gm" [G]], false, (true, 2), (false, 26))]
val _ = variants |> List.app (fn (name, alts, fr, e1, e2) =>
  (assert ("?f (?x * ?y) = ?f ?z, " ^ name ^ ", ob1") (judge (hole_pat alts fr) ob1 = e1);
   assert ("?f (?x * ?y) = ?f ?z, " ^ name ^ ", ob2") (judge (hole_pat alts fr) ob2 = e2);
   assert ("?f (?x * ?y) = ?f ?z, " ^ name ^ ", ob2, every run first-order")
     (#1 (judge (wrap (hole_pat alts fr)) (wrap_ob ob2)) = #1 e2)))

(* the bound (round12_run_bound/experiment_growth.ML): under n coercions, against a structure that
   never fits, n + 1 runs at the whole proposition *)
fun coes 0 t = t | coes n t = c "coe" [coes (n - 1) t]
val _ = [1, 2, 4, 8, 12] |> List.app (fn n =>
  let
    val (p, f) = wrap (mkpat (c "eq" [coes n (V "f" 1 $ c "mult" [V "h" 3, F "c", F "a"]), F "d"]) [] []
      [(("h", 3), [K], 0, false)])
    val ob = wrap_ob (c "eq" [coes n (c "mult" [C "K2", F "b", c "mult" [C "K2", F "c", F "a"]]), F "d"])
    val {found, runs} = search f p ob
  in assert (int n ^ " coercions: " ^ int runs ^ " runs") (not found andalso runs = n + 1) end)

(* the candidates left of each placeholder for a proposition (the name test's answer): one left
   is noted before the first run, none left fails where a run meets the placeholder *)
val _ =
  let
    val p1 = pattern (c "eq" [V "P" 0 $ V "x" 0 $ V "y" 0, V "Q" 0 $ V "y" 0 $ V "x" 0])
      [(("P", 0), [C "times", C "plus"]), (("Q", 0), [C "times", C "plus"])]
    val ob1 = c "eq" [c "plus" [F "a", F "b"], c "plus" [F "b", F "a"]]
    val p2 = pattern (c "eq" [V "P" 0 $ (V "Q" 0 $ V "x" 0), V "z" 0])
      [(("P", 0), [lam 1 (C "k"), C "suc"]), (("Q", 0), [C "suc", C "pred"])]
    val ob2 = c "eq" [c "suc" [c "suc" [F "a"]], F "d"]
    fun at p left ob = Context_Callbacks.search_runs ignores no_fit p left ob
  in
    List.app (fn (name, got, expected) => assert (name ^ ": " ^ Bool.toString (#found got) ^ " in " ^
        int (#runs got) ^ " runs") (got = {found = #1 expected, runs = #2 expected}))
     [("all left", at p1 [[0, 1], [0, 1]] ob1, (true, 5)),
      ("one left of each", at p1 [[1], [1]] ob1, (true, 1)),
      ("times alone for ?P", at p1 [[0], [0, 1]] ob1, (false, 1)),
      ("plus first", at p1 [[1, 0], [1, 0]] ob1, (true, 3)),
      ("none left of ?Q", at p1 [[0, 1], []] ob1, (false, 3)),
      ("all left again, the preparations kept", at p1 [[0, 1], [0, 1]] ob1, (true, 5)),
      ("none left of ?Q, which the first candidate of ?P leaves out", at p2 [[0, 1], []] (c "eq" [C "k", F "d"]),
       (true, 2)),
      ("suc alone for ?P, none left of ?Q", at p2 [[1], []] ob2, (false, 1)),
      ("suc alone for both", at p2 [[1], [0]] ob2, (true, 1))]
  end

(* a plain pattern runs once at each subterm *)
val _ = assert "a plain pattern, one run"
  (search no_fit (Context_Callbacks.plain_pattern (read "?x + ?y")) \<^prop>\<open>(a::nat) + b = c\<close>
    = {found = false, runs = 1})

(* hit_relaxed in both modes gives what it gave before the change (Isabelle_RPC e72ed7f): its match
   mode through mk_prop_pattern_matcher, its unify mode through experience_hit_rates.  Nothing here
   holds a coercion, so the global coercion table does not matter. *)
val _ =
  let
    val match_pats =
      ["?x + ?y", "?f (?x + ?y)", "Suc ?n", "?x \<le> ?y \<Longrightarrow> ?y \<le> ?x \<Longrightarrow> ?x = ?y",
       "map ?f (map ?g ?xs)", "\<lambda>x. ?f x", "\<forall>x. ?P x", "?x * ?y = ?y * ?x", "rev (rev ?xs)",
       "?f ?x = ?f ?y", "?f (?x + ?y) = ?f ?x + ?f ?y", "filter (\<lambda>z. ?P z) ?xs", "\<lambda>x y. ?g y x",
       "length (?xs @ ?ys)"]
    val props =
     [\<^prop>\<open>(a::nat) + b = b + a\<close>, \<^prop>\<open>Suc (a + b) = c\<close>,
      \<^prop>\<open>map f (map g xs) = map (f \<circ> g) xs\<close>, \<^prop>\<open>rev (rev xs) = xs\<close>,
      \<^prop>\<open>\<forall>x::nat. x \<le> x\<close>, \<^prop>\<open>x \<le> y \<Longrightarrow> y \<le> x \<Longrightarrow> (x::nat) = y\<close>,
      \<^prop>\<open>(\<lambda>x::nat. x + 1) = f\<close>, \<^prop>\<open>(a::nat) * b = b * a\<close>,
      \<^prop>\<open>h (a + b) = h a + (h b :: nat)\<close>, \<^prop>\<open>filter (\<lambda>z. z \<le> (c::nat)) xs = ys\<close>,
      \<^prop>\<open>\<exists>x::nat. x = 0\<close>, \<^prop>\<open>(1::int) - n = m\<close>, \<^prop>\<open>map ((+) (0::nat)) xs = xs\<close>,
      \<^prop>\<open>length (xs @ ys) = length xs + length ys\<close>,
      \<^prop>\<open>(\<lambda>x y. g y (x::nat)) = (k::nat \<Rightarrow> nat \<Rightarrow> nat)\<close>, \<^prop>\<open>f (Suc n) = f n + (1::nat)\<close>]
    val queries =
      ["?x + ?y = ?y + ?x", "Suc ?n \<le> ?m", "map ?f ?xs = ?ys", "?P ?x \<Longrightarrow> ?Q ?x",
       "\<forall>x. ?P x \<longrightarrow> ?Q x", "rev ?zs", "Suc 0 \<le> (1::nat)", "rev [] = ([]::nat list)",
       "(0::nat) + 0 = 0", "map Suc [0] = [1]"]
    val experiences =
      ["?a + 0 = ?a", "?n + ?m = ?m + ?n", "Suc ?k \<le> ?l \<Longrightarrow> ?k < ?l", "map ?g (?as @ ?bs) = ?cs",
       "\<forall>y. ?R y", "?h (rev ?ws) = ?t", "\<lambda>x. ?F x + ?G x", "Suc 0", "rev ([]::nat list)",
       "(0::nat) + 0", "map Suc ([]::nat list)", "0 \<le> (1::nat)"]
    val (ts, _, _) = Context_Callbacks.parse_patterns (Context.Proof ctxt) (match_pats, [])
    fun bit b = if b then "1" else "0"
    val match_bits = space_implode " " (map (fn t =>
      let val m = Context_Callbacks.mk_prop_pattern_matcher ctxt [t] [] in implode (map (bit o m) props) end) ts)
    val uk = Universal_Key.key_of_theory' \<^theory>
    val unify_bits = space_implode " " (map (fn q => implode (map (fn e =>
      bit (not (null (Context_Callbacks.experience_hit_rates (Context.Proof ctxt) [q] [(uk, [e])])))) experiences))
      queries)
  in
    assert ("match mode: " ^ match_bits) (match_bits =
      "1100001010000101 1100000010000101 0100000000000001 0000010000000000 0010000000000000 0000000000000000 " ^
      "0000100000000000 0000000100000000 0001000000000000 0000000000000000 0000000010000000 0000000001000000 " ^
      "0000000000000000 0000000000000100");
    assert ("unify mode: " ^ unify_bits) (unify_bits =
      "111111111111 101111111111 111111111111 111111111111 111111111111 111111111111 111111110000 " ^
      "111111101000 111111100100 111111100000")
  end

end
\<close>

end
