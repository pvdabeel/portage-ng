/*
 Author: Pieter Van den Abeele
 E-mail: pvdabeel@mac.com
 Copyright (c) 2005-2026, Pieter Van den Abeele

 Distributed under the terms of the LICENSE file in the root directory of this
 project.
*/

/** <module> BLOCK
Hash-chained ledger blocks, Ed25519 signatures, and quorum certificates.

A block is the ground term block(Index, PrevHash, Timestamp, Data, Hash, Cert).
The hash covers Index-PrevHash-Timestamp-Data. Cert is empty on a proposal
and holds the precommit signatures once the block is committed.
*/

:- module(block, []).

:- use_module(library(crypto)).
:- use_module(library(lists)).

% =============================================================================
%  BLOCK declarations
% =============================================================================

% -----------------------------------------------------------------------------
%  Canonical form and hashing
% -----------------------------------------------------------------------------

%! block:canonical(+Term, -Atom) is det.
%
% Atom is the write_canonical/1 text of Term. Hashing and signing both
% use this form so two nodes agree on the bytes of a record.

block:canonical(Term, Atom) :-
  with_output_to(atom(Atom), write_canonical(Term)).


%! block:hash(+Index, +PrevHash, +Timestamp, +Data, -Hash) is det.
%
% Hash is the SHA-256 hex digest of the canonical block body.

block:hash(Index, PrevHash, Timestamp, Data, Hash) :-
  block:canonical(Index-PrevHash-Timestamp-Data, Atom),
  crypto_data_hash(Atom, Hash, [algorithm(sha256), encoding(utf8)]).


%! block:hash_block(+Block, -Hash) is det.
%
% Recompute the body hash of Block.

block:hash_block(block(Index, PrevHash, Timestamp, Data, _, _), Hash) :-
  block:hash(Index, PrevHash, Timestamp, Data, Hash).


% -----------------------------------------------------------------------------
%  Keys and signatures
% -----------------------------------------------------------------------------

%! block:new_keypair(-KeyPair, -PublicKey) is det.
%
% Create an Ed25519 key pair and its public key. Both are hex atoms.

block:new_keypair(KeyPair, PublicKey) :-
  ed25519_new_keypair(KeyPair),
  ed25519_keypair_public_key(KeyPair, PublicKey).


%! block:sign(+KeyPair, +Term, -Signature) is det.
%
% Sign the canonical form of Term.

block:sign(KeyPair, Term, Signature) :-
  block:canonical(Term, Atom),
  ed25519_sign(KeyPair, Atom, Signature, [encoding(utf8)]).


%! block:verify(+PublicKey, +Term, +Signature) is semidet.
%
% True when Signature is a valid signature of Term under PublicKey.

block:verify(PublicKey, Term, Signature) :-
  block:canonical(Term, Atom),
  ed25519_verify(PublicKey, Atom, Signature, [encoding(utf8)]).


% -----------------------------------------------------------------------------
%  Block construction
% -----------------------------------------------------------------------------

%! block:genesis(+Id, +PublicKey, -Block) is det.
%
% Genesis block for a mesh bootstrapped by Id. The previous hash is '0'
% and the certificate is empty.

block:genesis(Id, PublicKey, Block) :-
  Data = genesis(Id, PublicKey),
  block:hash(0, '0', 0, Data, Hash),
  Block = block(0, '0', 0, Data, Hash, cert(0, [])).


%! block:propose(+Index, +PrevHash, +Data, -Block) is det.
%
% Build an uncertified proposal that extends PrevHash at Index.

block:propose(Index, PrevHash, Data, Block) :-
  get_time(Now),
  Timestamp is floor(Now),
  block:hash(Index, PrevHash, Timestamp, Data, Hash),
  Block = block(Index, PrevHash, Timestamp, Data, Hash, cert(none, [])).


%! block:with_cert(+Block, +Cert, -Committed) is det.
%
% Attach Cert to Block, producing the committed form.

block:with_cert(block(Index, Prev, Time, Data, Hash, _), Cert,
                block(Index, Prev, Time, Data, Hash, Cert)).


%! block:data(+Block, -Data) is det.
%
% Data record stored in Block.

block:data(block(_, _, _, Data, _, _), Data).


%! block:index(+Block, -Index) is det.
%
% Height of Block.

block:index(block(Index, _, _, _, _, _), Index).


%! block:hash_of(+Block, -Hash) is det.
%
% Stored hash of Block.

block:hash_of(block(_, _, _, _, Hash, _), Hash).


%! block:cert_of(+Block, -Cert) is det.
%
% Certificate of Block.

block:cert_of(block(_, _, _, _, _, Cert), Cert).


% -----------------------------------------------------------------------------
%  Validation
% -----------------------------------------------------------------------------

%! block:well_formed(+Block) is semidet.
%
% True when Block has the expected shape and its stored hash matches
% the body.

block:well_formed(block(Index, PrevHash, Timestamp, Data, Hash, Cert)) :-
  integer(Index),
  Index >= 0,
  atomic(PrevHash),
  integer(Timestamp),
  ground(Data),
  atomic(Hash),
  catch(block:hash(Index, PrevHash, Timestamp, Data, Hash), _, fail),
  block:well_formed_cert(Cert).

block:well_formed_cert(cert(Round, Sigs)) :-
  ( Round == none -> true ; integer(Round), Round >= 0 ),
  is_list(Sigs),
  forall(member(Id-Signature, Sigs),
         ( ground(Id), atomic(Signature) )).


%! block:extends(+Block, +Previous) is semidet.
%
% True when Block is the next well-formed block after Previous.

block:extends(Block, Previous) :-
  block:well_formed(Block),
  block:well_formed(Previous),
  Block = block(Index, PrevHash, _, _, _, _),
  Previous = block(PrevIndex, _, _, _, PrevStored, _),
  Index =:= PrevIndex + 1,
  PrevHash == PrevStored.


%! block:member_key(+Members, +Id, -PublicKey) is semidet.
%
% PublicKey of Id in the membership list Members of Id-PublicKey pairs.

block:member_key(Members, Id, PublicKey) :-
  memberchk(Id-PublicKey, Members).


%! block:quorum(+MemberCount, -Needed) is det.
%
% Number of votes required for MemberCount members. F is (N-1)//3 and
% the quorum is N-F, so N=1 needs 1, N=2 needs 2, N=3 needs 3, N=4 needs 3.

block:quorum(MemberCount, Needed) :-
  MemberCount >= 1,
  F is (MemberCount - 1) // 3,
  Needed is MemberCount - F.


%! block:valid_cert(+Cert, +Hash, +Members) is semidet.
%
% True when Cert holds at least a quorum of distinct valid precommit
% signatures over Hash from Members.

block:valid_cert(cert(Round, Sigs), Hash, Members) :-
  integer(Round),
  Round >= 0,
  is_list(Sigs),
  length(Members, N),
  block:quorum(N, Needed),
  block:unique_signers(Sigs, Members, Hash, 0, Count),
  Count >= Needed.


%! block:unique_signers(+Sigs, +Members, +Hash, +Acc, -Count) is semidet.
%
% Count distinct valid signers in Sigs. Duplicate ids fail.

block:unique_signers([], _, _, Count, Count).
block:unique_signers([Id-Signature|Rest], Members, Hash, Acc, Count) :-
  \+ memberchk(Id-_, Rest),
  block:member_key(Members, Id, PublicKey),
  block:verify(PublicKey, precommit(Hash), Signature),
  Acc1 is Acc + 1,
  block:unique_signers(Rest, Members, Hash, Acc1, Count).


%! block:valid_commit(+Block, +Previous, +Members) is semidet.
%
% True when Block extends Previous and carries a valid quorum certificate
% for the membership that was current when it was proposed.

block:valid_commit(Block, Previous, Members) :-
  block:extends(Block, Previous),
  block:hash_of(Block, Hash),
  block:cert_of(Block, Cert),
  block:valid_cert(Cert, Hash, Members).
