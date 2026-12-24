/*
 Author: Pieter Van den Abeele
 E-mail: pvdabeel@mac.com
 Copyright (c) 2005-2026, Pieter Van den Abeele

 Distributed under the terms of the LICENSE file in the root directory of this
 project.
*/

/** <module> LEDGERTEST
PLUnit tests for the Prolog distributed ledger.

These tests do not need the Gentoo tree. Multi-node cases start several
ledger nodes in one process on localhost ports.
*/

:- module(ledgertest, []).

:- use_module(library(plunit)).
:- use_module(library(filesex)).

:- prolog_load_context(directory, TestDir),
   file_directory_name(TestDir, LedgerDir),
   directory_file_path(LedgerDir, 'ledger.pl', LedgerFile),
   load_files(LedgerFile, [if(not_loaded)]).

% =============================================================================
%  LEDGERTEST declarations
% =============================================================================

% -----------------------------------------------------------------------------
%  Fixtures
% -----------------------------------------------------------------------------

%! ledgertest:tmp_dir(+Name, -Dir) is det.
%
% Fresh temporary directory for one node journal.

ledgertest:tmp_dir(Name, Dir) :-
  get_time(Now),
  Stamp is floor(Now * 1000),
  format(atom(Dir), '/tmp/prolog-ledger-~w-~w', [Name, Stamp]),
  make_directory_path(Dir).


%! ledgertest:start(+Id, +Port, +Dir, +Peers) is det.
%
% Start a localhost node without Bonjour.

ledgertest:start(Id, Port, Dir, Peers) :-
  node:start([ id(Id),
               port(Port),
               dir(Dir),
               peers(Peers),
               bonjour(false),
               bind(localhost),
               join(open),
               join_wait(3),
               append_timeout(8),
               round_timeout(0.4),
               sync_period(0.3)
             ]).


%! ledgertest:stop_all is det.
%
% Stop the four standard test nodes.

ledgertest:stop_all :-
  forall(member(Id, [a,b,c,d]),
         catch(node:stop(Id), _, true)),
  sleep(0.2).


%! ledgertest:wait_tip(+Node, +Index, +Timeout) is semidet.
%
% Wait until Node has committed Index.

ledgertest:wait_tip(Node, Index, Timeout) :-
  get_time(Now),
  Deadline is Now + Timeout,
  ledgertest:wait_tip_(Node, Index, Deadline).


%! ledgertest:wait_tip_(+Node, +Index, +Deadline) is semidet.
%
% Poll the tip of Node until Index or Deadline.

ledgertest:wait_tip_(Node, Index, Deadline) :-
  ( chain:tip_index(Node, Index) ->
      true
  ; get_time(Now),
    Now < Deadline,
    peer:sync(Node),
    sleep(0.05),
    ledgertest:wait_tip_(Node, Index, Deadline)
  ).


%! ledgertest:start_mesh4 is det.
%
% Bootstrap a and join b, c, and d.

ledgertest:start_mesh4 :-
  ledgertest:tmp_dir(a, Da),
  ledgertest:tmp_dir(b, Db),
  ledgertest:tmp_dir(c, Dc),
  ledgertest:tmp_dir(d, Dd),
  ledgertest:mesh_ports(Pa, Pb, Pc, Pd),
  ledgertest:start(a, Pa, Da, []),
  node:append_record(hello, _),
  ledgertest:start(b, Pb, Db, [peer(a, localhost, Pa)]),
  ledgertest:start(c, Pc, Dc, [peer(a, localhost, Pa)]),
  ledgertest:start(d, Pd, Dd, [peer(a, localhost, Pa)]),
  ledgertest:wait_members(4, 8),
  nb_setval(ledger_dirs, dirs(Da, Db, Dc, Dd)),
  nb_setval(ledger_ports, ports(Pa, Pb, Pc, Pd)).


%! ledgertest:wait_members(+Count, +Timeout) is semidet.
%
% Wait until every running test node sees Count members.

ledgertest:wait_members(Count, Timeout) :-
  get_time(Now),
  Deadline is Now + Timeout,
  ledgertest:wait_members_(Count, Deadline).


%! ledgertest:wait_members_(+Count, +Deadline) is semidet.
%
% Poll membership until Count or Deadline.

ledgertest:wait_members_(Count, Deadline) :-
  findall(Id, node:running(Id), Ids),
  ( forall(member(Id, Ids),
           ( chain:members(Id, Members),
             length(Members, Count) )) ->
      true
  ; get_time(Now),
    Now < Deadline,
    forall(member(Id, Ids), peer:sync(Id)),
    sleep(0.05),
    ledgertest:wait_members_(Count, Deadline)
  ).


%! ledgertest:mesh_ports(-Pa, -Pb, -Pc, -Pd) is det.
%
% Allocate four consecutive localhost ports that are not in use.

ledgertest:mesh_ports(Pa, Pb, Pc, Pd) :-
  ledgertest:free_port(19200, Pa),
  Pb is Pa + 1,
  Pc is Pa + 2,
  Pd is Pa + 3.


%! ledgertest:free_port(+Start, -Port) is det.
%
% Port is the first free TCP port at or after Start.

ledgertest:free_port(Start, Port) :-
  ( nb_current(ledger_next_port, Next0) ->
      Base is max(Start, Next0)
  ; Base = Start
  ),
  ledgertest:free_port_(Base, Port),
  Next is Port + 1,
  nb_setval(ledger_next_port, Next).


%! ledgertest:free_port_(+Start, -Port) is det.
%
% First free port at or after Start.

ledgertest:free_port_(Start, Port) :-
  ( ledgertest:port_free(Start) ->
      Port = Start
  ; Next is Start + 1,
    ledgertest:free_port_(Next, Port)
  ).


%! ledgertest:port_free(+Port) is semidet.
%
% True when nothing accepts TCP connections on Port.

ledgertest:port_free(Port) :-
  catch( ( tcp_socket(S),
           tcp_connect(S, localhost:Port),
           tcp_close_socket(S),
           fail
         ),
         _,
         true ).


% -----------------------------------------------------------------------------
%  Block validation
% -----------------------------------------------------------------------------

:- begin_tests(ledger_block).

test(tampered_hash_rejected) :-
  block:genesis(a, '00', Genesis),
  Genesis = block(I, P, T, D, _, C),
  Tampered = block(I, P, T, D, 'deadbeef', C),
  \+ block:well_formed(Tampered).

test(genesis_well_formed) :-
  block:genesis(a, '00', Genesis),
  block:well_formed(Genesis).

test(quorum_table) :-
  block:quorum(1, 1),
  block:quorum(2, 2),
  block:quorum(3, 3),
  block:quorum(4, 3).

:- end_tests(ledger_block).


% -----------------------------------------------------------------------------
%  One node and journal
% -----------------------------------------------------------------------------

:- begin_tests(ledger_single, [setup(ledgertest:stop_all), cleanup(ledgertest:stop_all)]).

test(bootstrap_and_append) :-
  ledgertest:tmp_dir(single, Dir),
  ledgertest:free_port(19300, Port),
  ledgertest:start(a, Port, Dir, []),
  node:append_record(hello, Block),
  block:data(Block, hello),
  chain:members(a, [_]),
  chain:tip_index(a, 1).

test(journal_reload) :-
  ledgertest:tmp_dir(reload, Dir),
  ledgertest:free_port(19310, Port),
  ledgertest:start(a, Port, Dir, []),
  node:append_record(persist, _),
  node:stop(a),
  sleep(0.2),
  ledgertest:start(a, Port, Dir, []),
  chain:tip_index(a, 1),
  consensus:data_committed(a, persist).

:- end_tests(ledger_single).


% -----------------------------------------------------------------------------
%  Mesh growth and BFT
% -----------------------------------------------------------------------------

:- begin_tests(ledger_mesh, [setup(ledgertest:stop_all), cleanup(ledgertest:stop_all)]).

test(second_node_joins) :-
  ledgertest:tmp_dir(ja, Da),
  ledgertest:tmp_dir(jb, Db),
  ledgertest:free_port(19320, Pa),
  Pb is Pa + 1,
  ledgertest:start(a, Pa, Da, []),
  node:append_record(hello, _),
  ledgertest:start(b, Pb, Db, [peer(a, localhost, Pa)]),
  chain:members(a, Members),
  length(Members, 2),
  chain:members(b, Members),
  node:select(a),
  node:append_record(second, _),
  ledgertest:wait_tip(b, 3, 5).

test(four_node_commit) :-
  ledgertest:start_mesh4,
  chain:members(a, Members),
  length(Members, 4),
  node:select(a),
  node:append_record(four, Block),
  block:cert_of(Block, cert(_, Sigs)),
  length(Sigs, Count),
  Count >= 3.

test(one_down_still_commits) :-
  ledgertest:start_mesh4,
  node:stop(d),
  sleep(0.3),
  node:select(a),
  node:append_record(three, _),
  consensus:data_committed(a, three),
  consensus:data_committed(b, three),
  consensus:data_committed(c, three), !.

test(two_down_cannot_commit) :-
  ledgertest:start_mesh4,
  node:stop(c),
  node:stop(d),
  node:select(a),
  \+ node:append_record(two, _).

test(byzantine_equivocate) :-
  ledgertest:start_mesh4,
  consensus:set_fault(d, equivocate),
  node:select(a),
  node:append_record(honest, _),
  consensus:data_committed(a, honest),
  consensus:data_committed(b, honest),
  consensus:data_committed(c, honest).

:- end_tests(ledger_mesh).


% -----------------------------------------------------------------------------
%  Offline catch-up and partition
% -----------------------------------------------------------------------------

:- begin_tests(ledger_sync, [setup(ledgertest:stop_all), cleanup(ledgertest:stop_all)]).

test(restart_catches_up) :-
  ledgertest:start_mesh4,
  nb_getval(ledger_dirs, dirs(_, _, _, Dd)),
  nb_getval(ledger_ports, ports(Pa, _, _, Pd)),
  chain:tip_index(a, Before),
  node:stop(d),
  sleep(0.3),
  node:select(a),
  node:append_record(while_down, _),
  chain:tip_index(a, After),
  After > Before,
  ledgertest:start(d, Pd, Dd, [peer(a, localhost, Pa)]),
  ledgertest:wait_tip(d, After, 12),
  consensus:data_committed(d, while_down).

test(partition_heal) :-
  ledgertest:start_mesh4,
  peer:set_partition(d, true),
  node:select(a),
  node:append_record(during_partition, _),
  chain:tip_index(a, Tip),
  node:select(d),
  \+ node:append_record(isolated, _),
  peer:set_partition(d, false),
  ledgertest:wait_tip(d, Tip, 8),
  consensus:data_committed(d, during_partition).

:- end_tests(ledger_sync).


% -----------------------------------------------------------------------------
%  Bonjour wrapper
% -----------------------------------------------------------------------------

:- begin_tests(ledger_discover).

test(consider_skips_self) :-
  discover:consider(a, a, 19101),
  \+ peer:target(a, a, _, _).

test(consider_adds_remote) :-
  catch(peer:stop(a), _, true),
  discover:consider(a, b, 19102),
  peer:target(a, b, b, 19102),
  catch(peer:stop(a), _, true).

test(hosts_to_peers) :-
  discover:hosts_to_peers([[b, 19102], [c, 19103]], [b-19102, c-19103]).

:- end_tests(ledger_discover).
