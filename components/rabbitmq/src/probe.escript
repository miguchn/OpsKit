#!/usr/bin/env escript
%% coding: utf-8
%%! +S 2:2 +A 2
-mode(compile).
-include_lib("amqp_client/include/amqp_client.hrl").

main([]) ->
    %% Never print connection parameters, auth headers, stack traces or message bodies.
    logger:set_primary_config(level, none),
    io:setopts([{encoding, unicode}]),
    put(stage, "读取验收配置及加载内置客户端"),
    try
        {ok, _} = application:ensure_all_started(inets),
        {ok, Data} = file:read_file("output/credentials"),
        Creds = maps:from_list([{K, V} || Line <- binary:split(Data, <<"\n">>, [global]),
                                         [K, V] <- [binary:split(Line, <<"=">>)]]),
        Hosts = string:tokens(os:getenv("OPS_HOSTS"), ","),
        N = length(Hosts),
        true = (N =:= 1 orelse N =:= 3) andalso length(lists:usort(Hosts)) =:= N,
        Expected = [list_to_binary("rabbit@ops" ++ integer_to_list(I)) || I <- lists:seq(1, N)],
        User = maps:get(<<"ADMIN_USER">>, Creds),
        Pass = maps:get(<<"ADMIN_PASSWORD">>, Creds),
        Auth = "Basic " ++ base64:encode_to_string(<<User/binary, ":", Pass/binary>>),
        put(stage, "管理端鉴权及集群成员检查"),
        await(fun() ->
            case api("nodes?columns=name,running", Auth) of
                Nodes when is_list(Nodes), length(Nodes) =:= N ->
                    Expected =:= lists:sort([Name || #{<<"name">> := Name,
                                                        <<"running">> := true} <- Nodes]);
                _ -> false
            end
        end, 60),
        io:format("管理端鉴权成功，指定节点 ~B/~B 在线。~n", [N, N]),
        Params = #amqp_params_network{username = maps:get(<<"APP_USER">>, Creds),
                                      password = maps:get(<<"APP_PASSWORD">>, Creds),
                                      virtual_host = maps:get(<<"VHOST">>, Creds),
                                      port = list_to_integer(os:getenv("OPS_AMQP_PORT")),
                                      connection_timeout = 10000},
        with_channels(Hosts, Params, [], fun(Channels) ->
            exercise(Channels, Params#amqp_params_network.virtual_host, Expected, Auth)
        end),
        io:format("AMQP 验收通过，已清理临时队列。~n")
    catch _:Reason ->
        Hint = case Reason of
            auth -> "管理凭据被拒绝，请核对 output/credentials";
            timeout -> "等待状态收敛超时，请核对节点与副本";
            _ -> "请检查 instance/logs/startup.log"
        end,
        io:format("OpsKit: ~ts 失败，~ts。~n", [get(stage), Hint]),
        halt(1)
    end.

api(Path, Auth) ->
    URL = "http://127.0.0.1:" ++ os:getenv("OPS_MGMT_PORT") ++ "/api/" ++ Path,
    %% OTP 27 otherwise tries to load system CA files even for loopback HTTP.
    %% Never follow redirects. This client accepts only the fixed local HTTP URL above.
    Options = [{autoredirect, false}, {timeout, 10000}, {ssl, [{verify, verify_peer}, {cacerts, []}]}],
    case httpc:request(get, {URL, [{"authorization", Auth}]}, Options, [{body_format, binary}]) of
        {ok, {{_, 200, _}, _, Body}} -> json:decode(Body);
        {ok, {{_, Status, _}, _, _}} when Status =:= 401; Status =:= 403 -> error(auth);
        _ -> pending
    end.

await(Check, Seconds) ->
    case Check() of
        true -> ok;
        false when Seconds > 0 -> timer:sleep(1000), await(Check, Seconds - 1);
        false -> error(timeout)
    end.

with_channels([], _, Acc, Test) -> Test(lists:reverse(Acc));
with_channels([Host | Rest], Params, Acc, Test) ->
    put(stage, "应用账号连接 AMQP " ++ Host),
    {ok, Conn} = amqp_connection:start(Params#amqp_params_network{host = Host}),
    try
        {ok, Ch} = amqp_connection:open_channel(Conn),
        with_channels(Rest, Params, [{Host, Ch} | Acc], Test)
    after
        amqp_connection:close(Conn, 5000)
    end.

exercise([{_, Ch} | _] = Channels, VHost, Expected, Auth) ->
    put(stage, "创建临时仲裁队列"),
    Suffix = binary:encode_hex(crypto:strong_rand_bytes(12)),
    Queue = <<"opskit.probe.", Suffix/binary>>,
    %% Expire the queue even if the deployer is interrupted before queue.delete.
    Args = [{<<"x-queue-type">>, longstr, <<"quorum">>},
            {<<"x-quorum-initial-group-size">>, long, length(Expected)},
            {<<"x-expires">>, long, 600000}],
    #'queue.declare_ok'{queue = Queue} = amqp_channel:call(Ch,
        #'queue.declare'{queue = Queue, durable = true, arguments = Args}),
    try
        put(stage, "核对仲裁队列的成员和在线副本"),
        Path = "queues/" ++ binary_to_list(uri_string:quote(VHost)) ++ "/" ++
               binary_to_list(Queue) ++ "?disable_stats=true",
        await(fun() ->
            case api(Path, Auth) of
                #{<<"type">> := <<"quorum">>, <<"members">> := Members, <<"online">> := Online} ->
                    lists:sort(Members) =:= Expected andalso lists:sort(Online) =:= Expected;
                _ -> false
            end
        end, 30),
        io:format("仲裁队列在线副本 ~B/~B。~n", [length(Expected), length(Expected)]),
        %% Each endpoint must both publish and receive. A single node loops back to itself.
        Pairs = lists:zip(Channels, tl(Channels) ++ [hd(Channels)]),
        lists:foreach(fun({From, To}) -> roundtrip(Queue, From, To) end, Pairs),
        put(stage, "删除验收队列")
    after
        #'queue.delete_ok'{} = amqp_channel:call(Ch, #'queue.delete'{queue = Queue})
    end.

roundtrip(Queue, {A, Publisher}, {B, Consumer}) ->
    put(stage, "发送持久消息及等待发布确认 " ++ A),
    #'confirm.select_ok'{} = amqp_channel:call(Publisher, #'confirm.select'{}),
    Token = crypto:strong_rand_bytes(32),
    ok = amqp_channel:call(Publisher, #'basic.publish'{routing_key = Queue, mandatory = true},
                           #amqp_msg{props = #'P_basic'{delivery_mode = 2}, payload = Token}),
    true = amqp_channel:wait_for_confirms(Publisher, {15, second}),
    put(stage, "接收、比对及确认消息 " ++ B),
    Get = #'basic.get'{queue = Queue, no_ack = false},
    {#'basic.get_ok'{delivery_tag = Tag}, #amqp_msg{payload = Token}} =
        fetch(Consumer, Get, 30),
    ok = amqp_channel:call(Consumer, #'basic.ack'{delivery_tag = Tag}),
    #'basic.get_empty'{} = amqp_channel:call(Consumer, Get),
    io:format("~s -> ~s  发布确认、消息比对、消费 ACK 通过。~n", [A, B]).

fetch(Consumer, Get, Retries) ->
    case amqp_channel:call(Consumer, Get) of
        #'basic.get_empty'{} when Retries > 0 ->
            timer:sleep(100),
            fetch(Consumer, Get, Retries - 1);
        Result -> Result
    end.
