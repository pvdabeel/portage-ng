/*
 Author: Pieter Van den Abeele
 E-mail: pvdabeel@mac.com
 Copyright (c) 2005-2026, Pieter Van den Abeele

 Distributed under the terms of the LICENSE file in the root directory of this
 project.
*/

/** <module> DISCOVER
Mesh discovery for the Prolog ledger.

Advertise and browse reuse portage-ng bonjour.pl with the service name
_prolog-ledger._tcp. This module only applies mesh policy: skip the local
id, remember addresses, and treat unknown ids as join candidates.
*/

:- module(discover, []).

:- use_module(library(lists)).

% =============================================================================
%  DISCOVER declarations
% =============================================================================

:- dynamic discover:active/1.
:- dynamic discover:loaded/0.


%! discover:service(-Service) is det.
%
% Bonjour service type of the ledger mesh.

discover:service('_prolog-ledger._tcp.').


% -----------------------------------------------------------------------------
%  Load the portage-ng Bonjour stack
% -----------------------------------------------------------------------------

%! discover:ensure_stack is det.
%
% Load bonjour.pl and the modules it needs when they are not already
% present. The ledger stays independent of loader.pl.

discover:ensure_stack :-
  ( discover:loaded ->
      true
  ; discover:root(Root),
    assertz(file_search_path(portage, Root)),
    discover:load_stack(Root),
    assertz(discover:loaded)
  ).


%! discover:root(-Root) is det.
%
% Repository root, parent of the Ledger directory.

discover:root(Root) :-
  source_file(discover:ensure_stack, File),
  file_directory_name(File, LedgerDir),
  file_directory_name(LedgerDir, Root).


%! discover:load_stack(+Root) is det.
%
% Load config, console, message, reader, subprocess, and bonjour.

discover:load_stack(Root) :-
  discover:load_if_missing(config:name(_), Root, 'Source/config.pl'),
  discover:load_if_missing(console:output_tty, Root, 'Source/Application/Output/console.pl'),
  discover:load_if_missing(message:warning(_), Root, 'Source/Application/Output/message.pl'),
  discover:load_if_missing(reader:invoke(_, _), Root, 'Source/Pipeline/reader.pl'),
  discover:load_if_missing(subprocess:dns_sd(_, _, _), Root, 'Source/Application/System/subprocess.pl'),
  discover:load_if_missing(bonjour:advertise(_, _, _), Root, 'Source/Application/System/bonjour.pl').


%! discover:load_if_missing(:Goal, +Root, +Relative) is det.
%
% Load Relative from Root unless Goal is already defined.

discover:load_if_missing(_, Root, Relative) :-
  directory_file_path(Root, Relative, File),
  load_files(File, [if(not_loaded)]).


% -----------------------------------------------------------------------------
%  Advertise and browse
% -----------------------------------------------------------------------------

%! discover:start(+Node, +Port) is det.
%
% Advertise Node on Port. Missing dns-sd is ignored.

discover:start(Node, Port) :-
  discover:ensure_stack,
  discover:service(Service),
  ( catch(bonjour:advertise(Service, Node, Port), _, fail) ->
      retractall(discover:active(Node)),
      assertz(discover:active(Node))
  ; true
  ).


%! discover:stop(+Node) is det.
%
% Drop the Bonjour registration of Node.

discover:stop(Node) :-
  ( discover:active(Node),
    discover:loaded ->
      discover:service(Service),
      catch(bonjour:unadvertise(Service, Node), _, true)
  ; true
  ),
  retractall(discover:active(Node)).


%! discover:browse(-Peers) is det.
%
% Peers is a list of Id-Port pairs currently advertised on the LAN.
% An empty list is returned when discovery is unavailable.

discover:browse(Peers) :-
  discover:ensure_stack,
  discover:service(Service),
  ( catch(bonjour:discover(Service, Hosts), _, fail) ->
      discover:hosts_to_peers(Hosts, Peers)
  ; Peers = []
  ).


%! discover:hosts_to_peers(+Hosts, -Peers) is det.
%
% Convert bonjour [Id, Port] pairs to Id-Port.

discover:hosts_to_peers([], []).
discover:hosts_to_peers([[Id, Port]|Rest], [Id-Port|Peers]) :- !,
  discover:hosts_to_peers(Rest, Peers).
discover:hosts_to_peers([_|Rest], Peers) :-
  discover:hosts_to_peers(Rest, Peers).


%! discover:refresh(+Node) is det.
%
% Browse the mesh and add every remote advertisement as a peer target.

discover:refresh(Node) :-
  discover:browse(Peers),
  forall(member(Id-Port, Peers),
         discover:consider(Node, Id, Port)).


%! discover:consider(+Node, +Id0, +Port) is det.
%
% Add a discovered peer unless it is Node itself.

discover:consider(Node, Id0, Port) :-
  discover:as_atom(Id0, Id),
  ( Id == Node ->
      true
  ; peer:add_target(Node, Id, Id, Port)
  ).


%! discover:as_atom(+In, -Atom) is det.
%
% Coerce a Bonjour instance name to an atom.

discover:as_atom(In, Atom) :-
  ( atom(In) -> Atom = In
  ; string(In) -> atom_string(Atom, In)
  ; atom_string(Atom, In)
  ).
