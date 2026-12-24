/*
 Author: Pieter Van den Abeele
 E-mail: pvdabeel@mac.com
 Copyright (c) 2005-2026, Pieter Van den Abeele

 Distributed under the terms of the LICENSE file in the root directory of this
 project.
*/

/** <module> LEDGER
Public API of the Prolog distributed ledger.

A private mesh starts as one node and grows as further nodes join.
Records are hash-chained and committed by Byzantine rounds among the
current membership.
*/

:- module(ledger, []).

:- use_module(library(lists)).

% =============================================================================
%  LEDGER declarations
% =============================================================================

% -----------------------------------------------------------------------------
%  Load the ledger modules
% -----------------------------------------------------------------------------

%! ledger:ensure_modules is det.
%
% Load the ledger implementation files from the directory of this file.

ledger:ensure_modules :-
  source_file(ledger:ensure_modules, File),
  file_directory_name(File, Dir),
  ledger:load_local(Dir, 'block.pl'),
  ledger:load_local(Dir, 'chain.pl'),
  ledger:load_local(Dir, 'consensus.pl'),
  ledger:load_local(Dir, 'peer.pl'),
  ledger:load_local(Dir, 'discover.pl'),
  ledger:load_local(Dir, 'node.pl').


%! ledger:load_local(+Dir, +Name) is det.
%
% Load Name from Dir unless it is already loaded.

ledger:load_local(Dir, Name) :-
  directory_file_path(Dir, Name, Path),
  load_files(Path, [if(not_loaded)]).


:- initialization(ledger:ensure_modules, now).


% -----------------------------------------------------------------------------
%  Public predicates
% -----------------------------------------------------------------------------

%! ledger:ledger_start(+Options) is det.
%
% Start a ledger node. See node:start/1 for Options.

ledger:ledger_start(Options) :-
  ledger:ensure_modules,
  node:start(Options).


%! ledger:ledger_stop is det.
%
% Stop the current ledger node.

ledger:ledger_stop :-
  node:stop_current.


%! ledger:ledger_append(+Data, -Block) is semidet.
%
% Commit Data and unify Block with the committed block.

ledger:ledger_append(Data, Block) :-
  node:append_record(Data, Block).


%! ledger:ledger_join is semidet.
%
% Request membership for the current node.

ledger:ledger_join :-
  node:join_current.


%! ledger:ledger_members(-Members) is det.
%
% Current membership as Id-PublicKey pairs.

ledger:ledger_members(Members) :-
  node:members(Members).


%! ledger:ledger_blocks(-Blocks) is det.
%
% Committed blocks of the current node.

ledger:ledger_blocks(Blocks) :-
  node:blocks(Blocks).


%! ledger:ledger_latest(-Block) is semidet.
%
% Latest committed block of the current node.

ledger:ledger_latest(Block) :-
  node:latest(Block).


%! ledger:ledger_peers(-Peers) is det.
%
% Known peers of the current node.

ledger:ledger_peers(Peers) :-
  node:peers(Peers).


%! ledger:ledger_add_peer(+Peer) is det.
%
% Add a peer to the current node.

ledger:ledger_add_peer(Peer) :-
  node:add_peer(Peer).


%! ledger:ledger_sync is det.
%
% Force discovery and catch-up on the current node.

ledger:ledger_sync :-
  node:sync.
