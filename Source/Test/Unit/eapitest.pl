/*
  Author:   Pieter Van den Abeele
  E-mail:   pvdabeel@mac.com
  Copyright (c) 2005-2026, Pieter Van den Abeele

  Distributed under the terms of the LICENSE file in the root directory of this
  project.
*/

/** <module> EAPITEST
Unit tests for the EAPI grammar (Source/Domain/Gentoo/eapi.pl).

Version parsing and PMS comparison, operators, blockers, keywords,
slots, IUSE, package and category names, dependency trees, key=value
metadata, Manifest and SRC_URI lines, REQUIRED_USE, LICENSE, bracketed
USE dependencies, VDB slot lines, metadata normalization, and nested
`@set` expansion. Grammar tests need no knowledge base; set-expansion
tests assert temporary `preference:local_set/2` facts.
*/

:- module(eapitest, []).

:- use_module(library(plunit)).
:- use_module(library(lists)).

% =============================================================================
%  EAPITEST declarations
% =============================================================================

% -----------------------------------------------------------------------------
%  EAPI version parsing tests
% -----------------------------------------------------------------------------

:- begin_tests(eapi_version_parsing).

test(simple_version, [true(V == version([1,0], '', 4, 0, [], 0, '1.0')), nondet]) :-
  atom_codes('1.0', Codes),
  phrase(eapi:version(V), Codes, []).

test(three_part_version, [true(V == version([1,2,3], '', 4, 0, [], 0, '1.2.3')), nondet]) :-
  atom_codes('1.2.3', Codes),
  phrase(eapi:version(V), Codes, []).

test(version_with_alpha, [nondet]) :-
  atom_codes('1.0a', Codes),
  phrase(eapi:version(version(_, Alpha, _, _, _, _, _)), Codes, []),
  Alpha \== ''.

test(version_with_revision, [nondet]) :-
  atom_codes('1.0-r1', Codes),
  phrase(eapi:version(version(_, _, _, _, _, Rev, _)), Codes, []),
  Rev == 1.

test(version_with_suffix_alpha, [nondet]) :-
  atom_codes('1.0_alpha1', Codes),
  phrase(eapi:version(version(_, _, Rank, _, _, _, _)), Codes, []),
  Rank == 0.

test(version_with_suffix_beta, [nondet]) :-
  atom_codes('1.0_beta2', Codes),
  phrase(eapi:version(version(_, _, Rank, _, _, _, _)), Codes, []),
  Rank == 1.

test(version_with_suffix_pre, [nondet]) :-
  atom_codes('1.0_pre3', Codes),
  phrase(eapi:version(version(_, _, Rank, _, _, _, _)), Codes, []),
  Rank == 2.

test(version_with_suffix_rc, [nondet]) :-
  atom_codes('1.0_rc1', Codes),
  phrase(eapi:version(version(_, _, Rank, _, _, _, _)), Codes, []),
  Rank == 3.

test(version_with_suffix_p, [nondet]) :-
  atom_codes('1.0_p1', Codes),
  phrase(eapi:version(version(_, _, Rank, _, _, _, _)), Codes, []),
  Rank == 5.

test(version_none_on_empty, [true(V == version_none)]) :-
  phrase(eapi:version0(V), [], []).

:- end_tests(eapi_version_parsing).


% -----------------------------------------------------------------------------
%  EAPI version comparison tests
% -----------------------------------------------------------------------------

%! pms_version(+Atom, -Version) is det.
%
% Parses a PMS version atom into its version/7 term. Shared fixture for the
% version comparison units below.

pms_version(Atom, V) :-
  atom_codes(Atom, Codes),
  phrase(eapi:version(V), Codes, []),
  !.


%! pms_compare(+Op, +AtomA, +AtomB) is semidet.
%
% eapi:version_compare/3 on two PMS version atoms.

pms_compare(Op, A, B) :-
  pms_version(A, VA),
  pms_version(B, VB),
  eapi:version_compare(Op, VA, VB).


:- begin_tests(eapi_version_compare).

test(equal_versions) :-
  pms_compare(=, '1.0', '1.0').

test(less_than) :-
  pms_compare(<, '1.0', '2.0').

test(greater_than) :-
  pms_compare(>, '3.0', '2.0').

test(revision_ordering) :-
  pms_compare(<, '1.0-r1', '1.0-r2').

test(suffix_ordering_alpha_before_beta) :-
  pms_compare(<, '1.0_alpha1', '1.0_beta1').

test(suffix_ordering_rc_before_release) :-
  pms_compare(<, '1.0_rc1', '1.0').

test(suffix_ordering_release_before_p) :-
  pms_compare(<, '1.0', '1.0_p1').

test(pms_suffix_chain, [true(Order == Expected)]) :-
  maplist(pms_version,
          ['1.0_alpha1', '1.0_beta1', '1.0_pre1', '1.0_rc1', '1.0', '1.0_p1'],
          Expected),
  Expected = [VA, VB, VC, VD, VE, VF],
  msort([VF, VD, VB, VE, VC, VA], Order).

% PMS algorithm 3.5/3.6: multi-suffix versions compare pairwise by suffix
% type then number, not lexicographically on the rest string (issue #30).
test(multi_suffix_p_beats_pre) :-
  pms_compare(>, '1.0_rc1_p2', '1.0_rc1_pre1').

test(multi_suffix_numeric_not_lexicographic) :-
  pms_compare(>, '1.0_rc1_p10', '1.0_rc1_p9').

test(multi_suffix_shorter_below_p) :-
  pms_compare(<, '1.0_rc1', '1.0_rc1_p1').

test(multi_suffix_shorter_above_pre) :-
  pms_compare(>, '1.0_rc1', '1.0_rc1_pre1').

test(multi_suffix_pms_chain, [true(Order == Expected)]) :-
  maplist(pms_version,
          ['1.0_rc1_pre1', '1.0_rc1', '1.0_rc1_p2', '1.0_rc1_p10', '1.0'],
          Expected),
  Expected = [VA, VB, VC, VD, VE],
  msort([VE, VC, VA, VD, VB], Order).

test(multi_suffix_equal_versions) :-
  pms_compare(=, '1.0_rc1_p2', '1.0_rc1_p2').

:- end_tests(eapi_version_compare).


% -----------------------------------------------------------------------------
%  EAPI version comparison: PMS section 3.3 vectors (issue #73)
% -----------------------------------------------------------------------------
%
% Table-driven vectors for the numeric-component comparison rules of PMS
% algorithms 3.2/3.3, focusing on component count and numeric padding.

:- begin_tests(eapi_version_pms_vectors).

% Each vector is A-Op-B, asserting eapi:version_compare(Op, A, B).
pms_order_vector('1'    < '1.0').     % more numeric components wins
pms_order_vector('1.0'  < '1.0.0').
pms_order_vector('1.0'  < '1.1').
pms_order_vector('1.2'  < '1.10').    % numeric, not lexicographic
pms_order_vector('1.01' < '1.1').     % leading zero sorts first (PMS 3.3)
pms_order_vector('9.0'  < '10.0').    % multi-digit first component
pms_order_vector('1.99' < '2.0').

test(pms_numeric_order_vectors) :-
  forall(pms_order_vector(A < B),
         ( pms_compare(<, A, B),
           pms_compare(>, B, A)
         )).

% Numeric padding (PMS 3.3): trailing zeros in a padded component must not
% change the normalized numeric key ('1.0' and '1.00' share [1,0]). The
% version/7 term keeps the display string as final tie-break, so the full
% terms stay distinguishable for entry identity, but the order-relevant
% numeric prefix is identical.
test(pms_padding_same_numeric_key) :-
  pms_version('1.0',  version(N1, A1, R1, S1, T1, Rev1, _)),
  pms_version('1.00', version(N2, A2, R2, S2, T2, Rev2, _)),
  N1 == N2, A1 == A2, R1 == R2, S1 == S2, T1 == T2, Rev1 == Rev2.

test(pms_padding_not_smaller_than_unpadded, [fail]) :-
  pms_compare(<, '1.00', '1.0').

:- end_tests(eapi_version_pms_vectors).


% -----------------------------------------------------------------------------
%  EAPI operator parsing tests
% -----------------------------------------------------------------------------

:- begin_tests(eapi_operator_parsing).

test(greater_equal, [true(Op == greaterequal)]) :-
  phrase(eapi:operator(Op), [62,61], []).

test(smaller_equal, [true(Op == smallerequal)]) :-
  phrase(eapi:operator(Op), [60,61], []).

test(greater, [true(Op == greater)]) :-
  phrase(eapi:operator(Op), [62], []).

test(smaller, [true(Op == smaller)]) :-
  phrase(eapi:operator(Op), [60], []).

test(equal, [true(Op == equal)]) :-
  phrase(eapi:operator(Op), [61], []).

test(tilde, [true(Op == tilde)]) :-
  phrase(eapi:operator(Op), [126], []).

test(none, [true(Op == none)]) :-
  phrase(eapi:operator(Op), [], []).

% Strict PMS-only grammar: non-PMS synonyms and the ':=' slot operator
% must not be consumed as version operators (issue #31).
test(strict_rejects_arrow_ge, [fail]) :-
  phrase(eapi:operator(_), [61,62], []).                 % =>

test(strict_rejects_arrow_le, [fail]) :-
  phrase(eapi:operator(_), [61,60], []).                 % =<

test(strict_rejects_slot_operator, [fail]) :-
  phrase(eapi:operator(_), [58,61], []).                 % :=

% Lenient CLI grammar: accepts => and =< synonyms, still rejects ':='.
test(query_arrow_ge, [true(Op == greaterequal)]) :-
  phrase(eapi:query_operator(Op), [61,62], []).          % =>

test(query_arrow_le, [true(Op == smallerequal)]) :-
  phrase(eapi:query_operator(Op), [61,60], []).          % =<

test(query_greater_equal, [true(Op == greaterequal)]) :-
  phrase(eapi:query_operator(Op), [62,61], []).          % >=

test(query_rejects_slot_operator, [fail]) :-
  phrase(eapi:query_operator(_), [58,61], []).           % :=

:- end_tests(eapi_operator_parsing).


% -----------------------------------------------------------------------------
%  EAPI blocking parsing tests
% -----------------------------------------------------------------------------

:- begin_tests(eapi_blocking_parsing).

test(strong_block, [true(B == strong)]) :-
  phrase(eapi:blocking(B), [33,33], []).

test(weak_block, [true(B == weak)]) :-
  phrase(eapi:blocking(B), [33], []).

test(no_block, [true(B == no)]) :-
  phrase(eapi:blocking(B), [], []).

:- end_tests(eapi_blocking_parsing).


% -----------------------------------------------------------------------------
%  EAPI keyword parsing tests
% -----------------------------------------------------------------------------

:- begin_tests(eapi_keyword_parsing).

test(stable_keyword, [true(K == stable(amd64))]) :-
  atom_codes(amd64, Codes),
  phrase(eapi:keyword(K), Codes, []).

test(unstable_keyword, [true(K == unstable(amd64))]) :-
  atom_codes('~amd64', Codes),
  phrase(eapi:keyword(K), Codes, []).

test(broken_keyword, [true(K == broken(amd64))]) :-
  atom_codes('-amd64', Codes),
  phrase(eapi:keyword(K), Codes, []).

test(keyword_list, [true(length(Ks, 3))]) :-
  atom_codes('amd64 ~arm64 -x86', Codes),
  phrase(eapi:keywords(Ks), Codes, []).

:- end_tests(eapi_keyword_parsing).


% -----------------------------------------------------------------------------
%  EAPI slot parsing tests
% -----------------------------------------------------------------------------

:- begin_tests(eapi_slot_parsing).

test(simple_slot, [true(S == [slot('0')])]) :-
  atom_codes('0', Codes),
  phrase(eapi:slot(S), Codes, []).

test(slot_with_subslot, [true(S == [slot('5'), subslot('3')])]) :-
  atom_codes('5/3', Codes),
  phrase(eapi:slot(S), Codes, []).

test(slot_restriction_star, [true(S == [any_different_slot])]) :-
  phrase(eapi:slot_restriction(S), [58,42], []).

test(slot_restriction_equal, [true(S == [any_same_slot])]) :-
  phrase(eapi:slot_restriction(S), [58,61], []).

test(slot_restriction_empty, [true(S == [])]) :-
  phrase(eapi:slot_restriction(S), [], []).

:- end_tests(eapi_slot_parsing).


% -----------------------------------------------------------------------------
%  EAPI IUSE parsing tests
% -----------------------------------------------------------------------------

:- begin_tests(eapi_iuse_parsing).

test(simple_iuse, [true(I == [test])]) :-
  atom_codes('test', Codes),
  phrase(eapi:iuse(repo://entry, I), Codes, []).

test(iuse_with_plus, [true(I == [plus(ssl)])]) :-
  atom_codes('+ssl', Codes),
  phrase(eapi:iuse(repo://entry, I), Codes, []).

test(iuse_with_minus, [true(I == [minus(debug)])]) :-
  atom_codes('-debug', Codes),
  phrase(eapi:iuse(repo://entry, I), Codes, []).

test(iuse_list, [true(length(I, 3))]) :-
  atom_codes('+ssl -debug test', Codes),
  phrase(eapi:iuse(repo://entry, I), Codes, []).

test(iuse_empty, [true(I == [])]) :-
  phrase(eapi:iuse(repo://entry, I), [], []).

:- end_tests(eapi_iuse_parsing).


% -----------------------------------------------------------------------------
%  EAPI IUSE_RUNTIME parsing tests (GLEP 62)
% -----------------------------------------------------------------------------

:- begin_tests(eapi_iuse_runtime_parsing).

test(iuse_runtime_value, [true(M == iuse_runtime([bar, baz]))]) :-
  atom_codes('IUSE_RUNTIME=bar baz', Codes),
  phrase(eapi:keyvalue(metadata, repo://entry, M), Codes, []).

test(iuse_runtime_default_marker, [true(M == iuse_runtime([plus(bar), baz]))]) :-
  atom_codes('IUSE_RUNTIME=+bar baz', Codes),
  phrase(eapi:keyvalue(metadata, repo://entry, M), Codes, []).

test(iuse_runtime_empty, [true(M == iuse_runtime([]))]) :-
  atom_codes('IUSE_RUNTIME=', Codes),
  phrase(eapi:keyvalue(metadata, repo://entry, M), Codes, []).

:- end_tests(eapi_iuse_runtime_parsing).


% -----------------------------------------------------------------------------
%  Experimental EAPI 10-pre and MASKED_USE (bug 790422)
% -----------------------------------------------------------------------------

%! eapitest:masked_terms(+Text, -Terms) is semidet.
%
% Parses a MASKED_USE value. Fails when the value is not MASKED_USE syntax.

eapitest:masked_terms(Text, Terms) :-
  atom_codes(Text, Codes),
  phrase(eapi:masked_use(t://e, Terms), Codes).


%! eapitest:masked_flags(+Text, +Enabled, -Flags) is semidet.

eapitest:masked_flags(Text, Enabled, Flags) :-
  eapitest:masked_terms(Text, Terms),
  eapi:masked_use_flags(Terms, Enabled, Flags).


%! eapitest:masked_reasons(+Text, +Enabled, -Reasons) is semidet.

eapitest:masked_reasons(Text, Enabled, Reasons) :-
  eapitest:masked_terms(Text, Terms),
  eapi:masked_use_reasons(Terms, Enabled, Reasons).


:- begin_tests(eapi_experimental).

test(eapi_8_same_version, [nondet]) :-
  atom_codes('EAPI=8', Codes),
  eapi:parse(metadata, repo://entry, Codes, eapi([V])),
  atom_codes('8', Plain),
  phrase(eapi:version(V), Plain).

test(eapi_10_pre, [nondet]) :-
  atom_codes('EAPI=10-pre', Codes),
  eapi:parse(metadata, repo://entry, Codes, eapi([V])),
  V = version([10], '', 4, 0, [], 0, '10-pre'),
  eapi:has_masked_use(V),
  eapi:has_masked_use('10-pre'),
  eapi:supported_eapi(V),
  eapi:eapi_at_least(V, 9),
  eapi:eapi_at_least('10-pre', 10).

test(eapi_9_pre1_supported, [nondet]) :-
  atom_codes('EAPI=9-pre1', Codes),
  eapi:parse(metadata, repo://entry, Codes, eapi([V])),
  eapi:eapi_number(V, 9),
  eapi:supported_eapi('9-pre1'),
  eapi:eapi_at_least('9-pre1', 9),
  \+ eapi:has_masked_use('9-pre1'),
  \+ eapi:has_masked_use(V).

test(bare_10_known_not_supported, [nondet]) :-
  atom_codes('EAPI=10', Codes),
  eapi:parse(metadata, repo://entry, Codes, eapi([V])),
  eapi:eapi_number(V, 10),
  eapi:eapi_at_least(10, 10),
  eapi:eapi_at_least('10', 9),
  \+ eapi:supported_eapi('10'),
  \+ eapi:supported_eapi(10),
  \+ eapi:supported_eapi(V),
  \+ eapi:has_masked_use('10'),
  \+ eapi:has_masked_use(V).

test(eapi_11_rejected, [fail]) :-
  atom_codes('EAPI=11', Codes),
  eapi:parse(metadata, repo://entry, Codes, eapi(_)).

test(eapi_10_pre_query) :-
  phrase(eapi:query([select(eapi, equal, V)]), ['eapi=10-pre']),
  eapi:has_masked_use(V).

:- end_tests(eapi_experimental).


:- begin_tests(eapi_masked_use).

test(perforce_targets_masked, [true(Flags == [python_single_target_python3_13])]) :-
  eapitest:masked_flags('!perforce? ( python_single_target_python3_13 )', [], Flags).

test(perforce_enabled_masks_nothing, [true(Flags == [])]) :-
  eapitest:masked_flags('!perforce? ( python_single_target_python3_13 )', [perforce], Flags).

test(portage_vectors) :-
  forall(member(Text-Enabled-Expected, [
           ''-[a]-[],
           a-[a]-[a],
           a-[]-[a],
           '!a? ( b c )'-[b]-[b, c],
           '!a? ( b c )'-[a, b]-[],
           'a? ( b )'-[a, b]-[b],
           'a? ( b )'-[b]-[],
           '!a? ( b ) !c? ( d )'-[c, d]-[b],
           '!a? ( b ) !a? ( c )'-[]-[b, c],
           '( a b )'-[]-[a, b],
           '!a? ( b !c? ( d ) )'-[]-[b, d],
           '!a? ( b !c? ( d ) )'-[c]-[b],
           '!a? ( b !c? ( d ) )'-[a]-[],
           '!a? ( b ) !b? ( c )'-[b, c]-[b],
           '!b? ( c ) !a? ( b )'-[b, c]-[b],
           '!c? ( d ) !b? ( c ) !a? ( b )'-[b, c, d]-[b],
           '!c? ( d ) !b? ( c ) !a? ( b )'-[a, b, c, d]-[],
           '!a? ( b c ) !b? ( c )'-[b, c]-[b, c],
           'a? ( b ) b? ( c )'-[a, b, c]-[b, c],
           '!a? ( b ) !b? ( a )'-[a]-[a],
           '!a? ( b ) !b? ( a )'-[]-[a, b],
           'a? ( b ) !b? ( a )'-[a, b]-[b],
           'a? ( a )'-[a]-[a]
         ]),
         ( eapitest:masked_flags(Text, Enabled, Flags),
           Flags == Expected
         )).

test(reasons) :-
  eapitest:masked_reasons('a', [], [a-[]]),
  eapitest:masked_reasons('( a )', [], [a-[]]),
  eapitest:masked_reasons('!a? ( b c )', [], [b-[minus(a)], c-[minus(a)]]),
  eapitest:masked_reasons('a? ( b )', [a], [b-[a]]),
  eapitest:masked_reasons('!a? ( b !c? ( d ) )', [],
                          [b-[minus(a)], d-[minus(a), minus(c)]]),
  eapitest:masked_reasons('a? ( ( b? ( c ) ) )', [a, b], [c-[a, b]]),
  eapitest:masked_reasons('!a? ( c ) !b? ( c )', [a], [c-[minus(b)]]),
  eapitest:masked_reasons('!a? ( c ) !b? ( c )', [], [c-[minus(a)]]),
  eapitest:masked_reasons('a? ( b ) !b? ( c )', [a, b, c], [b-[a]]).

test(matchall_declared, [true(Flags == [b, d, f])]) :-
  eapitest:masked_terms('!a? ( b !c? ( d ) ) e? ( f )', Terms),
  eapi:masked_use_declared(Terms, Flags).

test(iuse_accepts_declared_flags) :-
  eapitest:masked_terms('!a? ( b )', Terms),
  eapi:masked_use_iuse(Terms, [a, b]).

test(iuse_rejects_unknown_flag, [fail]) :-
  eapitest:masked_terms('!a? ( c )', Terms),
  eapi:masked_use_iuse(Terms, [a, b]).

test(iuse_rejects_unknown_conditional, [fail]) :-
  eapitest:masked_terms('!c? ( b )', Terms),
  eapi:masked_use_iuse(Terms, [a, b]).

test(metadata_key) :-
  atom_codes('MASKED_USE=!perforce? ( python_single_target_python3_13 )', Codes),
  eapi:parse(metadata, repo://entry, Codes, masked_use(Terms)),
  eapi:masked_use_flags(Terms, [], [python_single_target_python3_13]).

test(empty_declaration, [true(Terms == [])]) :-
  atom_codes('MASKED_USE=', Codes),
  eapi:parse(metadata, repo://entry, Codes, masked_use(Terms)).

test(rejected_syntax, [forall(member(Text, [
         '|| ( a b )',
         '^^ ( a b )',
         '?? ( a b )',
         '!a? ( || ( b c ) )',
         '!a',
         '-a',
         '!a? ( !b )',
         '!a? ( cat/pkg )',
         '!a? b',
         '!a? ( b',
         '!a? ( b ) )',
         '!a?( b )'
       ]))]) :-
  \+ eapitest:masked_terms(Text, _).

:- end_tests(eapi_masked_use).


% -----------------------------------------------------------------------------
%  Reader compressed file tests (GLEP 61)
% -----------------------------------------------------------------------------

:- begin_tests(reader_compressed).

test(gz_manifest_lines) :-
  eapitest:compressed_manifest_fixture(gz, Path),
  reader:invoke(Path, Lines),
  Lines == ["DIST foo-1.0.tar.gz 123 BLAKE2B abc"].

test(xz_manifest_lines, [condition(eapitest:tool_available(xz))]) :-
  eapitest:compressed_manifest_fixture(xz, Path),
  reader:invoke(Path, Lines),
  Lines == ["DIST foo-1.0.tar.gz 123 BLAKE2B abc"].

test(missing_compressed_file_is_empty) :-
  reader:invoke('/tmp/portage-ng-no-such-file.gz', Lines),
  Lines == [].

test(read_lines_to_codes_stream, [true(Codes == [`alpha`, `beta`])]) :-
  open_string("alpha\nbeta\n", S),
  setup_call_cleanup(
    true,
    reader:read_lines_to_codes(S, Codes),
    close(S)).

test(reader_test_repository_smoke) :-
  Plain = '/tmp/portage-ng-test-manifest.plain',
  setup_call_cleanup(
    open(Plain, write, S),
    writeln(S, 'DIST foo-1.0.tar.gz 123 BLAKE2B abc'),
    close(S)),
  setup_call_cleanup(
    ( assertz(rtest_mock_repo:get_cache_file('cat/pkg-1.0', Plain)),
      assertz(rtest_mock_repo:get_size(1))
    ),
    with_output_to(string(_), reader:test(rtest_mock_repo)),
    ( retractall(rtest_mock_repo:get_cache_file(_, _)),
      retractall(rtest_mock_repo:get_size(_))
    )).

:- end_tests(reader_compressed).


%! eapitest:tool_available(+Tool) is semidet.
%
% True when Tool is an executable on PATH (test condition helper).

eapitest:tool_available(Tool) :-
  catch(absolute_file_name(path(Tool), _,
                           [file_type(executable), access(execute)]),
        _, fail).


%! eapitest:compressed_manifest_fixture(+Ext, -Path) is det.
%
% Write a one-line Manifest and compress it with the system tool for
% Ext (`gz` or `xz`) under a deterministic temp path. The compressed
% file is left in place (temp directory, overwritten per run).

eapitest:compressed_manifest_fixture(Ext, Path) :-
  format(atom(Path), '/tmp/portage-ng-test-manifest.~w', [Ext]),
  Plain = '/tmp/portage-ng-test-manifest.plain',
  setup_call_cleanup(
    open(Plain, write, S),
    writeln(S, 'DIST foo-1.0.tar.gz 123 BLAKE2B abc'),
    close(S)),
  ( Ext == gz -> Tool = path(gzip) ; Tool = path(xz) ),
  process_create(Tool, ['-kf', Plain], [process(Pid)]),
  process_wait(Pid, exit(0)),
  ( Ext == gz -> Tmp = '/tmp/portage-ng-test-manifest.plain.gz'
  ; Tmp = '/tmp/portage-ng-test-manifest.plain.xz'
  ),
  rename_file(Tmp, Path).


% -----------------------------------------------------------------------------
%  EAPI package name parsing tests
% -----------------------------------------------------------------------------

:- begin_tests(eapi_package_parsing).

test(simple_name, [true(P == gcc)]) :-
  atom_codes(gcc, Codes),
  phrase(eapi:package(P), Codes, []).

test(hyphenated_name, [true(P == 'libxml2-utils')]) :-
  atom_codes('libxml2-utils', Codes),
  phrase(eapi:package(P), Codes, []).

test(name_with_plus, [true(P == 'gtk+')]) :-
  atom_codes('gtk+', Codes),
  phrase(eapi:package(P), Codes, []).

:- end_tests(eapi_package_parsing).


% -----------------------------------------------------------------------------
%  EAPI category parsing tests
% -----------------------------------------------------------------------------

:- begin_tests(eapi_category_parsing).

test(simple_category, [true(C == 'sys-apps')]) :-
  atom_codes('sys-apps', Codes),
  phrase(eapi:category(C), Codes, []).

test(virtual_category, [true(C == virtual)]) :-
  atom_codes(virtual, Codes),
  phrase(eapi:category(C), Codes, []).

:- end_tests(eapi_category_parsing).


% -----------------------------------------------------------------------------
%  EAPI dependency parsing tests
% -----------------------------------------------------------------------------

:- begin_tests(eapi_dependency_parsing).

test(simple_dep, [true(D == [package_dependency(install, no, 'dev-libs', openssl, none, version_none, [], [])])]) :-
  atom_codes('dev-libs/openssl', Codes),
  phrase(eapi:depend(repo://entry, D), Codes, []).

test(versioned_dep, [nondet]) :-
  atom_codes('>=dev-libs/openssl-1.1.0', Codes),
  phrase(eapi:depend(repo://entry, [package_dependency(install, no, 'dev-libs', openssl, greaterequal, V, [], [])]), Codes, []),
  V \== version_none.

test(blocked_dep, [true(D == [package_dependency(install, weak, 'dev-libs', foo, none, version_none, [], [])])]) :-
  atom_codes('!dev-libs/foo', Codes),
  phrase(eapi:depend(repo://entry, D), Codes, []).

test(strong_blocked_dep, [true(D == [package_dependency(install, strong, 'dev-libs', foo, none, version_none, [], [])])]) :-
  atom_codes('!!dev-libs/foo', Codes),
  phrase(eapi:depend(repo://entry, D), Codes, []).

test(multiple_deps, [true(length(D, 2))]) :-
  atom_codes('dev-libs/openssl dev-libs/glib', Codes),
  phrase(eapi:depend(repo://entry, D), Codes, []).

% Metadata parsing must fail hard on non-PMS operator spellings (issue #31):
% ':=' is the slot operator, never a version operator; => and =< are
% CLI-only synonyms.
test(metadata_rejects_slot_operator_prefix, [fail]) :-
  atom_codes(':=dev-libs/openssl', Codes),
  phrase(eapi:depend(repo://entry, _), Codes, []).

test(metadata_rejects_arrow_ge, [fail]) :-
  atom_codes('=>dev-libs/openssl-1.1.0', Codes),
  phrase(eapi:depend(repo://entry, _), Codes, []).

test(metadata_rejects_arrow_le, [fail]) :-
  atom_codes('=<dev-libs/openssl-1.1.0', Codes),
  phrase(eapi:depend(repo://entry, _), Codes, []).

% Slot operator in its legal position (after the package name) still parses.
test(metadata_slot_operator_legal_position, [true(S == [any_same_slot]), nondet]) :-
  atom_codes('dev-libs/glib:=', Codes),
  phrase(eapi:depend(repo://entry,
    [package_dependency(install, no, 'dev-libs', glib, none, version_none, S, [])]), Codes, []).

test(use_conditional_dep, [nondet]) :-
  atom_codes('ssl? ( dev-libs/openssl )', Codes),
  phrase(eapi:depend(repo://entry, [use_conditional_group(positive, ssl, _, _)]), Codes, []).

test(any_of_dep, [nondet]) :-
  atom_codes('|| ( dev-libs/openssl dev-libs/libressl )', Codes),
  phrase(eapi:depend(repo://entry, [any_of_group(_)]), Codes, []).

test(empty_dep, [true(D == [])]) :-
  phrase(eapi:depend(repo://entry, D), [], []).

% Each dependency key tags its leaves with its own phase at parse time,
% including inside groups; nothing downstream re-tags them.
test(phase_tag_per_key, [true(Phases == [install, run, pdepend])]) :-
  atom_codes('ssl? ( dev-libs/openssl )', Codes),
  phrase(eapi:depend(repo://entry,  [use_conditional_group(_, _, _, [package_dependency(P1, _, _, _, _, _, _, _)])]), Codes, []),
  phrase(eapi:rdepend(repo://entry, [use_conditional_group(_, _, _, [package_dependency(P2, _, _, _, _, _, _, _)])]), Codes, []),
  phrase(eapi:pdepend(repo://entry, [use_conditional_group(_, _, _, [package_dependency(P3, _, _, _, _, _, _, _)])]), Codes, []),
  Phases = [P1, P2, P3].

:- end_tests(eapi_dependency_parsing).


% -----------------------------------------------------------------------------
%  EAPI metadata key=value parsing tests
% -----------------------------------------------------------------------------

:- begin_tests(eapi_keyvalue_parsing).

test(parse_description, [true(M == description(["A test package"]))]) :-
  atom_codes('DESCRIPTION=A test package', Codes),
  eapi:parse(metadata, repo://entry, Codes, M).

test(parse_slot, [true(M == slot([slot('0')]))]) :-
  atom_codes('SLOT=0', Codes),
  eapi:parse(metadata, repo://entry, Codes, M).

test(parse_eapi, [nondet]) :-
  atom_codes('EAPI=8', Codes),
  eapi:parse(metadata, repo://entry, Codes, eapi(_)).

test(parse_keywords, [nondet]) :-
  atom_codes('KEYWORDS=amd64 ~arm64', Codes),
  eapi:parse(metadata, repo://entry, Codes, keywords(Ks)),
  length(Ks, 2).

test(parse_defined_phases, [nondet]) :-
  atom_codes('DEFINED_PHASES=compile configure install', Codes),
  eapi:parse(metadata, repo://entry, Codes, defined_phases(P)),
  length(P, 3).

:- end_tests(eapi_keyvalue_parsing).


% -----------------------------------------------------------------------------
%  EAPI helper tests
% -----------------------------------------------------------------------------

:- begin_tests(eapi_helpers).

test(use_flag_plus, [true(U == ssl)]) :-
  eapi:use_flag_name(plus(ssl), U).

test(use_flag_minus, [true(U == debug)]) :-
  eapi:use_flag_name(minus(debug), U).

test(use_flag_bare, [true(U == test)]) :-
  eapi:use_flag_name(test, U).

test(use_flag_directive, [true(U == ssl)]) :-
  eapi:use_flag_name(inverse(ssl), U).

test(use_flag_polarity, [true(Ps == [positive,negative,positive,positive,positive,negative,negative,negative])]) :-
  findall(P,
          ( member(T, [plus(f),minus(f),enable(f),equal(f),optenable(f),disable(f),inverse(f),optdisable(f)]),
            eapi:use_flag_polarity(T, P, f) ),
          Ps).

test(use_flag_bare_has_no_polarity, [fail]) :-
  eapi:use_flag_polarity(ssl, _, _).

test(check_prefix_atom_match) :-
  eapi:check_prefix_atom(python_targets, python_targets_python3_12).

test(check_prefix_atom_no_match, [fail]) :-
  eapi:check_prefix_atom(python_targets, ruby_targets_ruby31).

test(check_use_expand_atom_match) :-
  eapi:check_use_expand_atom(python_targets_python3_12).

test(check_use_expand_atom_no_match, [fail]) :-
  eapi:check_use_expand_atom(ssl).

test(version2numberlist, [true(N == [1,2,3])]) :-
  eapi:version2numberlist('1.2.3', N).

test(version2numberlist_empty, [true(N == [])]) :-
  eapi:version2numberlist('', N).

test(split_ws_atoms, [true(A == [foo, bar, baz])]) :-
  eapi:split_ws_atoms("foo bar baz", A).

test(split_ws_atoms_empty, [true(A == [])]) :-
  eapi:split_ws_atoms("", A).

test(parse_iuse_search_plus, [true((Sign == plus, Pat == foo))]) :-
  eapi:parse_iuse_search_value('+foo', Sign, Pat).

test(parse_iuse_search_minus, [true((Sign == minus, Pat == bar))]) :-
  eapi:parse_iuse_search_value('-bar', Sign, Pat).

test(parse_iuse_search_bare, [true((Sign == any, Pat == baz))]) :-
  eapi:parse_iuse_search_value(baz, Sign, Pat).

:- end_tests(eapi_helpers).


% -----------------------------------------------------------------------------
%  EAPI manifest parsing tests
% -----------------------------------------------------------------------------

:- begin_tests(eapi_manifest_parsing).

test(parse_ebuild_manifest, [nondet]) :-
  atom_codes('EBUILD foo-1.0.ebuild 1234 SHA512:abc', Codes),
  eapi:parse(manifest, repo://entry, Codes, manifest(ebuild, _, _, _)).

test(parse_dist_manifest, [nondet]) :-
  atom_codes('DIST foo-1.0.tar.gz 56789 SHA512:def', Codes),
  eapi:parse(manifest, repo://entry, Codes, manifest(dist, _, Size, _)),
  Size == 56789.

:- end_tests(eapi_manifest_parsing).


% -----------------------------------------------------------------------------
%  EAPI SRC_URI / URI parsing tests
% -----------------------------------------------------------------------------
%
% Covers the eapi:uri/3 DCG, especially the `->` rename form (PMS 9 §7.3.2).
% The historical operator-precedence bug in the inline if-then-else left the
% Proto/Base atoms unbound on renamed distfiles, which then propagated to
% download:resolve_mirror_uri/3 -> atom_string/2 -> instantiation_error in
% the upstream-fallback path. These tests pin both the rename and non-rename
% shapes so the bug cannot regress silently.

:- begin_tests(eapi_uri_parsing).

test(plain_uri, [nondet]) :-
  atom_codes('https://example.com/foo-1.0.tar.gz', Codes),
  phrase(eapi:uri(uri(P, B, L)), Codes, []),
  P == https,
  B == 'example.com/foo-1.0.tar.gz',
  L == 'foo-1.0.tar.gz'.

test(plain_uri_local_is_basename, [true(L == 'bar.tar.xz'), nondet]) :-
  atom_codes('ftp://mirror.example.org/pub/path/bar.tar.xz', Codes),
  phrase(eapi:uri(uri(_, _, L)), Codes, []).

test(mirror_uri, [nondet]) :-
  atom_codes('mirror://gnu/emacs/emacs-29.4.tar.xz', Codes),
  phrase(eapi:uri(uri(P, B, L)), Codes, []),
  P == mirror,
  B == 'gnu/emacs/emacs-29.4.tar.xz',
  L == 'emacs-29.4.tar.xz'.

% Renamed distfile (the actual regression case). Every field must be a
% ground atom -- veracrypt-1.26.20 used to come back as uri(_,_,'veracrypt-
% 1.26.20.tar.gz') with Proto and Base unbound.

test(renamed_uri_binds_all_fields, [nondet]) :-
  atom_codes('https://github.com/veracrypt/VeraCrypt/archive/VeraCrypt_1.26.20.tar.gz -> veracrypt-1.26.20.tar.gz', Codes),
  phrase(eapi:uri(uri(P, B, L)), Codes, []),
  ground(P), ground(B), ground(L),
  P == https,
  B == 'github.com/veracrypt/VeraCrypt/archive/VeraCrypt_1.26.20.tar.gz',
  L == 'veracrypt-1.26.20.tar.gz'.

test(renamed_uri_proto_not_unbound, [nondet]) :-
  atom_codes('https://example.org/upstream-name.tgz -> local-name.tgz', Codes),
  phrase(eapi:uri(uri(P, _, _)), Codes, []),
  nonvar(P).

test(renamed_uri_base_not_unbound, [nondet]) :-
  atom_codes('https://example.org/upstream-name.tgz -> local-name.tgz', Codes),
  phrase(eapi:uri(uri(_, B, _)), Codes, []),
  nonvar(B).

test(renamed_uri_local_matches_arrow_target, [nondet]) :-
  atom_codes('https://example.org/very/long/path/upstream-original.tar.gz -> short.tar.gz', Codes),
  phrase(eapi:uri(uri(_, _, L)), Codes, []),
  L == 'short.tar.gz'.

% Non-prototyped URI (rare, but covered by the second eapi:uri/3 clause).

test(nonprototyped_uri, [nondet]) :-
  atom_codes('plain-distfile.tar.gz', Codes),
  phrase(eapi:uri(uri(P, B, L)), Codes, []),
  P == '',
  B == '',
  L == 'plain-distfile.tar.gz'.

:- end_tests(eapi_uri_parsing).


% -----------------------------------------------------------------------------
%  EAPI REQUIRED_USE expression parsing tests (issue #73)
% -----------------------------------------------------------------------------
%
% PMS 8, Section 7.3.4: REQUIRED_USE supports flags, '!'-prefixed flags,
% USE-conditionals, '||' (or), '^^' (exactly-one-of) and '??'
% (at-most-one-of) groups, with arbitrary nesting.

:- begin_tests(eapi_required_use_parsing).

requse(Atom, U) :-
  atom_codes(Atom, Codes),
  phrase(eapi:required_use(test://e, U), Codes, []),
  !.

test(requse_plain_flag, [true(U == [required(foo)])]) :-
  requse('foo', U).

test(requse_blocking_flag, [true(U == [blocking(foo)])]) :-
  requse('!foo', U).

test(requse_flag_sequence, [true(U == [required(a), blocking(b), required(c)])]) :-
  requse('a !b c', U).

test(requse_positive_conditional,
     [true(U == [use_conditional_group(positive, doc, test://e, [required(man)])])]) :-
  requse('doc? ( man )', U).

test(requse_negative_conditional,
     [true(U == [use_conditional_group(negative, doc, test://e, [required(man)])])]) :-
  requse('!doc? ( man )', U).

test(requse_any_of_group,
     [true(U == [any_of_group([required(a), required(b)])])]) :-
  requse('|| ( a b )', U).

test(requse_exactly_one_of_group,
     [true(U == [exactly_one_of_group([required(a), required(b), required(c)])])]) :-
  requse('^^ ( a b c )', U).

test(requse_at_most_one_of_group,
     [true(U == [at_most_one_of_group([required(a), required(b)])])]) :-
  requse('?? ( a b )', U).

test(requse_nested_xor_in_conditional,
     [true(U == [use_conditional_group(positive, x, test://e,
                   [exactly_one_of_group([required(a), required(b)])])])]) :-
  requse('x? ( ^^ ( a b ) )', U).

test(requse_nested_conditional_in_or,
     [true(U == [any_of_group([use_conditional_group(positive, x, test://e,
                                 [required(a)]),
                               required(b)])])]) :-
  requse('|| ( x? ( a ) b )', U).

test(requse_blocking_inside_group,
     [true(U == [exactly_one_of_group([required(a), blocking(b)])])]) :-
  requse('^^ ( a !b )', U).

:- end_tests(eapi_required_use_parsing).


% -----------------------------------------------------------------------------
%  EAPI LICENSE group parsing tests (issue #73)
% -----------------------------------------------------------------------------
%
% PMS 8, Section 7.3: LICENSE is a dependency sequence whose leaves are
% license names; '||' groups, all-of groups and USE-conditionals apply.

:- begin_tests(eapi_license_parsing).

lic(Atom, L) :-
  atom_codes(Atom, Codes),
  phrase(eapi:license(test://e, L), Codes, []),
  !.

test(license_single, [true(L == ['GPL-2'])]) :-
  lic('GPL-2', L).

test(license_sequence, [true(L == ['GPL-2', 'LGPL-2.1'])]) :-
  lic('GPL-2 LGPL-2.1', L).

test(license_any_of_group,
     [true(L == [any_of_group(['GPL-2', 'BSD'])])]) :-
  lic('|| ( GPL-2 BSD )', L).

test(license_use_conditional,
     [true(L == [use_conditional_group(positive, doc, test://e, ['FDL-1.3'])])]) :-
  lic('doc? ( FDL-1.3 )', L).

test(license_all_of_inside_any_of,
     [true(L == [any_of_group([all_of_group(['MIT', 'BSD']), 'GPL-2'])])]) :-
  lic('|| ( ( MIT BSD ) GPL-2 )', L).

test(license_plus_suffix, [true(L == ['GPL-2+'])]) :-
  lic('GPL-2+', L).

:- end_tests(eapi_license_parsing).


% -----------------------------------------------------------------------------
%  EAPI bracketed USE-dependency syntax tests (issue #73)
% -----------------------------------------------------------------------------
%
% PMS 8, Section 8.3.4: 4-style USE dependencies ([flag], [-flag], [flag=],
% [!flag=], [flag?], [!flag?]) with (+)/(-) defaults.

:- begin_tests(eapi_usedep_brackets).

usedeps(Atom, U) :-
  atom_codes(Atom, Codes),
  phrase(eapi:use_dependencies(U), Codes, []),
  !.

test(usedep_enable, [true(U == [use(enable(foo), none)])]) :-
  usedeps('[foo]', U).

test(usedep_disable, [true(U == [use(disable(foo), none)])]) :-
  usedeps('[-foo]', U).

test(usedep_equal, [true(U == [use(equal(foo), none)])]) :-
  usedeps('[foo=]', U).

test(usedep_inverse_equal, [true(U == [use(inverse(foo), none)])]) :-
  usedeps('[!foo=]', U).

test(usedep_optenable, [true(U == [use(optenable(foo), none)])]) :-
  usedeps('[foo?]', U).

test(usedep_optdisable, [true(U == [use(optdisable(foo), none)])]) :-
  usedeps('[!foo?]', U).

test(usedep_default_positive, [true(U == [use(enable(foo), positive)])]) :-
  usedeps('[foo(+)]', U).

test(usedep_default_negative, [true(U == [use(enable(foo), negative)])]) :-
  usedeps('[foo(-)]', U).

test(usedep_equal_with_default, [true(U == [use(equal(foo), positive)])]) :-
  usedeps('[foo(+)=]', U).

test(usedep_optional_with_default, [true(U == [use(optdisable(foo), negative)])]) :-
  usedeps('[!foo(-)?]', U).

test(usedep_comma_list,
     [true(U == [use(enable(a), none),
                 use(equal(b), none),
                 use(optdisable(c), none)])]) :-
  usedeps('[a,b=,!c?]', U).

% Full package dependency carrying bracketed USE deps.
test(usedep_in_package_dependency, [nondet]) :-
  atom_codes('>=dev-libs/foo-1.2[bar=,!baz?]', Codes),
  phrase(eapi:package_dependency(install, test://e, D), Codes, []),
  D = package_dependency(install, no, 'dev-libs', foo, greaterequal, V, [], U),
  eapi:version_full(V, '1.2'),
  U == [use(equal(bar), none), use(optdisable(baz), none)].

:- end_tests(eapi_usedep_brackets).


% -----------------------------------------------------------------------------
%  EAPI VDB slot parsing tests
% -----------------------------------------------------------------------------

:- begin_tests(eapi_vdb_slot).

test(simple_slot_line, [true(T == [slot('0')])]) :-
  eapi:parse_vdb_slot_line('0', T).

test(slot_with_subslot, [true(T == [slot('5'), subslot('3')])]) :-
  eapi:parse_vdb_slot_line('5/3', T).

:- end_tests(eapi_vdb_slot).


% -----------------------------------------------------------------------------
%  EAPI metadata normalization tests
% -----------------------------------------------------------------------------

:- begin_tests(eapi_normalize_metadata).

test(slot_number_normalized) :-
  eapi:normalize_entry_metadata(slot, slot(3), slot('3')).

test(non_slot_passthrough, [true(I == depend(foo))]) :-
  eapi:normalize_entry_metadata(depend, depend(foo), I).

:- end_tests(eapi_normalize_metadata).


% -----------------------------------------------------------------------------
%  Nested @set expansion (pkgcore issue 280)
% -----------------------------------------------------------------------------

:- begin_tests(eapi_nested_sets).

test(expands_nested_file_set,
     [setup(eapitest:install_sets_(outer_inner)),
      cleanup(eapitest:uninstall_sets_(outer_inner))]) :-
  eapi:substitute_sets(['@eapi_test_outer'], Result),
  Result == ['testcat/inner', 'testcat/outer'].

test(expands_three_levels,
     [setup(eapitest:install_sets_(three_deep)),
      cleanup(eapitest:uninstall_sets_(three_deep))]) :-
  eapi:substitute_sets(['@eapi_test_a'], Result),
  Result == ['testcat/c', 'testcat/b', 'testcat/a'].

test(cycle_fails,
     [setup(eapitest:install_sets_(cycle_ab)),
      cleanup(eapitest:uninstall_sets_(cycle_ab)),
      fail]) :-
  eapi:substitute_sets(['@eapi_test_a'], _).

test(self_cycle_fails,
     [setup(eapitest:install_sets_(self_cycle)),
      cleanup(eapitest:uninstall_sets_(self_cycle)),
      fail]) :-
  eapi:substitute_sets(['@eapi_test_self'], _).

test(unknown_nested_fails,
     [setup(eapitest:install_sets_(unknown_nested)),
      cleanup(eapitest:uninstall_sets_(unknown_nested)),
      fail]) :-
  eapi:substitute_sets(['@eapi_test_bad'], _).

test(unknown_cli_passthrough) :-
  eapi:substitute_sets(['@eapi_test_unknown_cli'], Result),
  Result == ['@eapi_test_unknown_cli'].

test(plain_atom_passthrough) :-
  eapi:substitute_sets(['testcat/pkg'], Result),
  Result == ['testcat/pkg'].

test(string_member_coerced,
     [setup(eapitest:install_sets_(string_member)),
      cleanup(eapitest:uninstall_sets_(string_member))]) :-
  eapi:substitute_sets(['@eapi_test_str'], Result),
  Result == ['testcat/from-string'].

:- end_tests(eapi_nested_sets).


:- begin_tests(eapi_version_glob).

test(one_star_matches_component) :-
  eapi:version_glob_match('1*', '1'),
  eapi:version_glob_match('1*', '1.2'),
  eapi:version_glob_match('1*', '1-r1'),
  eapi:version_glob_match('1*', '1a'),
  eapi:version_glob_match('1*', '1_alpha'),
  eapi:version_glob_match('1.2*', '1.2_alpha'),
  eapi:version_glob_match('1.5*', '1.5.1').

test(one_star_rejects_longer_digit, [fail]) :-
  eapi:version_glob_match('1*', '10').

test(dotted_star_rejects_longer_digit, [fail]) :-
  eapi:version_glob_match('1.5*', '1.50').

test(name_glob_is_character_prefix) :-
  query:wildcard_match('mini*', minimal).

test(profile_eapi_gate) :-
  profile:eapi_at_least('9-pre1', 9),
  profile:eapi_at_least('5', 5),
  \+ profile:eapi_at_least('8', 9),
  profile:eapi_major('10', 10).

:- end_tests(eapi_version_glob).


%! eapitest:set_pairs_(+Id, -Pairs) is det.
%
% Named `preference:local_set/2` fixtures for nested-set tests.

eapitest:set_pairs_(outer_inner,
  ['@eapi_test_outer'-['@eapi_test_inner', 'testcat/outer'],
   '@eapi_test_inner'-['testcat/inner']]).
eapitest:set_pairs_(three_deep,
  ['@eapi_test_a'-['@eapi_test_b', 'testcat/a'],
   '@eapi_test_b'-['@eapi_test_c', 'testcat/b'],
   '@eapi_test_c'-['testcat/c']]).
eapitest:set_pairs_(cycle_ab,
  ['@eapi_test_a'-['@eapi_test_b'],
   '@eapi_test_b'-['@eapi_test_a']]).
eapitest:set_pairs_(self_cycle,
  ['@eapi_test_self'-['@eapi_test_self', 'testcat/x']]).
eapitest:set_pairs_(unknown_nested,
  ['@eapi_test_bad'-['@eapi_test_missing', 'testcat/x']]).
eapitest:set_pairs_(string_member,
  ['@eapi_test_str'-["@eapi_test_inner"],
   '@eapi_test_inner'-['testcat/from-string']]).


%! eapitest:install_sets_(+Id) is det.
%! eapitest:uninstall_sets_(+Id) is det.
%
% Assert or retract the fixture identified by Id.

eapitest:install_sets_(Id) :-
  eapitest:set_pairs_(Id, Pairs),
  eapitest:uninstall_set_pairs_(Pairs),
  forall(member(Name-Entries, Pairs),
         assertz(preference:local_set(Name, Entries))).


eapitest:uninstall_sets_(Id) :-
  eapitest:set_pairs_(Id, Pairs),
  eapitest:uninstall_set_pairs_(Pairs).


eapitest:uninstall_set_pairs_(Pairs) :-
  forall(member(Name-_, Pairs),
         retractall(preference:local_set(Name, _))).


% -----------------------------------------------------------------------------
%  Full coverage for Domain/Gentoo/eapi.pl
% -----------------------------------------------------------------------------

:- begin_tests(eapi_full_coverage).

test(eapi_grammar_and_helpers_full_coverage, [nondet]) :-
  % 1. Abstract syntax constructs
  forall(member(AST, [
    package_dependency(1,2,3,4,5,6,7,8),
    use_conditional_group(1,2,3,4),
    any_of_group(1),
    all_of_group(1),
    at_most_one_of_group(1),
    exactly_one_of_group(1),
    conflict(1,2)
  ]), eapi:abstract_syntax_construct(AST)),
  % 2. All eapi:value/5 and eapi:key/4 branches via eapi:parse/4
  MetaLines = [
    "DEFINED_PHASES=- compile_test+1.0",
    "DEPEND=cat/pkg",
    "DESCRIPTION=desc",
    "EAPI=8",
    "HOMEPAGE=https://example.org",
    "IUSE=+a -b c_1+2@3.4",
    "IUSE_RUNTIME=+a -b",
    "MASKED_USE=!perforce? ( python_single_target_python3_13 )",
    "EAPI=10-pre",
    "EAPI=9-pre1",
    "KEYWORDS=* ~amd64_linux -x86-fbsd",
    "LICENSE=MIT || ( GPL-2+ BSD_1.0 )",
    "RDEPEND=cat/pkg",
    "SLOT=0/1.2_a*=",
    "SRC_URI=https://a_b+c@d.e-1://example.org/f.tar.gz -> local.tar.gz",
    "USE=a b",
    "NEEDED.ELF.2=libc.so.6",
    "PROVIDES.ELF.2=libfoo.so.1",
    "RESTRICT=mirror strip",
    "REQUIRED_USE=a !b ^^ ( c d ) ?? ( e f )",
    "PDEPEND=cat/pkg",
    "IDEPEND=cat/pkg",
    "BDEPEND=cat/pkg",
    "PROVIDE=virtual/foo",
    "PROPERTIES=live interactive",
    "_eclasses_=cmake\t1234567890abcdef\tmeson\tabcdef1234567890",
    "_md5_=1234567890abcdef",
    "repository=gentoo",
    "BUILD_TIME=12345",
    "BUILD_TIME=notanumber",
    "UNUSED_KEY=some value"
  ],
  forall(member(ML, MetaLines),
         ( string_codes(ML, MC),
           eapi:parse(metadata, repo://entry, MC, _) )),
  ManifestLines = [
    "EBUILD foo-1.0.ebuild 100 SHA256 00",
    "MISC metadata.xml 200 SHA256 00",
    "AUX patch.diff 50 SHA256 00",
    "DIST foo-1.0.tar.gz 1000 SHA256 00"
  ],
  forall(member(ManL, ManifestLines),
         ( string_codes(ManL, ManC),
           eapi:parse(manifest, repo://entry, ManC, _) )),
  % 3. cdepend, qualified_package, virtual, subslot, timestamp, stringlist, chars_to_dash, chars_to_space
  string_codes("cat/pkg", DepC),
  phrase(eapi:cdepend(repo://entry, _), DepC),
  string_codes("cat/pkg-1.0", QPkgC),
  phrase(eapi:qualified_package(cat, pkg, _), QPkgC),
  string_codes("virtual/editor", VirtC),
  phrase(eapi:virtual(_), VirtC),
  string_codes("/1.0", SubC),
  phrase(eapi:subslot(_), SubC),
  string_codes("12345.67", TsC),
  phrase(eapi:timestamp(_), TsC),
  string_codes("foo bar", StrLC),
  phrase(eapi:stringlist(_), StrLC),
  string_codes("abc-def", DashC),
  phrase(eapi:chars_to_dash(_), DashC, _),
  phrase(eapi:chars_to_space(_), [], []),
  % 4. qualified_target and query / chars_to_comparator
  Targets = [
    "world", "system", "@myset", "./foo.ebuild", "/abs/foo.tbz2",
    ">=repo://cat/pkg-1.0:0=[a,b]", "=cat/pkg-1.0*:0/1", "pkg"
  ],
  forall(member(TgtS, Targets),
         ( string_codes(TgtS, TgtC),
           phrase(eapi:qualified_target(_), TgtC) )),
  QueryAtoms = [
    'version=1.0', 'eapi<=8', 'keywords=~amd64', 'iuse:=+foo*',
    'name!=bar', 'category~cat', 'slot>0', 'subslot<1',
    'license=>MIT', 'description=<text', 'maintainer>=dev'
  ],
  phrase(eapi:query(_), QueryAtoms),
  % 5. comparator_symbol, jumprule, pchar, versionrevision, versioninteger, use_dependency_list
  forall(member(Op, [greaterequal, greater, smallerequal, smaller, equal, wildcard, tilde, none, custom_op]),
         eapi:comparator_symbol(Op, _)),
  forall(member(Type-Ch, [
    c-45, c-95, c-43, c-46, c-0'a,
    u-45, u-95, u-43, u-64, u-46, u-0'a,
    s-45, s-95, s-43, s-46, s-0'a,
    k-45, k-95, k-0'a,
    v-45, v-95, v-42, v-46, v-0'a,
    r-45, r-95, r-42, r-46, r-0'a,
    f-45, f-95, f-43, f-46, f-0'a,
    p-45, p-95, p-43, p-46, p-64, p-0'a,
    t-46, t-0'1,
    m-0'a
  ]), eapi:jumprule(Type, Ch)),
  \+ phrase(eapi:pchar(_), [58]),
  \+ phrase(eapi:uri_chars(_), [41, 32]),
  \+ phrase(eapi:uri_chars(_), [40, 32]),
  phrase(eapi:use_dependency_list([]), []),
  string_codes("cat/my-pkg-1.0-r1-2.0", BadEndC),
  ignore(phrase(eapi:qualified_target(_), BadEndC)),
  string_codes("=cat/pkg-*", StarVerC),
  phrase(eapi:qualified_target(_), StarVerC),
  string_codes("=cat/pkg-1*", IntStarVerC),
  phrase(eapi:qualified_target(_), IntStarVerC),
  % 6. use_expand, file:lines, packageversion
  findall(UE, eapi:use_expand(UE), [_|_]),
  string_codes("line1\nline2\n", FileLinesC),
  phrase(file:lines(_), FileLinesC),
  eapi:packageversion('foo-1.0', foo, _),
  \+ eapi:packageversion('not_a_valid_pkg_version', _, _),
  setup_call_cleanup(
    retractall(config:failsilenton(version)),
    with_output_to(string(_), \+ eapi:packageversion('not_a_valid_pkg_version', _, _)),
    assertz(config:failsilenton(version))),
  % 7. version_glob_match, substitute_sets, elem, normalize_slot_term_, version_op, compare_ordered_entry
  V1 = version([1,0], '', 4, 0, [], 0, '1.0'),
  V2 = version([2,0], '', 4, 0, [], 0, '2.0'),
  eapi:version_glob_match(V1, '1.0'),
  eapi:version_glob_match('1.0*', V1),
  eapi:version_glob_boundary('', 'anything'),
  setup_call_cleanup(
    ( assertz(preference:local_world_entry('cat/worldpkg')),
      assertz(preference:system_pkg(sys, syspkg))
    ),
    ( eapi:substitute_sets([world], _),
      eapi:substitute_sets([system], _),
      eapi:substitute_sets(['@world'], _),
      eapi:substitute_sets(['@system'], _) ),
    ( retractall(preference:local_world_entry('cat/worldpkg')),
      retractall(preference:system_pkg(sys, syspkg))
    )),
  eapi:elem(b, [a(1), b(2)], 2),
  eapi:normalize_slot_term_(slot(1), slot('1')),
  eapi:normalize_slot_term_(subslot(2), subslot('2')),
  eapi:normalize_slot_term_(other, other),
  findall(VOp, eapi:version_op(VOp), VOps),
  forall(member(VOp, VOps),
         ignore(eapi:version_op_match(VOp, V1, V2))),
  ignore(eapi:version_op_match(smallerequal, V1, V1)),
  ignore(eapi:version_op_match(greaterequal, V1, V1)),
  eapi:compare_ordered_entry_version_desc(<, [V2, 'a'], [V1, 'b']),
  eapi:compare_ordered_entry_version_desc(>, [V1, 'a'], [V2, 'b']),
  eapi:compare_ordered_entry_version_desc(<, [V1, 'a'], [V1, 'b']),
  eapi:split_revision("_rc1-rfoo", "_rc1-rfoo", 0),
  eapi:suffix_keys("_unknown", [s(6, '_unknown')]),
  eapi:strip_prefix_atom(python_targets, python_targets_python3_12, python3_12),
  string_codes("a_1", UCharsC),
  phrase(eapi:uchars(_), UCharsC),
  string_codes("1.", VDotC),
  phrase(eapi:versionnumberpart(_, _), VDotC),
  string_codes("r1", RevC),
  phrase(eapi:versionrevision(_), RevC),
  setup_call_cleanup(
    ( assertz(preference:local_use(u_pos_cov)),
      assertz(preference:local_use(minus(u_neg_cov)))
    ),
    ( eapi:categorize_use(plus(u_neg_cov), negative, preference),
      eapi:categorize_use(minus(u_pos_cov), positive, preference),
      eapi:categorize_use(minus(u_neg_cov), negative, preference),
      eapi:categorize_use(minus(u_eb_cov), negative, ebuild),
      eapi:categorize_use(u_neg_cov, negative, preference),
      eapi:categorize_use(u_eb_cov, negative, default)
    ),
    ( retractall(preference:local_use(u_pos_cov)),
      retractall(preference:local_use(minus(u_neg_cov)))
    )),
  % 8. VDB kv lines & metadata.xml maintainers
  tmp_file(eapi_vdb_cov, TmpDir),
  make_directory_path(TmpDir),
  setup_call_cleanup(
    true,
    ( forall(member(F-Content, [
        'SLOT'-'0/0', 'EAPI'-'8', 'IUSE'-'a b', 'IUSE_RUNTIME'-'a',
        'REQUIRED_USE'-'a', 'USE'-'a', 'PROPERTIES'-'live',
        'BUILD_TIME'-'100', 'NEEDED.ELF.2'-'libc.so.6',
        'PROVIDES.ELF.2'-'liba.so', 'repository'-'gentoo'
      ]), ( os:compose_path(TmpDir, F, FP),
            setup_call_cleanup(open(FP, write, S), writeln(S, Content), close(S)) )),
      eapi:vdb_dir_kv_lines(TmpDir, [_|_]),
      os:compose_path(TmpDir, 'metadata.xml', MetaXml),
      setup_call_cleanup(
        open(MetaXml, write, SMX),
        writeln(SMX, '<pkgmetadata><maintainer><email>dev@gentoo.org</email></maintainer></pkgmetadata>'),
        close(SMX)),
      eapi:metadata_maintainers(MetaXml, ['dev@gentoo.org']),
      eapi:metadata_maintainers('/no/such/metadata.xml', []),
      eapi:metadata_emails_from_string(not_a_string, [])
    ),
    catch(delete_directory_and_contents(TmpDir), _, true)).

:- end_tests(eapi_full_coverage).

