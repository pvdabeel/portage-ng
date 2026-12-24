/*
 Author: Pieter Van den Abeele
 E-mail: pvdabeel@mac.com
 Copyright (c) 2005-2026, Pieter Van den Abeele

 Distributed under the terms of the LICENSE file in the root directory of this
 project.
*/

/** <module> PEER
WebSocket transport, reconnect, and certified catch-up for one ledger node.

Peers exchange Prolog terms. Catch-up accepts a remote suffix only when
every block hash and quorum certificate verifies.
*/

:- module(peer, []).

:- use_module(library(lists)).
:- use_module(library(http/websocket)).
:- use_module(library(http/thread_httpd)).
:- use_module(library(http/http_dispatch)).
:- use_module(library(http/http_server)).

% =============================================================================
%  PEER declarations
% =============================================================================

:- dynamic peer:server/2.
:- dynamic peer:link/4.
:- dynamic peer:target/4.
:- dynamic peer:thread/2.
:- dynamic peer:partition/1.
:- dynamic peer:period/2.
:- dynamic peer:stopped/1.


% -----------------------------------------------------------------------------
%  Lifecycle
% -----------------------------------------------------------------------------

%! peer:start(+Node, +Options) is det.
%
% Start the P2P listener, reconnect loop, and periodic sync of Node.
% Options: bind(Address), port(Port), sync_period(Seconds).

peer:start(Node, Options) :-
  peer:stop(Node),
  retractall(peer:stopped(Node)),
  option_or(Options, bind(Bind), Bind, localhost),
  option_or(Options, port(Port), Port, 0),
  option_or(Options, sync_period(Period), Period, 2),
  assertz(peer:period(Node, Period)),
  peer:start_server(Node, Bind, Port),
  thread_create(peer:maintain(Node), Thread, [detached(true)]),
  assertz(peer:thread(Node, Thread)).


%! peer:stop(+Node) is det.
%
% Stop networking for Node and close its sockets.

peer:stop(Node) :-
  retractall(peer:stopped(Node)),
  assertz(peer:stopped(Node)),
  retractall(peer:period(Node, _)),
  forall(peer:link(Node, _, Ws, Reader),
         peer:close_link(Ws, Reader)),
  ( peer:server(Node, Port) ->
      catch(call_with_time_limit(2, http_stop_server(Port, [])), _, true)
  ; true
  ),
  retractall(peer:server(Node, _)),
  retractall(peer:link(Node, _, _, _)),
  retractall(peer:target(Node, _, _, _)),
  retractall(peer:thread(Node, _)),
  retractall(peer:period(Node, _)),
  retractall(peer:partition(Node)),
  retractall(peer:stopped(Node)).


%! peer:option_or(+Options, +Term, -Value, +Default) is det.
%
% Value is the option in Options or Default. Local helper so this file
% does not depend on library(option) naming clashes.

peer:option_or(Options, bind(Value), Value, _) :-
  memberchk(bind(Value), Options), !.
peer:option_or(Options, port(Value), Value, _) :-
  memberchk(port(Value), Options), !.
peer:option_or(Options, sync_period(Value), Value, _) :-
  memberchk(sync_period(Value), Options), !.
peer:option_or(_, _, Default, Default).


%! peer:start_server(+Node, +Bind, +Port) is det.
%
% Listen for WebSocket peers on Bind:Port.

peer:start_server(Node, Bind, Port) :-
  atom_concat('/ledger_p2p_', Node, Path),
  http_handler(Path, peer:http_entry(Node), [prefix]),
  http_server(http_dispatch,
              [ port(Port),
                bind(Bind),
                workers(4),
                silent(true)
              ]),
  assertz(peer:server(Node, Port)).


%! peer:http_entry(+Node, +Request) is det.
%
% Upgrade an HTTP request to a ledger WebSocket session.

peer:http_entry(Node, Request) :-
  http_upgrade_to_websocket(peer:session(Node), [], Request).


%! peer:session(+Node, +WebSocket) is det.
%
% Serve one inbound peer connection.

peer:session(Node, WebSocket) :-
  peer:read_loop(Node, unknown, WebSocket).


% -----------------------------------------------------------------------------
%  Targets, connect, reconnect
% -----------------------------------------------------------------------------

%! peer:add_target(+Node, +Id, +Host, +Port) is det.
%
% Remember a peer address and try to connect.

peer:add_target(Node, Id, Host, Port) :-
  Id \== Node,
  retractall(peer:target(Node, Id, _, _)),
  assertz(peer:target(Node, Id, Host, Port)),
  chain:remember_peer(Node, Id, Host, Port),
  peer:connect(Node, Id, Host, Port).


%! peer:connect(+Node, +Id, +Host, +Port) is det.
%
% Open a WebSocket to Host:Port when Node is not partitioned and the
% link is not already up.

peer:connect(Node, Id, Host, Port) :-
  ( peer:partition(Node) ->
      true
  ; peer:link(Node, Id, _, _) ->
      true
  ; format(atom(URL), 'ws://~w:~w/ledger_p2p_~w', [Host, Port, Id]),
    ( catch(http_open_websocket(URL, Ws, []), _, fail) ->
        peer:attach(Node, Id, Ws),
        peer:send_ws(Ws, hello(Node)),
        peer:request_tip(Node, Id)
    ; true
    )
  ).


%! peer:attach(+Node, +Id, +WebSocket) is det.
%
% Record an open socket and start its reader thread.

peer:attach(Node, Id, WebSocket) :-
  thread_create(peer:read_loop(Node, Id, WebSocket), Reader, [detached(true)]),
  retractall(peer:link(Node, Id, _, _)),
  assertz(peer:link(Node, Id, WebSocket, Reader)).


%! peer:maintain(+Node) is det.
%
% Reconnect missing peers and run periodic catch-up until stopped.

peer:maintain(Node) :-
  catch(peer:maintain_loop(Node), peer_stop, true).


%! peer:maintain_loop(+Node) is det.
%
% One reconnect and sync cycle, then sleep.

peer:maintain_loop(Node) :-
  ( peer:stopped(Node) ->
      true
  ; peer:period(Node, Period) ->
      ( peer:partition(Node) ->
          true
      ; peer:reconnect_all(Node),
        peer:sync(Node)
      ),
      sleep(Period),
      peer:maintain_loop(Node)
  ; true
  ).


%! peer:reconnect_all(+Node) is det.
%
% Retry every known target that has no live socket.

peer:reconnect_all(Node) :-
  forall(peer:target(Node, Id, Host, Port),
         peer:connect(Node, Id, Host, Port)).


% -----------------------------------------------------------------------------
%  Send and receive
% -----------------------------------------------------------------------------

%! peer:broadcast(+Node, +Message) is det.
%
% Send Message to every live peer of Node.

peer:broadcast(Node, Message) :-
  ( peer:partition(Node) ->
      true
  ; forall(peer:link(Node, _, Ws, _),
           peer:send_ws(Ws, Message))
  ).


%! peer:send(+Node, +Id, +Message) is det.
%
% Send Message to peer Id when a socket is open.

peer:send(Node, Id, Message) :-
  ( peer:partition(Node) ->
      true
  ; peer:link(Node, Id, Ws, _) ->
      peer:send_ws(Ws, Message)
  ; peer:broadcast(Node, Message)
  ).


%! peer:send_ws(+WebSocket, +Message) is det.
%
% Write Message as a canonical Prolog term.

peer:send_ws(WebSocket, Message) :-
  block:canonical(Message, Atom),
  catch(ws_send(WebSocket, text(Atom)), _, true).


%! peer:read_loop(+Node, +Id, +WebSocket) is det.
%
% Read terms from WebSocket until it closes.

peer:read_loop(Node, Id, WebSocket) :-
  ( catch(ws_receive(WebSocket, Msg), _, fail) ->
      ( catch(peer:handle_frame(Node, Id, WebSocket, Msg), _, fail) ->
          true
      ; peer:drop_socket(Node, WebSocket)
      )
  ; peer:drop_socket(Node, WebSocket)
  ).


%! peer:handle_frame(+Node, +Id, +WebSocket, +Msg) is det.
%
% Dispatch one WebSocket frame.

peer:handle_frame(Node, Id, WebSocket, Msg) :-
  ( get_dict(opcode, Msg, close) ->
      peer:drop_socket(Node, WebSocket)
  ; ( get_dict(data, Msg, Data),
      peer:parse_term(Data, Term) ->
        ignore(peer:on_term(Node, Id, WebSocket, Term)),
        peer:next_id(Id, Term, NextId)
    ; NextId = Id
    ),
    peer:read_loop(Node, NextId, WebSocket)
  ).


%! peer:next_id(+Id, +Term, -NextId) is det.
%
% After hello(Remote), subsequent frames on this socket belong to Remote.

peer:next_id(_, hello(Remote), Remote) :- !.
peer:next_id(Id, _, Id).


%! peer:parse_term(+Data, -Term) is semidet.
%
% Parse a canonical term from atom, string, or codes.

peer:parse_term(Data, Term) :-
  ( atom(Data) -> Atom = Data
  ; string(Data) -> atom_string(Atom, Data)
  ; is_list(Data) -> atom_codes(Atom, Data)
  ; fail
  ),
  catch(atom_to_term(Atom, Term, _), _, fail),
  ground(Term).


%! peer:drop_socket(+Node, +WebSocket) is det.
%
% Forget a closed socket.

peer:drop_socket(Node, WebSocket) :-
  ( peer:link(Node, Id, WebSocket, _) ->
      retractall(peer:link(Node, Id, WebSocket, _))
  ; true
  ),
  catch(ws_close(WebSocket, 1000, ""), _, true).


%! peer:close_link(+WebSocket, +Reader) is det.
%
% Close a socket and join its reader.

peer:close_link(WebSocket, Reader) :-
  catch(ws_close(WebSocket, 1000, ""), _, true),
  catch(close(WebSocket), _, true),
  ( Reader == inbound ->
      true
  ; peer:stop_thread(Reader)
  ).


%! peer:stop_thread(+Thread) is det.
%
% Ask Thread to stop. Detached threads are not joined.

peer:stop_thread(Thread) :-
  catch(thread_signal(Thread, throw(peer_stop)), _, true).


% -----------------------------------------------------------------------------
%  Incoming terms
% -----------------------------------------------------------------------------

%! peer:on_term(+Node, +Id, +WebSocket, +Term) is det.
%
% Handle one decoded peer message.

peer:on_term(Node, _, WebSocket, hello(Remote)) :- !,
  ( peer:link(Node, Remote, _, _) ->
      true
  ; peer:attach_known(Node, Remote, WebSocket)
  ).
peer:on_term(Node, _, _, proposal(Height, Round, Block, Proposer, Signature)) :- !,
  consensus:deliver(Node, proposal(Height, Round, Block, Proposer, Signature)).
peer:on_term(Node, _, _, prevote(Height, Round, Hash, Voter, Signature)) :- !,
  consensus:deliver(Node, prevote(Height, Round, Hash, Voter, Signature)).
peer:on_term(Node, _, _, precommit(Height, Round, Hash, Voter, Signature)) :- !,
  consensus:deliver(Node, precommit(Height, Round, Hash, Voter, Signature)).
peer:on_term(Node, _, _, submit(Data)) :- !,
  consensus:deliver(Node, submit(Data)).
peer:on_term(Node, Id, _, join(Remote, PublicKey)) :- !,
  node:on_join_request(Node, Id, Remote, PublicKey).
peer:on_term(Node, Id, _, query_tip) :- !,
  peer:reply_tip(Node, Id).
peer:on_term(Node, Id, _, tip(Index, Hash)) :- !,
  peer:on_tip(Node, Id, Index, Hash).
peer:on_term(Node, Id, _, query_from(Index)) :- !,
  peer:reply_from(Node, Id, Index).
peer:on_term(Node, _, _, blocks(Blocks)) :- !,
  peer:apply_blocks(Node, Blocks).
peer:on_term(Node, _, _, committed(_Block)) :- !,
  peer:sync(Node).
peer:on_term(_, _, _, _).


%! peer:attach_known(+Node, +Remote, +WebSocket) is det.
%
% Bind an inbound socket to Remote after hello.

peer:attach_known(Node, Remote, WebSocket) :-
  retractall(peer:link(Node, Remote, _, _)),
  assertz(peer:link(Node, Remote, WebSocket, inbound)).


% -----------------------------------------------------------------------------
%  Catch-up
% -----------------------------------------------------------------------------

%! peer:sync(+Node) is det.
%
% Ask every live peer for its committed tip.

peer:sync(Node) :-
  forall(peer:link(Node, Id, _, _),
         peer:request_tip(Node, Id)).


%! peer:request_tip(+Node, +Id) is det.
%
% Ask Id for its committed tip.

peer:request_tip(Node, Id) :-
  peer:send(Node, Id, query_tip).


%! peer:reply_tip(+Node, +Id) is det.
%
% Answer a tip query from the local chain.

peer:reply_tip(Node, Id) :-
  ( chain:tip(Node, Block) ->
      block:index(Block, Index),
      block:hash_of(Block, Hash),
      peer:send(Node, Id, tip(Index, Hash))
  ; peer:send(Node, Id, tip(-1, none))
  ).


%! peer:on_tip(+Node, +Id, +Index, +Hash) is det.
%
% Fetch a suffix when the peer tip is ahead of the local tip.

peer:on_tip(Node, Id, Index, _) :-
  chain:tip_index(Node, Local),
  ( Index > Local ->
      peer:send(Node, Id, query_from(Local))
  ; true
  ).


%! peer:reply_from(+Node, +Id, +Index) is det.
%
% Send certified blocks after Index.

peer:reply_from(Node, Id, Index) :-
  chain:from(Node, Index, Blocks),
  peer:send(Node, Id, blocks(Blocks)).


%! peer:apply_blocks(+Node, +Blocks) is det.
%
% Install or extend the local chain with a certified suffix.

peer:apply_blocks(_, []) :- !.
peer:apply_blocks(Node, Blocks) :-
  ( chain:empty(Node) ->
      ( chain:install_blocks(Node, Blocks) ->
          node:mark_caught_up(Node)
      ; true
      )
  ; Blocks = [First|_],
    block:index(First, Index),
    chain:tip_index(Node, Local),
    ( Index =:= Local + 1 ->
        ( chain:append_suffix(Node, Blocks) ->
            node:mark_caught_up(Node)
        ; true
        )
    ; Index =:= 0,
      chain:tip_index(Node, Local),
      length(Blocks, Len),
      RemoteTip is Len - 1,
      ( RemoteTip > Local,
        chain:install_blocks(Node, Blocks) ->
          node:mark_caught_up(Node)
      ; true
      )
    )
  ).


%! peer:set_partition(+Node, +Flag) is det.
%
% Test hook. When Flag is true, Node neither sends nor accepts catch-up
% traffic and drops live sockets.

peer:set_partition(Node, true) :- !,
  retractall(peer:partition(Node)),
  assertz(peer:partition(Node)),
  forall(peer:link(Node, _, Ws, Reader),
         peer:close_link(Ws, Reader)),
  retractall(peer:link(Node, _, _, _)).
peer:set_partition(Node, false) :-
  retractall(peer:partition(Node)),
  peer:reconnect_all(Node),
  peer:sync(Node).


%! peer:links(+Node, -Ids) is det.
%
% Ids of peers with a live socket.

peer:links(Node, Ids) :-
  findall(Id, peer:link(Node, Id, _, _), Ids0),
  sort(Ids0, Ids).
