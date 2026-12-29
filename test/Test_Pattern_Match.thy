(*
  Context_Callbacks.mk_prop_pattern_matcher: every true match of a term pattern is
  found, however many there are, and a pattern c ?x1 ... ?xn with distinct variables
  (simple_matcher) is judged by c with its n arguments, not by the name c alone.
*)
theory Test_Pattern_Match
  imports Main Isabelle_RPC.Remote_Procedure_Calling
begin

ML \<open>
local
fun assert msg b = if b then () else error ("Test_Pattern_Match: " ^ msg)
val _ = Strhashtab.update Context_Callbacks.coercion_ignores (\<^const_name>\<open>of_nat\<close>, ())

fun matcher pats types =
  (case Context_Callbacks.parse_patterns (Context.Proof \<^context>) (pats, types) of
    (ts, Ts, []) => Context_Callbacks.mk_prop_pattern_matcher \<^context> ts Ts
  | (_, _, warnings) => error (cat_lines warnings))
fun check pat (yes, no) =
  let val matches = matcher [pat] []
      val show = Syntax.string_of_term \<^context>
  in
    List.app (fn t => assert (pat ^ " finds " ^ show t) (matches t)) yes;
    List.app (fn t => assert (pat ^ " does not find " ^ show t) (not (matches t))) no
  end

val props = maps (map Thm.full_prop_of o #2) (Facts.dest_static false [] (Global_Theory.facts_of \<^theory>))
fun count f = length (filter f props)
in
val _ = check "?x + ?y"
  ([\<^prop>\<open>(a::nat) + b = c\<close>, \<^prop>\<open>\<forall>a. Suc (a + b) = c\<close>, \<^prop>\<open>of_nat (a + b) = (c::int)\<close>],
   [\<^prop>\<open>map ((+) (a::nat)) xs = ys\<close>, \<^prop>\<open>(a::nat) * b = c\<close>])
(*more arguments than the pattern gives*)
val _ = check "fst ?p" ([\<^prop>\<open>fst p (x::nat) = (y::nat)\<close>], [\<^prop>\<open>map fst ps = (xs::nat list)\<close>])
(*an argument that is an abstraction*)
val _ = check "Ex ?P" ([\<^prop>\<open>\<exists>x y. x < (y::nat)\<close>], [\<^prop>\<open>\<forall>x. x = x\<close>])
val _ = check "(+) ?x" ([\<^prop>\<open>map ((+) (a::nat)) xs = ys\<close>], [\<^prop>\<open>foldr (+) xs (0::nat) = y\<close>])
val _ = check "0" ([\<^prop>\<open>(a::nat) = 0\<close>], [\<^prop>\<open>(a::nat) = 1\<close>])
val _ = check "_ + _" ([\<^prop>\<open>(a::nat) + b = c\<close>], [\<^prop>\<open>map ((+) (a::nat)) xs = ys\<close>])
val _ = check "\<lambda>x y. y + x" ([\<^prop>\<open>(a::nat) + b = c\<close>], [\<^prop>\<open>(a::nat) * b = c\<close>])
(*not simple: a repeated variable, a fixed argument, a variable that is applied*)
val _ = check "?x + ?x" ([\<^prop>\<open>(a::nat) + a = b\<close>], [\<^prop>\<open>(a::nat) + b = c\<close>])
val _ = check "?x + 0" ([\<^prop>\<open>(a::nat) + 0 = b\<close>], [\<^prop>\<open>(a::nat) + b = 0\<close>])
val _ = check "?f (?x + ?y) = ?f ?x + ?f ?y"
  ([\<^prop>\<open>h (a + b) = h a + (h (b::nat) :: nat)\<close>], [\<^prop>\<open>h (a + b) = h a + (k (b::nat) :: nat)\<close>])
(*a coercion is looked through, and asks nothing by itself*)
val _ = check "of_nat ?x + ?y" ([\<^prop>\<open>(a::nat) + b = c\<close>], [\<^prop>\<open>(of_nat a :: int) = b\<close>])
val _ = check "of_nat ?n" ([], [\<^prop>\<open>(of_nat a :: int) = b\<close>])

(*all patterns must match, a type pattern too*)
val both = matcher ["?x + ?y", "?x * ?y"] []
val _ = assert "both patterns" (both \<^prop>\<open>(a::nat) + b * c = d\<close> andalso not (both \<^prop>\<open>(a::nat) + b = d\<close>))
val typed = matcher ["?x + ?y"] ["int"]
val _ = assert "a type pattern" (typed \<^prop>\<open>(a::int) + b = c\<close> andalso not (typed \<^prop>\<open>(a::nat) + b = c\<close>))

(*"_" in a type pattern is a wildcard, each one apart, also with a sort*)
fun type_check pat (yes, no) =
  let val matches = matcher [] [pat]
      val show = Syntax.string_of_term \<^context>
  in
    List.app (fn t => assert (pat ^ " finds " ^ show t) (matches t)) yes;
    List.app (fn t => assert (pat ^ " does not find " ^ show t) (not (matches t))) no
  end
val _ = type_check "_ set" ([\<^prop>\<open>(A::nat set) = B\<close>], [\<^prop>\<open>(xs::nat list) = ys\<close>])
val _ = type_check "(_, _) prod" ([\<^prop>\<open>fst (p::nat \<times> int) = n\<close>], [\<^prop>\<open>(n::nat) = m\<close>])
val _ = type_check "(_::linorder) list"
  ([\<^prop>\<open>(xs::nat list) = ys\<close>], [\<^prop>\<open>(xs::nat set list) = ys\<close>])
(*a named type variable the fallback makes "_" is a wildcard too, with a warning*)
val _ =
  (case Context_Callbacks.parse_patterns (Context.Proof \<^context>) ([], ["(nat, ?n) prod"]) of
    (_, [T], [_]) =>
      assert "(nat, ?n) prod finds nat \<times> int"
        (Context_Callbacks.mk_prop_pattern_matcher \<^context> [] [T]
          \<^prop>\<open>fst (p::nat \<times> int) = n\<close>)
  | _ => error "Test_Pattern_Match: (nat, ?n) prod is read, with one warning")

(*nothing bounds the matches, whichever way a pattern is judged*)
fun applied c n = exists_subterm (fn t =>
  (case strip_comb t of (Const (d, _), args) => c = d andalso length args >= n | _ => false))
val eqs = count (applied \<^const_name>\<open>HOL.eq\<close> 2)
val _ = assert "more than 200 equations" (eqs > 200)
val _ = assert "every equation" (count (matcher ["?x = ?y"] []) = eqs)
val _ = assert "more than 200 matches of a pattern that is not simple"
  (count (matcher ["of_nat ?x = ?y"] []) > 200)
val comm = matcher ["?x * ?y = ?y * ?x"] []
val _ = assert "commutativity after every other proposition"
  (count comm > 0 andalso comm (Thm.full_prop_of @{thm mult.commute}))
end
\<close>

end
