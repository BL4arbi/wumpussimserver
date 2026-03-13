#!/usr/bin/env swipl

%% Agent chasseur Wumpus World - INF4067 HW1
%% CLP(FD) + reif, REST stateless, port 8081

:- use_module(library(main)).
:- use_module(library(settings)).
:- use_module(library(http/http_server)).
:- use_module(library(http/http_json)).
:- use_module(library(http/http_cors)).
:- use_module(library(lists)).
:- use_module(library(pairs)).
:- use_module(library(clpfd)).
:- use_module(library(dif)).
:- use_module(reif).

:- set_setting(http:cors, [*]).
:- cors_enable.
:- initialization(run, main).

%% KB : dict contenant les croyances de l'agent
%% Passe dans le JSON via hunter_kb (pas d'assert/retract)
initial_kb(kb{
    init:false, gmax:4, walls:[], vis:[], no_pit:[], no_wu:[],
    hbr:[], hst:[], nbr:[], nst:[], kwu:none,
    wdead:false, gold:false, arrow:false, pref:find_gold
}).

%% ---------- Serveur HTTP ----------

run :- http_server(http_dispatch, [port(8081)]), thread_get_message(_).
:- http_handler(root(action), handle_action, []).

%% Preflight CORS
handle_action(Req) :- option(method(options), Req), !,
    cors_enable(Req, [methods([put])]), format('Content-type: text/plain\r\n\r\n').

%% PUT /action : pipeline principal avec fallback
handle_action(Req) :- cors_enable,
    catch(( http_read_json_dict(Req, S, [value_string_as(atom), tag('')]),
            do_turn(S) ),
        Err, (term_to_atom(Err,E), reply_json_dict(_{action:move,dbg:E}))).

do_turn(S) :-
    catch(go(S), Err, (term_to_atom(Err,E),
        reply_json_dict(_{action:move,hunterState:S,dbg:E}))), !.
do_turn(S) :- reply_json_dict(_{action:move,hunterState:S,dbg:fail}).

%% Pipeline : extract -> init -> update beliefs -> prefs -> pick action -> reponse
go(S) :-
    ex_pos(S,X,Y), ex_dir(S,Dir), ex_perc(S,Perc), ex_et(S,Et),
    kb_load(S,KB0),
    do_init(Et,X,Y,KB0,KB1),
    do_update(X,Y,Perc,KB1,KB2),
    do_prefs(KB2,KB3),
    pick(X,Y,Dir,Perc,Et,KB3,KB4,Act),
    pred_pos(X,Y,Dir,Act,KB4,NX,NY,ND),
    build(S,NX,NY,ND,Act,KB4,Resp),
    term_to_atom(d(X,Y,Dir,Perc,Act),DA),
    put_dict(dbg,Resp,DA,R), reply_json_dict(R).

%% ---------- Extraction JSON ----------
%% Selection de clauses avec cut (get_dict non reifiable)

to_int(X,X) :- integer(X), !.
to_int(X,I) :- number(X), !, I #= truncate(X).
to_int(_,0).

%% Position depuis beliefs.certain_fluents.fat_hunter.c
ex_pos(S,X,Y) :- is_dict(S), get_dict(beliefs,S,B), is_dict(B),
    get_dict(certain_fluents,B,F), is_dict(F), get_dict(fat_hunter,F,H),
    is_dict(H), get_dict(c,H,C), get_dict(x,C,X0), get_dict(y,C,Y0), !,
    to_int(X0,X), to_int(Y0,Y).
ex_pos(_,1,1).

%% Direction depuis beliefs.certain_fluents.dir[0].d
ex_dir(S,D) :- is_dict(S), get_dict(beliefs,S,B), is_dict(B),
    get_dict(certain_fluents,B,F), is_dict(F), get_dict(dir,F,[DI|_]),
    is_dict(DI), get_dict(d,DI,D), !.
ex_dir(_,north).

ex_perc(S,P) :- is_dict(S), get_dict(percepts,S,P), is_list(P), !.
ex_perc(_,[]).

ex_et(S,E) :- is_dict(S), get_dict(beliefs,S,B), is_dict(B),
    get_dict(certain_eternals,B,E), !.
ex_et(_,none).

%% ---------- Serialisation KB (round-trip REST) ----------

kb_load(S,KB) :- is_dict(S), get_dict(hunter_kb,S,D), is_dict(D), !, decode_kb(D,KB).
kb_load(_,KB) :- initial_kb(KB).

%% Encodage : listes [X,Y] -> {x:X,y:Y}
encode_kb(KB,E) :-
    get_dict(init,KB,I), get_dict(gmax,KB,G), get_dict(wdead,KB,WD),
    get_dict(gold,KB,Go), get_dict(arrow,KB,Ar), get_dict(pref,KB,Pr),
    get_dict(kwu,KB,KW), enc_kw(KW,EKW),
    maplist(enc_f(KB),[walls,vis,no_pit,no_wu,hbr,hst,nbr,nst],ELs),
    ELs = [EW,EV,ENP,ENW,EHB,EHS,ENB,ENS],
    E = _{init:I,gmax:G,walls:EW,vis:EV,no_pit:ENP,no_wu:ENW,
        hbr:EHB,hst:EHS,nbr:ENB,nst:ENS,kwu:EKW,wdead:WD,
        gold:Go,arrow:Ar,pref:Pr}.
enc_f(KB,Key,EL) :- get_dict(Key,KB,L), enc_cls(L,EL).
enc_cls([],[]).
enc_cls([[X,Y]|R],[_{x:X,y:Y}|ER]) :- enc_cls(R,ER).
enc_kw(none,none).
enc_kw([X,Y],_{x:X,y:Y}).

%% Decodage : {x:X,y:Y} -> [X,Y]
decode_kb(D,KB) :-
    dor(init,D,false,I), dor(gmax,D,4,G0), to_int(G0,G),
    dor(wdead,D,false,WD), dor(gold,D,false,Go), dor(arrow,D,false,Ar),
    dor(pref,D,find_gold,Pr), dor(kwu,D,none,RKW), dec_kw(RKW,KW),
    maplist(dec_f(D),[walls,vis,no_pit,no_wu,hbr,hst,nbr,nst],DLs),
    DLs = [W,V,NP,NW,HB,HS,NB,NS],
    KB = kb{init:I,gmax:G,walls:W,vis:V,no_pit:NP,no_wu:NW,
            hbr:HB,hst:HS,nbr:NB,nst:NS,kwu:KW,wdead:WD,
            gold:Go,arrow:Ar,pref:Pr}.
dec_f(D,Key,L) :- dor(Key,D,[],R), dec_cls(R,L).
dor(K,D,_,V) :- is_dict(D), get_dict(K,D,V), !.
dor(_,_,Def,Def).
dec_cls([],[]).
dec_cls([D|R],[[X,Y]|DR]) :- is_dict(D), get_dict(x,D,X0), get_dict(y,D,Y0), !,
    to_int(X0,X), to_int(Y0,Y), dec_cls(R,DR).
dec_cls([_|R],DR) :- dec_cls(R,DR).
dec_kw(none,none) :- !.
dec_kw(D,[X,Y]) :- is_dict(D), get_dict(x,D,X0), get_dict(y,D,Y0),
    to_int(X0,X), to_int(Y0,Y).

%% ---------- Operations KB ----------
%% kbm: test membre, kba: ajout (if_/3+memberd_t), kbd: retrait (tfilter+dif)

kbm(K,KB,X,Y) :- get_dict(K,KB,L), member([X,Y],L).
kba(K,X,Y,In,Out) :- get_dict(K,In,L),
    if_(memberd_t([X,Y],L), Out=In, put_dict(K,In,[[X,Y]|L],Out)).
kbd(K,X,Y,In,Out) :- get_dict(K,In,L),
    tfilter(reif:dif([X,Y]),L,Cl), put_dict(K,In,Cl,Out).

%% ---------- Initialisation (tour 1) ----------
%% Charge gmax et murs depuis les eternals, marque (1,1) safe

do_init(_,_,_,KB,KB) :- get_dict(init,KB,true), !.
do_init(Et,X,Y,KB0,KB) :-
    put_dict(init,KB0,true,K1), init_gmax(Et,K1,K2), init_walls(Et,K2,K3),
    kba(vis,X,Y,K3,K4), kba(no_pit,X,Y,K4,K5), kba(no_wu,X,Y,K5,KB).

init_gmax(Et,In,Out) :- dif(Et,none), is_dict(Et), get_dict(cells,Et,Cs), !,
    findall(V,(member(C,Cs),get_dict(x,C,V0),to_int(V0,V)),Xs),
    findall(V,(member(C,Cs),get_dict(y,C,V0),to_int(V0,V)),Ys),
    max_list(Xs,MX), max_list(Ys,MY),
    (MX #>= MY, !, GM=MX ; GM=MY), put_dict(gmax,In,GM,Out).
init_gmax(_,In,Out) :- put_dict(gmax,In,4,Out).

init_walls(Et,In,Out) :- dif(Et,none), is_dict(Et), get_dict(eat_walls,Et,WL), !,
    foldl(add_w,WL,In,Out).
init_walls(_,In,In).
add_w(W,In,Out) :- is_dict(W), get_dict(c,W,C), get_dict(x,C,X0), get_dict(y,C,Y0), !,
    to_int(X0,X), to_int(Y0,Y), kba(walls,X,Y,In,Out).
add_w(_,In,In).

%% ---------- Mise a jour des croyances ----------
%% Visite la case, enregistre breeze/stench, propage la securite

do_update(X,Y,Perc,KB0,KB) :-
    kba(vis,X,Y,KB0,K1), kba(no_pit,X,Y,K1,K2), kba(no_wu,X,Y,K2,K3),
    upd_br(X,Y,Perc,K3,K4), upd_st(X,Y,Perc,K4,K5),
    upd_scream(Perc,K5,K6), mark_safe(X,Y,Perc,K6,K7),
    try_deduce(K7,KB).

%% Breeze/stench : if_/3 + memberd_t
upd_br(X,Y,P,In,Out) :- if_(memberd_t(breeze,P),
    kba(hbr,X,Y,In,Out), kba(nbr,X,Y,In,Out)).
upd_st(X,Y,P,In,Out) :- if_(memberd_t(stench,P),
    kba(hst,X,Y,In,Out), kba(nst,X,Y,In,Out)).
upd_scream(P,In,Out) :- if_(memberd_t(scream,P),
    put_dict(wdead,In,true,Out), Out=In).

%% Pas de breeze/stench => voisins safe
mark_safe(X,Y,Perc,In,Out) :- \+ member(breeze,Perc), \+ member(stench,Perc), !,
    adj(X,Y,In,Ns), foldl(mark_both,Ns,In,Out).
mark_safe(X,Y,Perc,In,Out) :- \+ member(breeze,Perc), !,
    adj(X,Y,In,Ns), foldl(mark_np,Ns,In,Out).
mark_safe(X,Y,Perc,In,Out) :- \+ member(stench,Perc), !,
    adj(X,Y,In,Ns), foldl(mark_nw,Ns,In,Out).
mark_safe(_,_,_,KB,KB).
mark_both([X,Y],In,Out) :- kba(no_pit,X,Y,In,T), kba(no_wu,X,Y,T,Out).
mark_np([X,Y],In,Out) :- kba(no_pit,X,Y,In,Out).
mark_nw([X,Y],In,Out) :- kba(no_wu,X,Y,In,Out).

%% ---------- Deduction wumpus ----------
%% Intersection des candidats autour des cases stench

try_deduce(KB,KB) :- get_dict(kwu,KB,K), dif(K,none), !.
try_deduce(KB,KB) :- get_dict(wdead,KB,true), !.
try_deduce(KB0,KB) :- get_dict(hst,KB0,[]), !, KB=KB0.
try_deduce(KB0,KB) :- get_dict(hst,KB0,SC),
    cands(SC,KB0,Sets), isect_all(Sets,Com),
    ( Com = [[WX,WY]], !, put_dict(kwu,KB0,[WX,WY],KB) ; KB=KB0 ).
cands([],_,[]).
cands([[X,Y]|R],KB,Res) :- adj(X,Y,KB,Ns),
    findall([NX,NY],(member([NX,NY],Ns),\+ kbm(walls,KB,NX,NY),\+ kbm(no_wu,KB,NX,NY)),Cs),
    cands(R,KB,More), ( Cs=[], !, Res=More ; Res=[Cs|More] ).
isect_all([],[]).
isect_all([F|R],Com) :- foldl(isect,R,F,Com).
isect(L,Acc,Res) :- findall(X,(member(X,Acc),member(X,L)),Res).

%% ---------- Preferences ----------
%% find_gold -> return_exit apres grab

do_prefs(In,Out) :- get_dict(gold,In,G),
    if_(G=true, put_dict(pref,In,return_exit,Out), put_dict(pref,In,find_gold,Out)).

%% ---------- Choix d'action ----------
%% Clauses = priorites. Cut = determinisme.
%% P1:grab P2:climb P3:retour A* P4:shoot P5:explore P6:frontiere P7:backtrack P8:home P9:climb

pick(_,_,_,Perc,_,KB0,KB,grab) :- member(glitter,Perc), !,
    put_dict(gold,KB0,true,KB).
pick(X,Y,_,_,Et,KB,KB,climb) :- get_dict(pref,KB,return_exit),
    get_exit(Et,EX,EY), X#=EX, Y#=EY, !.
pick(X,Y,Dir,_,_,KB,KB,Act) :- get_dict(pref,KB,return_exit), !,
    astar_step(X,Y,Dir,1,1,KB,Act).
pick(X,Y,Dir,_,_,KB0,KB,Act) :-
    get_dict(kwu,KB0,[WX,WY]), get_dict(wdead,KB0,false), get_dict(arrow,KB0,false),
    D #= abs(X-WX)+abs(Y-WY), D #= 1, !,
    need_dir(X,Y,WX,WY,Need), shoot_or_turn(Dir,Need,KB0,KB,Act).
pick(X,Y,Dir,_,_,KB,KB,Act) :- safe_unvisited_neighbor(X,Y,Dir,KB,Act), !.
pick(X,Y,Dir,_,_,KB,KB,Act) :- safe_frontier_astar(X,Y,Dir,KB,Act), !.
pick(X,Y,Dir,_,_,KB,KB,Act) :- safe_visited_neighbor(X,Y,Dir,KB,Act), !.
pick(X,Y,Dir,_,Et,KB,KB,Act) :- get_exit(Et,EX,EY),
    astar_step(X,Y,Dir,EX,EY,KB,Act), !.
pick(_,_,_,_,_,KB,KB,climb).

shoot_or_turn(D,D,KB0,KB,shoot) :- !, put_dict(arrow,KB0,true,KB).
shoot_or_turn(D,N,KB,KB,Act) :- turn_to(D,N,Act).

%% ---------- Securite ----------
%% safe = no_pit ET (wdead OU no_wu)

safe(KB,X,Y) :- kbm(no_pit,KB,X,Y), wu_safe(KB,X,Y).
wu_safe(KB,_,_) :- get_dict(wdead,KB,true), !.
wu_safe(KB,X,Y) :- kbm(no_wu,KB,X,Y).

%% ---------- Voisins ----------

%% Voisin safe non visite : on s'y dirige
safe_unvisited_neighbor(X,Y,Dir,KB,Act) :-
    adj(X,Y,KB,Ns), member([NX,NY],Ns),
    safe(KB,NX,NY), \+ kbm(vis,KB,NX,NY),
    face_then_move(X,Y,Dir,NX,NY,Act).

%% Voisin safe visite : backtrack
safe_visited_neighbor(X,Y,Dir,KB,Act) :-
    adj(X,Y,KB,Ns), member([NX,NY],Ns),
    safe(KB,NX,NY), kbm(vis,KB,NX,NY),
    face_then_move(X,Y,Dir,NX,NY,Act).

%% Move si en face, sinon tourner
face_then_move(X,Y,Dir,NX,NY,move) :- fwd(X,Y,Dir,NX,NY), !.
face_then_move(X,Y,Dir,NX,NY,Act) :- need_dir(X,Y,NX,NY,Need), turn_to(Dir,Need,Act).

%% ---------- Frontiere safe ----------
%% Cases non visitees, safe, accessibles via A*

safe_frontier_astar(X,Y,Dir,KB,Act) :-
    findall([FX,FY],(
        kbm(vis,KB,VX,VY), adj(VX,VY,KB,Ns), member([FX,FY],Ns),
        \+ kbm(vis,KB,FX,FY), \+ kbm(walls,KB,FX,FY),
        safe(KB,FX,FY)), Raw),
    sort(Raw,Targets), Targets = [_|_],
    findall(D-[TX,TY],(member([TX,TY],Targets),mdist([X,Y],[TX,TY],D)),Prs),
    sort(Prs,SPrs), pairs_values(SPrs,Sorted),
    try_targets(X,Y,Dir,KB,Sorted,Act).

try_targets(X,Y,Dir,KB,[T|_],Act) :- T=[TX,TY],
    astar_step(X,Y,Dir,TX,TY,KB,Act), !.
try_targets(X,Y,Dir,KB,[_|R],Act) :- try_targets(X,Y,Dir,KB,R,Act).

%% ---------- A* ----------
%% Chemin le plus court a travers les cases visitees

astar_step(X,Y,Dir,TX,TY,KB,Act) :-
    get_dict(vis,KB,Vis),
    mdist([X,Y],[TX,TY],H),
    astar_lp([[H,0,[X,Y],[[X,Y]]]],[TX,TY],[],Vis,Path),
    Path = [_,[NX,NY]|_], !,
    face_then_move(X,Y,Dir,NX,NY,Act).

%% Boucle A* : open list triee par f=g+h
astar_lp([],_,_,_,_) :- !, fail.
astar_lp([[_,_,G,Rev]|_],G,_,_,Path) :- !, reverse(Rev,Path).
astar_lp([[_,Gc,Cur,Rev]|Rest],Goal,Cl,Vis,Path) :-
    Cur = [CX,CY],
    findall([F,NG,Nb,[Nb|Rev]],(
        adj_pair(CX,CY,NX,NY), Nb=[NX,NY],
        (member(Nb,Vis) ; Nb==Goal),
        \+ member(Nb,Rev), \+ member(Nb,Cl),
        NG #= Gc+1, mdist(Nb,Goal,H), F #= NG+H), Succs),
    append(Rest,Succs,Comb), sort(Comb,Sorted),
    astar_lp(Sorted,Goal,[Cur|Cl],Vis,Path).

adj_pair(X,Y,NX,Y) :- NX #= X+1.
adj_pair(X,Y,NX,Y) :- NX #= X-1.
adj_pair(X,Y,X,NY) :- NY #= Y+1.
adj_pair(X,Y,X,NY) :- NY #= Y-1.

%% ---------- Geometrie CLP(FD) ----------

%% Voisins valides (hors murs, dans la grille)
adj(X,Y,KB,Ns) :- get_dict(gmax,KB,M), get_dict(walls,KB,Wl),
    findall([NX,NY],(
        (NX #= X+1,NY=Y ; NX #= X-1,NY=Y ; NX=X,NY #= Y+1 ; NX=X,NY #= Y-1),
        NX #>= 1, NY #>= 1, NX #=< M, NY #=< M,
        \+ member([NX,NY],Wl)),Ns).

%% Case devant le hunter
fwd(X,Y,north,X,NY) :- NY #= Y+1.
fwd(X,Y,south,X,NY) :- NY #= Y-1.
fwd(X,Y,east,NX,Y)  :- NX #= X+1.
fwd(X,Y,west,NX,Y)  :- NX #= X-1.

mdist([X1,Y1],[X2,Y2],D) :- D #= abs(X1-X2)+abs(Y1-Y2).

%% Direction cible
need_dir(X,_,NX,_,east)  :- NX #> X, !.
need_dir(X,_,NX,_,west)  :- NX #< X, !.
need_dir(_,Y,_,NY,north)  :- NY #> Y, !.
need_dir(_,Y,_,NY,south)  :- NY #< Y, !.
need_dir(_,_,_,_,north).

%% Rotation
turn_to(D,D,move) :- !.
turn_to(D,N,right) :- rt(D,N), !.
turn_to(D,N,left)  :- lt(D,N), !.
turn_to(_,_,right).

rt(north,east). rt(east,south). rt(south,west). rt(west,north).
lt(north,west). lt(west,south). lt(south,east). lt(east,north).

%% Sortie depuis les eternals
get_exit(E,EX,EY) :- dif(E,none), is_dict(E), get_dict(eat_exit,E,EE), is_dict(EE),
    get_dict(c,EE,C), get_dict(x,C,X0), get_dict(y,C,Y0), !,
    to_int(X0,EX), to_int(Y0,EY).
get_exit(_,1,1).

%% ---------- Reponse JSON ----------
%% Met a jour position/direction, attache hunter_kb

build(S,NX,NY,ND,Act,KB,Resp) :- encode_kb(KB,EKB), build_(S,NX,NY,ND,Act,EKB,Resp).
build_(S,NX,NY,ND,Act,EKB,Resp) :-
    is_dict(S), get_dict(beliefs,S,B), is_dict(B),
    get_dict(certain_fluents,B,Fl), is_dict(Fl),
    get_dict(fat_hunter,Fl,H), is_dict(H), !,
    upd_h(H,NX,NY,NH), put_dict(fat_hunter,Fl,NH,F1),
    upd_d(Fl,F1,ND,F2), put_dict(certain_fluents,B,F2,NB),
    put_dict(beliefs,S,NB,S1), put_dict(hunter_kb,S1,EKB,S2),
    keep_p(S,S2,NS), Resp = _{action:Act,hunterState:NS}.
build_(S,_,_,_,Act,EKB,Resp) :-
    is_dict(S), !, put_dict(hunter_kb,S,EKB,NS),
    Resp = _{action:Act,hunterState:NS}.
build_(_,_,_,_,Act,EKB,_{action:Act,hunterState:_{hunter_kb:EKB}}).

upd_h(H,NX,NY,NH) :- get_dict(h,H,_), !, put_dict(c,H,_{x:NX,y:NY},NH).
upd_h(_,NX,NY,_{c:_{x:NX,y:NY}}).
upd_d(Fl,F1,ND,F2) :- get_dict(dir,Fl,[DI|_]), is_dict(DI), get_dict(h,DI,DH), !,
    put_dict(dir,F1,[_{d:ND,h:DH}],F2).
upd_d(_,F1,ND,F2) :- put_dict(dir,F1,[_{d:ND}],F2).
keep_p(S,S1,NS) :- get_dict(percepts,S,P), !, put_dict(percepts,S1,P,NS).
keep_p(_,NS,NS).

%% Prediction position apres action
pred_pos(X,Y,Dir,move,KB,NX,NY,Dir) :-
    fwd(X,Y,Dir,FX,FY), get_dict(gmax,KB,M), get_dict(walls,KB,Wl),
    FX #>= 1, FY #>= 1, FX #=< M, FY #=< M, \+ member([FX,FY],Wl), !,
    NX=FX, NY=FY.
pred_pos(X,Y,Dir,move,_,X,Y,Dir) :- !.
pred_pos(X,Y,Dir,right,_,X,Y,ND) :- rt(Dir,ND), !.
pred_pos(X,Y,Dir,left,_,X,Y,ND)  :- lt(Dir,ND), !.
pred_pos(X,Y,Dir,_,_,X,Y,Dir).