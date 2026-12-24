(*
  Declared experiences (Tools/experience.ML): the declarations that
  Test_Declared_Experience sees -- at theory level, in a locale, in a bundle.
*)
theory Test_Declared_Experience_Base
  imports Main Isabelle_RPC.Remote_Procedure_Calling
begin

declare [[formalization_experience card_of_infinite_set
  when_to_use \<open>Stating a property of the cardinality `card A` of a set that may be infinite.\<close>
  experience \<open>`card A` is 0 for an infinite set `A`; add the premise `finite A` to a statement about `card A`.\<close>]]

declare [[proof_experience dvd_by_witness
  when_to_use \<open>Proving a divisibility.\<close>
  goal_patterns \<open>_ dvd _\<close> and \<open>?a dvd ?a * _\<close>
  experience \<open>Give the witness `k` of `b = a * k`.\<close>]]

(*the same content again*)
declare [[proof_experience dvd_by_witness
  when_to_use \<open>Proving a divisibility.\<close>
  goal_patterns \<open>_ dvd _\<close> and \<open>?a dvd ?a * _\<close>
  experience \<open>Give the witness `k` of `b = a * k`.\<close>]]

locale odot =
  fixes odot :: "'a \<Rightarrow> 'a \<Rightarrow> 'a" (infixl \<open>\<odot>\<close> 70)
begin

declare [[proof_experience odot_regroup
  when_to_use \<open>Regrouping a product of `\<odot>`.\<close>
  goal_patterns \<open>(_ \<odot> _) \<odot> _ = _\<close>
  experience \<open>Unfold `\<odot>`, then regroup.\<close>]]

end

bundle experience_bundle =
  [[formalization_experience from_bundle
      when_to_use \<open>Formalizing where the bundle is included.\<close>
      experience \<open>The bundle's experience.\<close>]]

end
