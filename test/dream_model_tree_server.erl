%% Test-only PostgreSQL endpoint. Forward real traffic to the disposable
%% fixture on the same machine. Supply an unusual server reply for one
%% test and record the rewritten notice and the conversion request.
-module(dream_model_tree_server).
-export([start/3, observation/1, requested_ids/1, stop/1]).

start(Version, Schema, Reply) when Version >= 16, Version =< 19 ->
    Ip = {127,0,0,1},
    {ok, Listen} = gen_tcp:listen(0, [binary, {ip, Ip}, {active, false}, {nodelay,true}]),
    {ok, Port} = inet:port(Listen),
    State = ets:new(tree_server, [set, public]),
    true = ets:insert(State, [{lines, <<>>}, {request, <<>>}]),
    Parent = self(),
    Acceptor = spawn_link(fun await_listener/0),
    ok = gen_tcp:controlling_process(Listen, Acceptor),
    Acceptor ! {ready, Listen, 5400 + Version, Schema, Reply, State, Parent},
    {Port, {State, Acceptor}}.

await_listener() ->
    receive
        {ready, Listen, Port, Schema, Reply, State, Parent} ->
            accept(Listen, Port, Schema, Reply, State, Parent)
    end.

await_client() ->
    receive
        {serve, Client, Port, Schema, Reply, State} ->
            serve(Client, Port, Schema, Reply, State)
    end.

observation({State, _}) ->
    {ets:lookup_element(State, lines, 2), ets:lookup_element(State, request, 2)}.

requested_ids({State, _}) ->
    lists:usort([Names || {{oids, _}, Names} <- ets:tab2list(State)]).

%% Record the exact one-dimensional int arrays bound by the catalog
%% queries. Repeated queries for the same set can share a parameter.
remember({ok, <<1:32,0:32,Id:32,Count:32,1:32,Data/binary>>}, State)
        when Id == 20; Id == 23; Id == 26 ->
    Values = [N || <<Size:32,N:(Size*8)/signed>> <= Data],
    case length(Values) == Count of
        true -> ets:insert(State, {{oids, make_ref()}, lists:sort(Values)});
        false -> ok
    end;
remember(_, _) -> ok.

stop({State, Acceptor}) ->
    Monitor = monitor(process, Acceptor),
    unlink(Acceptor),
    exit(Acceptor, shutdown),
    receive
        {'DOWN', Monitor, process, Acceptor, _} -> ets:delete(State), nil
    after 5000 -> error(fixture_shutdown_timeout)
    end.

accept(Listen, Port, Schema, Reply, State, Parent) ->
    %% Two connections, one for ordinary queries and one for Describe.
    Ref = monitor(process, Parent),
    Workers = [accept_client(Listen, Port, Schema, Reply, State) || _ <- [1,2]],
    gen_tcp:close(Listen),
    receive
        {'DOWN', Ref, process, Parent, _} ->
            [exit(Pid, shutdown) || Pid <- Workers]
    end.

accept_client(Listen, Port, Schema, Reply, State) ->
    {ok, Client} = gen_tcp:accept(Listen),
    Worker = spawn_link(fun await_client/0),
    ok = gen_tcp:controlling_process(Client, Worker),
    Worker ! {serve, Client, Port, Schema, Reply, State},
    Worker.

serve(Client, Port, Schema, Reply, State) ->
    {ok, Server} = gen_tcp:connect({127,0,0,1}, Port,
        [binary, {active,false}, {nodelay,true}], 5000),
    try
        {ok, <<Size:32>>} = gen_tcp:recv(Client, 4, 5000),
        {ok, Startup} = gen_tcp:recv(Client, Size - 4, 5000),
        Body = startup(Startup, Schema),
        ok = gen_tcp:send(Server, <<(byte_size(Body)+4):32, Body/binary>>),
        ok = inet:setopts(Client, [{active,once}]),
        ok = inet:setopts(Server, [{active,once}]),
        relay(Client, Server, Reply, State, <<>>, <<>>)
    after
        gen_tcp:close(Client),
        gen_tcp:close(Server)
    end.

startup(Body, <<>>) -> Body;
startup(Body, Schema) ->
    Last = byte_size(Body)-1,
    <<Prefix:Last/binary, 0>> = Body,
    <<Prefix/binary, "search_path",0,Schema/binary,0,0>>.

relay(Client, Server, Reply, State, FromApp, FromDb) ->
    receive
        {tcp, Client, Bytes} ->
            Rest = frames(<<FromApp/binary,Bytes/binary>>, Server, app, Reply, State),
            inet:setopts(Client, [{active,once}]),
            relay(Client, Server, Reply, State, Rest, FromDb);
        {tcp, Server, Bytes} ->
            Rest = frames(<<FromDb/binary,Bytes/binary>>, Client, db, Reply, State),
            inet:setopts(Server, [{active,once}]),
            relay(Client, Server, Reply, State, FromApp, Rest);
        {tcp_closed, _} -> ok;
        {tcp_error, _, _} -> ok
    after 60000 -> ok
    end.

frames(<<Tag, Size:32, Data/binary>> = All, Dest, Direction, Reply, State)
        when Size >= 4, byte_size(Data) >= Size - 4 ->
    Bytes = Size - 4,
    <<Payload:Bytes/binary, Rest/binary>> = Data,
    Frame = binary:part(All,0,Size+1),
    Send = handle(Direction, Tag, Payload, Frame, Reply, State),
    case gen_tcp:send(Dest, Send) of
        ok -> frames(Rest, Dest, Direction, Reply, State);
        %% The driver closes the connection on an invalid server frame.
        %% Sending the trailing RowDescription on that socket can race
        %% tcp_closed when the fixture is delivering a malformed notice.
        {error, einval} when Reply == incomplete_notice, Direction == db -> <<>>;
        {error, closed} -> <<>>
    end;
frames(Rest, _, _, _, _) -> Rest.

%% The conversion request contains one bytea parameter. It is sent by
%% the client after the notice and before result-column name conversion.
handle(app, $B, Bytes, Frame, _, State) ->
    case ets:lookup(State, waiting) of
        [{waiting,true}] ->
            case binding(Bytes) of
                {ok, BytesIn} ->
                    ets:delete(State, waiting),
                    ets:insert(State,{{converting,self()},true}),
                    ets:insert(State,{request, binary:copy(BytesIn)});
                none -> ok
            end;
        [] -> remember(binding(Bytes), State)
    end,
    Frame;
%% Replace just the SQL probe field of RowDescription to simulate a
%% dropped type or an extension name in a different namespace.
handle(db, $T, <<1:16,"model_probe",0,Rel:32,Attr:16,_Type:32,Tail/binary>>,
       _, {column_type,Oid}, _) ->
    packet($T, <<1:16,"model_probe",0,Rel:32,Attr:16,Oid:32,Tail/binary>>);
handle(db, $N, Payload, Frame, Reply, State) ->
    case binary:match(Payload, <<"Mrewritten parse tree">>) of
        nomatch -> Frame;
        _ ->
            [Detail|_] = [Value || <<$D,Value/binary>> <- binary:split(Payload, <<0>>, [global])],
            ets:insert(State,[{lines,binary:copy(Detail)},{request,<<>>},{waiting,true}]),
            notice(Reply, Frame)
    end;
handle(db, $D, _, Frame, {replace_conversion, Text}, State) ->
    case ets:take(State,{converting,self()}) of
        [] -> Frame;
        [_] -> packet($D, <<1:16,(byte_size(Text)):32,Text/binary>>)
    end;
handle(db, $D, <<1:16, Length:32, _:Length/binary>>, Frame, {version, Text}, State) ->
    case ets:insert_new(State,{version,true}) of
        true -> packet($D, <<1:16,(byte_size(Text)):32,Text/binary>>);
        false -> Frame
    end;
handle(_, _, _, Frame, _, _) -> Frame.

binding(Bytes) ->
    {_,A} = split_string(Bytes),
    {_,B} = split_string(A),
    <<N:16,_:(N*2)/binary,More/binary>> = B,
    case More of
        <<1:16,Length:32,Value:Length/binary,_/binary>> -> {ok,Value};
        _ -> none
    end.

split_string(Binary) ->
    [Head,Tail] = binary:split(Binary, <<0>>),
    {Head,Tail}.

notice({replace_conversion, _}, Frame) -> Frame;
notice({column_type,_}, Frame) -> Frame;
notice(observe, Frame) -> Frame;
notice(without_notice, _) -> <<>>;
notice({replace_notice, Lines}, _) ->
    packet($N, <<"SLOG",0,"VLOG",0,"C00000",0,"Mrewritten parse tree:",0,"D", Lines/binary,0,0>>);
%% V (non-localized severity) is required. This fails before the
%% driver has a structured server error or a statement position.
notice(incomplete_notice, _) ->
    packet($N, <<"SLOG",0,"C00000",0,"Mmissing severity",0,0>>);
notice(extra_notice, Frame) ->
    [Frame,packet($N, <<"SLOG",0,"VLOG",0,"C00000",0,"Mextra detail",0,"Dunrelated",0,0>>)];
notice({version, _}, Frame) -> Frame.

packet(Tag, Payload) -> <<Tag,(byte_size(Payload)+4):32,Payload/binary>>.
