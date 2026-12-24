# Prolog distributed ledger — design

This library keeps a private, hash-chained sequence of Prolog records and
replicates it across a mesh of SWI-Prolog processes. It answers the need for
a distributed sequence of records among peers that may crash, go offline, or
lie, without becoming a public cryptocurrency chain.

## Purpose

A ledger here is an append-only list of ground terms. Every committed block
names the hash of the previous block, so a node can detect a rewritten
history. Agreement on the next block is a Byzantine quorum among the
*current* membership. The mesh starts as one node and grows when a join
record is committed.

Public membership and proof-of-work are out of scope. Open membership would
need Sybil resistance. This design instead treats membership as ledger
state: a node may ask to join, and the current quorum must commit that join.

## Architecture

| Module | Role |
|--------|------|
| `ledger` | Public API |
| `block` | Hashing, Ed25519 signatures, certificates, validation |
| `chain` | Committed blocks, membership view, journal |
| `consensus` | Propose / prevote / precommit rounds |
| `peer` | WebSocket transport, reconnect, catch-up |
| `discover` | Mesh policy on top of portage-ng `bonjour.pl` |
| `node` | Lifecycle, bootstrap, join, optional HTTP control |

Each process may run several named nodes for tests. The public predicates
operate on the node selected by the last `ledger_start/1`.

## Blocks and certificates

A committed block is:

```prolog
block(Index, PrevHash, Timestamp, Data, Hash, Cert)
```

`Hash` is SHA-256 of the canonical body `Index-PrevHash-Timestamp-Data`.
`Cert` is `cert(Round, Signatures)` holding precommit signatures over that
hash. Genesis is index 0, previous hash `'0'`, data `genesis(Id, PubKey)`,
and an empty certificate.

Catch-up accepts a block only when the hash recomputes, the block extends
the previous hash, and the certificate verifies against the membership that
was current at that height. A single lying peer cannot feed a fake suffix.

## Membership and quorum

Membership is derived from the chain: genesis names the bootstrap node, and
each `join(Id, PubKey)` adds a member. Quorum uses `F = (N-1)//3` and needs
`N-F` votes:

| N | F | Votes needed | Meaning |
|---|---|--------------|---------|
| 1 | 0 | 1 | Bootstrap node commits alone |
| 2 | 0 | 2 | Both members must agree |
| 3 | 0 | 3 | All members must agree |
| 4 | 1 | 3 | One member may lie or fail |

Byzantine tolerance with `F >= 1` begins at four members. Sizes 2 and 3 stay
safe by requiring every current member.

A minority of the current membership cannot commit. Those nodes still
participate: they reconnect, serve certified blocks, and catch up. They do
not write a local-only block that would later have to be rolled back.

## Consensus

Rounds follow the Tendermint shape. The proposer for height `H` round `R` is
member `(H+R) mod N` in the membership sorted by id.

1. The proposer broadcasts a signed proposal that extends the tip.
2. Members prevote the proposal hash, unless they are locked on another hash.
3. After `N-F` prevotes, members lock and precommit.
4. After `N-F` precommits, the block commits with those signatures as `Cert`.
5. On timeout the round increments and a new proposer tries.

Votes and proposals are Ed25519-signed. A replica cannot forge another
replica's vote. Newly accepted votes are gossiped again so a star-shaped
peer list still reaches every member.

`ledger_append/2` forwards the record to the current proposer and returns
when that record appears in a committed block, or fails on timeout.

## Bootstrap, join, and growth

A node with an empty journal and no reachable mesh writes genesis naming
itself. A node that finds an existing mesh downloads the certified chain as
an observer. If `join(open)` (the default), it then requests
`join(Id, PubKey)`. The current quorum commits that record; from the next
height the new node votes.

A returning member does not join again. Its id is already on the chain; it
only catches up.

Two nodes that both start with empty journals and never see each other form
two ledgers. Startup therefore waits `join_wait` for discovery before
deciding it is alone.

## Offline catch-up

Every commit writes the chain, and the journal directory also stores the
key pair and last-seen peers. On restart the node reloads that journal,
reconnects, and asks peers for their certified tip. If a peer is ahead, the
node fetches the missing suffix and accepts it only after certificate
checks.

A maintain thread reconnects missing peers and repeats the tip query, so a
process that stayed up during a partition catches up when the network
returns. The same path covers a process that was stopped and started again
from the same directory.

## Bonjour

Discovery reuses `Source/Application/System/bonjour.pl`. The ledger calls
`bonjour:advertise/3` and `bonjour:discover/2` with service
`_prolog-ledger._tcp.` and the node id as the instance name. It does not
call `advertise/0` or `discover/1`, which publish the portage-ng service.

`discover.pl` only applies mesh policy: skip the local id, remember
addresses, connect, catch up, and treat unknown ids as join candidates.
Voting still requires a committed join. `bonjour:unadvertise/3` drops the
registration on stop.

If `dns-sd` is missing, the node starts with the configured peer list only.

## Journal layout

Under `dir`:

- `node.key` — Ed25519 key pair
- `chain.pl` — committed blocks as canonical terms
- `peers.pl` — last-seen `Id-Host-Port` triples

## HTTP control

When `http_port(Port)` is given, the node serves:

- `GET /ledger_http_<id>/blocks`
- `GET /ledger_http_<id>/members`
- `GET /ledger_http_<id>/peers`
- `POST /ledger_http_<id>/append` with a canonical term body
- `POST /ledger_http_<id>/join`

## Limits

- Members are not removed; the mesh only grows.
- LAN discovery is unauthenticated. Join still requires a quorum commit.
- There is no public chain and no proof-of-work.
- The library is not loaded by any portage-ng proving mode.
