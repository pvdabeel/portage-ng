/*
 Author: Pieter Van den Abeele
 E-mail: pvdabeel@mac.com
 Copyright (c) 2005-2026, Pieter Van den Abeele

 Distributed under the terms of the LICENSE file in the root directory of this
 project.
*/

/** <module> CHAIN
Committed chain, membership view, and journal persistence for one node.

Each running node owns a chain identified by its node id. Membership is
derived from genesis and committed join/2 records. The journal stores the
key pair, the committed blocks, and last-seen peer addresses.
*/

:- module(chain, []).

:- use_module(library(crypto)).
:- use_module(library(lists)).
:- use_module(library(pairs)).
:- use_module(library(filesex)).

% =============================================================================
%  CHAIN declarations
% =============================================================================

:- dynamic chain:block/3.
:- dynamic chain:key/3.
:- dynamic chain:peer/4.
:- dynamic chain:dir/2.


% -----------------------------------------------------------------------------
%  Node directory and keys
% -----------------------------------------------------------------------------

%! chain:prepare_dir(+Node, +Dir) is det.
%
% Remember Dir as the journal directory of Node and create it.

chain:prepare_dir(Node, Dir) :-
  make_directory_path(Dir),
  retractall(chain:dir(Node, _)),
  assertz(chain:dir(Node, Dir)).


%! chain:directory(+Node, -Dir) is semidet.
%
% Journal directory of Node.

chain:directory(Node, Dir) :-
  chain:dir(Node, Dir).


%! chain:load_or_create_key(+Node, -PublicKey) is det.
%
% Load the Ed25519 key pair of Node from its journal directory, or
% create and persist a new pair.

chain:load_or_create_key(Node, PublicKey) :-
  chain:dir(Node, Dir),
  directory_file_path(Dir, 'node.key', File),
  ( exists_file(File) ->
      chain:read_key_file(File, KeyPair),
      ed25519_keypair_public_key(KeyPair, PublicKey)
  ; block:new_keypair(KeyPair, PublicKey),
      chain:write_key_file(File, KeyPair)
  ),
  retractall(chain:key(Node, _, _)),
  assertz(chain:key(Node, KeyPair, PublicKey)).


%! chain:read_key_file(+File, -KeyPair) is det.
%
% Read a hex key pair written by write_key_file/2.

chain:read_key_file(File, KeyPair) :-
  setup_call_cleanup(
    open(File, read, In),
    read_string(In, _, String),
    close(In)),
  split_string(String, "", " \n\t", [Hex]),
  atom_string(KeyPair, Hex).


%! chain:write_key_file(+File, +KeyPair) is det.
%
% Persist KeyPair as a single hex line.

chain:write_key_file(File, KeyPair) :-
  setup_call_cleanup(
    open(File, write, Out),
    format(Out, '~w~n', [KeyPair]),
    close(Out)).


%! chain:keypair(+Node, -KeyPair) is semidet.
%
% Private key pair of Node.

chain:keypair(Node, KeyPair) :-
  chain:key(Node, KeyPair, _).


%! chain:public_key(+Node, -PublicKey) is semidet.
%
% Public key of Node.

chain:public_key(Node, PublicKey) :-
  chain:key(Node, _, PublicKey).


% -----------------------------------------------------------------------------
%  Chain access
% -----------------------------------------------------------------------------

%! chain:reset(+Node) is det.
%
% Drop the in-memory chain, keys, and peers of Node.

chain:reset(Node) :-
  retractall(chain:block(Node, _, _)),
  retractall(chain:key(Node, _, _)),
  retractall(chain:peer(Node, _, _, _)),
  retractall(chain:dir(Node, _)).


%! chain:empty(+Node) is semidet.
%
% True when Node has no committed blocks.

chain:empty(Node) :-
  \+ chain:block(Node, _, _).


%! chain:tip(+Node, -Block) is semidet.
%
% Latest committed block of Node.

chain:tip(Node, Block) :-
  chain:block(Node, Index, Block),
  \+ ( chain:block(Node, Later, _), Later > Index ).


%! chain:tip_index(+Node, -Index) is det.
%
% Index of the latest committed block, or -1 when the chain is empty.

chain:tip_index(Node, Index) :-
  ( chain:tip(Node, Block) ->
      block:index(Block, Index)
  ; Index = -1
  ).


%! chain:get(+Node, +Index, -Block) is semidet.
%
% Committed block at Index.

chain:get(Node, Index, Block) :-
  chain:block(Node, Index, Block).


%! chain:blocks(+Node, -Blocks) is det.
%
% Committed blocks of Node in index order.

chain:blocks(Node, Blocks) :-
  findall(Index-Block, chain:block(Node, Index, Block), Pairs),
  keysort(Pairs, Sorted),
  pairs_values(Sorted, Blocks).


%! chain:from(+Node, +Index, -Blocks) is det.
%
% Committed blocks of Node with index greater than Index.

chain:from(Node, Index, Blocks) :-
  chain:blocks(Node, All),
  include(chain:after(Index), All, Blocks).


%! chain:after(+Index, +Block) is semidet.
%
% True when Block sits after Index.

chain:after(Index, Block) :-
  block:index(Block, BlockIndex),
  BlockIndex > Index.


% -----------------------------------------------------------------------------
%  Membership
% -----------------------------------------------------------------------------

%! chain:members_at(+Node, +Index, -Members) is det.
%
% Membership after the block at Index has been applied. Members is a
% list of Id-PublicKey pairs sorted by Id.

chain:members_at(Node, Index, Members) :-
  chain:blocks(Node, Blocks),
  chain:members_from_blocks(Blocks, Index, [], Unsorted),
  sort(Unsorted, Members).


%! chain:members(+Node, -Members) is det.
%
% Membership at the current tip. Empty when the chain is empty.

chain:members(Node, Members) :-
  ( chain:tip_index(Node, Index),
    Index >= 0 ->
      chain:members_at(Node, Index, Members)
  ; Members = []
  ).


%! chain:members_from_blocks(+Blocks, +Index, +Acc, -Members) is det.
%
% Fold genesis and join records up to Index into Acc.

chain:members_from_blocks([], _, Members, Members).
chain:members_from_blocks([Block|Rest], Index, Acc, Members) :-
  block:index(Block, BlockIndex),
  ( BlockIndex > Index ->
      Members = Acc
  ; block:data(Block, Data),
    chain:apply_membership(Data, Acc, Acc1),
    chain:members_from_blocks(Rest, Index, Acc1, Members)
  ).


%! chain:apply_membership(+Data, +Acc, -Next) is det.
%
% Update membership Acc with one committed record.

chain:apply_membership(genesis(Id, PublicKey), _, [Id-PublicKey]) :- !.
chain:apply_membership(join(Id, PublicKey), Acc, Next) :- !,
  ( memberchk(Id-_, Acc) ->
      Next = Acc
  ; Next = [Id-PublicKey|Acc]
  ).
chain:apply_membership(_, Members, Members).


%! chain:known_member(+Node, +Id) is semidet.
%
% True when Id is in the current membership of Node.

chain:known_member(Node, Id) :-
  chain:members(Node, Members),
  memberchk(Id-_, Members).


%! chain:quorum(+Node, -Needed) is det.
%
% Votes required by the current membership of Node.

chain:quorum(Node, Needed) :-
  chain:members(Node, Members),
  length(Members, N),
  block:quorum(N, Needed).


% -----------------------------------------------------------------------------
%  Commit and replace
% -----------------------------------------------------------------------------

%! chain:install_genesis(+Node, +Block) is det.
%
% Install a verified genesis block as the first block of Node.

chain:install_genesis(Node, Block) :-
  block:well_formed(Block),
  block:index(Block, 0),
  retractall(chain:block(Node, _, _)),
  assertz(chain:block(Node, 0, Block)),
  chain:save(Node).


%! chain:commit(+Node, +Block) is semidet.
%
% Append Block when it is a valid commit on the current tip.

chain:commit(Node, Block) :-
  chain:tip(Node, Tip),
  block:index(Tip, TipIndex),
  chain:members_at(Node, TipIndex, Members),
  block:valid_commit(Block, Tip, Members),
  block:index(Block, Index),
  \+ chain:block(Node, Index, _),
  assertz(chain:block(Node, Index, Block)),
  chain:save(Node).


%! chain:append_suffix(+Node, +Blocks) is semidet.
%
% Commit each block in Blocks, which must extend the current tip.

chain:append_suffix(_, []).
chain:append_suffix(Node, [Block|Rest]) :-
  chain:commit(Node, Block),
  chain:append_suffix(Node, Rest).


%! chain:install_blocks(+Node, +Blocks) is semidet.
%
% Replace the in-memory chain of Node with Blocks after validating the
% whole sequence from genesis.

chain:install_blocks(Node, [Genesis|Rest]) :-
  block:well_formed(Genesis),
  block:index(Genesis, 0),
  block:data(Genesis, genesis(_, _)),
  chain:validate_suffix(Genesis, Rest, [Genesis|Rest]),
  retractall(chain:block(Node, _, _)),
  forall(member(Block, [Genesis|Rest]),
         ( block:index(Block, Index),
           assertz(chain:block(Node, Index, Block)) )),
  chain:save(Node).


%! chain:validate_suffix(+Previous, +Rest, +All) is semidet.
%
% Validate Rest as commits that extend Previous. All is the full chain
% used to recover membership at each height.

chain:validate_suffix(_, [], _).
chain:validate_suffix(Previous, [Block|Rest], All) :-
  block:index(Previous, PrevIndex),
  chain:members_from_blocks(All, PrevIndex, [], Unsorted),
  sort(Unsorted, Members),
  block:valid_commit(Block, Previous, Members),
  chain:validate_suffix(Block, Rest, All).


% -----------------------------------------------------------------------------
%  Peers remembered in the journal
% -----------------------------------------------------------------------------

%! chain:remember_peer(+Node, +Id, +Host, +Port) is det.
%
% Remember that Id was last seen at Host:Port.

chain:remember_peer(Node, Id, Host, Port) :-
  retractall(chain:peer(Node, Id, _, _)),
  assertz(chain:peer(Node, Id, Host, Port)),
  chain:save_peers(Node).


%! chain:peers(+Node, -Peers) is det.
%
% Known peers of Node as Id-Host-Port triples.

chain:peers(Node, Peers) :-
  findall(Id-Host-Port, chain:peer(Node, Id, Host, Port), Peers).


% -----------------------------------------------------------------------------
%  Journal
% -----------------------------------------------------------------------------

%! chain:save(+Node) is det.
%
% Write the committed chain and peers of Node to its journal directory.

chain:save(Node) :-
  chain:dir(Node, Dir),
  directory_file_path(Dir, 'chain.pl', File),
  chain:blocks(Node, Blocks),
  setup_call_cleanup(
    open(File, write, Out),
    forall(member(Block, Blocks),
           ( write_canonical(Out, Block), write(Out, '.\n') )),
    close(Out)),
  chain:save_peers(Node).


%! chain:save_peers(+Node) is det.
%
% Write last-seen peers of Node.

chain:save_peers(Node) :-
  ( chain:dir(Node, Dir) ->
      directory_file_path(Dir, 'peers.pl', File),
      chain:peers(Node, Peers),
      setup_call_cleanup(
        open(File, write, Out),
        forall(member(Peer, Peers),
               ( write_canonical(Out, Peer), write(Out, '.\n') )),
        close(Out))
  ; true
  ).


%! chain:load(+Node) is semidet.
%
% Load a previously saved chain and peer list for Node. Fails when no
% chain journal exists.

chain:load(Node) :-
  chain:dir(Node, Dir),
  directory_file_path(Dir, 'chain.pl', File),
  exists_file(File),
  chain:read_terms(File, Blocks),
  Blocks = [_|_],
  chain:install_blocks(Node, Blocks),
  chain:load_peers(Node).


%! chain:load_peers(+Node) is det.
%
% Load last-seen peers when the peer journal exists.

chain:load_peers(Node) :-
  chain:dir(Node, Dir),
  directory_file_path(Dir, 'peers.pl', File),
  ( exists_file(File) ->
      chain:read_terms(File, Peers),
      retractall(chain:peer(Node, _, _, _)),
      forall(member(Id-Host-Port, Peers),
             assertz(chain:peer(Node, Id, Host, Port)))
  ; true
  ).


%! chain:read_terms(+File, -Terms) is det.
%
% Read a file of write_canonical terms terminated by full stops.

chain:read_terms(File, Terms) :-
  setup_call_cleanup(
    open(File, read, In),
    chain:read_terms_(In, Terms),
    close(In)).


%! chain:read_terms_(+In, -Terms) is det.
%
% Read terms from In until end of file.

chain:read_terms_(In, Terms) :-
  read(In, Term),
  ( Term == end_of_file ->
      Terms = []
  ; Terms = [Term|Rest],
    chain:read_terms_(In, Rest)
  ).
