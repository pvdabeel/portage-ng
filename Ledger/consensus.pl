/*
 Author: Pieter Van den Abeele
 E-mail: pvdabeel@mac.com
 Copyright (c) 2005-2026, Pieter Van den Abeele

 Distributed under the terms of the LICENSE file in the root directory of this
 project.
*/

/** <module> CONSENSUS
Tendermint-style Byzantine rounds for one ledger node.

A height is decided by propose, prevote, and precommit. A block commits
when N-F current members have precommitted the same hash. Membership and
the proposer set are taken from the chain tip.
*/

:- module(consensus, []).

:- use_module(library(lists)).

% =============================================================================
%  CONSENSUS declarations
% =============================================================================

:- dynamic consensus:round/3.
:- dynamic consensus:proposal/5.
:- dynamic consensus:prevote/5.
:- dynamic consensus:precommit/5.
:- dynamic consensus:locked/3.
:- dynamic consensus:pending/2.
:- dynamic consensus:queue/2.
:- dynamic consensus:thread/2.
:- dynamic consensus:timeout/2.
:- dynamic consensus:fault/2.


% -----------------------------------------------------------------------------
%  Lifecycle
% -----------------------------------------------------------------------------

%! consensus:start(+Node, +Options) is det.
%
% Reset round state for Node and start its consensus thread. Options:
%   - round_timeout(Seconds) default 1.0

consensus:start(Node, Options) :-
  consensus:stop(Node),
  consensus:reset(Node),
  ( memberchk(round_timeout(Timeout), Options) -> true ; Timeout = 1.0 ),
  assertz(consensus:timeout(Node, Timeout)),
  message_queue_create(Queue),
  assertz(consensus:queue(Node, Queue)),
  assertz(consensus:round(Node, 1, 0)),
  thread_create(consensus:loop(Node), Thread, [detached(true)]),
  assertz(consensus:thread(Node, Thread)).


%! consensus:stop(+Node) is det.
%
% Stop the consensus thread of Node and drop its round state.

consensus:stop(Node) :-
  ( consensus:queue(Node, Queue) ->
      catch(thread_send_message(Queue, stop), _, true)
  ; true
  ),
  sleep(0.05),
  ( consensus:queue(Node, Queue0) ->
      catch(message_queue_destroy(Queue0), _, true)
  ; true
  ),
  consensus:reset(Node).


%! consensus:stop_thread(+Thread) is det.
%
% Ask the consensus thread to stop. The thread is detached.

consensus:stop_thread(Thread) :-
  catch(thread_signal(Thread, throw(stop)), _, true).


%! consensus:reset(+Node) is det.
%
% Drop round state, votes, and the pending queue of Node.

consensus:reset(Node) :-
  retractall(consensus:round(Node, _, _)),
  retractall(consensus:proposal(Node, _, _, _, _)),
  retractall(consensus:prevote(Node, _, _, _, _)),
  retractall(consensus:precommit(Node, _, _, _, _)),
  retractall(consensus:locked(Node, _, _)),
  retractall(consensus:pending(Node, _)),
  retractall(consensus:queue(Node, _)),
  retractall(consensus:thread(Node, _)),
  retractall(consensus:timeout(Node, _)).


%! consensus:deliver(+Node, +Message) is det.
%
% Queue Message for the consensus thread of Node.

consensus:deliver(Node, Message) :-
  ( consensus:queue(Node, Queue) ->
      catch(thread_send_message(Queue, Message), _, true)
  ; true
  ).


%! consensus:set_fault(+Node, +Fault) is det.
%
% Test hook. Fault equivocate makes Node emit a second conflicting vote.

consensus:set_fault(Node, Fault) :-
  retractall(consensus:fault(Node, _)),
  assertz(consensus:fault(Node, Fault)).


%! consensus:clear_fault(+Node) is det.
%
% Drop the test fault hook of Node.

consensus:clear_fault(Node) :-
  retractall(consensus:fault(Node, _)).


% -----------------------------------------------------------------------------
%  Client submission
% -----------------------------------------------------------------------------

%! consensus:enqueue(+Node, +Data) is det.
%
% Queue Data to be proposed at a later height.

consensus:enqueue(Node, Data) :-
  ( consensus:pending(Node, Data) ->
      true
  ; assertz(consensus:pending(Node, Data))
  ),
  consensus:deliver(Node, poke).


%! consensus:submit(+Node, +Data, +Timeout) is semidet.
%
% Enqueue Data, or forward it to the current proposer, and wait until it
% appears in a committed block or Timeout expires.

consensus:submit(Node, Data, Timeout) :-
  ( chain:known_member(Node, Node) ->
      consensus:submit_member(Node, Data, Timeout)
  ; fail
  ).


%! consensus:submit_member(+Node, +Data, +Timeout) is semidet.
%
% Member path of submit/3.

consensus:submit_member(Node, Data, Timeout) :-
  consensus:current_proposer(Node, Proposer),
  ( Proposer == Node ->
      consensus:enqueue(Node, Data)
  ; peer:send(Node, Proposer, submit(Data))
  ),
  consensus:wait_committed(Node, Data, Timeout).


%! consensus:wait_committed(+Node, +Data, +Timeout) is semidet.
%
% Succeed when a committed block of Node carries Data.

consensus:wait_committed(Node, Data, Timeout) :-
  get_time(Now),
  Deadline is Now + Timeout,
  consensus:wait_committed_(Node, Data, Deadline).


%! consensus:wait_committed_(+Node, +Data, +Deadline) is semidet.
%
% Poll the chain until Data is committed or Deadline passes.

consensus:wait_committed_(Node, Data, Deadline) :-
  ( consensus:data_committed(Node, Data) ->
      true
  ; get_time(Now),
    Now < Deadline,
    sleep(0.05),
    consensus:wait_committed_(Node, Data, Deadline)
  ).


%! consensus:data_committed(+Node, +Data) is semidet.
%
% True when some committed block of Node stores Data.

consensus:data_committed(Node, Data) :-
  chain:blocks(Node, Blocks),
  member(Block, Blocks),
  block:data(Block, Data).


% -----------------------------------------------------------------------------
%  Consensus thread
% -----------------------------------------------------------------------------

%! consensus:loop(+Node) is det.
%
% Process consensus messages for Node until stop.

consensus:loop(Node) :-
  catch(consensus:loop_(Node), stop, true).


%! consensus:loop_(+Node) is det.
%
% One consensus wait/handle cycle, then repeat.

consensus:loop_(Node) :-
  consensus:queue(Node, Queue),
  consensus:timeout(Node, Timeout),
  consensus:maybe_propose(Node),
  ( thread_get_message(Queue, Message, [timeout(Timeout)]) ->
      ( Message == stop ->
          true
      ; consensus:handle(Node, Message),
        consensus:loop_(Node)
      )
  ; consensus:advance_round(Node),
    consensus:loop_(Node)
  ).


%! consensus:handle(+Node, +Message) is det.
%
% Handle one queued consensus message.

consensus:handle(_, poke) :- !.
consensus:handle(Node, submit(Data)) :- !,
  consensus:enqueue(Node, Data).
consensus:handle(Node, join(Id, PublicKey)) :- !,
  consensus:enqueue(Node, join(Id, PublicKey)).
consensus:handle(Node, proposal(Height, Round, Block, Proposer, Signature)) :- !,
  consensus:on_proposal(Node, Height, Round, Block, Proposer, Signature).
consensus:handle(Node, prevote(Height, Round, Hash, Voter, Signature)) :- !,
  consensus:on_prevote(Node, Height, Round, Hash, Voter, Signature).
consensus:handle(Node, precommit(Height, Round, Hash, Voter, Signature)) :- !,
  consensus:on_precommit(Node, Height, Round, Hash, Voter, Signature).
consensus:handle(_, _).


%! consensus:maybe_propose(+Node) is det.
%
% Propose when Node is the current member proposer, is caught up, and
% has pending data or a locked block.

consensus:maybe_propose(Node) :-
  ( consensus:ready_to_propose(Node, Height, Round, Block) ->
      consensus:emit_proposal(Node, Height, Round, Block)
  ; true
  ).


%! consensus:ready_to_propose(+Node, -Height, -Round, -Block) is semidet.
%
% True when Node should emit a proposal for the current round.

consensus:ready_to_propose(Node, Height, Round, Block) :-
  node:caught_up(Node),
  chain:known_member(Node, Node),
  chain:tip(Node, Tip),
  block:index(Tip, TipIndex),
  Height is TipIndex + 1,
  consensus:round(Node, Height, Round),
  consensus:current_proposer(Node, Node),
  \+ consensus:proposal(Node, Height, Round, _, _),
  consensus:proposal_block(Node, Height, Block).


%! consensus:proposal_block(+Node, +Height, -Block) is semidet.
%
% Block to propose: the locked block if any, otherwise a new block from
% the pending queue.

consensus:proposal_block(Node, _, Block) :-
  consensus:locked(Node, _, Block), !.
consensus:proposal_block(Node, Height, Block) :-
  consensus:pending(Node, Data),
  chain:tip(Node, Tip),
  block:hash_of(Tip, PrevHash),
  block:propose(Height, PrevHash, Data, Block).


%! consensus:emit_proposal(+Node, +Height, +Round, +Block) is det.
%
% Sign and broadcast a proposal, then process it locally.

consensus:emit_proposal(Node, Height, Round, Block) :-
  block:hash_of(Block, Hash),
  chain:keypair(Node, KeyPair),
  block:sign(KeyPair, proposal(Height, Round, Hash), Signature),
  Message = proposal(Height, Round, Block, Node, Signature),
  consensus:on_proposal(Node, Height, Round, Block, Node, Signature),
  peer:broadcast(Node, Message),
  consensus:maybe_equivocate_proposal(Node, Height, Round, Block).


%! consensus:maybe_equivocate_proposal(+Node, +Height, +Round, +Block) is det.
%
% Test hook: broadcast a second proposal with different data.

consensus:maybe_equivocate_proposal(Node, Height, Round, Block) :-
  ( consensus:fault(Node, equivocate) ->
      block:index(Block, Index),
      chain:tip(Node, Tip),
      block:hash_of(Tip, PrevHash),
      block:propose(Index, PrevHash, equivocate(Node), Other),
      block:hash_of(Other, Hash),
      chain:keypair(Node, KeyPair),
      block:sign(KeyPair, proposal(Height, Round, Hash), Signature),
      peer:broadcast(Node, proposal(Height, Round, Other, Node, Signature))
  ; true
  ).


% -----------------------------------------------------------------------------
%  Proposal, prevote, precommit
% -----------------------------------------------------------------------------

%! consensus:on_proposal(+Node, +Height, +Round, +Block, +Proposer, +Signature) is det.
%
% Accept a valid proposal for the current round and prevote it.

consensus:on_proposal(Node, Height, Round, Block, Proposer, Signature) :-
  ( consensus:valid_proposal(Node, Height, Round, Block, Proposer, Signature) ->
      ( consensus:proposal(Node, Height, Round, Block, Proposer) ->
          true
      ; retractall(consensus:proposal(Node, Height, Round, _, _)),
        assertz(consensus:proposal(Node, Height, Round, Block, Proposer)),
        peer:broadcast(Node, proposal(Height, Round, Block, Proposer, Signature))
      ),
      block:hash_of(Block, Hash),
      consensus:maybe_prevote(Node, Height, Round, Hash)
  ; true
  ).


%! consensus:valid_proposal(+Node, +Height, +Round, +Block, +Proposer, +Signature) is semidet.
%
% True when the proposal is for the current height and round, the
% proposer is the scheduled member, the signature verifies, and the
% block extends the local tip.

consensus:valid_proposal(Node, Height, Round, Block, Proposer, Signature) :-
  node:caught_up(Node),
  chain:known_member(Node, Node),
  consensus:round(Node, Height, Round),
  consensus:proposer_at(Node, Height, Round, Proposer),
  chain:members(Node, Members),
  block:member_key(Members, Proposer, PublicKey),
  block:well_formed(Block),
  block:index(Block, Height),
  chain:tip(Node, Tip),
  block:extends(Block, Tip),
  block:hash_of(Block, Hash),
  block:verify(PublicKey, proposal(Height, Round, Hash), Signature).


%! consensus:maybe_prevote(+Node, +Height, +Round, +Hash) is det.
%
% Prevote Hash unless Node is locked on a different hash.

consensus:maybe_prevote(Node, Height, Round, Hash) :-
  ( consensus:locked(Node, _, Locked) ->
      block:hash_of(Locked, LockedHash),
      ( LockedHash == Hash ->
          consensus:emit_prevote(Node, Height, Round, Hash)
      ; true
      )
  ; consensus:emit_prevote(Node, Height, Round, Hash)
  ).


%! consensus:emit_prevote(+Node, +Height, +Round, +Hash) is det.
%
% Record and broadcast a prevote, unless Node already prevoted this round.

consensus:emit_prevote(Node, Height, Round, Hash) :-
  ( consensus:prevote(Node, Height, Round, Node, _) ->
      true
  ; chain:keypair(Node, KeyPair),
    block:sign(KeyPair, prevote(Height, Round, Hash), Signature),
    consensus:on_prevote(Node, Height, Round, Hash, Node, Signature),
    peer:broadcast(Node, prevote(Height, Round, Hash, Node, Signature)),
    consensus:maybe_equivocate_vote(Node, prevote, Height, Round, Hash)
  ).


%! consensus:on_prevote(+Node, +Height, +Round, +Hash, +Voter, +Signature) is det.
%
% Record a valid prevote and precommit when the quorum is reached.

consensus:on_prevote(Node, Height, Round, Hash, Voter, Signature) :-
  ( consensus:valid_vote(Node, prevote, Height, Round, Hash, Voter, Signature) ->
      ( consensus:prevote(Node, Height, Round, Voter, _) ->
          true
      ; assertz(consensus:prevote(Node, Height, Round, Voter, Hash)),
        peer:broadcast(Node, prevote(Height, Round, Hash, Voter, Signature))
      ),
      consensus:maybe_precommit(Node, Height, Round, Hash)
  ; true
  ).


%! consensus:maybe_precommit(+Node, +Height, +Round, +Hash) is det.
%
% Lock and precommit Hash when a quorum of prevotes is present.

consensus:maybe_precommit(Node, Height, Round, Hash) :-
  chain:quorum(Node, Needed),
  findall(Voter, consensus:prevote(Node, Height, Round, Voter, Hash), Voters0),
  sort(Voters0, Voters),
  length(Voters, Count),
  ( Count >= Needed ->
      consensus:lock_hash(Node, Height, Round, Hash),
      consensus:emit_precommit(Node, Height, Round, Hash)
  ; true
  ).


%! consensus:lock_hash(+Node, +Height, +Round, +Hash) is det.
%
% Lock the proposal block for Hash at this height and round.

consensus:lock_hash(Node, Height, Round, Hash) :-
  ( consensus:proposal(Node, Height, Round, Block, _),
    block:hash_of(Block, Hash) ->
      retractall(consensus:locked(Node, _, _)),
      assertz(consensus:locked(Node, Round, Block))
  ; true
  ).


%! consensus:emit_precommit(+Node, +Height, +Round, +Hash) is det.
%
% Record and broadcast a precommit, unless Node already precommitted.

consensus:emit_precommit(Node, Height, Round, Hash) :-
  ( consensus:precommit(Node, Height, Round, Node, _) ->
      true
  ; chain:keypair(Node, KeyPair),
    block:sign(KeyPair, precommit(Hash), Signature),
    consensus:on_precommit(Node, Height, Round, Hash, Node, Signature),
    peer:broadcast(Node, precommit(Height, Round, Hash, Node, Signature)),
    consensus:maybe_equivocate_vote(Node, precommit, Height, Round, Hash)
  ).


%! consensus:on_precommit(+Node, +Height, +Round, +Hash, +Voter, +Signature) is det.
%
% Record a valid precommit and commit when the quorum is reached.

consensus:on_precommit(Node, Height, Round, Hash, Voter, Signature) :-
  ( consensus:valid_vote(Node, precommit, Height, Round, Hash, Voter, Signature) ->
      ( consensus:precommit(Node, Height, Round, Voter, _) ->
          true
      ; assertz(consensus:precommit(Node, Height, Round, Voter, Hash)),
        consensus:store_precommit_sig(Node, Height, Round, Voter, Signature),
        peer:broadcast(Node, precommit(Height, Round, Hash, Voter, Signature))
      ),
      consensus:maybe_commit(Node, Height, Round, Hash)
  ; true
  ).


:- dynamic consensus:precommit_sig/6.


%! consensus:store_precommit_sig(+Node, +Height, +Round, +Voter, +Signature) is det.
%
% Remember the precommit signature used to build the certificate.

consensus:store_precommit_sig(Node, Height, Round, Voter, Signature) :-
  retractall(consensus:precommit_sig(Node, Height, Round, Voter, _, _)),
  consensus:precommit(Node, Height, Round, Voter, Hash),
  assertz(consensus:precommit_sig(Node, Height, Round, Voter, Hash, Signature)).


%! consensus:maybe_commit(+Node, +Height, +Round, +Hash) is det.
%
% Commit the proposed block when a quorum of precommits is present.

consensus:maybe_commit(Node, Height, Round, Hash) :-
  chain:quorum(Node, Needed),
  findall(Voter-Signature,
          consensus:precommit_sig(Node, Height, Round, Voter, Hash, Signature),
          Sigs0),
  sort(Sigs0, Sigs),
  length(Sigs, Count),
  ( Count >= Needed,
    consensus:proposal(Node, Height, Round, Block, _),
    block:hash_of(Block, Hash) ->
      consensus:commit_block(Node, Round, Block, Sigs)
  ; true
  ).


%! consensus:commit_block(+Node, +Round, +Block, +Sigs) is det.
%
% Attach the certificate, commit Block, drop pending data, and advance.

consensus:commit_block(Node, Round, Block, Sigs) :-
  block:with_cert(Block, cert(Round, Sigs), Committed),
  ( chain:commit(Node, Committed) ->
      block:data(Committed, Data),
      retractall(consensus:pending(Node, Data)),
      consensus:clear_height(Node),
      block:index(Committed, Index),
      Next is Index + 1,
      retractall(consensus:round(Node, _, _)),
      assertz(consensus:round(Node, Next, 0)),
      peer:broadcast(Node, committed(Committed)),
      consensus:deliver(Node, poke)
  ; true
  ).


%! consensus:valid_vote(+Node, +Kind, +Height, +Round, +Hash, +Voter, +Signature) is semidet.
%
% True when Voter is a current member and Signature matches Kind.

consensus:valid_vote(Node, Kind, Height, Round, Hash, Voter, Signature) :-
  consensus:round(Node, Height, Round),
  chain:members(Node, Members),
  block:member_key(Members, Voter, PublicKey),
  consensus:vote_term(Kind, Height, Round, Hash, Term),
  block:verify(PublicKey, Term, Signature).


%! consensus:vote_term(+Kind, +Height, +Round, +Hash, -Term) is det.
%
% Signed payload for a prevote or precommit.

consensus:vote_term(prevote, Height, Round, Hash, prevote(Height, Round, Hash)).
consensus:vote_term(precommit, _, _, Hash, precommit(Hash)).


%! consensus:maybe_equivocate_vote(+Node, +Kind, +Height, +Round, +Hash) is det.
%
% Test hook: broadcast a second vote for a different hash.

consensus:maybe_equivocate_vote(Node, Kind, Height, Round, Hash) :-
  ( consensus:fault(Node, equivocate) ->
      atom_concat(Hash, '-x', Other),
      chain:keypair(Node, KeyPair),
      consensus:vote_term(Kind, Height, Round, Other, Term),
      block:sign(KeyPair, Term, Signature),
      consensus:equivocate_message(Kind, Height, Round, Other, Node, Signature, Message),
      peer:broadcast(Node, Message)
  ; true
  ).


%! consensus:equivocate_message(+Kind, +Height, +Round, +Hash, +Node, +Signature, -Message) is det.
%
% Conflicting vote message used by the equivocate test hook.

consensus:equivocate_message(prevote, Height, Round, Hash, Node, Signature,
                             prevote(Height, Round, Hash, Node, Signature)).
consensus:equivocate_message(precommit, Height, Round, Hash, Node, Signature,
                             precommit(Height, Round, Hash, Node, Signature)).


% -----------------------------------------------------------------------------
%  Round management
% -----------------------------------------------------------------------------

%! consensus:advance_round(+Node) is det.
%
% Move to the next round of the current height after a timeout.

consensus:advance_round(Node) :-
  ( consensus:round(Node, Height, Round) ->
      Next is Round + 1,
      retractall(consensus:round(Node, _, _)),
      assertz(consensus:round(Node, Height, Next)),
      consensus:maybe_propose(Node)
  ; true
  ).


%! consensus:clear_height(+Node) is det.
%
% Drop proposals, votes, and the lock after a commit.

consensus:clear_height(Node) :-
  retractall(consensus:proposal(Node, _, _, _, _)),
  retractall(consensus:prevote(Node, _, _, _, _)),
  retractall(consensus:precommit(Node, _, _, _, _)),
  retractall(consensus:precommit_sig(Node, _, _, _, _, _)),
  retractall(consensus:locked(Node, _, _)).


%! consensus:sync_height(+Node) is det.
%
% Align the local round height with the chain tip after catch-up.

consensus:sync_height(Node) :-
  chain:tip_index(Node, Index),
  Height is Index + 1,
  retractall(consensus:round(Node, _, _)),
  assertz(consensus:round(Node, Height, 0)),
  consensus:clear_height(Node),
  consensus:deliver(Node, poke).


%! consensus:current_proposer(+Node, -Proposer) is semidet.
%
% Proposer for the current height and round.

consensus:current_proposer(Node, Proposer) :-
  consensus:round(Node, Height, Round),
  consensus:proposer_at(Node, Height, Round, Proposer).


%! consensus:proposer_at(+Node, +Height, +Round, -Proposer) is semidet.
%
% Member scheduled to propose at Height and Round.

consensus:proposer_at(Node, Height, Round, Proposer) :-
  chain:members(Node, Members),
  Members = [_|_],
  length(Members, N),
  Index is (Height + Round) mod N,
  nth0(Index, Members, Proposer-_).
