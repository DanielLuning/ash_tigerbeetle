defmodule Mix.Tasks.AshTigerbeetle.InstallTest do
  use ExUnit.Case, async: true

  import Igniter.Test

  # The shape of a new Phoenix application after the AshPostgres installer: a repo that uses
  # AshPostgres.Repo, the repo in the children of the application, and a test helper that
  # starts ExUnit and sets the sandbox mode.
  @mix_exs """
  defmodule Test.MixProject do
    use Mix.Project

    def project do
      [app: :test, version: "0.1.0", elixir: "~> 1.18", deps: deps()]
    end

    def application do
      [mod: {Test.Application, []}, extra_applications: [:logger]]
    end

    defp deps do
      []
    end
  end
  """

  @application """
  defmodule Test.Application do
    use Application

    @impl true
    def start(_type, _args) do
      children = [
        TestWeb.Telemetry,
        Test.Repo,
        TestWeb.Endpoint
      ]

      Supervisor.start_link(children, strategy: :one_for_one, name: Test.Supervisor)
    end
  end
  """

  @repo """
  defmodule Test.Repo do
    use AshPostgres.Repo, otp_app: :test

    @impl true
    def installed_extensions do
      ["uuid-ossp", "citext"]
    end
  end
  """

  @test_helper """
  ExUnit.start()
  Ecto.Adapters.SQL.Sandbox.mode(Test.Repo, :manual)
  """

  @runtime """
  import Config

  if config_env() == :prod do
    database_url = System.get_env("DATABASE_URL")
  end
  """

  defp files(overrides \\ %{}) do
    %{
      "mix.exs" => @mix_exs,
      "lib/test/application.ex" => @application,
      "lib/test/repo.ex" => @repo,
      "test/test_helper.exs" => @test_helper,
      "config/runtime.exs" => @runtime
    }
    |> Map.merge(overrides)
    |> Map.reject(fn {_path, content} -> is_nil(content) end)
  end

  defp install(files, argv \\ []) do
    files
    |> then(&test_project(files: &1))
    |> Igniter.compose_task("ash_tigerbeetle.install", argv)
  end

  defp content(igniter, path) do
    igniter.rewrite |> Rewrite.source!(path) |> Rewrite.Source.get(:content)
  end

  describe "a new application" do
    test "the formatter imports the package and orders the section of the extension" do
      igniter = install(files())

      assert content(igniter, ".formatter.exs") =~ "import_deps: [:ash_tigerbeetle]"

      assert content(igniter, "config/config.exs") =~
               ~s|config :spark, formatter: ["Ash.Resource": [section_order: [:tigerbeetle]]]|
    end

    test "dev and test get a local replica on their own port, with its request size" do
      igniter = install(files())

      assert content(igniter, "config/dev.exs") == """
             import Config

             config :ash_tigerbeetle,
               cluster_id: 0,
               addresses: ["127.0.0.1:" <> System.get_env("TIGERBEETLE_DEV_PORT", "3000")],
               request_events_max: 253
             """

      assert content(igniter, "config/test.exs") =~
               ~s|addresses: ["127.0.0.1:" <> System.get_env("TIGERBEETLE_TEST_PORT", "3001")]|

      assert content(igniter, "config/test.exs") =~ "request_events_max: 253"
    end

    test "production reads both values from the environment in the existing prod block" do
      igniter = install(files())

      assert content(igniter, "config/runtime.exs") == """
             import Config

             if config_env() == :prod do
               database_url = System.get_env("DATABASE_URL")

               config :ash_tigerbeetle,
                 cluster_id:
                   String.to_integer(
                     System.get_env("TIGERBEETLE_CLUSTER_ID") ||
                       raise("environment variable TIGERBEETLE_CLUSTER_ID is missing")
                   ),
                 addresses:
                   String.split(
                     System.get_env("TIGERBEETLE_ADDRESSES") ||
                       raise(
                         "environment variable TIGERBEETLE_ADDRESSES is missing (comma-separated host:port)"
                       ),
                     ","
                   )
             end
             """
    end

    test "with no runtime.exs, the installer writes one with a prod block" do
      runtime = content(install(files(%{"config/runtime.exs" => nil})), "config/runtime.exs")

      assert runtime =~ "if config_env() == :prod do"
      assert runtime =~ ~s|System.get_env("TIGERBEETLE_CLUSTER_ID")|
      assert runtime =~ ~s|System.get_env("TIGERBEETLE_ADDRESSES")|
    end

    test "the application starts the client after the repo" do
      application = content(install(files()), "lib/test/application.ex")

      [before_client, _after] = String.split(application, "AshTigerBeetle.Client")
      assert before_client =~ "Test.Repo"
    end

    test "the test helper checks the replica before ExUnit starts" do
      assert content(install(files()), "test/test_helper.exs") == """
             AshTigerBeetle.Test.ensure_replica!()
             ExUnit.start()
             Ecto.Adapters.SQL.Sandbox.mode(Test.Repo, :manual)
             """
    end

    test "the repo gets ash-functions, and the codegen task makes its migration" do
      igniter = install(files())

      assert content(igniter, "lib/test/repo.ex") =~
               ~s|["uuid-ossp", "citext", "ash-functions"]|

      assert_has_task(igniter, "ash.codegen", ["add_ash_functions"])
    end

    test "the notice says how to start the replica" do
      igniter = install(files())

      assert_has_notice(igniter, &(&1 =~ "mix ash_tigerbeetle.start"))
      assert igniter.warnings == []
      assert igniter.issues == []
    end
  end

  describe "a second run" do
    test "changes nothing" do
      files()
      |> install()
      |> apply_igniter!()
      |> Igniter.compose_task("ash_tigerbeetle.install", [])
      |> assert_unchanged()
    end

    test "keeps values that the application set" do
      dev = """
      import Config

      config :ash_tigerbeetle, cluster_id: 7, addresses: ["10.0.0.1:3000"]
      """

      igniter = install(files(%{"config/dev.exs" => dev}))

      assert content(igniter, "config/dev.exs") =~ "cluster_id: 7"
      assert content(igniter, "config/dev.exs") =~ ~s|addresses: ["10.0.0.1:3000"]|
      assert content(igniter, "config/dev.exs") =~ "request_events_max: 253"
    end
  end

  describe "the test helper" do
    test "with the check already there, nothing changes" do
      helper = "AshTigerBeetle.Test.ensure_replica!()\nExUnit.start()\n"

      files(%{"test/test_helper.exs" => helper})
      |> install()
      |> assert_unchanged("test/test_helper.exs")
    end

    test "with only ExUnit.start, the check goes before it" do
      igniter = install(files(%{"test/test_helper.exs" => "ExUnit.start(capture_log: true)\n"}))

      assert content(igniter, "test/test_helper.exs") ==
               "AshTigerBeetle.Test.ensure_replica!()\nExUnit.start(capture_log: true)\n"
    end

    test "with no ExUnit.start, a warning names the line to add" do
      files(%{"test/test_helper.exs" => "Code.put_compiler_option(:warnings_as_errors, true)\n"})
      |> install()
      |> assert_unchanged("test/test_helper.exs")
      |> assert_has_warning(&(&1 =~ "has no ExUnit.start"))
    end

    test "with no test helper, a warning names the line to add" do
      # test_project always writes a test helper; remove it first.
      files()
      |> then(&test_project(files: &1))
      |> Igniter.rm("test/test_helper.exs")
      |> apply_igniter!()
      |> Igniter.compose_task("ash_tigerbeetle.install", [])
      |> assert_has_warning(&(&1 =~ "No test/test_helper.exs"))
    end
  end

  describe "ash-functions in the repo" do
    test "a repo with no installed_extensions/0 gets one" do
      repo = """
      defmodule Test.Repo do
        use AshPostgres.Repo, otp_app: :test
      end
      """

      igniter = install(files(%{"lib/test/repo.ex" => repo}))

      assert content(igniter, "lib/test/repo.ex") =~
               ~s|def installed_extensions do\n    ["ash-functions"]|

      assert_has_task(igniter, "ash.codegen", ["add_ash_functions"])
    end

    test "with the entry already there, the repo is unchanged and there is no codegen" do
      repo = String.replace(@repo, ~s|"citext"]|, ~s|"citext", "ash-functions"]|)

      igniter = install(files(%{"lib/test/repo.ex" => repo}))

      assert_unchanged(igniter, "lib/test/repo.ex")
      assert igniter.tasks == []
    end

    test "a plain Ecto repo is left as it is, and a warning names the AshPostgres installer" do
      repo = """
      defmodule Test.Repo do
        use Ecto.Repo, otp_app: :test, adapter: Ecto.Adapters.Postgres
      end
      """

      files(%{"lib/test/repo.ex" => repo})
      |> install()
      |> assert_unchanged("lib/test/repo.ex")
      |> assert_has_warning(&(&1 =~ "mix igniter.install ash_postgres"))
    end

    test "installed_extensions/0 that does not return a list is left as it is" do
      repo = """
      defmodule Test.Repo do
        use AshPostgres.Repo, otp_app: :test

        @impl true
        def installed_extensions do
          base_extensions()
        end

        defp base_extensions, do: ["citext"]
      end
      """

      files(%{"lib/test/repo.ex" => repo})
      |> install()
      |> assert_unchanged("lib/test/repo.ex")
      |> assert_has_warning(&(&1 =~ "does not return a list"))
    end

    test "with no repo module, a warning names --repo and atomic_range_check?" do
      igniter = install(files(%{"lib/test/repo.ex" => nil}))

      assert_has_warning(igniter, &(&1 =~ "--repo" and &1 =~ "atomic_range_check?: false"))
    end

    test "--repo names another repo" do
      repo = String.replace(@repo, "Test.Repo", "Test.Ledger.Repo")

      igniter =
        files(%{"lib/test/repo.ex" => nil, "lib/test/ledger/repo.ex" => repo})
        |> install(["--repo", "Test.Ledger.Repo"])

      assert content(igniter, "lib/test/ledger/repo.ex") =~ ~s|"ash-functions"|
    end

    test "--no-ash-functions leaves the repo as it is" do
      igniter = install(files(), ["--no-ash-functions"])

      assert_unchanged(igniter, "lib/test/repo.ex")
      assert igniter.tasks == []
    end
  end

  describe "the section order" do
    test "the section of the extension goes first, as AshPostgres puts its own" do
      config = """
      import Config

      config :spark, formatter: ["Ash.Resource": [section_order: [:postgres, :resource]]]
      """

      assert content(install(files(%{"config/config.exs" => config})), "config/config.exs") =~
               "section_order: [:tigerbeetle, :postgres, :resource]"
    end
  end
end
