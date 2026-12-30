defmodule Techat.RuntimeConfigTest do
  # config/runtime.exs as a production release reads it: each setting in
  # docs/CONFIG.md, with a value that cannot work, stops the start with a
  # sentence naming the variable. Changes the environment, so not async.
  use ExUnit.Case

  @vars ~w(TECHAT_DATA SECRET_KEY_BASE PHX_HOST PHX_SCHEME PORT PHX_SERVER POOL_SIZE
           TECHAT_TRUSTED_PROXIES TECHAT_ALLOWED_ORIGINS TECHAT_MAX_UPLOAD_MB
           TECHAT_MAX_PHOTO_MB TECHAT_MAX_UPLOAD_MB_PER_HOUR TECHAT_MAX_RESTORE_GB
           TECHAT_BIND TECHAT_STOP_ON_STDIN_CLOSE TECHAT_LOCAL_SETUP)
  @secret String.duplicate("s", 64)

  setup do
    saved = Map.new(@vars, &{&1, System.get_env(&1)})

    data =
      Path.join(System.tmp_dir!(), "techat-runtime-test-#{System.unique_integer([:positive])}")

    on_exit(fn ->
      for {name, value} <- saved,
          do: if(value, do: System.put_env(name, value), else: System.delete_env(name))

      File.rm_rf!(data)
    end)

    %{data: data}
  end

  # The production config for these variables (all others unset).
  defp read(env) do
    for name <- @vars, do: System.delete_env(name)
    for {name, value} <- env, do: System.put_env(name, value)
    Config.Reader.read!(Path.expand("../../config/runtime.exs", __DIR__), env: :prod)
  end

  defp base(ctx), do: %{"TECHAT_DATA" => ctx.data, "SECRET_KEY_BASE" => @secret}

  defp endpoint(config), do: config[:techat][TechatWeb.Endpoint]

  test "the defaults: http on localhost:4000, no Secure cookies", ctx do
    config = read(base(ctx))
    assert endpoint(config)[:url] == [host: "localhost", port: 4000, scheme: "http"]
    assert endpoint(config)[:check_origin] == {TechatWeb.Origins, :allowed?, []}
    assert config[:techat][:allowed_origins] == []
    assert config[:techat][:secure_cookies] == false
    assert config[:techat][Techat.Backup][:max_restore_gb] == 100
  end

  # The origin rule (TechatWeb.Origins) against the address this config makes.
  defp origin_ok?(config, origin) do
    url = endpoint(config)[:url]
    public = %URI{scheme: url[:scheme], host: url[:host], port: url[:port]}
    TechatWeb.Origins.allowed?(origin, public, config[:techat][:allowed_origins])
  end

  test "the bind address: every interface by default, TECHAT_BIND when set", ctx do
    assert endpoint(read(base(ctx)))[:http][:ip] == {0, 0, 0, 0, 0, 0, 0, 0}

    config = read(Map.put(base(ctx), "TECHAT_BIND", " 127.0.0.1 "))
    assert endpoint(config)[:http][:ip] == {127, 0, 0, 1}
    assert endpoint(config)[:http][:port] == 4000

    assert endpoint(read(Map.put(base(ctx), "TECHAT_BIND", "::1")))[:http][:ip] ==
             {0, 0, 0, 0, 0, 0, 0, 1}
  end

  test "the server stops with its standard input only when TECHAT_STOP_ON_STDIN_CLOSE is true",
       ctx do
    assert read(base(ctx))[:techat][:stop_on_stdin_close] == false

    for value <- ["true", " 1 ", "TRUE"],
        do:
          assert(
            read(Map.put(base(ctx), "TECHAT_STOP_ON_STDIN_CLOSE", value))[:techat][
              :stop_on_stdin_close
            ] == true
          )

    for value <- ["false", "0", ""],
        do:
          assert(
            read(Map.put(base(ctx), "TECHAT_STOP_ON_STDIN_CLOSE", value))[:techat][
              :stop_on_stdin_close
            ] == false
          )

    error =
      assert_raise RuntimeError, fn ->
        read(Map.put(base(ctx), "TECHAT_STOP_ON_STDIN_CLOSE", "yes please"))
      end

    assert error.message =~ "TECHAT_STOP_ON_STDIN_CLOSE must be true or false"
  end

  test "setup from this machine with no code only when TECHAT_LOCAL_SETUP is true, and it is true or false",
       ctx do
    assert read(base(ctx))[:techat][:local_setup] == false
    assert read(Map.put(base(ctx), "TECHAT_LOCAL_SETUP", "true"))[:techat][:local_setup] == true

    for value <- ["", "false", " false "] do
      assert read(Map.put(base(ctx), "TECHAT_LOCAL_SETUP", value))[:techat][:local_setup] ==
               false,
             value
    end

    for value <- ["1", "yes", "TRUE", "off"] do
      error =
        assert_raise RuntimeError, fn ->
          read(Map.put(base(ctx), "TECHAT_LOCAL_SETUP", value))
        end

      assert error.message ==
               "TECHAT_LOCAL_SETUP must be true or false, for example " <>
                 "TECHAT_LOCAL_SETUP=false; it is #{inspect(value)}."
    end
  end

  defmodule Ok do
    @behaviour Plug
    def init(opts), do: opts
    def call(conn, _opts), do: Plug.Conn.send_resp(conn, 200, "ok")
  end

  # The desktop app sets TECHAT_BIND=127.0.0.1. A server started with the
  # http options this config makes answers on loopback and refuses a
  # connection to any other address of this machine.
  test "with TECHAT_BIND=127.0.0.1 another address of this machine is refused", ctx do
    other =
      case :inet.getifaddrs() do
        {:ok, ifaces} ->
          for {_name, opts} <- ifaces,
              {:addr, {a, _, _, _} = addr} <- opts,
              a != 127,
              do: addr

        _ ->
          []
      end

    if other == [], do: flunk("this machine has no IPv4 address besides loopback")

    http = endpoint(read(Map.put(base(ctx), "TECHAT_BIND", "127.0.0.1")))[:http]

    server =
      start_supervised!({Bandit, plug: __MODULE__.Ok, ip: http[:ip], port: 0, startup_log: false})

    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)

    assert {:ok, socket} = :gen_tcp.connect({127, 0, 0, 1}, port, [:binary], 1000)
    :gen_tcp.close(socket)

    for addr <- other do
      assert {:error, _} = :gen_tcp.connect(addr, port, [:binary], 1000), inspect(addr)
    end
  end

  test "on localhost, the socket also takes the loopback spellings on the same port, and only those",
       ctx do
    config = read(base(ctx))

    for origin <- ["http://localhost:4000", "http://127.0.0.1:4000", "http://[::1]:4000"],
        do: assert(origin_ok?(config, origin), origin)

    for origin <- [
          "http://127.0.0.1:4001",
          "https://127.0.0.1:4000",
          "http://127.0.0.2:4000",
          "http://[::2]:4000",
          "http://localhost.evil.example:4000",
          "http://evil.example",
          "http://127.0.0.1",
          "null"
        ],
        do: refute(origin_ok?(config, origin), origin)
  end

  test "on a public name, loopback addresses are refused", ctx do
    config = read(Map.put(base(ctx), "PHX_HOST", "chat.example.com"))
    assert origin_ok?(config, "https://chat.example.com")
    assert origin_ok?(config, "https://CHAT.example.com:443")

    for origin <- [
          "http://127.0.0.1:4000",
          "http://localhost:4000",
          "http://[::1]:4000",
          "http://chat.example.com",
          "https://chat.example.com:8443",
          "https://evil.example"
        ],
        do: refute(origin_ok?(config, origin), origin)
  end

  test "a public name means https on 443, Secure cookies and HSTS", ctx do
    config = read(Map.put(base(ctx), "PHX_HOST", "chat.example.com"))
    assert endpoint(config)[:url] == [host: "chat.example.com", port: 443, scheme: "https"]
    assert endpoint(config)[:check_origin] == {TechatWeb.Origins, :allowed?, []}
    assert config[:techat][:secure_cookies] and config[:techat][:hsts]
  end

  # Each bad value: the variable, the value, and the start refused.
  @bad [
    {"PHX_HOST", "https://chat.example.com"},
    {"PHX_HOST", "chat.example.com:8443"},
    {"PHX_HOST", "chat.example.com/techat"},
    {"PHX_HOST", "chat example.com"},
    {"PHX_SCHEME", "ftp"},
    {"PORT", "http"},
    {"PORT", "0"},
    {"PORT", "70000"},
    {"POOL_SIZE", "lots"},
    {"TECHAT_TRUSTED_PROXIES", "10.0.0.0/33"},
    {"TECHAT_TRUSTED_PROXIES", "cloudflared"},
    {"TECHAT_ALLOWED_ORIGINS", "chat2.example.com"},
    {"TECHAT_ALLOWED_ORIGINS", "https://chat2.example.com/path"},
    {"TECHAT_ALLOWED_ORIGINS", "https://"},
    {"TECHAT_ALLOWED_ORIGINS", "http://:4000"},
    {"SECRET_KEY_BASE", "too-short"},
    {"TECHAT_MAX_UPLOAD_MB", "-1"},
    {"TECHAT_MAX_PHOTO_MB", "five"},
    {"TECHAT_MAX_UPLOAD_MB_PER_HOUR", "0"},
    {"TECHAT_MAX_RESTORE_GB", "0.5"},
    {"TECHAT_DATA", " "},
    {"TECHAT_BIND", "localhost"},
    {"TECHAT_BIND", "127.0.0.1:4000"},
    {"TECHAT_BIND", "300.0.0.1"}
  ]

  for {name, value} <- @bad do
    test "#{name}=#{inspect(value)} stops the start and says why", ctx do
      error =
        assert_raise RuntimeError, fn ->
          read(Map.put(base(ctx), unquote(name), unquote(value)))
        end

      assert error.message =~ unquote(name)
      assert error.message =~ "for example"
    end
  end

  test "good values for each are taken", ctx do
    config =
      read(
        Map.merge(base(ctx), %{
          "PHX_HOST" => "chat.example.com",
          "PORT" => "8080",
          "POOL_SIZE" => "3",
          "TECHAT_TRUSTED_PROXIES" => "10.47.53.0/24, 127.0.0.1, ::1",
          "TECHAT_ALLOWED_ORIGINS" => "https://chat2.example.com",
          "TECHAT_MAX_UPLOAD_MB" => "50",
          "TECHAT_MAX_RESTORE_GB" => "20"
        })
      )

    assert endpoint(config)[:http][:port] == 8080

    assert config[:techat][:allowed_origins] == ["https://chat2.example.com"]
    assert origin_ok?(config, "https://chat2.example.com")
    refute origin_ok?(config, "http://chat2.example.com")

    assert config[:techat][Techat.Repo][:pool_size] == 3
    assert config[:techat][Techat.Uploads][:max_upload_mb] == 50
    assert config[:techat][Techat.Backup][:max_restore_gb] == 20
  end

  test "the secret: written once, by the server that has the folder, 0600, and kept", ctx do
    env = %{"TECHAT_DATA" => ctx.data}
    path = Path.join(ctx.data, "secret_key_base")
    File.mkdir_p!(ctx.data)

    # Reading the configuration writes nothing, for a command or a server.
    for env <- [env, Map.put(env, "PHX_SERVER", "true")] do
      assert byte_size(endpoint(read(env))[:secret_key_base]) >= 64
      assert File.ls!(ctx.data) == []
    end

    first = read(Map.put(env, "PHX_SERVER", "true"))
    assert first[:techat][:secret_key_file] == path
    assert Techat.SecretKey.settle(path, endpoint(first)[:secret_key_base]) == :ok
    assert File.ls!(ctx.data) == ["secret_key_base"]
    assert Bitwise.band(File.stat!(path).mode, 0o777) == 0o600
    again = read(Map.put(env, "PHX_SERVER", "true"))
    assert endpoint(first)[:secret_key_base] == endpoint(again)[:secret_key_base]
    assert Techat.SecretKey.settle(path, endpoint(again)[:secret_key_base]) == :ok

    # Another one there by now is never replaced, nor served beside.
    File.write!(path, @secret)

    assert {:error, "the key that signs cookies" <> _} =
             Techat.SecretKey.settle(path, endpoint(again)[:secret_key_base])

    assert File.read!(path) == @secret

    # Given, it is used and nothing is written.
    File.rm!(path)
    given = read(Map.merge(env, %{"PHX_SERVER" => "true", "SECRET_KEY_BASE" => @secret}))
    assert endpoint(given)[:secret_key_base] == @secret
    assert given[:techat][:secret_key_file] == nil
    refute File.exists?(path)
  end
end
