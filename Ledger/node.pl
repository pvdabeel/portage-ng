/*
 Author: Pieter Van den Abeele
 E-mail: pvdabeel@mac.com
 Copyright (c) 2005-2026, Pieter Van den Abeele

 Distributed under the terms of the LICENSE file in the root directory of this
 project.
*/

/** <module> NODE
Lifecycle of one ledger node: keys, journal, bootstrap or join, consensus,
peer transport, and optional Bonjour discovery.
*/

:- module(node, []).

:- use_module(library(lists)).
:- use_module(library(option)).
:- use_module(library(http/thread_httpd)).
:- use_module(library(http/http_dispatch)).

% =============================================================================
%  NODE declarations
% =============================================================================

:- dynamic node:current/1.
:- dynamic node:running/1.
:- dynamic node:caught/1.
:- dynamic node:join_mode/2.
:- dynamic node:bonjour/2.
:- dynamic node:http/2.
:- dynamic node:timeout/2.


% -----------------------------------------------------------------------------
%  Current node
% -----------------------------------------------------------------------------

%! node:select(+Node) is det.
%
% Make Node the target of the public ledger predicates.

node:select(Node) :-
  retractall(node:current(_)),
  assertz(node:current(Node)).


%! node:id(-Node) is semidet.
%
% Node currently selected for the public API.

node:id(Node) :-
  node:current(Node).


%! node:caught_up(+Node) is semidet.
%
% True when Node has finished its initial catch-up.

node:caught_up(Node) :-
  node:caught(Node).


%! node:mark_caught_up(+Node) is det.
%
% Record that Node has a certified chain and may vote if it is a member.
% Join is requested from the start thread, never from a socket reader.

node:mark_caught_up(Node) :-
  retractall(node:caught(Node)),
  assertz(node:caught(Node)),
  consensus:sync_height(Node).


% -----------------------------------------------------------------------------
%  Start and stop
% -----------------------------------------------------------------------------

%! node:start(+Options) is det.
%
% Start a node. Options:
%   - id(Id) required
%   - port(Port) required
%   - dir(Dir) required
%   - peers(List) of Id-Host-Port or Host:Port
%   - bind(Address) default localhost, or 0.0.0.0 when bonjour is true
%   - bonjour(Bool) default true
%   - join(open|closed) default open
%   - join_wait(Seconds) default 2
%   - http_port(Port)
%   - append_timeout(Seconds) default 10
%   - round_timeout(Seconds) default 1.0
%   - sync_period(Seconds) default 2

node:start(Options) :-
  option(id(Node), Options),
  option(port(Port), Options),
  option(dir(Dir), Options),
  node:stop(Node),
  node:select(Node),
  chain:prepare_dir(Node, Dir),
  chain:load_or_create_key(Node, _),
  node:store_options(Node, Options),
  node:bind_address(Options, Bind),
  peer:start(Node, [port(Port), bind(Bind)|Options]),
  node:add_configured_peers(Node, Options),
  node:maybe_bonjour(Node, Port, Options),
  consensus:start(Node, Options),
  node:maybe_http(Node, Options),
  node:boot_or_join(Node, Options),
  node:maybe_auto_join(Node),
  assertz(node:running(Node)).


%! node:store_options(+Node, +Options) is det.
%
% Remember join mode, Bonjour flag, and timeouts.

node:store_options(Node, Options) :-
  option(join(Join), Options, open),
  option(bonjour(Bonjour), Options, true),
  option(append_timeout(Timeout), Options, 10),
  retractall(node:join_mode(Node, _)),
  retractall(node:bonjour(Node, _)),
  retractall(node:timeout(Node, _)),
  assertz(node:join_mode(Node, Join)),
  assertz(node:bonjour(Node, Bonjour)),
  assertz(node:timeout(Node, Timeout)).


%! node:bind_address(+Options, -Bind) is det.
%
% Bind address: explicit bind/1, else all interfaces when Bonjour is on.

node:bind_address(Options, Bind) :-
  ( option(bind(Bind), Options) ->
      true
  ; option(bonjour(false), Options) ->
      Bind = localhost
  ; Bind = '0.0.0.0'
  ).


%! node:maybe_bonjour(+Node, +Port, +Options) is det.
%
% Advertise and browse when Bonjour is enabled.

node:maybe_bonjour(Node, Port, Options) :-
  ( option(bonjour(false), Options) ->
      true
  ; discover:start(Node, Port),
    discover:refresh(Node)
  ).


%! node:add_configured_peers(+Node, +Options) is det.
%
% Add peers listed in Options.

node:add_configured_peers(Node, Options) :-
  option(peers(Peers), Options, []),
  forall(member(Peer, Peers),
         node:add_peer_spec(Node, Peer)).


%! node:add_peer_spec(+Node, +Spec) is det.
%
% Accept Id-Host-Port, peer(Id, Host, Port), or Host:Port.

node:add_peer_spec(Node, Id-Host-Port) :- !,
  peer:add_target(Node, Id, Host, Port).
node:add_peer_spec(Node, peer(Id, Host, Port)) :- !,
  peer:add_target(Node, Id, Host, Port).
node:add_peer_spec(Node, Spec) :-
  node:parse_host_port(Spec, Host, Port),
  peer:add_target(Node, Host, Host, Port).


%! node:parse_host_port(+Spec, -Host, -Port) is det.
%
% Parse Host:Port from an atom or string.

node:parse_host_port(Spec, Host, Port) :-
  ( atom(Spec) -> Atom = Spec ; atom_string(Atom, Spec) ),
  atomic_list_concat([Host, PortAtom], ':', Atom),
  atom_number(PortAtom, Port).


%! node:stop(+Node) is det.
%
% Stop Node and release its threads and sockets.

node:stop(Node) :-
  node:stop_http(Node),
  peer:stop(Node),
  consensus:stop(Node),
  discover:stop(Node),
  retractall(node:running(Node)),
  retractall(node:caught(Node)),
  retractall(node:join_mode(Node, _)),
  retractall(node:bonjour(Node, _)),
  retractall(node:timeout(Node, _)),
  retractall(node:http(Node, _)),
  chain:reset(Node).


%! node:stop_current is det.
%
% Stop the currently selected node.

node:stop_current :-
  ( node:current(Node) ->
      node:stop(Node),
      retractall(node:current(_))
  ; true
  ).


% -----------------------------------------------------------------------------
%  Bootstrap and join
% -----------------------------------------------------------------------------

%! node:boot_or_join(+Node, +Options) is det.
%
% Load a journal, join an existing mesh, or bootstrap as the first node.

node:boot_or_join(Node, _) :-
  chain:load(Node), !,
  node:mark_caught_up(Node).
node:boot_or_join(Node, Options) :-
  option(join_wait(Wait), Options, 2),
  option(peers(Peers), Options, []),
  option(bonjour(Bonjour), Options, true),
  ( Peers == [], Bonjour == false ->
      node:bootstrap(Node)
  ; node:wait_for_mesh(Node, Wait),
    ( chain:empty(Node) ->
        node:bootstrap(Node)
    ; node:mark_caught_up(Node)
    )
  ).


%! node:wait_for_mesh(+Node, +Wait) is det.
%
% Browse and sync until a remote chain appears or Wait seconds pass.

node:wait_for_mesh(_, Wait) :-
  Wait =< 0, !.
node:wait_for_mesh(Node, Wait) :-
  get_time(Now),
  Deadline is Now + Wait,
  node:wait_for_mesh_(Node, Deadline).


%! node:wait_for_mesh_(+Node, +Deadline) is det.
%
% Poll discovery and catch-up until the chain is non-empty or time is up.

node:wait_for_mesh_(Node, Deadline) :-
  ( node:bonjour(Node, true) ->
      discover:refresh(Node)
  ; true
  ),
  peer:sync(Node),
  ( \+ chain:empty(Node) ->
      true
  ; get_time(Now),
    Now < Deadline,
    sleep(0.1),
    node:wait_for_mesh_(Node, Deadline)
  ).


%! node:bootstrap(+Node) is det.
%
% Write genesis naming Node and become the sole member.

node:bootstrap(Node) :-
  chain:public_key(Node, PublicKey),
  block:genesis(Node, PublicKey, Genesis),
  chain:install_genesis(Node, Genesis),
  node:mark_caught_up(Node).


%! node:maybe_auto_join(+Node) is det.
%
% Request membership when join mode is open and Node is not yet a member.

node:maybe_auto_join(Node) :-
  ( node:join_mode(Node, open),
    \+ chain:known_member(Node, Node),
    \+ chain:empty(Node) ->
      node:join(Node)
  ; true
  ).


%! node:join(+Node) is semidet.
%
% Ask the mesh to commit join(Node, PublicKey) and wait until Node is a
% member.

node:join(Node) :-
  chain:public_key(Node, PublicKey),
  chain:members(Node, Members),
  ( Members = [First-_|_] ->
      peer:send(Node, First, join(Node, PublicKey)),
      peer:broadcast(Node, join(Node, PublicKey))
  ; fail
  ),
  node:timeout(Node, Timeout),
  node:wait_member(Node, Timeout).


%! node:wait_member(+Node, +Timeout) is semidet.
%
% Wait until Node appears in the committed membership.

node:wait_member(Node, Timeout) :-
  get_time(Now),
  Deadline is Now + Timeout,
  node:wait_member_(Node, Deadline).


%! node:wait_member_(+Node, +Deadline) is semidet.
%
% Poll membership until Node is a member or Deadline passes.

node:wait_member_(Node, Deadline) :-
  ( chain:known_member(Node, Node) ->
      true
  ; get_time(Now),
    Now < Deadline,
    peer:sync(Node),
    sleep(0.05),
    node:wait_member_(Node, Deadline)
  ).


%! node:on_join_request(+Node, +From, +Id, +PublicKey) is det.
%
% A member that receives a join request enqueues it for consensus.

node:on_join_request(Node, _, Id, PublicKey) :-
  ( chain:known_member(Node, Node),
    \+ chain:known_member(Node, Id),
    \+ consensus:pending(Node, join(Id, PublicKey)) ->
      consensus:enqueue(Node, join(Id, PublicKey)),
      peer:broadcast(Node, join(Id, PublicKey))
  ; true
  ).


% -----------------------------------------------------------------------------
%  Public operations on the current node
% -----------------------------------------------------------------------------

%! node:append_record(+Data, -Block) is semidet.
%
% Append Data on the current node and unify Block with the committed
% block that stores it.

node:append_record(Data, Block) :-
  node:current(Node),
  ground(Data),
  node:timeout(Node, Timeout),
  consensus:submit(Node, Data, Timeout),
  consensus:wait_committed(Node, Data, Timeout),
  chain:blocks(Node, Blocks),
  member(Block, Blocks),
  block:data(Block, Data), !.


%! node:blocks(-Blocks) is det.
%
% Committed blocks of the current node.

node:blocks(Blocks) :-
  node:current(Node),
  chain:blocks(Node, Blocks).


%! node:latest(-Block) is semidet.
%
% Tip of the current node.

node:latest(Block) :-
  node:current(Node),
  chain:tip(Node, Block).


%! node:members(-Members) is det.
%
% Membership of the current node.

node:members(Members) :-
  node:current(Node),
  chain:members(Node, Members).


%! node:peers(-Peers) is det.
%
% Known peers of the current node.

node:peers(Peers) :-
  node:current(Node),
  chain:peers(Node, Peers).


%! node:add_peer(+Spec) is det.
%
% Add a peer to the current node.

node:add_peer(Spec) :-
  node:current(Node),
  node:add_peer_spec(Node, Spec).


%! node:sync is det.
%
% Force a catch-up round on the current node.

node:sync :-
  node:current(Node),
  ( node:bonjour(Node, true) ->
      discover:refresh(Node)
  ; true
  ),
  peer:sync(Node).


%! node:join_current is semidet.
%
% Request membership for the current node.

node:join_current :-
  node:current(Node),
  node:join(Node).


% -----------------------------------------------------------------------------
%  Optional HTTP control
% -----------------------------------------------------------------------------

%! node:maybe_http(+Node, +Options) is det.
%
% Start the optional HTTP control server when http_port(Port) is given.

node:maybe_http(Node, Options) :-
  ( option(http_port(Port), Options) ->
      node:bind_address(Options, Bind),
      node:register_http(Node),
      http_server(http_dispatch, [port(Port), bind(Bind), workers(2), silent(true)]),
      retractall(node:http(Node, _)),
      assertz(node:http(Node, Port))
  ; true
  ).


%! node:stop_http(+Node) is det.
%
% Stop the HTTP control server of Node.

node:stop_http(Node) :-
  ( node:http(Node, Port) ->
      catch(call_with_time_limit(2, http_stop_server(Port, [])), _, true)
  ; true
  ),
  retractall(node:http(Node, _)).


%! node:register_http(+Node) is det.
%
% Register HTTP control handlers for Node.

node:register_http(Node) :-
  format(atom(Base), '/ledger_http_~w', [Node]),
  atom_concat(Base, '/blocks', Blocks),
  atom_concat(Base, '/members', Members),
  atom_concat(Base, '/peers', Peers),
  atom_concat(Base, '/append', Append),
  atom_concat(Base, '/join', Join),
  http_handler(Blocks, node:http_blocks(Node), []),
  http_handler(Members, node:http_members(Node), []),
  http_handler(Peers, node:http_peers(Node), []),
  http_handler(Append, node:http_append(Node), [method(post)]),
  http_handler(Join, node:http_join(Node), [method(post)]).


%! node:http_blocks(+Node, +Request) is det.
%
% Write the committed chain as canonical terms.

node:http_blocks(Node, _Request) :-
  chain:blocks(Node, Blocks),
  format('Content-type: text/plain~n~n'),
  forall(member(Block, Blocks),
         ( write_canonical(Block), nl )).


%! node:http_members(+Node, +Request) is det.
%
% Write the current membership.

node:http_members(Node, _Request) :-
  chain:members(Node, Members),
  format('Content-type: text/plain~n~n'),
  write_canonical(Members), nl.


%! node:http_peers(+Node, +Request) is det.
%
% Write known peers.

node:http_peers(Node, _Request) :-
  chain:peers(Node, Peers),
  format('Content-type: text/plain~n~n'),
  write_canonical(Peers), nl.


%! node:http_append(+Node, +Request) is det.
%
% Read a canonical term from the POST body and append it.

node:http_append(Node, Request) :-
  memberchk(input(In), Request),
  read_string(In, _, String),
  atom_string(Atom, String),
  atom_to_term(Atom, Data, _),
  node:select(Node),
  ( ground(Data),
    node:append_record(Data, Block) ->
      format('Content-type: text/plain~n~n'),
      write_canonical(Block), nl
  ; format('Status: 409 Conflict~n~nappend failed~n')
  ).


%! node:http_join(+Node, +Request) is det.
%
% Request membership for Node.

node:http_join(Node, _Request) :-
  ( node:join(Node) ->
      format('Content-type: text/plain~n~njoined~n')
  ; format('Status: 409 Conflict~n~njoin failed~n')
  ).
