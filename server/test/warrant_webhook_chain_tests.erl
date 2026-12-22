-module(warrant_webhook_chain_tests).
-include_lib("eunit/include/eunit.hrl").

webhook_chain_test_() ->
    {setup, fun setup/0, fun cleanup/1,
     [fun webhook_first/0, fun mixed_writers/0]}.

setup() ->
    Dir = filename:join("/tmp", "warrant-chain-" ++
                        binary_to_list(binary:encode_hex(crypto:strong_rand_bytes(8)))),
    ok = file:make_dir(Dir),
    {ok, Pid} = ledger_db:start_link(Dir),
    {Pid, Dir}.

cleanup({Pid, Dir}) ->
    gen_server:stop(Pid),
    file:del_dir_r(Dir).

push(Project, Ref, Shas) ->
    Commits = [#{id => Sha, message => <<"change">>,
                 timestamp => <<"2026-12-22T12:00:00Z">>} || Sha <- Shas],
    warrant_webhook_handler:handle_event(
        <<"push">>, #{ref => Ref, commits => Commits}, <<"org">>, Project).

rows(Project) ->
    ledger_db:q(<<"SELECT seq, commit_sha, timestamp, prev_chain_hash, chain_hash
                   FROM hash_chain WHERE org = ?1 AND project = ?2 ORDER BY seq">>,
                [<<"org">>, Project]).

webhook_first() ->
    P = <<"first">>,
    ok = push(P, <<"refs/heads/topic">>, [<<"ignored">>]),
    ?assertEqual([], rows(P)),
    ok = push(P, <<"refs/heads/main">>, [<<"a">>, <<"b">>]),
    Rows = rows(P),
    [{_, <<"a">>, _, <<"genesis">>, H}, {_, <<"b">>, _, H, H2}] = Rows,
    ?assertEqual(64, byte_size(H)),
    ?assertEqual(64, byte_size(H2)),
    ?assertEqual({ok, 2}, ledger_hash_handler:verify_chain(Rows)).

mixed_writers() ->
    P = <<"mixed">>,
    {ok, #{seq := Seq, chain_hash := H}} =
        ledger_db:append_hash(<<"org">>, P, <<"a">>, null, <<"first">>, <<"api">>, <<"t1">>),
    ok = push(P, <<"refs/heads/master">>, [<<"b">>]),
    {ok, #{prev_chain_hash := H2}} =
        ledger_db:append_hash(<<"org">>, P, <<"c">>, null, <<"last">>, <<"api">>, <<"t3">>),
    Rows = rows(P),
    [{Seq, <<"a">>, _, <<"genesis">>, H}, {_, <<"b">>, _, H, H2},
     {_, <<"c">>, _, H2, _}] = Rows,
    ?assertEqual({ok, 3}, ledger_hash_handler:verify_chain(Rows)).
