# Prolog distributed ledger

Private mesh ledger for SWI-Prolog. One node can bootstrap a chain; further
nodes join, catch up, and vote. Design notes are in [DESIGN.md](DESIGN.md).

## Load

From the repository root:

```prolog
:- use_module('Ledger/ledger').
```

## Start a mesh

Bootstrap node:

```prolog
ledger:ledger_start([ id(a),
                      port(18201),
                      dir('/tmp/ledger-a'),
                      bonjour(false)
                    ]).
ledger:ledger_append(hello, Block).
```

Second node, pointed at the first:

```prolog
ledger:ledger_start([ id(b),
                      port(18202),
                      dir('/tmp/ledger-b'),
                      peers([peer(a, localhost, 18201)]),
                      bonjour(false)
                    ]).
```

With Bonjour enabled (the default), nodes advertise `_prolog-ledger._tcp.`
through portage-ng `bonjour.pl` and join without a peer list.

## Tests

```sh
make test-ledger
```

The suite does not load the Gentoo tree and is not part of `make test`.
