if Code.ensure_loaded?(Igniter) do
  defmodule Mix.Tasks.AshTigerbeetle.Install do
    @shortdoc "Installs AshTigerBeetle into an application with Ash and AshPostgres"

    @moduledoc """
    #{@shortdoc}. Run it with Igniter (the package is not on Hex yet, so name its repository):

        mix igniter.install ash_tigerbeetle@github:DanielLuning/ash_tigerbeetle

    Add `--dry-run` to see the changes first.

    It changes only the dependencies, the config, the application, the formatter, the
    repo and `test/test_helper.exs`, and it never changes a resource: which resources hold
    Accounts and Transfers is your choice. Each step keeps what is already there, so the
    task can run again.

      * `.formatter.exs` imports `:ash_tigerbeetle`, and the Spark formatter puts the
        section `tigerbeetle` in the section order of a resource.
      * `config/dev.exs` and `config/test.exs` get `cluster_id: 0`, the address
        `127.0.0.1` with the port from `TIGERBEETLE_DEV_PORT` (default 3000) or
        `TIGERBEETLE_TEST_PORT` (default 3001), and `request_events_max: 253`, the request
        size of the local replica that `mix ash_tigerbeetle.start` runs.
      * `config/runtime.exs` reads `TIGERBEETLE_CLUSTER_ID` and `TIGERBEETLE_ADDRESSES`
        (comma-separated) in production, and raises at boot when one is missing.
      * The application starts `AshTigerBeetle.Client` after the repo.
      * `test/test_helper.exs` calls `AshTigerBeetle.Test.ensure_replica!/0` before
        `ExUnit.start/1`, so a test run without a replica fails at once.
      * The repo's `installed_extensions/0` lists `"ash-functions"`: the atomic range check
        of `AshTigerBeetle.Type.Amount` needs it. AshPostgres's installer adds it too.

    ## Options

      * `--repo` (`-r`) - the repo module. Defaults to the `Repo` module of the application.
      * `--no-ash-functions` - leave `installed_extensions/0` as it is. Then set
        `constraints: [atomic_range_check?: false]` on each `AshTigerBeetle.Type.Amount`
        attribute: without the function, every atomic update of an amount fails.
    """

    use Igniter.Mix.Task

    alias Igniter.Code.Common
    alias Igniter.Code.Function, as: CodeFunction
    alias Igniter.Code.List, as: CodeList
    alias Igniter.Code.Module, as: CodeModule
    alias Igniter.Project.{Application, Config, Formatter}
    alias Igniter.Project.Module, as: ProjectModule

    @impl Igniter.Mix.Task
    def info(_argv, _composing_task) do
      %Igniter.Mix.Task.Info{
        group: :ash,
        schema: [repo: :string, ash_functions: :boolean, yes: :boolean],
        defaults: [ash_functions: true],
        aliases: [r: :repo, y: :yes],
        example: "mix igniter.install ash_tigerbeetle@github:DanielLuning/ash_tigerbeetle"
      }
    end

    @impl Igniter.Mix.Task
    def igniter(igniter) do
      opts = igniter.args.options

      repo =
        case opts[:repo] do
          nil -> ProjectModule.module_name(igniter, "Repo")
          name -> ProjectModule.parse(name)
        end

      igniter
      |> Formatter.import_dep(:ash_tigerbeetle)
      |> Spark.Igniter.prepend_to_section_order(:"Ash.Resource", [:tigerbeetle])
      |> configure_local("dev.exs", "TIGERBEETLE_DEV_PORT", "3000")
      |> configure_local("test.exs", "TIGERBEETLE_TEST_PORT", "3001")
      |> configure_prod()
      |> Application.add_new_child(AshTigerBeetle.Client,
        after: &(&1 == repo)
      )
      |> add_replica_check()
      |> add_ash_functions(repo, opts[:ash_functions])
      |> add_notices()
    end

    # A local replica: cluster 0, its own port in each environment (so a test run never
    # touches dev data), and the request size of a replica started with --development.
    defp configure_local(igniter, file, port_env, port) do
      address =
        Sourceror.parse_string!(~s|["127.0.0.1:" <> System.get_env("#{port_env}", "#{port}")]|)

      igniter
      |> Config.configure_new(file, :ash_tigerbeetle, [:cluster_id], 0)
      |> Config.configure_new(
        file,
        :ash_tigerbeetle,
        [:addresses],
        {:code, address}
      )
      |> Config.configure_new(file, :ash_tigerbeetle, [:request_events_max], 253)
    end

    # No production default: a missing value raises at boot.
    defp configure_prod(igniter) do
      cluster_id =
        Sourceror.parse_string!("""
        String.to_integer(
          System.get_env("TIGERBEETLE_CLUSTER_ID") ||
            raise("environment variable TIGERBEETLE_CLUSTER_ID is missing")
        )
        """)

      addresses =
        Sourceror.parse_string!("""
        String.split(
          System.get_env("TIGERBEETLE_ADDRESSES") ||
            raise("environment variable TIGERBEETLE_ADDRESSES is missing (comma-separated host:port)"),
          ","
        )
        """)

      keep = [updater: &{:ok, &1}]

      igniter
      |> Config.configure_runtime_env(
        :prod,
        :ash_tigerbeetle,
        [:cluster_id],
        {:code, cluster_id},
        keep
      )
      |> Config.configure_runtime_env(
        :prod,
        :ash_tigerbeetle,
        [:addresses],
        {:code, addresses},
        keep
      )
    end

    @test_helper "test/test_helper.exs"

    # Before ExUnit.start, after the application (and its client) started.
    defp add_replica_check(igniter) do
      if Igniter.exists?(igniter, @test_helper) do
        Igniter.update_elixir_file(igniter, @test_helper, &add_replica_check_call/1)
      else
        Igniter.add_warning(
          igniter,
          "No #{@test_helper}: add AshTigerBeetle.Test.ensure_replica!() before ExUnit.start()."
        )
      end
    end

    defp add_replica_check_call(zipper) do
      call = &CodeFunction.function_call?(&1, {AshTigerBeetle.Test, :ensure_replica!}, 0)
      start = &CodeFunction.function_call?(&1, {ExUnit, :start}, [0, 1])

      if match?({:ok, _}, Common.move_to(zipper, call)) do
        {:ok, zipper}
      else
        case Common.move_to(zipper, start) do
          {:ok, start_zipper} ->
            {:ok,
             Common.add_code(start_zipper, "AshTigerBeetle.Test.ensure_replica!()",
               placement: :before
             )}

          :error ->
            {:warning,
             "#{@test_helper} has no ExUnit.start: add AshTigerBeetle.Test.ensure_replica!() before it."}
        end
      end
    end

    @without_ash_functions """
     Add "ash-functions" to the installed_extensions/0 of the repo, or set
    constraints: [atomic_range_check?: false] on each AshTigerBeetle.Type.Amount attribute.
    """

    defp add_ash_functions(igniter, _repo, false), do: igniter

    # Only an AshPostgres repo has installed_extensions/0. A change needs a migration, so the
    # codegen task runs after the install; when the entry is there, nothing changes.
    defp add_ash_functions(igniter, repo, _true) do
      case ProjectModule.find_module(igniter, repo) do
        {:ok, {igniter, _source, zipper}} ->
          case ash_functions_state(zipper, repo) do
            :present ->
              igniter

            :missing ->
              igniter
              |> ProjectModule.find_and_update_module!(repo, &add_ash_functions_to/1)
              |> Ash.Igniter.codegen("add_ash_functions")

            {:warning, text} ->
              Igniter.add_warning(igniter, text <> @without_ash_functions)
          end

        {:error, igniter} ->
          Igniter.add_warning(
            igniter,
            "There is no repo module #{inspect(repo)} (set it with --repo)." <>
              @without_ash_functions
          )
      end
    end

    defp ash_functions_state(zipper, repo) do
      with {:ok, body} <- Common.move_to_do_block(zipper),
           {:ok, _use} <- CodeModule.move_to_use(body, AshPostgres.Repo) do
        extensions_state(body, repo)
      else
        _ ->
          {:warning,
           "#{inspect(repo)} is not an AshPostgres.Repo: run mix igniter.install ash_postgres " <>
             "first, then this installer again."}
      end
    end

    defp extensions_state(body, repo) do
      with {:ok, def_zipper} <- CodeFunction.move_to_def(body, :installed_extensions, 0),
           {:ok, list} <- Common.move_right(def_zipper, &CodeList.list?/1) do
        if CodeList.find_list_item_index(
             list,
             &Common.nodes_equal?(&1, "ash-functions")
           ),
           do: :present,
           else: :missing
      else
        :error ->
          case CodeFunction.move_to_def(body, :installed_extensions, 0) do
            {:ok, _def} ->
              {:warning, "installed_extensions/0 of #{inspect(repo)} does not return a list."}

            :error ->
              :missing
          end
      end
    end

    defp add_ash_functions_to(zipper) do
      with {:ok, zipper} <- CodeFunction.move_to_def(zipper, :installed_extensions, 0),
           {:ok, zipper} <- Common.move_right(zipper, &CodeList.list?/1) do
        CodeList.append_new_to_list(zipper, "ash-functions")
      else
        :error ->
          {:ok,
           Common.add_code(zipper, """
           @impl true
           def installed_extensions do
             ["ash-functions"]
           end
           """)}
      end
    end

    defp add_notices(igniter) do
      Igniter.add_notice(igniter, """
      AshTigerBeetle: start a local TigerBeetle replica.
        Development: mix ash_tigerbeetle.start
        Tests:       MIX_ENV=test mix ash_tigerbeetle.start --detach
      The tasks download the pinned TigerBeetle release into _build, or run its container
      with --runner podman or --runner docker. A replica that you run in a container of your
      own needs io_uring, which the default seccomp profile blocks. See the testing guide.
      """)
    end
  end
else
  defmodule Mix.Tasks.AshTigerbeetle.Install do
    @shortdoc "Installs AshTigerBeetle. Needs Igniter"

    @moduledoc """
    #{@shortdoc}: add igniter to your dependencies, or run

        mix igniter.install ash_tigerbeetle@github:DanielLuning/ash_tigerbeetle

    With Igniter, `mix help ash_tigerbeetle.install` lists the changes and the option
    `--no-ash-functions`. The README lists the steps by hand.
    """

    use Mix.Task

    @impl Mix.Task
    def run(_argv) do
      Mix.shell().error("""
      The task ash_tigerbeetle.install needs Igniter. Add igniter to your dependencies, or run
      mix igniter.install ash_tigerbeetle@github:DanielLuning/ash_tigerbeetle
      and try again. The README lists the steps by hand.
      """)

      exit({:shutdown, 1})
    end
  end
end
