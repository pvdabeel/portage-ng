/*
  Author:   Pieter Van den Abeele
  E-mail:   pvdabeel@mac.com
  Copyright (c) 2005-2026, Pieter Van den Abeele

  Distributed under the terms of the LICENSE file in the root directory of this
  project.
*/

/** <module> USETEST
Unit tests for the USE rules (Source/Domain/Gentoo/Rules/Resolving/use.pl).

build_with_use state helpers, REQUIRED_USE choice-group seeding,
use_dep_unsat fail-closed checks, leftover ^^ conflict reconciliation
(portage-ng#120), soft-antecedent retract when a HARD BWU pin blocks
`flag? ( body )`, use.mask precedence over soft defaults and use.force,
the cross-dependency build_with_use memo, equality USE pins, IUSE
assoc helpers and ABI_X86 flags. Synthetic qtest entries only; no
knowledge base is needed.
*/

:- module(usetest, []).

:- use_module(library(plunit)).
:- use_module(library(assoc)).
:- use_module(library(lists)).

% =============================================================================
%  USETEST declarations
% =============================================================================

% -----------------------------------------------------------------------------
%  USE helper predicate tests
% -----------------------------------------------------------------------------
:- begin_tests(use_empty_state).

test(empty_state, [true(S == use_state([],[]))]) :-
  use:empty_use_state(S).

:- end_tests(use_empty_state).


:- begin_tests(use_normalize_bwu).

test(already_state, [true(R == use_state([a,b],[c]))]) :-
  use:normalize_build_with_use(use_state([b,a],[c]), R).

test(list_form, [true(R == use_state([x],[y]))]) :-
  use:normalize_build_with_use([required(x), naf(required(y))], R).

test(unknown_form, [true(R == use_state([],[]))]) :-
  use:normalize_build_with_use(42, R).

:- end_tests(use_normalize_bwu).


:- begin_tests(use_context_bwu).

test(with_bwu, [true(S == use_state([a],[]))]) :-
  use:context_build_with_use_state([build_with_use:use_state([a],[])], S).

test(without_bwu, [true(S == use_state([],[]))]) :-
  use:context_build_with_use_state([other_key:val], S).

test(empty_ctx, [true(S == use_state([],[]))]) :-
  use:context_build_with_use_state([], S).

:- end_tests(use_context_bwu).


:- begin_tests(use_bwu_requirements).

test(state_form, [true(En-Dis == [a,b]-[c])]) :-
  use:build_with_use_requirements(use_state([b,a],[c]), En, Dis).

test(list_form_enable, [true(En == [x])]) :-
  use:build_with_use_requirements([required(x)], En, _).

test(list_form_disable_naf, [true(Dis == [y])]) :-
  use:build_with_use_requirements([naf(required(y))], _, Dis).

test(list_form_disable_assumed, [true(Dis == [z])]) :-
  use:build_with_use_requirements([assumed(minus(z))], _, Dis).

:- end_tests(use_bwu_requirements).


% REQUIRED_USE choice-group seeding (portage-ng#87/#88): when a package is
% pulled with an empty build_with_use but its own `|| ( ... )` / `^^ ( ... )`
% choice group has no satisfied member under the profile defaults, the
% resolver must seed the highest-priority member so the package (and its
% conditional dep[flag?] edges) build with the chosen backend. We exercise
% the profile-independent logic directly using a non-existent entry (so
% effective USE is empty and entry_iuse_plus_default is empty), forcing the
% deterministic "last member" fallback.

:- begin_tests(rules_required_use_choice_seed).

test(pick_falls_back_to_last_member, [true(F == z3)]) :-
  use:requse_pick_satisfying_flag(portage://'nonexistent-pkg-0',
      [required(z1), required(z2), required(z3)], F).

test(any_of_unsatisfied_needs_seed, [true(F == z3)]) :-
  use:choice_group_needs_seed(portage://'nonexistent-pkg-0', [], [],
      any_of_group([required(z1), required(z2), required(z3)]), F).

test(any_of_already_satisfied_no_seed, [fail]) :-
  use:choice_group_needs_seed(portage://'nonexistent-pkg-0', [z2], [],
      any_of_group([required(z1), required(z2), required(z3)]), _).

test(exactly_one_unsatisfied_needs_seed, [true(F == z3)]) :-
  use:choice_group_needs_seed(portage://'nonexistent-pkg-0', [], [],
      exactly_one_of_group([required(z1), required(z2), required(z3)]), F).

test(at_most_one_never_seeds, [fail]) :-
  use:choice_group_needs_seed(portage://'nonexistent-pkg-0', [], [],
      at_most_one_of_group([required(z1), required(z2), required(z3)]), _).

test(seed_term_enables_chosen_flag, [true(Out == use_state([z3], []))]) :-
  use:seed_choice_group_term(portage://'nonexistent-pkg-0',
      any_of_group([required(z1), required(z2), required(z3)]),
      use_state([], []), Out).

test(seed_term_passthrough_when_satisfied, [true(Out == use_state([z2], []))]) :-
  use:seed_choice_group_term(portage://'nonexistent-pkg-0',
      any_of_group([required(z1), required(z2), required(z3)]),
      use_state([z2], []), Out).

% A plain required()/conditional term must NOT be seeded from empty BWU
% (only choice groups are), preserving the documented samba-safe behavior.
test(plain_required_not_seeded, [fail]) :-
  use:choice_group_needs_seed(portage://'nonexistent-pkg-0', [], [],
      required(z1), _).

% The seed loop must seed the choice group but leave conditional terms
% (e.g. net-fs/samba's `gpg? ( addc )`) untouched, so it never flips a
% flag away from the profile default and poisons the build_with_use.
test(seed_loop_ignores_conditional_terms,
     [true(Out == use_state([z3], []))]) :-
  use:seed_choice_groups_loop(portage://'nonexistent-pkg-0',
      [ use_conditional_group(positive, gpg, portage://'nonexistent-pkg-0',
                              [required(addc)]),
        any_of_group([required(z1), required(z2), required(z3)]) ],
      use_state([], []), Out, 5).

% A profile-masked member must never be seeded: the profile strips it back
% off at build time, so seeding it guarantees a REQUIRED_USE failure (e.g.
% ^^ ( elogind systemd ) on a non-systemd profile where `systemd` is
% use-masked -> the seeder must pick elogind). portage-ng#91.
test(masked_member_excluded_from_seed,
     [setup(assertz(preference:local_profile_masked_use_flag(z3))),
      cleanup(retract(preference:local_profile_masked_use_flag(z3))),
      true(F == z2)]) :-
  use:requse_pick_satisfying_flag(portage://'nonexistent-pkg-0',
      [required(z1), required(z2), required(z3)], F).

test(seedable_false_for_masked_flag,
     [setup(assertz(preference:local_profile_masked_use_flag(z3))),
      cleanup(retract(preference:local_profile_masked_use_flag(z3))),
      fail]) :-
  use:requse_flag_seedable(portage://'nonexistent-pkg-0', z3).

test(seedable_true_for_unmasked_flag, [true]) :-
  use:requse_flag_seedable(portage://'nonexistent-pkg-0', z1).

% When every member is masked the group is genuinely unsatisfiable; the
% seeder falls back to the full list (last member) rather than failing, so
% the normal domain-assumption path still reports it.
test(all_masked_falls_back_to_full_list,
     [setup(( assertz(preference:local_profile_masked_use_flag(z1)),
              assertz(preference:local_profile_masked_use_flag(z2)),
              assertz(preference:local_profile_masked_use_flag(z3)) )),
      cleanup(( retract(preference:local_profile_masked_use_flag(z1)),
                retract(preference:local_profile_masked_use_flag(z2)),
                retract(preference:local_profile_masked_use_flag(z3)) )),
      true(F == z3)]) :-
  use:requse_pick_satisfying_flag(portage://'nonexistent-pkg-0',
      [required(z1), required(z2), required(z3)], F).

:- end_tests(rules_required_use_choice_seed).


% Synthetic qtest entry fixtures shared by the USE rule units below. All
% are KB-independent: CI has no Portage tree, so no live metadata may be
% required.

%! use_entry_memo_reset(+Repo://Id) is det.
%
% Drops every per-entry USE memo so a unit starts from cold caches.

use_entry_memo_reset(Repo://Id) :-
  retractall(memo:eff_use_cache_(Repo, Id, _, _)),
  retractall(memo:iuse_info_cache_(Repo, Id, _)),
  retractall(memo:self_use_cache_(Repo, Id, _, _)).


%! use_entry_setup(+Repo://Id, +Category, +Name, +Flag) is det.
%
% Registers Repo://Id as version 0 of Category/Name with Flag declared in
% IUSE (default off), on cold USE memos.

use_entry_setup(Repo://Id, Category, Name, Flag) :-
  use_entry_cleanup(Repo://Id),
  assertz(cache:ordered_entry(Repo, Id, Category, Name,
                              version([0],'',4,0,[],0,'0'))),
  assertz(memo:iuse_info_cache_(Repo, Id, iuse_info([Flag], []))).


%! use_entry_cleanup(+Repo://Id) is det.

use_entry_cleanup(Repo://Id) :-
  retractall(cache:ordered_entry(Repo, Id, _, _, _)),
  use_entry_memo_reset(Repo://Id).


% -----------------------------------------------------------------------------
% Candidate USE changes for bracketed dependencies
% -----------------------------------------------------------------------------

:- begin_tests(use_requested_flags).

%! requested_setup(-Id)
%
% One default-off flag and two default-on flags, one of them unrequested.

requested_setup(Id) :-
  Id = 'dev-test/requested-1',
  requested_cleanup(Id),
  assertz(cache:ordered_entry(qtest, Id, 'dev-test', requested,
                              version([1], '', 4, 0, [], 0, '1'))),
  assertz(memo:iuse_info_cache_(qtest, Id,
          iuse_info([qt_off, qt_on, qt_unused], [qt_on, qt_unused]))).


%! requested_cleanup(+Id)
%
% Remove the synthetic candidate and both forms of its USE memo.

requested_cleanup(Id) :-
  use_entry_cleanup(qtest://Id),
  retractall(memo:effective_use_fact(qtest, Id, _)),
  nbstore:reset(memo_candidate_use_flag).


test(only_declared_requests_are_evaluated,
     [setup(requested_setup(Id)), cleanup(requested_cleanup(Id))]) :-
  State = use_state([qt_missing, qt_off, qt_off], [qt_on, qt_absent]),
  use:build_with_use_changes(State, qtest://Id, Changes),
  Changes == [use_change(qt_off, enable), use_change(qt_off, enable),
              use_change(qt_on, disable)],
  nbstore:get(memo_candidate_use_flag, flag(qtest, Id, qt_on), true),
  nbstore:get(memo_candidate_use_flag, flag(qtest, Id, qt_off), false),
  \+ nbstore:get(memo_candidate_use_flag, flag(qtest, Id, qt_unused), _),
  \+ nbstore:get(memo_candidate_use_flag, flag(qtest, Id, qt_missing), _),
  \+ memo:effective_use_fact(qtest, Id, _),
  use:entry_effective_use_set(qtest://Id, Full),
  Full == [qt_on, qt_unused].


test(complete_set_takes_precedence,
     [setup(requested_setup(Id)), cleanup(requested_cleanup(Id))]) :-
  State = use_state([qt_off], [qt_on]),
  use:build_with_use_changes(State, qtest://Id, [_, _]),
  assertz(memo:effective_use_fact(qtest, Id, [qt_off])),
  use:build_with_use_changes(State, qtest://Id, []).


test(next_proof_rechecks_mask_even_when_pinned,
     [setup(requested_setup(Id)), cleanup(requested_cleanup(Id))]) :-
  State = use_state([qt_on], []),
  use:build_with_use_changes(State, qtest://Id, []),
  setup_call_cleanup(
    asserta(preference:local_profile_masked_use_flag(qt_on), Ref),
    memo:with_pinned_knowledge(
      ( memo:clear_caches,
        use:build_with_use_changes(State, qtest://Id, [use_change(qt_on, enable)])
      )),
    erase(Ref)).

:- end_tests(use_requested_flags).


% Joint USE-dep / REQUIRED_USE / profile-hard fail-closed checks
% (portage-ng#109/#111 — emerge use_dep_unsat class).
%
% Synthetic qtest entry + memo:eff_use_cache_/4 (same pattern as
% builder_base_use_state).
:- begin_tests(rules_use_dep_unsat).

ude_entry(qtest://'acct-user/git-0').
ude_requse(exactly_one_of_group([required(git), required(gitea),
                                 required(gitolite)])).

ude_setup :-
  ude_entry(E),
  ude_cleanup,
  E = Repo://Id,
  ude_requse(RU),
  assertz(cache:entry_metadata(Repo, Id, required_use, RU)),
  % Profile/default-on sibling (not HARD atom): positive via eff-use memo.
  assertz(memo:eff_use_cache_(Repo, Id, git, positive)).

ude_cleanup :-
  ude_entry(Repo://Id),
  use_entry_memo_reset(Repo://Id),
  retractall(cache:entry_metadata(Repo, Id, required_use, _)).

% Exactly-one-of with two positives: disable the non-HARD sibling.
test(exactly_one_of_n_gt_1_disables_non_hard,
     [setup(ude_setup), cleanup(ude_cleanup),
      true(Fixes == [disable(git)])]) :-
  ude_entry(E), ude_requse(RU),
  use:requse_term_fixes(E, [gitea], [], RU, Fixes).

% Two HARD enables in ^^ cannot be fixed by disable — Fixes fails.
test(exactly_one_of_two_hard_unfixable,
     [setup(ude_setup), cleanup(ude_cleanup), fail]) :-
  ude_entry(E), ude_requse(RU),
  use:requse_term_fixes(E, [git, gitea], [], RU, _).

% HARD enable of a globally masked flag is use_dep_unsat.
test(bwu_rejects_masked_hard_enable,
     [setup(assertz(preference:local_profile_masked_use_flag(gitea))),
      cleanup(retract(preference:local_profile_masked_use_flag(gitea))),
      fail]) :-
  ude_entry(E),
  use:bwu_respects_profile_hard(E, use_state([gitea], [])).

test(bwu_accepts_unmasked_hard_enable, [true]) :-
  ude_entry(E),
  use:bwu_respects_profile_hard(E, use_state([gitea], [])).

% Post-stabilize joint check: REQUIRED_USE ^^ with two HARD enables fails.
test(use_dep_atom_unsat_on_hard_collision,
     [setup(ude_setup), cleanup(ude_cleanup), fail]) :-
  ude_entry(E),
  use:use_dep_atom_satisfiable(E, use_state([git, gitea], [])).

test(use_dep_atom_sat_after_disable_sibling,
     [setup(ude_setup), cleanup(ude_cleanup), true]) :-
  ude_entry(E),
  use:use_dep_atom_satisfiable(E, use_state([gitea], [git, gitolite])).

:- end_tests(rules_use_dep_unsat).


% HARD consumer pin vs a soft `flag? ( implied )` implication. Body-push
% is preferred when it does not fight BWU; otherwise the soft antecedent
% is retracted -- except an IUSE `+` default in the body, which overturns
% the disable pin (portage-ng#121 / overlay test81). Empty BWU and
% HARD/profile antecedents stay untouched.
:- begin_tests(rules_requse_antecedent_retract).

rar_entry(qtest://'net-fs/samba-0').
rar_impl(use_conditional_group(positive, gpg, qtest://'net-fs/samba-0',
                              [required(addc)])).
rar_ads(use_conditional_group(negative, ads, qtest://'net-fs/samba-0',
                             [required(minus(addc))])).
rar_outer(use_conditional_group(negative, unsupported, qtest://'sci-libs/hdf5-0',
                               [use_conditional_group(positive, threads,
                                   qtest://'sci-libs/hdf5-0',
                                   [required(minus(hl))])])).

rar_setup :-
  rar_cleanup,
  rar_entry(Repo://Id),
  rar_impl(Impl),
  rar_ads(Ads),
  assertz(cache:ordered_entry(Repo, Id, 'net-fs', samba,
                              version([0],'',4,0,[],0,'0'))),
  assertz(cache:entry_metadata(Repo, Id, required_use, Impl)),
  assertz(cache:entry_metadata(Repo, Id, required_use, Ads)),
  assertz(memo:eff_use_cache_(Repo, Id, gpg, positive)),
  assertz(memo:eff_use_cache_(Repo, Id, addc, negative)),
  assertz(memo:eff_use_cache_(Repo, Id, ads, negative)),
  assertz(memo:eff_use_cache_(Repo, Id, client, positive)).

rar_cleanup :-
  rar_entry(Repo://Id),
  retractall(cache:ordered_entry(Repo, Id, _, _, _)),
  retractall(cache:entry_metadata(Repo, Id, required_use, _)),
  use_entry_memo_reset(Repo://Id),
  retractall(preference:local_profile_forced_use_flag(gpg)).

rar_hdf_entry(qtest://'sci-libs/hdf5-0').

rar_hdf_setup :-
  rar_hdf_cleanup,
  rar_hdf_entry(Repo://Id),
  rar_outer(Outer),
  assertz(cache:ordered_entry(Repo, Id, 'sci-libs', hdf5,
                              version([0],'',4,0,[],0,'0'))),
  assertz(cache:entry_metadata(Repo, Id, required_use, Outer)),
  assertz(memo:eff_use_cache_(Repo, Id, threads, positive)),
  assertz(memo:eff_use_cache_(Repo, Id, hl, negative)),
  assertz(memo:eff_use_cache_(Repo, Id, unsupported, negative)).

rar_hdf_cleanup :-
  rar_hdf_entry(Repo://Id),
  retractall(cache:ordered_entry(Repo, Id, _, _, _)),
  retractall(cache:entry_metadata(Repo, Id, required_use, _)),
  use_entry_memo_reset(Repo://Id).

% Consumer HARD `-addc` + soft global gpg → disable gpg, do not enable addc.
test(hard_disable_retracts_soft_antecedent,
     [setup(rar_setup), cleanup(rar_cleanup),
      true(Fixes == [disable(gpg)])]) :-
  rar_entry(E), rar_impl(Impl),
  use:requse_term_fixes(E, [client], [addc], Impl, Fixes).

% No HARD `-addc`: keep the preferred body-push (enable addc).
test(no_hard_pin_still_enables_body,
     [setup(rar_setup), cleanup(rar_cleanup),
      true(Fixes == [enable(addc)])]) :-
  rar_entry(E), rar_impl(Impl),
  use:requse_term_fixes(E, [client], [], Impl, Fixes).

% Another consumer HARD `[gpg]` + HARD `-addc` is an unsat meet.
test(hard_antecedent_not_retracted,
     [setup(rar_setup), cleanup(rar_cleanup), fail]) :-
  rar_entry(E), rar_impl(Impl),
  use:requse_term_fixes(E, [client, gpg], [addc], Impl, _).

% Profile use.force on the antecedent is not soft.
test(profile_forced_antecedent_not_retracted,
     [setup((rar_setup,
             assertz(preference:local_profile_forced_use_flag(gpg)))),
      cleanup(rar_cleanup), fail]) :-
  rar_entry(E), rar_impl(Impl),
  use:requse_term_fixes(E, [client], [addc], Impl, _).

% Full stabilize on a samba-like pair: `-addc` stays, gpg is retracted.
test(stabilize_retracts_gpg_keeps_hard_addc,
     [setup(rar_setup), cleanup(rar_cleanup),
      true(Out == use_state([client], [addc, gpg]))]) :-
  rar_entry(E),
  use:stabilize_required_use(E, use_state([client], [addc]), Out).

test(stabilize_after_retract_is_sat,
     [setup(rar_setup), cleanup(rar_cleanup), true]) :-
  rar_entry(E),
  use:stabilize_required_use(E, use_state([client], [addc]), Out),
  use:use_dep_atom_satisfiable(E, Out).

% Empty BWU still must not invent -gpg from global USE (seed path).
test(empty_bwu_does_not_retract_conditional,
     [setup(rar_setup), cleanup(rar_cleanup),
      true(Out == use_state([], []))]) :-
  rar_entry(E),
  use:stabilize_required_use(E, use_state([], []), Out).

% hdf5: HARD hl(+) vs threads? ( !hl ) → -threads, not +unsupported.
test(nested_retracts_inner_not_escape_hatch,
     [setup(rar_hdf_setup), cleanup(rar_hdf_cleanup),
      true(Out == use_state([hl], [threads]))]) :-
  rar_hdf_entry(E),
  use:stabilize_required_use(E, use_state([hl], []), Out).

test(nested_retract_sat,
     [setup(rar_hdf_setup), cleanup(rar_hdf_cleanup), true]) :-
  rar_hdf_entry(E),
  use:stabilize_required_use(E, use_state([hl], []), Out),
  use:use_dep_atom_satisfiable(E, Out).

% Two soft antecedents of the same HARD-disabled consequent.
test(both_soft_antecedents_retracted,
     [setup(rar_two_setup), cleanup(rar_two_cleanup),
      true(Out == use_state([], [a, b, x]))]) :-
  rar_two_entry(E),
  use:stabilize_required_use(E, use_state([], [x]), Out).

rar_two_entry(qtest://'dev-libs/twoimpl-0').

rar_two_setup :-
  rar_two_cleanup,
  rar_two_entry(Repo://Id),
  A = use_conditional_group(positive, a, Repo://Id, [required(x)]),
  B = use_conditional_group(positive, b, Repo://Id, [required(x)]),
  assertz(cache:ordered_entry(Repo, Id, 'dev-libs', twoimpl,
                              version([0],'',4,0,[],0,'0'))),
  assertz(cache:entry_metadata(Repo, Id, required_use, A)),
  assertz(cache:entry_metadata(Repo, Id, required_use, B)),
  assertz(memo:eff_use_cache_(Repo, Id, a, positive)),
  assertz(memo:eff_use_cache_(Repo, Id, b, positive)),
  assertz(memo:eff_use_cache_(Repo, Id, x, negative)).

rar_two_cleanup :-
  rar_two_entry(Repo://Id),
  retractall(cache:ordered_entry(Repo, Id, _, _, _)),
  retractall(cache:entry_metadata(Repo, Id, required_use, _)),
  use_entry_memo_reset(Repo://Id).

rar_qt_entry(qtest://'dev-qt/qtbase-0').
rar_qt_impl(use_conditional_group(positive, gui, qtest://'dev-qt/qtbase-0',
                                 [any_of_group([required(x11),
                                                required(wayland)])])).

rar_qt_setup :-
  rar_qt_cleanup,
  rar_qt_entry(Repo://Id),
  rar_qt_impl(Impl),
  assertz(cache:ordered_entry(Repo, Id, 'dev-qt', qtbase,
                              version([0],'',4,0,[],0,'0'))),
  assertz(cache:entry_metadata(Repo, Id, required_use, Impl)),
  assertz(cache:entry_metadata(Repo, Id, iuse, plus(gui))),
  assertz(cache:entry_metadata(Repo, Id, iuse, plus(x11))),
  assertz(cache:entry_metadata(Repo, Id, iuse, wayland)),
  assertz(memo:iuse_info_cache_(Repo, Id,
                               iuse_info([gui,wayland,x11],[gui,x11]))),
  assertz(memo:eff_use_cache_(Repo, Id, gui, positive)),
  assertz(memo:eff_use_cache_(Repo, Id, x11, positive)),
  assertz(memo:eff_use_cache_(Repo, Id, wayland, negative)).

rar_qt_cleanup :-
  rar_qt_entry(Repo://Id),
  retractall(cache:ordered_entry(Repo, Id, _, _, _)),
  retractall(cache:entry_metadata(Repo, Id, _, _)),
  use_entry_memo_reset(Repo://Id).

% Overlay test81 / virtualbox-vs-qtbase: projected `-x11` vs IUSE `+x11`
% inside `gui? ( || ( x11 wayland ) )` must keep x11, not retract gui.
test(iuse_plus_arm_overturns_disable_pin,
     [setup(rar_qt_setup), cleanup(rar_qt_cleanup),
      true(Fixes == [enable(x11)])]) :-
  rar_qt_entry(E), rar_qt_impl(Impl),
  use:requse_term_fixes(E, [], [x11], Impl, Fixes).

test(iuse_plus_stabilize_keeps_preferred_arm,
     [setup(rar_qt_setup), cleanup(rar_qt_cleanup),
      true(Out == use_state([x11], []))]) :-
  rar_qt_entry(E),
  use:stabilize_required_use(E, use_state([], [x11]), Out).

:- end_tests(rules_requse_antecedent_retract).


% Leftover REQUIRED_USE ^^ conflict after stabilize (portage-ng#120).
% The :validate model is proved without BWU, so empty profile USE plus
% a parent [gitea] atom records assumed(conflict(required_use, ^^))
% even though BResolved is already legal. That leftover must not invent
% gitolite (last-member pick) for dep-walk, suggestions, or the executor.

:- begin_tests(rules_requse_leftover_conflict).

% Local copy of the #111 qtest fixture: PLUnit setups are module-local.
lfc_entry(qtest://'acct-user/git-0').
lfc_group(exactly_one_of_group([required(git), required(gitea),
                                required(gitolite)])).
lfc_conflict(assumed(conflict(required_use, Group))) :-
  lfc_group(Group).

lfc_setup :-
  lfc_entry(E),
  lfc_cleanup,
  E = Repo://Id,
  lfc_group(RU),
  assertz(cache:entry_metadata(Repo, Id, required_use, RU)),
  assertz(memo:eff_use_cache_(Repo, Id, git, positive)).

lfc_cleanup :-
  lfc_entry(Repo://Id),
  use_entry_memo_reset(Repo://Id),
  retractall(cache:entry_metadata(Repo, Id, required_use, _)).

test(conflict_pick_skipped_when_bwu_has_member, [true(Changes == [])]) :-
  lfc_conflict(C),
  use:model_required_use_changes([C], use_state([gitea], []), Changes).

% z1/z2/z3 are not in global USE, so pick_flag falls back to last.
test(conflict_pick_without_bwu_still_last_member,
     [true(Changes == [use_change(z3, enable)])]) :-
  C = assumed(conflict(required_use,
        exactly_one_of_group([required(z1), required(z2), required(z3)]))),
  use:model_required_use_changes([C], Changes).

test(reconcile_drops_when_verify_ok,
     [setup(lfc_setup), cleanup(lfc_cleanup),
      true(R == [])]) :-
  lfc_entry(E),
  lfc_conflict(C),
  use:reconcile_required_use_model(E, use_state([gitea], [git, gitolite]),
                                   [C], R).

test(reconcile_drops_covered_even_if_verify_open,
     [setup(lfc_setup), cleanup(lfc_cleanup),
      true(R == [])]) :-
  lfc_entry(E),
  lfc_conflict(C),
  use:reconcile_required_use_model(E, use_state([gitea], []), [C], R).

test(reconcile_keeps_conflict_on_empty_bwu,
     [setup(lfc_setup), cleanup(lfc_cleanup)]) :-
  lfc_entry(E),
  lfc_conflict(C),
  use:reconcile_required_use_model(E, use_state([], []), [C], R),
  assertion(R == [C]).

test(reconcile_keeps_real_assumed_flag,
     [setup(lfc_setup), cleanup(lfc_cleanup),
      true(R == [assumed(gitea)])]) :-
  lfc_entry(E),
  lfc_conflict(C),
  use:reconcile_required_use_model(E, use_state([gitea], [git, gitolite]),
                                   [assumed(gitea), C], R).

test(dep_walk_does_not_add_sibling,
     [true(BWU == use_state([gitea], []))]) :-
  lfc_conflict(C),
  use:dep_walk_context([C], use_state([gitea], []), [other:x], Model),
  memberchk(build_with_use:BWU, Model).

:- end_tests(rules_requse_leftover_conflict).


% Global use.mask beats soft profile package.use (clang-runtime abi_x86_32
% on non-multilib amd64). Soft enable must not make optenable `[flag?]`
% force a masked flag onto dependencies.
:- begin_tests(rules_use_mask_beats_soft).

ums_entry(qtest://'llvm-runtimes/clang-runtime-0').

ums_setup :-
  ums_entry(E),
  ums_cleanup,
  % Flag declared in IUSE default-off so soft/mask apply.
  use_entry_setup(E, 'llvm-runtimes', 'clang-runtime', abi_x86_32),
  assertz(preference:local_profile_masked_use_flag(abi_x86_32)),
  assertz(preference:local_profile_use_soft(
            simple('llvm-runtimes', 'clang-runtime', []),
            abi_x86_32, positive)).

ums_cleanup :-
  ums_entry(E),
  use_entry_cleanup(E),
  retractall(preference:local_profile_masked_use_flag(abi_x86_32)),
  retractall(preference:local_profile_use_soft(simple('llvm-runtimes',
                                                     'clang-runtime', _),
                                              abi_x86_32, _)).

test(effective_use_masked_despite_soft_package_use,
     [setup(ums_setup), cleanup(ums_cleanup),
      true(Pol == negative)]) :-
  ums_entry(E),
  use:effective_use_for_entry(E, abi_x86_32, Pol).

test(optenable_skips_globally_masked_flag,
     [setup(ums_setup), cleanup(ums_cleanup),
      true(Req == none)]) :-
  ums_entry(E),
  use:use_dep_requirement([self(E)], optenable(abi_x86_32), negative, Req).

:- end_tests(rules_use_mask_beats_soft).


% Consumer-gated USE deps (`[F?]`, `[!F?]`, `[F=]`, `[!F=]`) must be decided
% from the consumer's SOLVED USE -- the ?{Context} build_with_use that
% dep_walk_context/4 fills with the post-REQUIRED_USE picks -- not from the
% profile + IUSE reading alone (portage-ng#121). Both polarities matter: a
% solved enable makes the gate live, a solved disable vetoes it.
:- begin_tests(rules_gated_use_dep_solved_state).

% Profile says the flag is OFF (IUSE `bar`, i.e. declared default-off).
gus_off_entry(qtest://'x11-libs/consumer-off-0').

% Profile says the flag is ON (IUSE `+bar`, nothing overriding it).
gus_on_entry(qtest://'x11-libs/consumer-on-0').

gus_setup :-
  gus_cleanup,
  gus_off_entry(OffRepo://OffId),
  assertz(cache:ordered_entry(OffRepo, OffId, 'x11-libs', 'consumer-off',
                              version([0],'',4,0,[],0,'0'))),
  assertz(cache:entry_metadata(OffRepo, OffId, iuse, bar)),
  assertz(memo:eff_use_cache_(OffRepo, OffId, bar, negative)),
  gus_on_entry(OnRepo://OnId),
  assertz(cache:ordered_entry(OnRepo, OnId, 'x11-libs', 'consumer-on',
                              version([0],'',4,0,[],0,'0'))),
  assertz(cache:entry_metadata(OnRepo, OnId, iuse, plus(bar))).

gus_cleanup :-
  gus_off_entry(OffRepo://OffId),
  retractall(cache:ordered_entry(OffRepo, OffId, _, _, _)),
  retractall(cache:entry_metadata(OffRepo, OffId, _, _)),
  use_entry_memo_reset(OffRepo://OffId),
  gus_on_entry(OnRepo://OnId),
  retractall(cache:ordered_entry(OnRepo, OnId, _, _, _)),
  retractall(cache:entry_metadata(OnRepo, OnId, _, _)),
  use_entry_memo_reset(OnRepo://OnId).

% REQUIRED_USE forced the flag on: `[bar?]` is live even though the profile
% has it off. The prover's `assumed(bar)` key reaches the gate as the
% consumer's build_with_use via dep_walk_context/4.
test(requse_enable_makes_optenable_live,
     [setup(gus_setup), cleanup(gus_cleanup),
      true(Req == requirement(enable, bar, none))]) :-
  gus_off_entry(E),
  use:dep_walk_context([assumed(bar)], use_state([],[]),
                       [build_with_use:use_state([],[])], Model),
  use:use_dep_requirement([self(E)|Model], optenable(bar), none, Req).

% Same solved state for the bidirectional form.
test(requse_enable_makes_equal_follow,
     [setup(gus_setup), cleanup(gus_cleanup),
      true(Req == requirement(enable, bar, none))]) :-
  gus_off_entry(E),
  use:use_dep_requirement([self(E), build_with_use:use_state([bar],[])],
                          equal(bar), none, Req).

% Nothing flipped the flag: the gate stays inert.
test(profile_off_keeps_optenable_inert,
     [setup(gus_setup), cleanup(gus_cleanup),
      true(Req == none)]) :-
  gus_off_entry(E),
  use:use_dep_requirement([self(E)], optenable(bar), none, Req).

% The veto direction: profile has the flag on, but the solved state turns it
% off, so `[bar?]` must not force `+bar` onto the provider.
test(solved_disable_vetoes_optenable,
     [setup(gus_setup), cleanup(gus_cleanup),
      true(Req == none)]) :-
  gus_on_entry(E),
  use:use_dep_requirement([self(E), build_with_use:use_state([],[bar])],
                          optenable(bar), none, Req).

% Without a solved disable the same edge stays live (profile reading).
test(profile_on_keeps_optenable_live,
     [setup(gus_setup), cleanup(gus_cleanup),
      true(Req == requirement(enable, bar, none))]) :-
  gus_on_entry(E),
  use:use_dep_requirement([self(E)], optenable(bar), none, Req).

% Mirror image: profile has the flag off, the solved state turns it on, so
% `[!bar?]` must not force `-bar` onto the provider.
test(solved_enable_vetoes_optdisable,
     [setup(gus_setup), cleanup(gus_cleanup),
      true(Req == none)]) :-
  gus_off_entry(E),
  use:use_dep_requirement([self(E), build_with_use:use_state([bar],[])],
                          optdisable(bar), none, Req).

test(profile_off_keeps_optdisable_live,
     [setup(gus_setup), cleanup(gus_cleanup),
      true(Req == requirement(disable, bar, none))]) :-
  gus_off_entry(E),
  use:use_dep_requirement([self(E)], optdisable(bar), none, Req).

% A solved disable is also what `[bar=]` / `[!bar=]` follow.
test(solved_disable_drives_equal,
     [setup(gus_setup), cleanup(gus_cleanup),
      true(Req == requirement(disable, bar, none))]) :-
  gus_on_entry(E),
  use:use_dep_requirement([self(E), build_with_use:use_state([],[bar])],
                          equal(bar), none, Req).

test(solved_disable_drives_inverse,
     [setup(gus_setup), cleanup(gus_cleanup),
      true(Req == requirement(enable, bar, none))]) :-
  gus_on_entry(E),
  use:use_dep_requirement([self(E), build_with_use:use_state([],[bar])],
                          inverse(bar), none, Req).

:- end_tests(rules_gated_use_dep_solved_state).


% An equality edge projects the consumer's value onto the provider, but the
% provider can refuse it -- its REQUIRED_USE overturns the projection, or a
% hard bracket from another consumer outranks it. The consumer then has to
% follow instead, or the finished plan violates the equality it proved
% (portage-ng#121, virtualbox -X vs qtbase[X=]).
:- begin_tests(rules_equality_follow).

ef_consumer(qtest://'app-emulation/consumer-0').
ef_provider(qtest://'dev-qt/provider-0').

ef_setup :-
  ef_cleanup,
  ef_consumer(CRepo://CId),
  assertz(cache:ordered_entry(CRepo, CId, 'app-emulation', 'consumer',
                              version([0],'',4,0,[],0,'0'))),
  assertz(cache:entry_metadata(CRepo, CId, iuse, x11)),
  assertz(memo:eff_use_cache_(CRepo, CId, x11, negative)),
  ef_provider(PRepo://PId),
  assertz(cache:ordered_entry(PRepo, PId, 'dev-qt', 'provider',
                              version([0],'',4,0,[],0,'0'))),
  assertz(cache:entry_metadata(PRepo, PId, iuse, plus(x11))).

ef_cleanup :-
  ef_consumer(CRepo://CId),
  retractall(cache:ordered_entry(CRepo, CId, _, _, _)),
  retractall(cache:entry_metadata(CRepo, CId, _, _)),
  use_entry_memo_reset(CRepo://CId),
  ef_provider(PRepo://PId),
  retractall(cache:ordered_entry(PRepo, PId, _, _, _)),
  retractall(cache:entry_metadata(PRepo, PId, _, _)),
  use_entry_memo_reset(PRepo://PId),
  retractall(memo:bwu_eq_origin_(_, _, _, _, _, _)),
  retractall(memo:eq_follow_pending_(_, _, _, _)),
  retractall(memo:bwu_force_pending_(_, _, _)),
  empty_assoc(Empty),
  nb_setval(prover_learned_constraints, Empty).

% The consumer has x11 off, so `provider[x11=]` projects `-x11`.
ef_record_origin(Directive) :-
  ef_consumer(C),
  use:record_eq_edge_origins('dev-qt', 'provider', [self(C)], [Directive]).

test(records_projected_value_and_mode,
     [setup(ef_setup), cleanup(ef_cleanup),
      true([Flag, Projected, Mode] == [x11, disable, same])]) :-
  ef_record_origin(use(equal(x11), none)),
  ef_consumer(C),
  memo:bwu_eq_origin_('dev-qt', 'provider', Flag, Projected, Mode, C).

% The provider settled on +x11 against a projected -x11: the consumer must
% build with +x11, and the provider is remembered so the restart seeds both
% ends of the edge.
test(overturned_projection_learns_consumer_follow,
     [setup(ef_setup), cleanup(ef_cleanup),
      true([Follow, Provider] == [use_state([x11], []),
                                  provider('dev-qt', 'provider')])]) :-
  ef_record_origin(use(equal(x11), none)),
  ef_provider(P),
  use:maybe_follow_equality_overturns('dev-qt', 'provider', P,
                                      use_state([x11], [])),
  memo:eq_follow_pending_('app-emulation', 'consumer', Follow, Provider).

% `[!x11=]` reads the other way round: a provider on +x11 wants the consumer
% off, which it already is, so nothing is learned.
test(inverse_mode_agrees_with_settled_value,
     [setup(ef_setup), cleanup(ef_cleanup), fail]) :-
  ef_record_origin(use(inverse(x11), none)),
  ef_provider(P),
  use:maybe_follow_equality_overturns('dev-qt', 'provider', P,
                                      use_state([x11], [])),
  memo:eq_follow_pending_(_, _, _, _).

% Provider took the projected value: no follow.
test(honoured_projection_learns_nothing,
     [setup(ef_setup), cleanup(ef_cleanup), fail]) :-
  ef_record_origin(use(equal(x11), none)),
  ef_provider(P),
  use:maybe_follow_equality_overturns('dev-qt', 'provider', P,
                                      use_state([], [x11])),
  memo:eq_follow_pending_(_, _, _, _).

% A flag the consumer does not declare cannot be followed.
test(unknown_consumer_flag_is_ineligible,
     [setup(ef_setup), cleanup(ef_cleanup), fail]) :-
  ef_consumer(C),
  use:eq_follow_flag_eligible(C, wayland).

% The follow overrides whatever the consumer's own edges projected, so the
% flag moves to the followed side instead of colliding with it.
test(apply_follow_moves_flag_to_followed_side,
     [setup(ef_setup), cleanup(ef_cleanup),
      true(BWU == use_state([other, x11], []))]) :-
  prover:learn(eq_follow('app-emulation', 'consumer'),
               use_state([x11], []), _),
  use:apply_learned_eq_follow('app-emulation', 'consumer',
                              use_state([other], [x11]), BWU).

test(apply_follow_is_noop_without_a_learned_follow,
     [setup(ef_setup), cleanup(ef_cleanup),
      true(BWU == use_state([other], [x11]))]) :-
  use:apply_learned_eq_follow('app-emulation', 'consumer',
                              use_state([other], [x11]), BWU).

% Both deferred force kinds ride the same batched reprove.
test(deferred_pending_collects_both_force_kinds,
     [setup(ef_setup), cleanup(ef_cleanup),
      true(Pending == [bwu_force('dev-qt', 'provider', [icu]),
                       eq_follow('app-emulation', 'consumer',
                                 use_state([x11], []),
                                 provider('dev-qt', 'provider'))])]) :-
  use:record_bwu_force_pending('dev-qt', 'provider', [icu]),
  use:record_eq_follow_pending('app-emulation', 'consumer',
                               use_state([x11], []),
                               provider('dev-qt', 'provider')),
  use:deferred_use_pending(Pending).

% The restart seeds the consumer that changes AND the provider whose
% dependency literal was resolved against the consumer's old value.
test(flush_seeds_both_ends_of_the_equality_edge,
     [setup(ef_setup), cleanup(ef_cleanup)]) :-
  Pending = [eq_follow('app-emulation', 'consumer', use_state([x11], []),
                       provider('dev-qt', 'provider'))],
  heuristic:pending_use_force_cn(Pending, 'app-emulation', 'consumer'),
  heuristic:pending_use_force_cn(Pending, 'dev-qt', 'provider'),
  \+ heuristic:pending_use_force_cn(Pending, 'dev-libs', 'bystander').

:- end_tests(rules_equality_follow).


% Global use.mask beats global use.force when both apply (Gentoo
% arch/base big-endian: "Forced and masked by default"). Force-before-
% mask incorrectly enabled the flag and broke strict binpkg USE match
% for ghc (#113).
:- begin_tests(rules_use_mask_beats_force).

umf_entry(qtest://'dev-lang/ghc-0').

umf_setup :-
  umf_entry(E),
  umf_cleanup,
  use_entry_setup(E, 'dev-lang', ghc, 'big-endian'),
  assertz(preference:local_profile_masked_use_flag('big-endian')),
  assertz(preference:local_profile_forced_use_flag('big-endian')).

umf_cleanup :-
  umf_entry(E),
  use_entry_cleanup(E),
  retractall(preference:local_profile_masked_use_flag('big-endian')),
  retractall(preference:local_profile_forced_use_flag('big-endian')).

test(effective_use_masked_despite_global_force,
     [setup(umf_setup), cleanup(umf_cleanup),
      true(Pol == negative)]) :-
  umf_entry(E),
  use:effective_use_for_entry(E, 'big-endian', Pol).

test(candidate_raw_excludes_forced_and_masked,
     [setup(umf_setup), cleanup(umf_cleanup)]) :-
  umf_entry(E),
  \+ use:candidate_effective_use_enabled_raw(E, 'big-endian').

test(categorize_use_mask_beats_force,
     [setup(umf_setup), cleanup(umf_cleanup),
      true(State == negative),
      true(Reason == profile_use_mask)]) :-
  umf_entry(E),
  eapi:categorize_use_for_entry('big-endian', E, State, Reason).

:- end_tests(rules_use_mask_beats_force).


:- begin_tests(use_candidate_bwu_memo, [cleanup(use:clear_bwu_cross_dep_memos)]).

test(merge_empty_ctx_with_memo, [true(B == use_state([wayland],[]))]) :-
  use:clear_bwu_cross_dep_memos,
  assertz(memo:candidate_bwu_('dev-qt', qtbase, use_state([wayland], []))),
  use:merge_memo_candidate_bwu('dev-qt', qtbase, use_state([], []), B).

test(merge_union_ctx_and_memo, [true(B == use_state([gui,wayland],[]))]) :-
  use:clear_bwu_cross_dep_memos,
  assertz(memo:candidate_bwu_('dev-qt', qtbase, use_state([wayland], []))),
  use:merge_memo_candidate_bwu('dev-qt', qtbase, use_state([gui], []), B).

test(accumulate_two_edges, [true(M == use_state([icu,wayland],[]))]) :-
  use:clear_bwu_cross_dep_memos,
  use:accumulate_candidate_bwu('dev-qt', qtbase, use_state([wayland], [])),
  use:accumulate_candidate_bwu('dev-qt', qtbase, use_state([icu], [])),
  memo:candidate_bwu_('dev-qt', qtbase, M).

test(seed_run_before_install_phase, [true(M == use_state([dbus],[]))]) :-
  use:clear_bwu_cross_dep_memos,
  InstallDeps = [grouped_package_dependency(no, 'dev-libs', glib,
      [package_dependency(install, no, 'dev-libs', glib, none, version_none, [], [])])],
  RunDeps = [grouped_package_dependency(no, 'dev-libs', glib,
      [package_dependency(run, no, 'dev-libs', glib, none, version_none, [],
                          [use(enable(dbus), positive)])])],
  ranking:seed_bwu_memo_from_dep_tree(InstallDeps),
  ranking:seed_bwu_memo_from_dep_tree(RunDeps),
  memo:candidate_bwu_('dev-libs', glib, M).

:- end_tests(use_candidate_bwu_memo).


:- begin_tests(equality_use_pin_propagation, [cleanup(use:clear_bwu_cross_dep_memos)]).

test(equal_provider_enabled_enables_self, [true(Mode == enable)]) :-
  use:clear_bwu_cross_dep_memos,
  assertz(memo:candidate_bwu_('dev-qt', qtbase, use_state([icu], []))),
  once(ranking:equality_pin_from_usedep('dev-qt', qtbase, use(equal(icu), negative), icu, Mode)).

test(equal_provider_disabled_disables_self, [true(Mode == disable)]) :-
  use:clear_bwu_cross_dep_memos,
  assertz(memo:candidate_bwu_('dev-qt', qtbase, use_state([], [icu]))),
  once(ranking:equality_pin_from_usedep('dev-qt', qtbase, use(equal(icu), positive), icu, Mode)).

test(inverse_provider_enabled_disables_self, [true(Mode == disable)]) :-
  use:clear_bwu_cross_dep_memos,
  assertz(memo:candidate_bwu_('dev-qt', qtbase, use_state([icu], []))),
  once(ranking:equality_pin_from_usedep('dev-qt', qtbase, use(inverse(icu), negative), icu, Mode)).

test(inverse_provider_disabled_enables_self, [true(Mode == enable)]) :-
  use:clear_bwu_cross_dep_memos,
  assertz(memo:candidate_bwu_('dev-qt', qtbase, use_state([], [icu]))),
  once(ranking:equality_pin_from_usedep('dev-qt', qtbase, use(inverse(icu), positive), icu, Mode)).

test(unpinned_provider_yields_no_pin, [fail]) :-
  use:clear_bwu_cross_dep_memos,
  ranking:equality_pin_from_usedep('dev-qt', qtbase, use(equal(icu), negative), icu, _Mode).

test(term_walk_collects_top_level, [true(Pairs == [icu-enable])]) :-
  use:clear_bwu_cross_dep_memos,
  assertz(memo:candidate_bwu_('dev-qt', qtbase, use_state([icu], []))),
  Term = package_dependency(install, no, 'dev-qt', qtbase, tilde, version_none, [],
                            [use(equal(icu), negative), use(enable(network), positive)]),
  findall(F-M, ranking:equality_pin_from_term(Term, F, M), Pairs).

test(term_walk_descends_all_of_group, [true(Pairs == [icu-enable])]) :-
  use:clear_bwu_cross_dep_memos,
  assertz(memo:candidate_bwu_('dev-qt', qtbase, use_state([icu], []))),
  Term = all_of_group([package_dependency(install, no, 'dev-qt', qtbase, tilde, version_none, [],
                                          [use(equal(icu), negative)])]),
  findall(F-M, ranking:equality_pin_from_term(Term, F, M), Pairs).

test(conditional_group_not_descended, [true(Pairs == [])]) :-
  use:clear_bwu_cross_dep_memos,
  assertz(memo:candidate_bwu_('dev-qt', qtbase, use_state([icu], []))),
  Term = use_conditional_group(positive, someflag, none,
           [package_dependency(install, no, 'dev-qt', qtbase, tilde, version_none, [],
                               [use(equal(icu), negative)])]),
  findall(F-M, ranking:equality_pin_from_term(Term, F, M), Pairs).

test(pin_conflict_detected) :-
  ranking:pin_flags_conflict([icu], [icu]).

test(pin_no_conflict, [fail]) :-
  ranking:pin_flags_conflict([icu], [foo]).

test(seed_conditional_minus_use_recurses, [fail]) :-
  ranking:seed_use_conditional_inactive(positive, minus(foo), some://entry).

test(seed_conditional_non_entry_recurses, [fail]) :-
  ranking:seed_use_conditional_inactive(positive, foo, not_an_entry).

:- end_tests(equality_use_pin_propagation).


:- begin_tests(use_iuse_default).

test(split_plus_minus_bare, [true(Flags-Plus == [a,b,c]-[a])]) :-
  use:split_raw_iuse([plus(a), minus(b), c], Flags, Plus).

test(positive_wins, [true(D == positive)]) :-
  use_entry_cleanup(iusetest://'x/y-1'),
  assertz(memo:iuse_info_cache_(iusetest, 'x/y-1', iuse_info([foo], [foo]))),
  use:entry_iuse_default(iusetest://'x/y-1', foo, D),
  use_entry_cleanup(iusetest://'x/y-1').

test(declared_bare_is_negative, [true(D == negative)]) :-
  use_entry_cleanup(iusetest://'x/y-1'),
  assertz(memo:iuse_info_cache_(iusetest, 'x/y-1', iuse_info([bar, foo], [bar]))),
  use:entry_iuse_default(iusetest://'x/y-1', foo, D),
  use_entry_cleanup(iusetest://'x/y-1').

test(undeclared_fails, [fail]) :-
  use_entry_cleanup(iusetest://'x/y-1'),
  assertz(memo:iuse_info_cache_(iusetest, 'x/y-1', iuse_info([foo], []))),
  use:entry_iuse_default(iusetest://'x/y-1', baz, _).

:- end_tests(use_iuse_default).


:- begin_tests(use_symmetric_diff).

test(different_lists) :-
  use:symmetric_diff_nonempty([a,b], [b,c]).

test(same_lists, [fail]) :-
  use:symmetric_diff_nonempty([a,b], [a,b]).

test(both_empty, [fail]) :-
  use:symmetric_diff_nonempty([], []).

test(one_empty) :-
  use:symmetric_diff_nonempty([a], []).

:- end_tests(use_symmetric_diff).


:- begin_tests(use_abi_x86_flag).

test(valid_abi_flag) :-
  use:is_abi_x86_flag(abi_x86_64).

test(valid_abi_flag_32) :-
  use:is_abi_x86_flag(abi_x86_32).

test(not_abi_flag, [fail]) :-
  use:is_abi_x86_flag(python_targets_python3_12).

test(not_atom, [fail]) :-
  use:is_abi_x86_flag(123).

:- end_tests(use_abi_x86_flag).


% Portage profile-use-stable stack: package.use.stable > package.use >
% use.stable, and only when KEYWORDS lists the host arch as stable.
% make.conf (local_env_use) beats use.stable. use.stable.mask beats
% use.stable.force.

:- begin_tests(use_stable_files).

test(stable_keyword_stack,
     [setup(sus_setup(stable)), cleanup(sus_cleanup)]) :-
  E = sustest://'test-stable/pkg-0',
  use:effective_use_for_entry(E, stabletest_a, positive),
  use:effective_use_for_entry(E, stabletest_b, negative),
  use:effective_use_for_entry(E, stabletest_c, negative),
  use:effective_use_for_entry(E, stabletest_d, positive),
  use:effective_use_for_entry(E, stabletest_e, positive),
  use:effective_use_for_entry(E, stabletest_f, positive).

test(unstable_ignores_stable_files,
     [setup(sus_setup(unstable)), cleanup(sus_cleanup)]) :-
  E = sustest://'test-stable/pkg-0',
  use:effective_use_for_entry(E, stabletest_a, negative),
  use:effective_use_for_entry(E, stabletest_b, negative),
  use:effective_use_for_entry(E, stabletest_c, negative),
  use:effective_use_for_entry(E, stabletest_d, positive),
  use:effective_use_for_entry(E, stabletest_e, negative),
  use:effective_use_for_entry(E, stabletest_f, negative).

test(make_conf_beats_use_stable,
     [setup(sus_env_setup), cleanup(sus_env_cleanup)]) :-
  use:effective_use_for_entry(sustest://'test-stable/pkg-0',
                              stabletest_e, negative).

test(stable_mask_beats_stable_force,
     [setup(sus_mask_setup), cleanup(sus_cleanup)]) :-
  use:effective_use_for_entry(sustest://'test-stable/pkg-0',
                              stabletest_e, negative).

test(use_remaining_coverage,
     [nondet,
      setup(( unittest:accept_stable_amd64,
              V1 = version([1,0], '', 4, 0, [], 0, '1.0'),
              knowledgebase:vdb_repository(Vdb),
              assertz(cache:ordered_entry(Vdb, 'ucat/upkg-1.0', ucat, upkg, V1)),
              assertz(cache:entry_metadata(Vdb, 'ucat/upkg-1.0', iuse, fa)),
              assertz(cache:entry_metadata(Vdb, 'ucat/upkg-1.0', iuse, fb)),
              assertz(cache:entry_metadata(Vdb, 'ucat/upkg-1.0', use, fa)),
              assertz(cache:ordered_entry(qtest, 'ucat/upkg-1.0', ucat, upkg, V1)),
              assertz(cache:entry_metadata(qtest, 'ucat/upkg-1.0', keywords, stable(amd64))),
              assertz(cache:entry_metadata(qtest, 'ucat/upkg-1.0', iuse, plus(fa))),
              assertz(cache:entry_metadata(qtest, 'ucat/upkg-1.0', iuse, plus(fb))),
              assertz(cache:entry_metadata(qtest, 'ucat/upkg-1.0', iuse, fc)),
              assertz(preference:local_use(fa)),
              assertz(preference:local_use(fb)),
              assertz(preference:local_use(llvm_slot_20)),
              memo:clear_caches,
              use:clear_bwu_cross_dep_memos )),
      cleanup(( unittest:restore_stable_amd64,
                knowledgebase:vdb_repository(Vdb),
                retractall(cache:ordered_entry(Vdb, 'ucat/upkg-1.0', _, _, _)),
                retractall(cache:entry_metadata(Vdb, 'ucat/upkg-1.0', _, _)),
                retractall(cache:ordered_entry(qtest, 'ucat/upkg-1.0', _, _, _)),
                retractall(cache:entry_metadata(qtest, 'ucat/upkg-1.0', _, _)),
                retractall(preference:local_use(fa)),
                retractall(preference:local_use(fb)),
                retractall(preference:local_use(llvm_slot_20)),
                memo:clear_caches,
                use:clear_bwu_cross_dep_memos ))]) :-
  knowledgebase:vdb_repository(Vdb),
  RE = qtest://'ucat/upkg-1.0',
  VE = Vdb://'ucat/upkg-1.0',
  % val_hook with []
  feature_unification:val_hook(use_state([a], []), [], use_state([a], [])),
  feature_unification:val_hook([], use_state([a], []), use_state([a], [])),
  % process_bwu_directive fallback
  use:process_bwu_directive([], not_a_use_directive, use_state([], []), use_state([], [])),
  % model_assumption_to_change all conflict shapes & excess flags
  use:model_assumption_to_change(assumed(conflict(required, fa)), use_state([], []), use_change(fa, enable)),
  use:model_assumption_to_change(assumed(conflict(required, minus(fa))), use_state([], []), use_change(fa, disable)),
  use:model_assumption_to_change(assumed(conflict(blocking, minus(fa))), use_state([], []), use_change(fa, enable)),
  use:model_assumption_to_change(assumed(conflict(blocking, fa)), use_state([], []), use_change(fa, disable)),
  use:model_assumption_to_change(assumed(conflict(required_use, any_of_group([required(fa)]))),
                                 use_state([], []), use_change(fa, enable)),
  use:model_assumption_to_change(assumed(conflict(required_use, at_most_one_of_group([required(fa), required(fb)]))),
                                 use_state([], []), use_change(fb, disable)),
  % use_dep_requirement fallbacks & absent IUSE defaults
  use:use_dep_requirement([], equal(unkn_flag), positive, requirement(enable, unkn_flag, positive)),
  use:use_dep_requirement([], inverse(unkn_flag), positive, requirement(disable, unkn_flag, positive)),
  use:use_dep_requirement([], optdisable(unkn_flag), none, none),
  use:use_dep_requirement([], unknown_directive(unkn_flag), none, none),
  use:use_dep_default_satisfies_absent_iuse(positive, enable),
  use:use_dep_default_satisfies_absent_iuse(negative, disable),
  \+ use:use_dep_default_satisfies_absent_iuse(none, enable),
  use:use_expand_prefix_has_explicit_selection(llvm_slot),
  % installed_pkg_satisfies_use_reqs & requirement
  use:installed_pkg_satisfies_use_reqs([], VE,
    [use(enable(fa), none), use(disable(fb), none), use(optdisable(unkn_flag), none), non_use_item]),
  % context_build_with_use_list
  use:context_build_with_use_list([build_with_use:use_state([fa], [fb])], [assumed(fa), assumed(minus(fb))]),
  % installed_entry_satisfies_use_change, installed_entry_satisfies_plan_use, newuse/changeduse
  use:installed_entry_satisfies_use_change(VE, []),
  use:installed_entry_satisfies_use_change(VE, [use_change(fa, enable), use_change(fb, disable)]),
  use:installed_entry_satisfies_plan_use(VE, RE,
    [suggestion(use_change, RE, [use_change(fa, enable)])]),
  use:newuse_mismatch(VE),
  use:changeduse_mismatch(VE),
  % required_use_term_satisfied
  CtxSelf = [self(RE)],
  retractall(preference:local_use(fb)),
  retractall(cache:entry_metadata(qtest, 'ucat/upkg-1.0', iuse, plus(fb))),
  assertz(cache:entry_metadata(qtest, 'ucat/upkg-1.0', iuse, fb)),
  memo:clear_caches,
  use:required_use_term_satisfied(CtxSelf, required(minus(fb))),
  use:required_use_term_satisfied(CtxSelf, use_conditional_group(positive, fa, RE, [required(fa)])),
  use:required_use_term_satisfied(CtxSelf, use_conditional_group(negative, fb, RE, [required(fa)])),
  use:required_use_term_satisfied(CtxSelf, any_of_group([required(fa)])),
  use:required_use_term_satisfied(CtxSelf, exactly_one_of_group([required(fa), required(fb)])),
  use:required_use_term_satisfied(CtxSelf, at_most_one_of_group([required(fa), required(fb)])),
  % bwu_conflict_disable, seed/stabilize loops, requse_term_fixes, describe_use_dep_unsat
  use:bwu_conflict_disable(at_most_one_of_group([required(fa), required(fb)]), [fb], RE, fa),
  use:bwu_conflict_disable(
    use_conditional_group(negative, fc, RE, [exactly_one_of_group([required(fa), required(fb)])]),
    [fb], RE, fa),
  use:seed_choice_groups_loop(RE, [], use_state([], []), use_state([], []), 0),
  use:stabilize_required_use_loop(RE, [], use_state([], []), use_state([], []), 0),
  use:requse_term_fixes(RE, [fa, fb], [], at_most_one_of_group([required(fa), required(fb)]), []),
  use:requse_term_fixes(RE, [], [], unknown_requse_term, []),
  use:describe_use_dep_unsat(RE, use_state([], []), use_dep_unsat(RE, use_state([], []), _)),
  use:required_use_conflict_group_deps(any_of_group([required(fa)]), [required(fa)]),
  use:required_use_conflict_group_deps(at_most_one_of_group([required(fa)]), [required(fa)]),
  use:requse_term_ok_with_bwu(RE, [], [], at_most_one_of_group([required(fa), required(fb)])),
  use:requse_term_ok_with_bwu(RE, [], [], unknown_requse_term),
  % bwu_flag_settled_state, eq_follow, bwu_force_pending_any, reconcile_cross_dep_bwu, verify_candidate_satisfies_bwu_state
  use:bwu_flag_settled_state(RE, use_state([], []), fa, enable),
  use:bwu_flag_settled_state(RE, use_state([], []), fb, disable),
  use:eq_follow_wanted_state(enable, opposite, disable),
  use:eq_follow_wanted_state(disable, opposite, enable),
  use:eq_follow_bwu(disable, fa, use_state([], [fa])),
  assertz(memo:bwu_force_pending_(ucat, upkg, [fa])),
  use:bwu_force_pending_any([bwu_force(ucat, upkg, [fa])]),
  use:accumulate_candidate_bwu(ucat, upkg, use_state([], [])),
  use:store_bwu_component(candidate_bwu_hard_, ucat, upkg, use_state([fa], [])),
  use:reconcile_cross_dep_bwu(ucat, upkg, use_state([fa, fb], []), use_state([], [fa, fb]),
                              use_state([fa], [fb])),
  use:verify_candidate_satisfies_bwu_state(RE, use_state([fa], [fb])),
  use:check_bwu_ed_conflict(ucat, upkg, [build_with_use:use_state([fa], [])]),
  use:compute_ed_conflict_desc(use_state([fa], []), use_state([], [fa]),
                               use_flag_conflict([fa], [fa], [fa])).

:- end_tests(use_stable_files).


sus_flags([stabletest_a, stabletest_b, stabletest_c,
           stabletest_d, stabletest_e, stabletest_f]).

sus_setup(Keyword) :-
  ( userconfig:current_arch(_) ->
      true
  ; setenv('ACCEPT_KEYWORDS', amd64)
  ),
  userconfig:current_arch(Arch),
  Repo = sustest,
  Id = 'test-stable/pkg-0',
  use_entry_cleanup(Repo://Id),
  retractall(cache:entry_metadata(Repo, Id, _, _)),
  assertz(cache:ordered_entry(Repo, Id, 'test-stable', pkg,
                              version([0], '', 4, 0, [], 0, '0'))),
  sus_flags(Flags),
  sort(Flags, FlagSet),
  assertz(memo:iuse_info_cache_(Repo, Id, iuse_info(FlagSet, []))),
  ( Keyword == stable ->
      assertz(cache:entry_metadata(Repo, Id, keywords, stable(Arch)))
  ; assertz(cache:entry_metadata(Repo, Id, keywords, unstable(Arch)))
  ),
  preference:profile_package_use_spec('test-stable/pkg', Spec),
  assertz(preference:local_profile_use_soft(Spec, stabletest_a, negative)),
  assertz(preference:local_profile_use_soft(Spec, stabletest_d, positive)),
  preference:assert_stable_use_soft(Spec, stabletest_a, positive),
  preference:assert_stable_use_soft(Spec, stabletest_b, negative),
  preference:assert_stable_use_soft(Spec, stabletest_c, negative),
  preference:assert_stable_use_soft(Spec, stabletest_f, positive),
  assertz(preference:local_profile_stable_use(stabletest_a)),
  assertz(preference:local_profile_stable_use(stabletest_b)),
  assertz(preference:local_profile_stable_use(stabletest_c)),
  assertz(preference:local_profile_stable_use(stabletest_e)),
  sus_drop_soft_index.

sus_env_setup :-
  sus_setup(stable),
  assertz(preference:local_env_use(minus(stabletest_e))).

sus_env_cleanup :-
  retractall(preference:local_env_use(minus(stabletest_e))),
  sus_cleanup.

sus_mask_setup :-
  sus_setup(stable),
  assertz(preference:local_profile_stable_forced_use_flag(stabletest_e)),
  assertz(preference:local_profile_stable_masked_use_flag(stabletest_e)).

sus_cleanup :-
  Repo = sustest,
  Id = 'test-stable/pkg-0',
  use_entry_cleanup(Repo://Id),
  retractall(cache:entry_metadata(Repo, Id, _, _)),
  ( preference:profile_package_use_spec('test-stable/pkg', Spec) ->
      retractall(preference:local_profile_use_soft(Spec, _, _)),
      retractall(preference:local_profile_stable_use_soft(Spec, _, _))
  ; true
  ),
  sus_flags(Flags),
  forall(member(Flag, Flags),
         ( retractall(preference:local_profile_stable_use(Flag)),
           retractall(preference:local_profile_stable_use(minus(Flag))),
           retractall(preference:local_profile_stable_soft_flag(Flag)),
           retractall(preference:local_profile_stable_masked_use_flag(Flag)),
           retractall(preference:local_profile_stable_forced_use_flag(Flag))
         )),
  sus_drop_soft_index.

sus_drop_soft_index :-
  preference:init_reset_indexes.
